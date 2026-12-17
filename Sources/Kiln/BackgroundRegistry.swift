import Foundation
import Darwin

enum BackgroundRegistry {
    static let label = "dev.local.tartlibrary.registry-relay"
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Tart Library", isDirectory: true)
    }
    static var helperURL: URL { supportDirectory.appendingPathComponent("KilnRegistryRelay") }
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    enum Error: LocalizedError {
        case missingHelper
        case launchctl(String)
        var errorDescription: String? {
            switch self {
            case .missingHelper: return "The registry background helper is missing from this app build."
            case .launchctl(let message): return "Could not manage the background registry: \(message)"
            }
        }
    }

    static func enable() throws {
        let source = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/KilnRegistryRelay")
        guard FileManager.default.isExecutableFile(atPath: source.path) else { throw Error.missingHelper }
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = launchctl(["bootout", "gui/\(getuid())", plistURL.path])
        if FileManager.default.fileExists(atPath: helperURL.path) { try FileManager.default.removeItem(at: helperURL) }
        try FileManager.default.copyItem(at: source, to: helperURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperURL.path)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [helperURL.path, NativeRegistry.socketPath],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardErrorPath": supportDirectory.appendingPathComponent("registry-relay.log").path
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)
        let result = launchctl(["bootstrap", "gui/\(getuid())", plistURL.path])
        guard result.succeeded else { throw Error.launchctl(result.output) }
    }

    static func disable() throws {
        if FileManager.default.fileExists(atPath: plistURL.path) {
            let result = launchctl(["bootout", "gui/\(getuid())", plistURL.path])
            guard result.succeeded else { throw Error.launchctl(result.output) }
            try FileManager.default.removeItem(at: plistURL)
        }
    }

    private static func launchctl(_ args: [String]) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return CommandResult(arguments: args, output: String(decoding: data, as: UTF8.self), status: process.terminationStatus)
        } catch {
            return CommandResult(arguments: args, output: error.localizedDescription, status: -1)
        }
    }
}
