import Darwin
import Foundation

guard CommandLine.arguments.count == 2 else {
    fputs("Usage: TartRegistryRelay <registry-unix-socket>\n", stderr)
    exit(2)
}

let socketPath = CommandLine.arguments[1]
_ = Darwin.signal(SIGPIPE, SIG_IGN)

func pump(_ source: Int32, _ destination: Int32) {
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let count = Darwin.recv(source, &buffer, buffer.count, 0)
        if count <= 0 { break }
        var sent = 0
        while sent < count {
            let amount = buffer.withUnsafeBytes { bytes in
                Darwin.send(destination, bytes.baseAddress!.advanced(by: sent), count - sent, 0)
            }
            if amount <= 0 { break }
            sent += amount
        }
        if sent < count { break }
    }
    Darwin.shutdown(destination, SHUT_WR)
}

func handle(_ incoming: Int32) {
    let outgoing = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard outgoing >= 0 else { Darwin.close(incoming); return }
    var remote = sockaddr_un()
    remote.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    remote.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(socketPath.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: remote.sun_path) else {
        Darwin.close(incoming); Darwin.close(outgoing); return
    }
    withUnsafeMutableBytes(of: &remote.sun_path) { $0.copyBytes(from: bytes) }
    let connected = withUnsafePointer(to: &remote) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(outgoing, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        Darwin.close(incoming); Darwin.close(outgoing); return
    }
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .utility).async { pump(incoming, outgoing); group.leave() }
    group.enter()
    DispatchQueue.global(qos: .utility).async { pump(outgoing, incoming); group.leave() }
    group.wait()
    Darwin.close(incoming)
    Darwin.close(outgoing)
}

let listener = Darwin.socket(AF_INET, SOCK_STREAM, 0)
guard listener >= 0 else { exit(1) }
var reuse: Int32 = 1
setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
var address = sockaddr_in()
address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
address.sin_family = sa_family_t(AF_INET)
address.sin_port = in_port_t(5001).bigEndian
address.sin_addr.s_addr = inet_addr("127.0.0.1")
let bound = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
}
guard bound == 0, Darwin.listen(listener, 64) == 0 else {
    fputs("Could not bind 127.0.0.1:5001: \(String(cString: strerror(errno)))\n", stderr)
    Darwin.close(listener)
    exit(1)
}
while true {
    let incoming = Darwin.accept(listener, nil, nil)
    if incoming < 0 { continue }
    DispatchQueue.global(qos: .utility).async { handle(incoming) }
}
