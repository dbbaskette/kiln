import Foundation
import Darwin
import CryptoKit

extension GoldenImage {
    var supportsLinked: Bool {
        pcID == nil && os == "darwin" && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }
    var preparedRepository: String { "tart-library/prepared-" + id.uuidString.lowercased() }
}

// The preparation is version-specific. The local seed is a never-booted, empty
// Tart overlay, outside vms/ so it can't be selected as a guest or a CI base.
struct LinkedBase: Codable, Equatable {
    let version: UUID
    let repository, digest: String
    var pin: String { RegistryImage.host + "/" + repository + "@" + digest }
    var tag: String { RegistryImage.host + "/" + repository + ":base" }

    var valid: Bool {
        digest.range(of: #"\Asha256:[a-f0-9]{64}\z"#, options: .regularExpression) != nil &&
        (try? LocalPublication(repository + ":base").image.repository) == repository
    }

    static func known(_ image: GoldenImage, _ settings: VMPreferences?) -> Self? {
        guard let settings, settings.machineIdentity == image.identity else { return nil }
        if let linked = settings.linkedBase, linked.version == image.id, linked.valid { return linked }
        guard settings.publishedImageFingerprint == image.digest,
              let reference = settings.publishedImageReference.flatMap(OCIImageReference.init),
              reference.host == RegistryImage.host, let digest = settings.publishedImageDigest else { return nil }
        let base = Self(version: image.id, repository: reference.repository, digest: digest)
        return base.valid ? base : nil
    }

    func automatic(_ image: GoldenImage, settings: VMPreferences) -> Bool {
        guard Self.known(image, settings) == self,
              settings.explicitPublications?.keys.contains(where: { OCIImageReference($0)?.repository == repository }) != true
        else { return false }
        return repository == image.preparedRepository ||
            (tag == LocalStackedClonePlan(sourceName: image.name).imageReference &&
             settings.publishedImageReference == tag && settings.publishedImageDigest == digest)
    }
}

struct LinkedSeed: Codable, Equatable {
    static let files = ["config.json", "nvram.bin", "manifest.json", "overlay.asif"]
    let base: LinkedBase
    let content: String
    let stamps: [String]
    let backing: [String]
}

extension GoldenVault {
    var tartCache: URL { root.deletingLastPathComponent().appendingPathComponent("cache") }
    func seedFolder(_ image: GoldenImage) -> URL { vault.appendingPathComponent("linked-" + image.id.uuidString) }

    func checkLinked(_ image: GoldenImage) throws {
        guard image.supportsLinked, try load().image(image.key) == image, isIntact(image),
              try VMInventory.state(at: folder(image)) == "stopped",
              VMDiskLayout.inspect(name: image.name, root: root) == .standalone else {
            throw PCError("The Golden Image changed or started. Refresh and check the protected version.")
        }
    }

    func cacheFolder(_ base: LinkedBase) -> URL {
        tartCache.appendingPathComponent("OCIs/localhost%3A5001/" + base.repository + "/" + base.digest)
    }

    private func safeCachePath(_ dir: URL) -> Bool {
        let relative = String(dir.path.dropFirst(tartCache.path.count + 1))
        let home = root.deletingLastPathComponent().resolvingSymlinksInPath()
        return dir.resolvingSymlinksInPath().path == home.appendingPathComponent("cache/" + relative).path
    }

    func checkedCache(_ base: LinkedBase) throws -> [String] {
        let dir = cacheFolder(base)
        guard base.valid, safeCachePath(dir),
              VMDiskLayout.inspect(name: base.digest, root: dir.deletingLastPathComponent()) == .standalone else {
            throw PCError("Missing or linked cache folder.")
        }
        let stamp = try stamps(dir, ["config.json", "nvram.bin", "disk.img", "manifest.json"])
        let manifest = dir.appendingPathComponent("manifest.json")
        guard let size = DiskFootprint.read(manifest), size.allocated <= 16*1024*1024,
              try manifest.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max <= 16*1024*1024,
              "sha256:" + SHA256.hash(data: try Data(contentsOf: manifest)).map({ String(format: "%02x",$0) }).joined() == base.digest
        else { throw PCError("The cached manifest does not match its digest.") }
        return stamp
    }

    private func backingStamp(_ hash: String) throws -> [String] {
        let dir = tartCache.appendingPathComponent("content/sha256")
        guard hash.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
              safeCachePath(dir) else { throw PCError("Invalid Tart backing path.") }
        return try stamps(dir, [hash])
    }

    func readySeed(_ image: GoldenImage, base: LinkedBase) -> LinkedSeed? {
        let dir = seedFolder(image)
        guard image.id == base.version, base.valid, isIntact(image), ToolCatalog.vm(vault) != nil,
              let length = try? dir.appendingPathComponent("seed.json").resourceValues(forKeys: [.fileSizeKey]).fileSize, length < 16384,
              let attrs = try? stamps(dir, LinkedSeed.files + ["seed.json"]),
              let data = try? Data(contentsOf: dir.appendingPathComponent("seed.json")),
              let seed = try? JSONDecoder().decode(LinkedSeed.self, from: data),
              seed.base == base, seed.stamps == Array(attrs.dropLast()),
              (try? backingStamp(seed.content)) == seed.backing else { return nil }
        return seed
    }

