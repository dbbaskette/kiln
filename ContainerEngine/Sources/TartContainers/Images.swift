import Containerization
import ContainerizationOCI
import Foundation
import Virtualization

extension ContainerArchitecture {
    var platform: Platform { Platform(arch: rawValue, os: "linux") }

    func requireRuntime() throws {
        if self == .amd64 {
            switch VZLinuxRosettaDirectoryShare.availability {
            case .installed: break
            case .notInstalled: throw ContainerIssue("Install Rosetta on this Mac to run AMD64 images, then start again.")
            default: throw ContainerIssue("This Mac cannot run Intel containers through Rosetta. Choose an ARM64 image.")
            }
        }
    }
}

private let supported: [ContainerArchitecture] = [.arm64, .amd64]

func storage(_ arch: ContainerArchitecture) throws -> ImageStore {
    guard arch != .automatic else { throw ContainerIssue("Choose an image architecture.") }
    return try ImageStore(path: paths.imageStore(arch))
}

// A store's local index is platform-filtered. Use an empty metadata store to
// query the registry so a previous pull cannot hide the other architecture.
func available(_ ref: String) async throws -> Set<ContainerArchitecture> {
    let scratch = paths.root.appendingPathComponent("probe-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let probe = try ImageStore(path: scratch)
    let platforms = try await probe.platforms(reference: ref, insecure: localRegistry(ref))
    return Set(supported.filter { platforms.contains($0.platform) })
}

func localRegistry(_ ref: String) -> Bool {
    ref.hasPrefix("localhost:5001/") || ref.hasPrefix("127.0.0.1:5001/")
}

func fetch(_ reference: String, preference: ContainerArchitecture, refresh: Bool = false) async throws
    -> (Containerization.Image, ContainerArchitecture) {
    let ref = ContainerSpec.reference(reference)
    _ = try Reference.parse(ref)
    guard !ref.hasPrefix(pinPrefix) else { throw ContainerIssue("Reserved image name.") }
    if !refresh {
        for arch in supported where preference == .automatic || preference == arch {
            if let cached = try await storage(arch).getOrNil(reference: ref) {
                try arch.requireRuntime()
                return (cached, arch)
            }
        }
    }
    guard !ref.hasPrefix("localhost/kiln-build/") else {
        throw ContainerIssue("Local build missing for this platform. Rebuild or import its OCI archive.")
    }
    let arch = try preference.resolve(available: await available(ref))
    if !refresh { try arch.requireRuntime() }
    let store = try storage(arch)
    let previous = try await store.getOrNil(reference: ref)
    let image = try await store.pull(reference: ref, platform: arch.platform, insecure: localRegistry(ref))
    do {
        let config = try await image.config(for: arch.platform)
        guard config.os == "linux", config.architecture == arch.rawValue else {
            throw ContainerIssue("The image configuration does not match Linux \(arch.title).")
        }
        return (image, arch)
    } catch {
        if let previous { _ = try? await store.create(description: previous.description) }
        else { try? await store.delete(reference: ref) }
        throw error
    }
}

func catalog() async throws -> [ContainerImage] {
    var result = [ContainerImage]()
    for arch in supported {
        let store = try storage(arch)
        for image in try await store.list() where !image.reference.hasPrefix(pinPrefix) {
            guard let manifest = try? await image.manifest(for: arch.platform),
                  let metadata = try? await image.config(for: arch.platform),
                  let descriptor = try? await image.descriptor(for: arch.platform) else { continue }
            let config = metadata.config
            result.append(ContainerImage(reference: image.reference, digest: descriptor.digest,
                                         bytes: manifest.layers.reduce(0) { $0 + $1.size },
                                         command: (config?.entrypoint ?? []) + (config?.cmd ?? []), architecture: arch))
        }
    }
    return result.sorted {
        $0.reference == $1.reference ? $0.architecture == .arm64 && $1.architecture != .arm64 : $0.reference < $1.reference
    }
}
