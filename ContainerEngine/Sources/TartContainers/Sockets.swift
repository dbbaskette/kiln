import Containerization
import ContainerizationOS
import Foundation
import Darwin

private func address<T>(_ value: inout T, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
    withUnsafePointer(to: &value) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<T>.size)) }
    }
}

private func unix(_ path: String) throws -> sockaddr_un {
    var result = sockaddr_un()
    result.sun_family = sa_family_t(AF_UNIX)
    result.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let bytes = Array(path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: result.sun_path) else { throw ContainerIssue("Socket path is too long.") }
    withUnsafeMutableBytes(of: &result.sun_path) { $0.copyBytes(from: bytes) }
    return result
}

private func acceptLoop(_ listener: Int32, handler: @escaping (Int32) -> Void) throws {
    guard listen(listener, 32) == 0 else { close(listener); throw ContainerIssue("Cannot listen on socket.") }
    DispatchQueue.global(qos: .userInitiated).async {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { if errno == EINTR { continue }; break }
            handler(client)
        }
    }
}

private func pump(from input: Int32, to output: Int32) {
    var buffer = [UInt8](repeating: 0, count: 32768)
    while true {
        let n = read(input, &buffer, buffer.count)
        if n < 0 && errno == EINTR { continue }
        if n <= 0 { return }
        var offset = 0
        while offset < n {
            let written = buffer.withUnsafeBytes { Darwin.write(output, $0.baseAddress!.advanced(by: offset), n - offset) }
            if written < 0 && errno == EINTR { continue }
            if written <= 0 { return }
            offset += written
        }
    }
}

// One private, owner-only Unix socket per running guest. Input frames carry
// keystrokes or a window resize. Output is the unmodified PTY byte stream.
private final class ShellChannel: Writer, ReaderStream, @unchecked Sendable {
    let handle: FileHandle
    let input = AsyncStream.makeStream(of: Data.self)
    init(_ fd: Int32) { handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
    func stream() -> AsyncStream<Data> { input.stream }
    func write(_ data: Data) throws { try handle.write(contentsOf: data) }
    func close() {}
    func receive(_ process: LinuxProcess) {
        DispatchQueue.global().async {
            defer {
                self.input.continuation.finish()
                Task { try? await process.kill(.init(rawValue: SIGHUP)) }
            }
            while true {
                let header = self.handle.readData(ofLength: 2)
                guard header.count == 2 else { return }
                let n = Int(header[0]) * 256 + Int(header[1])
                let data = self.handle.readData(ofLength: n == 0 ? 4 : n)
                if n == 0 {
                    guard data.count == 4 else { return }
                    let size = Terminal.Size(width: UInt16(data[0]) * 256 + UInt16(data[1]),
                                             height: UInt16(data[2]) * 256 + UInt16(data[3]))
                    Task { try? await process.resize(to: size) }
                } else {
                    guard data.count == n else { return }
                    self.input.continuation.yield(data)
                }
            }
        }
    }
}

final class ShellServer {
    let fd: Int32
    let path: String
    init(path: String, container: LinuxContainer) throws {
        self.path = path
        var addr = try unix(path)
        unlink(path)
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        fd = listener
        guard listener >= 0, address(&addr, { bind(listener, $0, $1) }) == 0 else {
            if listener >= 0 { close(listener) }
            throw ContainerIssue("Cannot create shell socket.")
        }
        try acceptLoop(listener) { connection in
            let io = ShellChannel(connection)
            Task {
                defer { shutdown(connection, SHUT_RDWR) }
                do {
                    var config = container.config.process
                    config.arguments = ["/bin/sh", "-i"]
                    config.terminal = true
                    config.stdin = io
                    config.stdout = io
                    config.stderr = nil
                    config.environmentVariables.append("TERM=xterm-256color")
                    let process = try await container.exec(UUID().uuidString.lowercased(), configuration: config)
                    do {
                        try await process.start()
                        io.receive(process)
                        _ = try await process.wait()
                    } catch {
                        try? await process.delete()
                        throw error
                    }
                    try? await process.delete()
                } catch {
                    try? io.write(Data("Cannot open /bin/sh in this image. \(error)\r\n".utf8))
                }
            }
        }
    }
    func closeListener() { shutdown(fd, SHUT_RDWR); close(fd); unlink(path) }
}

func terminal(path: String) throws {
    var addr = try unix(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw ContainerIssue("Could not create terminal connection.") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard address(&addr, { connect(fd, $0, $1) }) == 0 else { throw ContainerIssue("Start this container before opening a shell.") }
    let tty = try Terminal.current
    try tty.setraw()
    defer { tty.tryReset() }
    let queue = DispatchQueue(label: "shell-input")
    let sendSize = {
        if let size = try? tty.size {
            try? handle.write(contentsOf: Data([0, 0, UInt8(size.width >> 8), UInt8(truncatingIfNeeded: size.width),
                                                UInt8(size.height >> 8), UInt8(truncatingIfNeeded: size.height)]))
        }
    }
    let resize = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: queue)
    resize.setEventHandler(handler: sendSize)
    resize.resume()
    sendSize()
    let keys = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: queue)
    keys.setEventHandler {
        var buf = [UInt8](repeating: 0, count: 4096)
        let n = read(STDIN_FILENO, &buf, buf.count)
        if n <= 0 { shutdown(fd, SHUT_RDWR); return }
        try? handle.write(contentsOf: Data([UInt8(n >> 8), UInt8(truncatingIfNeeded: n)] + buf.prefix(n)))
    }
    keys.resume()
    defer { keys.cancel(); resize.cancel() }
    pump(from: fd, to: STDOUT_FILENO)
}
