import Foundation
import Darwin

struct ContainerIssue: LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ text: String) { description = text }
}

struct ContainerPort: Codable, Equatable, Identifiable {
    var id = UUID()
    var host: Int
    var guest: Int
    var access: PortAccess?
    var link: PortLink?
}

struct ContainerFolder: Codable, Equatable, Identifiable {
    var id = UUID()
    var host: String
    var guest: String
    var readOnly = true
}

enum ContainerArchitecture: String, Codable, CaseIterable, Identifiable {
    case automatic, arm64, amd64
    var id: Self { self }
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .arm64: return "ARM64"
        case .amd64: return "AMD64"
        }
    }
    var searchTerms: String {
        switch self {
        case .automatic: return "automatic"
        case .arm64: return "arm64 aarch64 native"
        case .amd64: return "amd64 intel x86_64 x86-64 rosetta"
        }
    }
    var detail: String {
        switch self {
        case .automatic: return "Prefer native ARM64. Use Rosetta for Intel-only images."
        case .arm64: return "Run Linux natively on Apple silicon."
        case .amd64: return "Run Intel x86-64 Linux apps through Rosetta. Translation can be slower."
        }
    }

    func resolve(available: Set<Self>) throws -> Self {
        if self == .automatic {
            if available.contains(.arm64) { return .arm64 }
            if available.contains(.amd64) { return .amd64 }
        } else if available.contains(self) { return self }
        if available.contains(.amd64) { throw ContainerIssue("This image requires Intel. Choose AMD64 or Automatic.") }
        if available.contains(.arm64) { throw ContainerIssue("This image is available for ARM64. Choose ARM64 or Automatic.") }
        throw ContainerIssue("This tag has no supported Linux ARM64 or AMD64 image. Try another tag.")
    }
}

struct ContainerSpec: Codable, Equatable, Identifiable {
    static let registryID = UUID(uuidString: "00000000-0000-0000-0000-000000005001")!
    var id = UUID()
    var name: String
    var image: String
    // Missing in original ARM-only configurations.
    var architecture: ContainerArchitecture?
    var preference: ContainerArchitecture { registry ? .arm64 : architecture ?? .automatic }
    var command: [String] = []
    var environment: [String] = []
    var secretBindings:[SecretBinding]?
    var secretContext:SecretContext?
    var cpus = 2
    var memory = 512
    var network = true
    var sharedPackages: Bool?
    var ports: [ContainerPort] = []
    var mounts: [ContainerFolder] = []
    // Used only by the stack controller. Nil preserves ordinary container semantics.
    var composeCommand: [String]?
    var composeEntrypoint: [String]?
    var composeWorkdir: String?
    var stackHosts: [String: String]?
    var stackHealth: [String]?
    var stackInterval: Int?
    var stackTimeout: Int?
    var stackMCP: Bool?
    var stackManifest: String?
    var registry: Bool { id == Self.registryID }

    static func reference(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let head = String(text.prefix { $0 != "/" })
        if !text.contains("/") || !(head.contains(".") || head.contains(":") || head == "localhost") {
            text = "docker.io/" + text
        }
        if text.hasPrefix("docker.io/"), !text.dropFirst(10).contains("/") {
            text = "docker.io/library/" + text.dropFirst(10)
        }
        if text.split(separator: "/").last?.contains(":") != true { text += ":latest" }
        return text
    }

    static func registry(at directory: URL) -> Self {
        ContainerSpec(id: registryID, name: "tart-registry", image: "docker.io/library/registry:3.1.4",
                      environment: ["REGISTRY_HTTP_NET=unix", "REGISTRY_HTTP_ADDR=/tmp/tart-registry.sock",
                                    "REGISTRY_HTTP_HOST=http://localhost:5001", "OTEL_TRACES_EXPORTER=none"],
                      cpus: 1, memory: 512, network: false,
                      mounts: [.init(id: registryID, host: directory.path, guest: "/var/lib/registry", readOnly: false)])
    }

