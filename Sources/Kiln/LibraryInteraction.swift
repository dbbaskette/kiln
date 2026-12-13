import Foundation

struct VMFamilyRow: Identifiable {
    let vm: VM
    let depth: Int
    let hasChildren: Bool
    var id: String { vm.id }
}

enum VMFamilies {
    static func rows(_ machines: [VM], parents: [String: String], collapsed: Set<String>) -> [VMFamilyRow] {
        let names = Set(machines.map(\.key))
        let children = Dictionary(grouping: machines.filter {
            guard let parent = parents[$0.key] else { return false }
            return parent != $0.key && names.contains(parent)
        }, by: { parents[$0.key]! })
        var visited = Set<String>()
        var result: [VMFamilyRow] = []
        func visit(_ vm: VM, depth: Int, hidden: Bool = false) {
            guard visited.insert(vm.key).inserted else { return }
            let descendants = children[vm.key] ?? []
            if !hidden { result.append(VMFamilyRow(vm: vm, depth: depth, hasChildren: !descendants.isEmpty)) }
            for child in descendants {
                visit(child, depth: depth + 1, hidden: hidden || collapsed.contains(vm.key))
            }
        }
        for vm in machines where parents[vm.key].map({ !names.contains($0) || $0 == vm.key }) ?? true {
            visit(vm, depth: 0)
        }
        // Malformed or cyclic provenance must never make a VM disappear.
        for vm in machines where !visited.contains(vm.key) { visit(vm, depth: 0) }
        return result
    }
}

enum VMIdentity {
    static func availableCloneName(_ proposal: String, machines: [VM]) -> String {
        let names = Set(machines.filter(\.isLocal).map { $0.Name.lowercased() })
        guard names.contains(proposal.lowercased()) else { return proposal }
        var number = 2
        while names.contains("\(proposal.lowercased())-\(number)") { number += 1 }
        return "\(proposal)-\(number)"
    }

    static func displayName(_ name: String, preference: String?) -> String {
        if let preference, !preference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return preference }
        return name.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
            .components(separatedBy: " ").map { $0 == $0.lowercased() ? $0.capitalized : $0 }.joined(separator: " ")
    }

    static func operatingSystem(name: String, root: URL = CloneInference.vmRoot) -> String? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name).appendingPathComponent("config.json")),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (value["os"] as? String)?.lowercased()
    }
}

struct VMSettingsDraft: Equatable {
    var displayName = ""
    var note = ""
    var purpose = ""
    var cpu = ""
    var memory = ""
    var display = ""
    var refit = false
    var runOptions = VMRunOptions()
}

enum LibraryDrop {
    static func importFile(_ urls: [URL]) -> URL? {
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              url.pathExtension.lowercased() == "tvm",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return url
    }

    static func folder(_ urls: [URL]) -> URL? {
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        return url
    }
}

extension LibraryDrop {
    static func importNameValidation(_ name: String, existing: Set<String>) -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != ".", clean != "..", !clean.hasPrefix("-"),
              !clean.contains("/"), !clean.contains(":"), !clean.contains("\\"),
              !clean.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return "Enter a local VM name without slashes, colons, or a leading dash."
        }
        if existing.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) { return "A virtual machine with this name already exists." }
        return nil
    }

    static func shareValidation(name: String, path: String, existing: [SharedDirectory]) -> String? {
        guard !name.isEmpty, !name.contains(":"), !name.contains("/"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              path.hasPrefix("/"), !path.contains(":"), folder([URL(fileURLWithPath: path)]) != nil else {
            return "Choose an existing folder and a name without slashes or colons."
        }
        if existing.contains(where: { $0.name == name }) { return "A shared folder already uses this name." }
        return nil
    }
}

extension VMRunOptions {
    /// Network and device forms save independently, including when either has a cached draft.
    func replacingNetwork(with networkOptions: VMRunOptions) -> VMRunOptions {
        var result = self
        result.network = networkOptions.network
        result.sharedPackages = networkOptions.sharedPackages
        result.bridgedInterface = networkOptions.bridgedInterface
        result.forwards = networkOptions.forwards
        result.exposedPorts = networkOptions.exposedPorts
        result.softnetAllow = networkOptions.softnetAllow
        result.softnetBlock = networkOptions.softnetBlock
        result.vsockPorts = networkOptions.vsockPorts
        return result
    }
}

extension VMPreferences {
    func cloneSettings(source: String, pinnedImage: String?, includeShares: Bool) -> VMPreferences {
        var options = runOptions
        options?.disks = []
        // A second VM cannot bind the same host ports while its base is running.
        options?.exposedPorts = ""
        options?.forwards = []
        return VMPreferences(shares: includeShares ? shares : [], cloneSource: source,
                             cloneImageReference: pinnedImage, runOptions: options,
                             displayRefit: displayRefit, credentialID: credentialID,
                             signInOnConnect: signInOnConnect, intelApps: intelApps)
    }

    var unavailableAttachment: String? {
        for share in shares {
            var folder: ObjCBool = false
            if !FileManager.default.fileExists(atPath: share.path, isDirectory: &folder) || !folder.boolValue {
                return "Shared folder unavailable at \(share.path). Reconnect it or remove it in Sharing."
            }
        }
        for disk in runOptions?.disks ?? [] where disk.path.hasPrefix("/") {
            if !FileManager.default.isReadableFile(atPath: disk.path) {
                return "Disk unavailable at \(disk.path). Reconnect it or remove it in Devices."
            }
        }
        return nil
    }
}
