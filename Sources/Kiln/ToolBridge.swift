import CryptoKit
import Darwin
import Foundation

struct ToolDefinition: Codable, Identifiable, Equatable {
    let name, description, hash, schema: String
    var id: String { name }
}
struct ToolServer: Codable, Identifiable, Equatable {
    var name: String
    var path: String
    var args: [String]
    var tools: [ToolDefinition]
    var auth: String?
    var clientID: String?
    var issuer: String?
    var credential: String?
    var isHTTPS: Bool { path.hasPrefix("https://") }
    var id: String { name }
}
struct ToolProfile: Codable, Identifiable, Equatable {
    var id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    var name: String
    var project: String
    var targets: [String]
    var tools: [String]
    var guestHTTP: Bool?
}
struct ToolCatalog: Codable, Equatable {
    var revision = ""
    var profiles = [ToolProfile]()
    var servers = [ToolServer]()
    func binding(_ targets: [String]) -> String? {
        for target in targets where profiles.contains(where: { $0.targets.contains(target) }) {
            return target
        }
        return nil
    }
    static func vm(_ folder: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: folder.path),
            attrs[.type] as? FileAttributeType == .typeDirectory,
            let inode = attrs[.systemFileNumber] as? NSNumber, let birth = attrs[.creationDate] as? Date
        else { return nil }
        let key = "\(folder.standardizedFileURL.path)|\(inode)|\(birth.timeIntervalSince1970)"
        return "vm:" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/Tart Library/CI")
    }
}

/// Ask the same verifier used by stacks to resolve an explicitly assigned, pinned profile.
/// No process is launched for unassigned workloads.
enum SkillMount {
    struct Bindings: Decodable { let bindings: [String:String] }
    struct Response: Decodable { let folder: String }

    static func assigned(_ targets: [String], root: URL = ToolCatalog.root) throws -> Bool {
        let file = root.appendingPathComponent("skills/library.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        let db = try JSONDecoder().decode(Bindings.self, from: Data(contentsOf: file))
        return targets.contains { db.bindings[$0] != nil }
    }

    static func resolve(_ targets: [String], resources: URL?, root: URL = ToolCatalog.root) throws -> URL? {
        guard try assigned(targets, root: root) else { return nil }
        guard let resources else { throw ContainerIssue("Missing skill verifier.") }
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-I", "-B", resources.appendingPathComponent("CI/kiln_ci.py").path, "discover", "mount"]
        task.environment = ["PATH": "/usr/bin:/bin", "KILN_CI_HOME": root.path]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = output
        try task.run()
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(["targets":targets]))
        try input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw ContainerIssue(String(decoding:result.suffix(500),as:UTF8.self)) }
        let path = try JSONDecoder().decode(Response.self, from: result).folder
        guard !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath:path)
        guard url.deletingLastPathComponent().path == root.appendingPathComponent("skills/profiles").path,
              url.resolvingSymlinksInPath().path == path, !path.contains(":") else {
            throw ContainerIssue("Invalid skill mount. Check the profile in Skill Library.")
        }
        return url
    }
}

