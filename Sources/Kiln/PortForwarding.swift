import Darwin
import Foundation

struct MacInterface: Identifiable, Equatable {
    let name: String
    let address: String
    var id: String { name + "/" + address }
    var label: String { "\(name) · \(address)" }

    // Automatic sharing excludes tunnels, VM bridges, public and link-local addresses.
    var lan: Bool {
        guard name.hasPrefix("en"), Int(name.dropFirst(2)) != nil else { return false }
        let bytes = address.split(separator: ".").compactMap { UInt8($0) }
        return bytes.count == 4
            && (bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
                || (bytes[0] == 192 && bytes[1] == 168))
    }

    static func current() -> [Self] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var result = [Self]()
        var cursor = head
        while let item = cursor?.pointee {
            cursor = item.ifa_next
            guard let addr = item.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET,
                item.ifa_flags & UInt32(IFF_UP | IFF_LOOPBACK) == UInt32(IFF_UP)
            else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard
                getnameinfo(
                    addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0,
                    NI_NUMERICHOST) == 0
            else { continue }
            let ip = String(cString: buffer)
            guard !ip.hasPrefix("127."), ip != "0.0.0.0", !result.contains(where: { $0.address == ip })
            else { continue }
            result.append(.init(name: String(cString: item.ifa_name), address: ip))
        }
        return result.sorted { $0.id < $1.id }
    }
}

enum PortAccess: Codable, Hashable {
    case mac, lan
    case interface(String)
    var label: String {
        switch self {
        case .mac: return "This Mac only"
        case .lan: return "Local network"
        case .interface(let name): return name
        }
    }
    func addresses(on interfaces: [MacInterface]) throws -> [String] {
        let matches: [MacInterface]
        switch self {
        case .mac: return ["127.0.0.1"]
        case .lan: matches = interfaces.filter(\.lan)
        case .interface(let name): matches = interfaces.filter { $0.name == name }
        }
        guard !matches.isEmpty else {
            throw ContainerIssue(
                "\(label) is unavailable. Connect to the network or choose another interface.")
        }
        return ["127.0.0.1"] + matches.map(\.address)
    }
}

struct PortBinding: Codable, Equatable, Hashable, Identifiable {
    let address: String
    let host: Int
    let guest: Int
    var id: String { "\(address):\(host)" }
    var shared: Bool { address != "127.0.0.1" }

    static func plan(_ ports: [ContainerPort], on interfaces: [MacInterface] = MacInterface.current())
        throws -> [Self]
    {
        if let error = ContainerPort.problem(ports) { throw ContainerIssue(error) }
        return try ports.flatMap { port in
            try port.scope.addresses(on: interfaces).map {
                Self(address: $0, host: port.host, guest: port.guest)
            }
        }
    }

    func bindSocket(listenNow: Bool = true) throws -> Int32 {
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        guard let port = UInt16(exactly: host), port > 0,
            inet_pton(AF_INET, address, &local.sin_addr) == 1, local.sin_addr.s_addr != 0
        else {
            throw ContainerIssue("Invalid TCP address or port.")
        }
        local.sin_port = port.bigEndian
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ContainerIssue("Unable to create a TCP socket.") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let status = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard status == 0, !listenNow || listen(fd, 32) == 0 else {
            let reason = errno == EADDRINUSE ? "already in use" : String(cString: strerror(errno))
            Darwin.close(fd)
            throw ContainerIssue("Cannot open \(id) · \(reason). Choose another Mac port or interface.")
        }
        return fd
    }
    static func checkAvailable(_ bindings: [Self]) throws {
        for binding in bindings { Darwin.close(try binding.bindSocket(listenNow: false)) }
    }
}

extension ContainerPort {
    var scope: PortAccess {
        get { access ?? .mac }
        set { access = newValue == .mac ? nil : newValue }
    }
    static func problem(_ ports: [Self]) -> String? {
        var seen = Set<Int>()
        for port in ports {
            guard (1...65535).contains(port.host), (1...65535).contains(port.guest),
                port.host != 5001, seen.insert(port.host).inserted
            else {
                return "Use unique Mac ports from 1 to 65535. Port 5001 is reserved for the registry."
            }
        }
        return nil
    }
}

