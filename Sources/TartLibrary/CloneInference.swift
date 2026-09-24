import Foundation

struct CloneRelationship: Equatable {
    let sourceName: String
    let isInferred: Bool

    var label: String {
        "\(isInferred ? "Likely clone of" : "Clone of") \(sourceName)"
    }
}

struct CloneCandidate {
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

    static func infer(machines: [VM], root: URL = vmRoot) -> [String: String] {
        let candidates = machines.compactMap { vm -> CloneCandidate? in
            guard vm.isLocal else { return nil }
            let directory = root.appendingPathComponent(vm.Name, isDirectory: true)
            guard VMDiskLayout.inspect(name: vm.Name, root: root) == .standalone else { return nil }
            let config = directory.appendingPathComponent("config.json")
            guard let data = try? Data(contentsOf: config),
                  let fingerprint = fingerprint(for: data),
                  let createdAt = try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate else {
                return nil
            }
            return CloneCandidate(name: vm.Name, fingerprint: fingerprint, createdAt: createdAt)
        }
        return infer(candidates: candidates)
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
