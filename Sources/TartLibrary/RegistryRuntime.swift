import Foundation
import Darwin

enum ContainerCLI {
    static var executable: String? {
        if let override = ProcessInfo.processInfo.environment["CONTAINER_BINARY"],
           FileManager.default.isExecutableFile(atPath: override) { return override }
        return ["/opt/homebrew/bin/container", "/usr/local/bin/container"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func run(_ arguments: [String]) -> CommandResult {
        guard let executable else {
            return CommandResult(arguments: arguments, output: "Apple container is not installed. Install it with brew install container.", status: -1)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return CommandResult(arguments: arguments, output: String(decoding: data, as: UTF8.self), status: process.terminationStatus)
        } catch {
            return CommandResult(arguments: arguments, output: error.localizedDescription, status: -1)
        }
    }
}

struct NativeRegistryStatus: Equatable {
    enum State: String { case unavailable, absent, stopped, running }
    let state: State
    let address: String?
    let message: String?
}

enum NativeRegistry {
    static let name = "tart-registry"
    static let image = "registry:3.1.1"
    static var socketPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("TartRegistry/registry.sock").path
    }
    static var dataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("TartRegistry/data")
    }

    private struct Inspection: Decodable {
        struct Container: Decodable {
            struct Status: Decodable {
                struct Network: Decodable { let ipv4Address: String? }
                let state: String
                let networks: [Network]?
            }
            let status: Status?
        }
        let containers: [Container]

        init(from decoder: Decoder) throws {
            let container = try [Container](from: decoder)
            containers = container
        }
    }