// Each listener owns one concrete address. Cancel closes all open streams as well
// as the listener, so existing connections cannot outlive the guest session.
final class PortRelay {
    private let source: DispatchSourceRead
    private let queue = DispatchQueue(label: "kiln.tcp.accept")
    private var active: [Int32: Int32] = [:]
    private var closed = false

    private init(_ binding: PortBinding, destination: sockaddr_in) throws {
        let fd = try binding.bindSocket()
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(fd)
            throw ContainerIssue("Could not configure the TCP listener.")
        }
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { Darwin.close(fd) }
        source.setEventHandler { [weak self] in
            let client = Darwin.accept(fd, nil, nil)
            guard client >= 0 else { return }
            guard let self, !self.closed, self.active.count < 64 else {
                Darwin.close(client)
                return
            }
            self.forward(client, destination)
        }
        source.resume()
    }

    static func start(_ bindings: [PortBinding], ip: String?) throws -> [PortRelay] {
        guard !bindings.isEmpty else { return [] }
        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        guard let ip, !ip.hasPrefix("127."), inet_pton(AF_INET, ip, &remote.sin_addr) == 1,
            remote.sin_addr.s_addr != 0, !MacInterface.current().contains(where: { $0.address == ip })
        else {
            throw ContainerIssue("Waiting for a guest IPv4 address.")
        }
        var listeners = [PortRelay]()
        do {
            for binding in bindings {
                guard let port = UInt16(exactly: binding.guest), port > 0 else {
                    throw ContainerIssue("Invalid guest port.")
                }
                remote.sin_port = port.bigEndian
                listeners.append(try PortRelay(binding, destination: remote))
            }
            return listeners
        } catch {
            listeners.forEach { $0.stop() }
            throw error
        }
    }

    func stop() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            source.cancel()
            for (client, guest) in active {
                shutdown(client, SHUT_RDWR)
                shutdown(guest, SHUT_RDWR)
            }
        }
    }
    deinit { source.cancel() }

    private func forward(_ client: Int32, _ destination: sockaddr_in) {
        let guest = socket(AF_INET, SOCK_STREAM, 0)
        guard guest >= 0 else {
            Darwin.close(client)
            return
        }
        var yes: Int32 = 1
        for socket in [client, guest] {
            _ = fcntl(socket, F_SETFD, FD_CLOEXEC)
            _ = fcntl(socket, F_SETFL, 0)
            setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        }
        active[client] = guest
        DispatchQueue.global(qos: .utility).async { [self] in
            defer {
                queue.async { [self] in
                    active.removeValue(forKey: client)
                    Darwin.close(client)
                    Darwin.close(guest)
                }
            }
            var remote = destination
            var timeout: Int32 = 5
            setsockopt(
                guest, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &timeout, socklen_t(MemoryLayout<Int32>.size))
            guard
                withUnsafePointer(
                    to: &remote,
                    { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.connect(guest, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }) == 0
            else { return }
            let done = DispatchGroup()
            done.enter()
            DispatchQueue.global(qos: .utility).async {
                Self.copy(client, guest)
                done.leave()
            }
            Self.copy(guest, client)
            done.wait()
        }
    }

    private static func copy(_ from: Int32, _ to: Int32) {
        defer { shutdown(to, SHUT_WR) }
        var buffer = [UInt8](repeating: 0, count: 32768)
        while true {
            let count = read(from, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return }
            var sent = 0
            while sent < count {
                let n = buffer.withUnsafeBytes {
                    Darwin.write(to, $0.baseAddress!.advanced(by: sent), count - sent)
                }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return }
                sent += n
            }
        }
    }
}

enum PortLink: String, Codable, CaseIterable {
    case automatic = "Auto"
    case http = "HTTP"
    case https = "HTTPS"
    case tcp = "TCP"
}
extension ContainerPort {
    var linkKind: PortLink {
        get { link ?? .automatic }
        set { link = newValue == .automatic ? nil : newValue }
    }
}
