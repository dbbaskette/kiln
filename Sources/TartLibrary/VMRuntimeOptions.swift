import Darwin
import Foundation

struct VMRuntimeOptions {
    let clipboardDisabled: Bool
    let suspendable: Bool

    static func inspect(name: String, root: URL = CloneInference.vmRoot) -> VMRuntimeOptions? {
        guard let pid = try? VMInventory.runningPID(at: root.appendingPathComponent(name)) else { return nil }
        guard let arguments = processArguments(pid) else { return nil }
        return VMRuntimeOptions(clipboardDisabled: arguments.contains("--no-clipboard"),
                                suspendable: arguments.contains("--suspendable"))
    }

    static func processArguments(_ pid: pid_t) -> [String]? {
        var query: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&query, 3, nil, &size, nil, 0) == 0, size > 4, size <= 1_048_576 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        let status = bytes.withUnsafeMutableBytes { sysctl(&query, 3, $0.baseAddress, &size, nil, 0) }
        guard status == 0 else { return nil }
        return arguments(from: Array(bytes.prefix(size)))
    }

    // KERN_PROCARGS2: argc, executable path, NUL padding, then argc NUL-terminated
    // arguments. Do not split on spaces or inspect the environment that follows.
    static func arguments(from bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let count = (0..<4).reduce(0) { $0 | (Int(bytes[$1]) << ($1 * 8)) }
        guard count > 0, count < 10_000 else { return nil }
        var cursor = 4
        while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
        while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }
        var result: [String] = []
        for _ in 0..<count {
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
            guard cursor < bytes.count else { return nil }
            result.append(String(decoding: bytes[start..<cursor], as: UTF8.self))
            cursor += 1
        }
        return result
    }
}