    var problem: String? {
        guard name.range(of: #"\A[a-z0-9][a-z0-9-]{0,61}[a-z0-9]\z|\A[a-z0-9]\z"#, options: .regularExpression) != nil,
              registry || name != "tart-registry" else { return "Use a short lowercase name with letters, numbers and internal hyphens." }
        guard !image.isEmpty, !image.contains("://"), image.count <= 255,
              !image.contains(where: \.isWhitespace), !image.hasPrefix("-") else { return "Enter an OCI image such as alpine:3.22." }
        guard !command.contains(where: { $0.contains("\0") }), command.first != "",
              !environment.contains(where: { $0.contains("\0") }) else { return "Check the command and environment for invalid characters." }
        guard (1...16).contains(cpus), (256...32768).contains(memory) else { return "Choose 1–16 CPUs and 256–32768 MB." }
        guard network || ports.isEmpty else { return "Enable networking or remove the port mappings." }
        if let problem = ContainerPort.problem(ports) { return problem }
        if sharedPackages == true {
            guard network, !registry, secretBindings?.isEmpty != false else {
                return "Package sharing requires networking and a container without Kiln Secrets."
            }
            if mounts.contains(where: { $0.guest == "/kiln-packages" || $0.guest.hasPrefix("/kiln-packages/") }) {
                return "Reserve /kiln-packages for the Package Library."
            }
        }
        var destinations = Set<String>()
        for folder in mounts {
            var dir: ObjCBool = false
            guard !folder.host.contains("\0"), !folder.guest.contains("\0"), folder.host.hasPrefix("/"), FileManager.default.fileExists(atPath: folder.host, isDirectory: &dir),
                  dir.boolValue, URL(fileURLWithPath: folder.host).resolvingSymlinksInPath().path != "/" else {
                return "Choose an existing folder on this Mac."
            }
            let parts = folder.guest.split(separator: "/", omittingEmptySubsequences: false)
            guard folder.guest.hasPrefix("/"), parts.count > 1,
                  !parts.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  !["dev","proc","sys"].contains(String(parts[1])),
                  destinations.insert(folder.guest).inserted else { return "Use distinct absolute Linux paths such as /workspace." }
        }
        var keys = Set<String>()
        for entry in environment {
            let key = String(entry.prefix { $0 != "=" })
            guard entry.contains("="), key.range(of: #"\A[A-Za-z_][A-Za-z0-9_]*\z"#, options: .regularExpression) != nil,
                  keys.insert(key).inserted else { return "Enter one unique NAME=value per line." }
        }
        if let bindings=secretBindings, !bindings.isEmpty {
            guard !registry else { return "Registry secrets are managed separately." }
            if bindings.contains(where:{$0.file}) && mounts.contains(where: { $0.guest=="/run" || $0.guest=="/run/secrets" || $0.guest.hasPrefix("/run/secrets/") }) {
                return "Keep /run/secrets available for Keychain files."
            }
            return SecretBinding.problem(bindings,existing:keys)
        }
        return nil
    }
}

struct ContainerImage: Codable, Equatable, Identifiable {
    let reference: String
    let digest: String
    let bytes: Int64
    let command: [String]
    var architecture: ContainerArchitecture = .arm64
    var id: String { architecture.rawValue + "/" + reference }
}

struct ContainerStatus: Codable, Equatable {
    enum Phase: String, Codable {
        case pulling, preparing, starting, running, stopping, stopped, failed
        var active: Bool { ![.stopped, .failed].contains(self) }
    }
    var phase: Phase
    var message: String = ""
    var ip: String?
    var started: Date?
    var used: UInt64?
    var exit: Int32?
    var bindings: [PortBinding]?
    var healthy: Bool?
    var paused: Bool?
    var cpuMicros: UInt64?
    var networkBytes: UInt64?
    var manifest: String?
}

struct ContainerPaths {
    let root: URL
    static var standard: Self {
        let env = ProcessInfo.processInfo.environment
        let root = env["TART_CONTAINER_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Tart Library/Containers")
        return Self(root: root)
    }
    var machines: URL { root.appendingPathComponent("machines") }
    var store: URL { root.appendingPathComponent("images") }
    func imageStore(_ architecture: ContainerArchitecture) -> URL {
        architecture == .amd64 ? root.appendingPathComponent("images-amd64") : store
    }
    func disk(_ id: UUID) -> URL { folder(id).appendingPathComponent("root.ext4") }
    func platformFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("platform") }
    func diskArchitecture(_ id: UUID) throws -> ContainerArchitecture? {
        guard FileManager.default.fileExists(atPath: disk(id).path) else { return nil }
        // Existing disks made before platform selection were all ARM64.
        guard FileManager.default.fileExists(atPath: platformFile(id).path) else { return .arm64 }
        let text = try String(contentsOf: platformFile(id), encoding: .utf8)
        guard let arch = ContainerArchitecture(rawValue: text), arch != .automatic else {
            throw ContainerIssue("Unrecognized container disk architecture.")
        }
        return arch
    }
    var registry: URL {
        if let path = ProcessInfo.processInfo.environment["TART_CONTAINER_HOME"] {
            return URL(fileURLWithPath: path).appendingPathComponent("registry")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("TartRegistry")
    }
    var socket: String { registry.appendingPathComponent("registry.sock").path }
    func folder(_ id: UUID) -> URL { machines.appendingPathComponent(id.uuidString) }
    func config(_ id: UUID) -> URL { folder(id).appendingPathComponent("spec.json") }
    func shell(_ id: UUID) -> String {
        // AF_UNIX limits paths to 103 bytes. The per-user temporary directory
        // is private and avoids including the full Application Support prefix.
        let base = ProcessInfo.processInfo.environment["TART_CONTAINER_HOME"] == nil
            ? FileManager.default.temporaryDirectory : root
        return base.appendingPathComponent("tl-" + id.uuidString.prefix(18) + ".sock").path
    }
    func logfile(_ id: UUID) -> URL { folder(id).appendingPathComponent("output.log") }
    func stopFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("stop") }
    func statusFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("status.json") }
    func lockFile(_ id: UUID) -> URL { folder(id).appendingPathComponent("runtime.lock") }
    func read(_ id: UUID) throws -> ContainerSpec {
        let value = try JSONDecoder().decode(ContainerSpec.self, from: Data(contentsOf: config(id)))
        guard value.id == id else { throw ContainerIssue("Container identity mismatch.") }
        return value
    }
    func save(_ spec: ContainerSpec) throws {
        if let issue = spec.problem { throw ContainerIssue(issue) }
        try Self.makeFolder(root)
        try Self.makeFolder(folder(spec.id))
        let lock = try ContainerLock(lockFile(spec.id))
        defer { lock.unlock() }
        if let disk = try diskArchitecture(spec.id) {
            let old = try read(spec.id)
            guard old.image == spec.image, old.preference == spec.preference,
                  spec.preference == .automatic || spec.preference == disk else {
                throw ContainerIssue("Duplicate the settings to change the image or architecture of an existing disk.")
            }
        }
        try JSONEncoder().encode(spec).write(to: config(spec.id), options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config(spec.id).path)
    }
    static func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    func status(_ id: UUID) -> ContainerStatus {
        let stored = try? JSONDecoder().decode(ContainerStatus.self, from: Data(contentsOf: statusFile(id)))
        let active = ContainerLock.held(lockFile(id))
        if active {
            if let stored, stored.phase.active { return stored }
            return .init(phase: .starting)
        }
        if let stored, stored.phase.active { return .init(phase: .failed, message: "The runtime exited unexpectedly. See Logs.") }
        return stored ?? .init(phase: .stopped)
    }
    func tail(_ id: UUID, bytes: UInt64 = 65536) -> String {
        guard let handle = try? FileHandle(forReadingFrom: logfile(id)) else { return "" }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: end > bytes ? end - bytes : 0)
        return String(decoding: (try? handle.read(upToCount: Int(bytes))) ?? Data(), as: UTF8.self)
    }
}

// The kernel releases the lock even on crashes. No user process is signalled by PID.
final class ContainerLock {
    private var descriptor: Int32
    init(_ url: URL, wait: Bool = false) throws {
        descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(descriptor, LOCK_EX | (wait ? 0 : LOCK_NB)) != 0 {
            unlock()
            throw ContainerIssue("The container is busy. Wait for the current operation to finish.")
        }
    }
    static func held(_ url: URL) -> Bool {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return errno != ENOENT }
        defer { close(fd) }
        return flock(fd, LOCK_EX | LOCK_NB) != 0
    }
    func unlock() {
        if descriptor >= 0 { close(descriptor); descriptor = -1 }
    }
    deinit { unlock() }
}
