import Foundation
import Darwin

struct CloneRelationship: Equatable {
    let sourceName: String
    let isInferred: Bool
    var copyOnWrite = false

    var label: String {
        if copyOnWrite { return "Clone of \(sourceName) · Copy-on-write" }
        return "\(isInferred ? "Likely clone of" : "Clone of") \(sourceName)"
    }
}

struct CloneCandidate: Equatable {
    let name: String
    let fingerprint: Data
    let createdAt: Date
}

enum VMDiskLayout: String {
    case standalone
    case stacked
    case unknown

    static func inspect(name: String, root: URL = CloneInference.vmRoot) -> VMDiskLayout {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let manager = FileManager.default
        let hasDisk = manager.fileExists(atPath: directory.appendingPathComponent("disk.img").path)
        let hasManifest = manager.fileExists(atPath: directory.appendingPathComponent("manifest.json").path)
        let hasOverlay = manager.fileExists(atPath: directory.appendingPathComponent("overlay.asif").path)
        if hasDisk && !hasOverlay { return .standalone }
        if !hasDisk && hasManifest && hasOverlay { return .stacked }
        return .unknown
    }

    var label: String {
        switch self {
        case .standalone: return "Standalone disk"
        case .stacked: return "Immutable base + writable overlay"
        case .unknown: return "Unknown"
        }
    }
}

enum CloneInference {
    static var vmRoot: URL {
        let home = ProcessInfo.processInfo.environment["TART_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tart")
        return home.appendingPathComponent("vms")
    }

    // Private runner metadata belongs to this directory, never to a reused VM name.
    // Display only. It cannot grant access, restore a checkpoint or authorize deletion.
    static func recordedParent(at directory: URL) -> String? {
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        var bytes = [UInt8](repeating: 0, count: 512)
        let n = getxattr(directory.path, "dev.kiln.clone-source", &bytes, 512, 0, XATTR_NOFOLLOW)
        guard n > 0, let value = String(bytes: bytes.prefix(n), encoding: .utf8) else { return nil }
        let prefix = "\(info.st_ino):"
        guard value.hasPrefix(prefix) else { return nil }
        let name = String(value.dropFirst(prefix.count))
        guard !name.isEmpty, !name.contains("/"), name != directory.lastPathComponent,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return name
    }

    static func fingerprint(for data: Data) -> Data? {
        guard var config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              config["os"] as? String == "darwin",
              config["ecid"] as? String != nil,
              config["hardwareModel"] as? String != nil else {
            return nil
        }
        config.removeValue(forKey: "macAddress")
        return try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys])
    }

    static func infer(candidates: [CloneCandidate]) -> [String: String] {
        var output: [String: String] = [:]
        let groups = Dictionary(grouping: candidates, by: \.fingerprint)
        for group in groups.values {
            let sorted = group.sorted {
                if $0.createdAt == $1.createdAt { return $0.name < $1.name }
                return $0.createdAt < $1.createdAt
            }
            guard let base = sorted.first else { continue }
            for candidate in sorted.dropFirst() where candidate.createdAt > base.createdAt {
                output[candidate.name] = base.name
            }
        }
        return output
    }
}