    static func inspect() -> NativeRegistryStatus {
        guard ContainerCLI.executable != nil else {
            return NativeRegistryStatus(state: .unavailable, address: nil, message: "Install Apple container with brew install container.")
        }
        let result = ContainerCLI.run(["inspect", name])
        if !result.succeeded {
            if result.output.localizedCaseInsensitiveContains("not found") || result.output.localizedCaseInsensitiveContains("does not exist") {
                return NativeRegistryStatus(state: .absent, address: nil, message: nil)
            }
            return NativeRegistryStatus(state: .absent, address: nil, message: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let data = result.output.data(using: .utf8),
              let container = try? JSONDecoder().decode(Inspection.self, from: data).containers.first,
              let status = container.status else {
            return NativeRegistryStatus(state: .absent, address: nil, message: "Could not read Apple container status.")
        }
        let address = status.networks?.compactMap(\.ipv4Address).first?.components(separatedBy: "/").first
        return NativeRegistryStatus(state: status.state == "running" ? .running : .stopped, address: address, message: nil)
    }

    static func start() -> NativeRegistryStatus {
        if !ContainerCLI.run(["system", "status"]).succeeded {
            let result = ContainerCLI.run(["system", "start", "--disable-kernel-install"])
            guard result.succeeded else { return NativeRegistryStatus(state: .absent, address: nil, message: result.output) }
        }
        let current = inspect()
        let result: CommandResult
        switch current.state {
        case .running: return current
        case .stopped: result = ContainerCLI.run(["start", name])
        case .absent:
            do {
                try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dataDirectory.deletingLastPathComponent().path)
            } catch {
                return NativeRegistryStatus(state: .absent, address: nil, message: error.localizedDescription)
            }
            result = ContainerCLI.run([
                "run", "--detach", "--name", name,
                "--publish-socket", "\(socketPath):/tmp/tart-registry.sock",
                "--volume", "\(dataDirectory.path):/var/lib/registry",
                "--env", "REGISTRY_HTTP_NET=unix",
                "--env", "REGISTRY_HTTP_ADDR=/tmp/tart-registry.sock",
                "--env", "REGISTRY_HTTP_HOST=http://localhost:5001",
                "--env", "OTEL_TRACES_EXPORTER=none", image
            ])
        case .unavailable: return current
        }
        guard result.succeeded else {
            return NativeRegistryStatus(state: current.state, address: nil, message: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return inspect()
    }

    static func stop() -> NativeRegistryStatus {
        let result = ContainerCLI.run(["stop", name])
        if !result.succeeded {
            return NativeRegistryStatus(state: .running, address: nil, message: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return inspect()
    }
}

/// Bounded, bidirectional TCP relay. macOS 27 currently resets Apple container's
/// published ports, so Tart Library provides the stable loopback port itself.
final class RegistryProxy {
    enum ProxyError: LocalizedError {
        case socket(Int32)
        var errorDescription: String? {
            switch self {
            case .socket(let code): return "Registry forwarding failed: \(String(cString: strerror(code)))"
            }
        }
    }

    private final class Pair {
        let incoming: Int32
        let outgoing: Int32
        private let lock = NSLock()
        private var remaining = 2
        private let onClose: () -> Void

        init(incoming: Int32, outgoing: Int32, onClose: @escaping () -> Void) {
            self.incoming = incoming
            self.outgoing = outgoing
            self.onClose = onClose
        }

        func finish() {
            lock.lock()
            remaining -= 1
            let done = remaining == 0
            lock.unlock()
            if done {
                Darwin.close(incoming)
                Darwin.close(outgoing)
                onClose()
            }
        }

        func stop() {
            Darwin.shutdown(incoming, SHUT_RDWR)
            Darwin.shutdown(outgoing, SHUT_RDWR)
        }
    }

    private let lock = NSLock()
    private var listener: Int32 = -1
    private var target = ""
    private var active: [UUID: Pair] = [:]

    func start(socketPath: String) throws {
        lock.lock()
        let alreadyRunning = listener >= 0 && target == socketPath
        lock.unlock()
        if alreadyRunning { return }
        stop()
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ProxyError.socket(errno) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = in_port_t(5001).bigEndian
        local.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindStatus = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindStatus == 0, Darwin.listen(fd, 64) == 0 else {
            let saved = errno
            Darwin.close(fd)
            throw ProxyError.socket(saved)
        }
        lock.lock()
        listener = fd
        target = socketPath
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in self?.acceptConnections(on: fd, socketPath: socketPath) }
    }

    func stop() {
        lock.lock()
        let fd = listener
        listener = -1
        target = ""
        let connections = Array(active.values)
        lock.unlock()
        if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
        connections.forEach { $0.stop() }
    }

    private func acceptConnections(on fd: Int32, socketPath: String) {
        while true {
            let incoming = Darwin.accept(fd, nil, nil)
            if incoming < 0 { break }
            let outgoing = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            if outgoing < 0 { Darwin.close(incoming); continue }
            var remote = sockaddr_un()
            remote.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            remote.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(socketPath.utf8) + [0]
            guard pathBytes.count <= MemoryLayout.size(ofValue: remote.sun_path) else {
                Darwin.close(incoming)
                Darwin.close(outgoing)
                continue
            }
            withUnsafeMutableBytes(of: &remote.sun_path) { $0.copyBytes(from: pathBytes) }
            let connected = withUnsafePointer(to: &remote) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(outgoing, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if connected != 0 {
                NSLog("Tart Library registry relay: connect to %@ failed: %d (%s)", socketPath, errno, strerror(errno))
                Darwin.close(incoming)
                Darwin.close(outgoing)
                continue
            }
            var noSignal: Int32 = 1
            setsockopt(incoming, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(outgoing, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            let id = UUID()
            let pair = Pair(incoming: incoming, outgoing: outgoing) { [weak self] in
                self?.lock.lock()
                self?.active.removeValue(forKey: id)
                self?.lock.unlock()
            }
            lock.lock()
            active[id] = pair
            lock.unlock()
            DispatchQueue.global(qos: .utility).async { Self.copy(from: incoming, to: outgoing, pair: pair) }
            DispatchQueue.global(qos: .utility).async { Self.copy(from: outgoing, to: incoming, pair: pair) }
        }
    }

    private static func copy(from source: Int32, to destination: Int32, pair: Pair) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let readCount = buffer.withUnsafeMutableBytes { Darwin.recv(source, $0.baseAddress, $0.count, 0) }
            if readCount <= 0 { break }
            var sent = 0
            while sent < readCount {
                let count = buffer.withUnsafeBytes {
                    Darwin.send(destination, $0.baseAddress!.advanced(by: sent), readCount - sent, 0)
                }
                if count <= 0 { break }
                sent += count
            }
            if sent < readCount { break }
        }
        Darwin.shutdown(destination, SHUT_WR)
        pair.finish()
    }
}
