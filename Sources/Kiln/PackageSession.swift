import Foundation

/// Each opted-in guest gets only its own read-only setup directory.
/// EOF on the control pipe also shuts down the gateway if the parent exits.
final class PackageSession: @unchecked Sendable {
    let directory: URL
    private let helper: URL
    private var writer: FileHandle?
    private let queue = DispatchQueue(label: "dev.kiln.package-session", qos: .utility)
    private var closed = false

    init(resources: URL?, root: URL = ToolCatalog.root) throws {
        guard let script = resources?.appendingPathComponent("CI/shared.py"),
              FileManager.default.isReadableFile(atPath: script.path)
        else { throw ContainerIssue("The Package Library helper is missing. Reinstall Kiln.") }
        helper = script
        directory = root.appendingPathComponent("package-sessions/" + UUID().uuidString)
        try ContainerPaths.makeFolder(directory)
    }

    func start(ip: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard !closed else { throw CancellationError() }
                    let task = Process(), input = Pipe(), status = Pipe()
                    task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                    task.arguments = ["-I", "-B", helper.path, directory.path]
                    task.standardInput = input
                    task.standardOutput = status
                    task.standardError = FileHandle.nullDevice
                    task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                                        "HOME": FileManager.default.homeDirectoryForCurrentUser.path]
                    try task.run()
                    writer = input.fileHandleForWriting
                    try writer?.write(contentsOf: Data((ip + "\n").utf8))
                    guard status.fileHandleForReading.readData(ofLength: 6) == Data("ready\n".utf8) else {
                        throw ContainerIssue("Package sharing requires a private virtual bridge and Python 3.")
                    }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func close() {
        queue.sync {
            closed = true
            try? writer?.close()
            writer = nil
            try? FileManager.default.removeItem(at: directory)
        }
    }

    deinit {
        try? writer?.close()
        try? FileManager.default.removeItem(at: directory)
    }
}
