import Foundation
import Darwin

struct NativeRegistryStatus: Equatable {
    enum State: String { case unavailable, absent, stopped, running }
    let state: State
    let address: String?
    let message: String?
}

enum NativeRegistry {
    private static let id = ContainerSpec.registryID
    private static var paths: ContainerPaths { .standard }
    static var socketPath: String { paths.socket }

    static func inspect() -> NativeRegistryStatus {
        if let issue = ContainerRuntime.problem { return .init(state: .unavailable, address: nil, message: issue) }
        let state = paths.status(id)
        if state.phase == .running && FileManager.default.fileExists(atPath: socketPath) {
            return .init(state: .running, address: nil, message: nil)
        }
        return .init(state: FileManager.default.fileExists(atPath: paths.config(id).path) ? .stopped : .absent,
                     address: nil, message: state.message.isEmpty ? nil : state.message)
    }

    static func start() -> NativeRegistryStatus {
        do {
            if let issue = ContainerRuntime.problem { throw ContainerIssue(issue) }
            let data = paths.registry.appendingPathComponent("data")
            try ContainerPaths.makeFolder(paths.registry)
            try ContainerPaths.makeFolder(data)
            let gate = try ContainerLock(paths.registry.appendingPathComponent("startup.lock"), wait: true)
            defer { gate.unlock() }
            if inspect().state == .running { return inspect() }
            var process: Process?
            if !ContainerLock.held(paths.lockFile(id)) {
                guard !FileManager.default.fileExists(atPath: socketPath) else {
                    throw ContainerIssue("The registry socket is in use. Stop the older tart-registry container before starting the bundled registry.")
                }
                let spec = ContainerSpec.registry(at: data)
                try paths.save(spec)
                process = try ContainerRuntime.start(spec)
            }
            for _ in 0..<900 {
                let value = inspect()
                if value.state == .running { return value }
                if process?.isRunning == false || (process == nil && !ContainerLock.held(paths.lockFile(id))) {
                    throw ContainerIssue(value.message ?? "Registry exited. Check the runtime log.")
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            throw ContainerIssue("Registry is still starting. Refresh VM Images to check progress.")
        } catch { return .init(state: .stopped, address: nil, message: error.localizedDescription) }
    }

    static func stop() -> NativeRegistryStatus {
        do {
            try ContainerRuntime.stop(id)
            for _ in 0..<100 where ContainerLock.held(paths.lockFile(id)) { Thread.sleep(forTimeInterval: 0.1) }
            if ContainerLock.held(paths.lockFile(id)) { throw ContainerIssue("Registry is still stopping.") }
            return inspect()
        } catch { return .init(state: .running, address: nil, message: error.localizedDescription) }
    }
}

/// Loopback-only relay for the registry's private Unix socket.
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