// The directory is the capability. Its parent, server policy and target selection are host-only.
// Stdio wakes a single worker. HTTP is an explicit, private per-guest option.
final class ToolBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.local.tartstudio.mcp", qos: .utility)
    private let source: DispatchSourceFileSystemObject
    private let broker: URL
    private let target: String
    private let profile: ToolProfile
    var wantsHTTP: Bool { profile.guestHTTP == true }
    private var connection: Pipe?
    private let candidates: [String]
    private var binding: [String: Any] {
        ["target": target, "candidates": candidates, "profile": profile.id, "project": profile.project]
    }
    private let root: URL
    private var closed = false
    let directory: URL

    static func open(
        _ targets: [String], resources: URL? = Bundle.main.resourceURL, root: URL = ToolCatalog.root
    )
        throws -> ToolBridge?
    {
        let file = root.appendingPathComponent("tools.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try JSONDecoder().decode(ToolCatalog.self, from: Data(contentsOf: file))
        guard let target = data.binding(targets),
            let profile = data.profiles.first(where: { $0.targets.contains(target) })
        else { return nil }
        guard let resources else { throw ContainerIssue("Missing MCP runtime.") }
        return try ToolBridge(
            target: target, candidates: targets, profile: profile, root: root, resources: resources)
    }

    private init(
        target: String, candidates: [String], profile: ToolProfile, root: URL, resources: URL
    ) throws {
        self.target = target
        self.candidates = candidates
        self.profile = profile
        self.root = root
        self.broker = resources.appendingPathComponent("CI/guesthost.py")
        let dir = root.appendingPathComponent("sessions/" + UUID().uuidString)
        self.directory = dir
        try ContainerPaths.makeFolder(dir)
        do {
            try FileManager.default.copyItem(
                at: resources.appendingPathComponent("CI/guest.py"),
                to: dir.appendingPathComponent("studio.py"))
            for name in ["connect.sh", "relay.sh"] {
                try FileManager.default.copyItem(
                    at: resources.appendingPathComponent("CI/" + name),
                    to: dir.appendingPathComponent(name))
            }
            guard FileManager.default.isReadableFile(atPath: broker.path) else {
                throw ContainerIssue("Missing MCP broker.")
            }
            let fd = Darwin.open(dir.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { throw ContainerIssue("Could not open MCP session.") }
            let watcher = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
            self.source = watcher
            watcher.setCancelHandler { Darwin.close(fd) }
            watcher.setEventHandler { [weak self] in self?.drain() }
            watcher.resume()
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
    }

    /// The host owns the binding. The guest gets only a per-boot credential.
    func startHTTP(ip: String) async throws {
        guard wantsHTTP else { return }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard !closed, connection == nil else { throw CancellationError() }
                    let p = Process()
                    let input = Pipe()
                    let output = Pipe()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                    p.arguments = ["-I", "-B", broker.path, "serve"]
                    p.environment = ["KILN_CI_HOME": root.path, "PATH": "/usr/bin:/bin"]
                    p.standardInput = input
                    p.standardOutput = output
                    p.standardError = FileHandle.nullDevice
                    try p.run()
                    let writer = input.fileHandleForWriting
                    var config = binding
                    config["peer"] = ip
                    try writer.write(contentsOf: JSONSerialization.data(withJSONObject: config) + Data([10]))
                    let bytes = output.fileHandleForReading.availableData
                    guard let reply = try? JSONDecoder().decode([String: String].self, from: bytes),
                        let endpoint = reply["endpoint"], let token = reply["token"]
                    else {
                        throw ContainerIssue(
                            "MCP HTTP needs a private shared network. The stdio adapter is still available.")
                    }
                    // Never follow links in the writable guest session directory.
                    for (name, text) in [
                        ("token", token), ("authorization", "Authorization: Bearer " + token),
                        ("endpoint", endpoint),
                    ] {
                        try Data((text + "\n").utf8).write(
                            to: directory.appendingPathComponent(name), options: .withoutOverwriting)
                    }
                    connection = input
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    private func drain() {
        guard !closed, let stream = opendir(directory.path) else { return }
        defer { closedir(stream) }
        var count = 0
        while let entry = readdir(stream), count < 64 {
            count += 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
            }
            guard name.range(of: #"\A[a-f0-9]{32}\.ask\z"#, options: .regularExpression) != nil else {
                continue
            }
            let file = directory.appendingPathComponent(name)
            let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            guard unlink(file.path) == 0 else { continue }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0,
                st.st_size <= 65536,
                st.st_nlink == 0
            else { continue }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let bytes = try? handle.read(upToCount: 65537), bytes.count <= 65536,
                let request = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                let data = try? JSONSerialization.data(
                    withJSONObject: binding.merging(
                        ["request": request], uniquingKeysWith: { a, _ in a }))
            else { continue }
            let output = directory.appendingPathComponent(String(name.prefix(32)) + ".reply")
            do {
                let response = try invoke(data)
                try response.write(to: output, options: .atomic)
            } catch { continue }
            // Let cancellation and new requests run before processing another call.
            queue.async { [weak self] in self?.drain() }
            break
        }
    }

    private func invoke(_ data: Data) throws -> Data {
        let p = Process()
        let input = Pipe()
        let output = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", "-B", broker.path]
        p.environment = ["KILN_CI_HOME": root.path, "PATH": "/usr/bin:/bin"]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try p.run()
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
        let reply = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, reply.count <= 1_048_576 else {
            throw ContainerIssue("Tool request failed.")
        }
        return reply
    }

    func close() {
        source.cancel()
        let dir = directory
        queue.async { [self] in
            closed = true
            try? connection?.fileHandleForWriting.close()
            connection = nil
            try? FileManager.default.removeItem(at: dir)
        }
    }
    deinit {
        try? connection?.fileHandleForWriting.close()
        source.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}