    func buildSeed(_ image: GoldenImage, base: LinkedBase, checked: [String]) throws {
        try checkLinked(image)
        guard base.version == image.id, try checkedCache(base) == checked else { throw PCError("Cache changed. Retry preparation.") }
        let name = "kiln-prepare-" + UUID().uuidString.lowercased()
        let temporary = root.appendingPathComponent(name)
        let args = try CloneRequest(source: base.pin, name: name, mode: .stacked, allowHTTP: true).arguments()
        let result = TartProcess.run(args)
        guard result.succeeded else { throw PCError(String(result.redactedForActivity.output.suffix(500))) }
        let identity = ToolCatalog.vm(temporary)
        defer {
            if identity != nil, ToolCatalog.vm(temporary) == identity,
               (try? VMInventory.state(at: temporary)) == "stopped" { _ = TartProcess.run(["delete",name]) }
        }
        try withLock {
            try checkLinked(image)
            guard identity != nil, try Set(FileManager.default.contentsOfDirectory(atPath: temporary.path)) == Set(LinkedSeed.files) else {
                throw PCError("Unexpected Tart template layout.")
            }
            let attrs = try stamps(temporary, LinkedSeed.files)
            let raw = try Data(contentsOf: temporary.appendingPathComponent("manifest.json"))
            struct Manifest: Decodable {
                struct Layer: Decodable { let annotations: [String:String]? }
                let layers: [Layer]
            }
            let hashes = Set(try JSONDecoder().decode(Manifest.self, from: raw).layers.compactMap {
                $0.annotations?["org.cirruslabs.tart.disk-file-content-digest"]
            })
            guard hashes.count == 1, let hash = hashes.first, hash.hasPrefix("sha256:"),
                  try checkedCache(base) == checked, try VMInventory.state(at: temporary) == "stopped",
                  ToolCatalog.vm(temporary) == identity else { throw PCError("Tart did not produce a stable single-base overlay.") }
            let content = String(hash.dropFirst(7))
            let seed = LinkedSeed(base: base, content: content, stamps: attrs, backing: try backingStamp(content))
            try JSONEncoder().encode(seed).write(to: temporary.appendingPathComponent("seed.json"), options: .withoutOverwriting)
            let dest = seedFolder(image)
            if FileManager.default.fileExists(atPath: dest.path) {
                try validateSeedOwnership(image)
                guard renamex_np(temporary.path, dest.path, UInt32(RENAME_SWAP)) == 0 else { throw PCError("Cannot replace the previous template.") }
                // SWAP leaves the old, verified Kiln template at the staging name.
                try FileManager.default.removeItem(at: temporary)
            } else if renamex_np(temporary.path, dest.path, UInt32(RENAME_EXCL)) != 0 {
                throw PCError("Could not protect the Linked Clone template.")
            }
        }
    }

    func retireTemplate(_ image: GoldenImage, base: LinkedBase, preferences: LibraryPreferences,
                        move: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        try withLock {
            try checkLinked(image)
            try validateSeedOwnership(image)
            guard LinkedBase.known(image,preferences.machines[image.key]) == base,
                  try JSONDecoder().decode(LinkedSeed.self, from: Data(contentsOf: seedFolder(image).appendingPathComponent("seed.json"))).base == base
            else { throw PCError("The preparation changed. Review this version again.") }
            for dir in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) where dir.lastPathComponent != ".DS_Store" {
                let name = dir.lastPathComponent, prefs = preferences.machines[name]
                guard ToolCatalog.vm(dir) != nil else { throw PCError("Unverified VM folder.") }
                let layout = VMDiskLayout.inspect(name: name,root:root)
                if layout == .standalone { continue }
                guard layout == .stacked, prefs?.machineIdentity == ToolCatalog.vm(dir),
                      let origin = prefs?.stackedGoldenID, origin != image.id,
                      let pin = prefs?.cloneImageReference, pin != base.pin else {
                    throw PCError("Keep preparation while \(name) has a dependent or unverified disk.")
                }
            }
            try move(seedFolder(image))
        }
    }

    func validateSeedOwnership(_ image: GoldenImage) throws {
        let dir = seedFolder(image)
        let files = LinkedSeed.files + ["seed.json"]
        _ = try stamps(dir, files)
        guard try Set(FileManager.default.contentsOfDirectory(atPath: dir.path)) == Set(files),
              try JSONDecoder().decode(LinkedSeed.self, from: Data(contentsOf: dir.appendingPathComponent("seed.json"))).base.version == image.id
        else { throw PCError("Unexpected files in the Linked Clone template. Inspect the vault first.") }
    }

    // Match Tart's local stacked copy layout. Never expose a partial VM, reuse a
    // network identity, or replace an existing destination.
    func instantiate(_ image: GoldenImage, seed: LinkedSeed, target: String) throws {
        try withLock {
            try checkLinked(image)
            // Match Tart's home lock for creation and immutable disk GC.
            let lock = open(root.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard lock >= 0 else { throw PCError("Cannot lock Tart storage.") }
            defer { close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw PCError("Tart storage is busy. Try again shortly.") }
            guard LibraryDrop.importNameValidation(target, existing: []) == nil,
                  readySeed(image, base: seed.base) == seed else { throw PCError("Check the name and prepare Linked Clones again.") }
            let temp = vault.appendingPathComponent("new-" + UUID().uuidString)
            try copy(LinkedSeed.files, from: seedFolder(image), to: temp)
            defer { try? FileManager.default.removeItem(at: temp) }
            try regenerateMAC(in: temp)
            try checkLinked(image)
            guard try stamps(seedFolder(image), LinkedSeed.files) == seed.stamps, readySeed(image, base: seed.base) == seed,
                  renamex_np(temp.path, root.appendingPathComponent(target).path, UInt32(RENAME_EXCL)) == 0
            else { throw PCError("The template changed or the name is already in use.") }
        }
    }
}
