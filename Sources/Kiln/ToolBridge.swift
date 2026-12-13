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
    var id: String { name }
}
struct ToolProfile: Codable, Identifiable, Equatable {
    var id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    var name: String
    var project: String
    var targets: [String]
    var tools: [String]
}
struct ToolCatalog: Codable, Equatable {
    var revision = ""
    var profiles = [ToolProfile]()
    var servers = [ToolServer]()
    func binding(_ targets: [String]) -> String? {
        for target in targets where profiles.contains(where: { $0.targets.contains(target) }) { return target }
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

// The directory is the capability. Its parent, server policy and target selection are host-only.
// A directory event wakes a single worker. No idle process, TCP port or bearer token.
final class ToolBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.local.tartstudio.mcp", qos: .utility)
    private let source: DispatchSourceFileSystemObject
    private let broker: URL
    private let target: String
    private let revision: String
    private let root: URL
    private var closed = false
    let directory: URL

    static func open(_ targets: [String], resources: URL? = Bundle.main.resourceURL, root: URL = ToolCatalog.root)
        throws -> ToolBridge?
    {
        let file = root.appendingPathComponent("tools.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try JSONDecoder().decode(ToolCatalog.self, from: Data(contentsOf: file))
        guard let target = data.binding(targets) else { return nil }
        guard let resources else { throw ContainerIssue("Missing MCP runtime.") }
        return try ToolBridge(target: target, revision: data.revision, root: root, resources: resources)
    }

    private init(target: String, revision: String, root: URL, resources: URL) throws {
        self.target = target
        self.revision = revision
        self.root = root
        self.broker = resources.appendingPathComponent("CI/guesthost.py")
        let dir = root.appendingPathComponent("sessions/" + UUID().uuidString)
        self.directory = dir
        try ContainerPaths.makeFolder(dir)
        do {
            try FileManager.default.copyItem(
                at: resources.appendingPathComponent("CI/guest.py"), to: dir.appendingPathComponent("studio.py"))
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

    private func drain() {
        guard !closed, let stream = opendir(directory.path) else { return }
        defer { closedir(stream) }
        var count = 0
        while let entry = readdir(stream), count < 64 {
            count += 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) }
            }
            guard name.range(of: #"\A[a-f0-9]{32}\.ask\z"#, options: .regularExpression) != nil else { continue }
            let file = directory.appendingPathComponent(name)
            let fd = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            guard unlink(file.path) == 0 else { continue }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, st.st_size <= 65536,
                st.st_nlink == 0
            else { continue }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let bytes = try? handle.read(upToCount: 65537), bytes.count <= 65536,
                let request = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                let data = try? JSONSerialization.data(withJSONObject: [
                    "target": target, "revision": revision, "request": request,
                ])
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
        p.environment = ["TART_CI_HOME": root.path, "PATH": "/usr/bin:/bin"]
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        try p.run()
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
        let reply = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, reply.count <= 1_048_576 else { throw ContainerIssue("Tool request failed.") }
        return reply
    }

    func close() {
        source.cancel()
        let dir = directory
        queue.async { [self] in
            closed = true
            try? FileManager.default.removeItem(at: dir)
        }
    }
    deinit {
        source.cancel()
        try? FileManager.default.removeItem(at: directory)
    }
}
