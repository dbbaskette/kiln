import Foundation

struct OCIImageReference {
    let host: String
    let repository: String
    let reference: String
    let isDigest: Bool

    init?(_ value: String) {
        guard let slash = value.firstIndex(of: "/") else { return nil }
        host = String(value[..<slash])
        let remainder = String(value[value.index(after: slash)...])
        if let range = remainder.range(of: "@sha256:", options: .backwards) {
            repository = String(remainder[..<range.lowerBound])
            reference = "sha256:" + String(remainder[range.upperBound...])
            isDigest = true
        } else if let colon = remainder.lastIndex(of: ":") {
            repository = String(remainder[..<colon])
            reference = String(remainder[remainder.index(after: colon)...])
            isDigest = false
        } else { return nil }
        guard !host.isEmpty, !repository.isEmpty, !reference.isEmpty else { return nil }
    }

    var fullName: String {
        "\(host)/\(repository)\(isDigest ? "@" : ":")\(reference)"
    }

    func cachedDigest(root: URL = ImageLibrary.cacheRoot) -> String? {
        if isDigest { return reference }
        let escapedHost = host.replacingOccurrences(of: ":", with: "%3A")
        let alias = root.appendingPathComponent(escapedHost)
            .appendingPathComponent(repository)
            .appendingPathComponent(reference)
        let resolved = alias.resolvingSymlinksInPath()
        let digest = resolved.lastPathComponent
        return digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) == nil ? nil : digest
    }
}

struct LibraryImage: Identifiable, Hashable {
    let id: String
    let host: String
    let repository: String
    let digest: String?
    var registryTags: [String] = []
    var cachedReferences: [String] = []
    var guestDiskGB: Int? = nil
    var cacheSizeBytes: Int64? = nil
    var layerBytes: Int64? = nil

    var searchIndex: String {
        let aliases = registryTags.map { "\(host)/\(repository):\($0)" }
        let fields = [preferredReference, subtitle, digest ?? ""] + aliases + cachedReferences
        return fields.joined(separator: " ")
    }
    var isPublished: Bool { !registryTags.isEmpty }
    var isCached: Bool { !cachedReferences.isEmpty }
    var name: String { repository.split(separator: "/").last.map(String.init) ?? repository }
    var preferredReference: String {
        if let tag = registryTags.sorted().first { return "\(host)/\(repository):\(tag)" }
        return cachedReferences.first(where: { !$0.contains("@sha256:") }) ?? cachedReferences.first ?? id
    }
    var pinnedReference: String? { digest.map { "\(host)/\(repository)@\($0)" } }
    var subtitle: String {
        [isPublished ? "Published" : nil, isCached ? "Cached" : nil, registryTags.sorted().first].compactMap { $0 }.joined(separator: " · ")
    }
}

enum ImageLibrary {
    static var cacheRoot: URL {
        let home = ProcessInfo.processInfo.environment["TART_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tart")
        return home.appendingPathComponent("cache/OCIs")
    }

    static func group(cachedVMs: [VM], registryImages: [RegistryImage], cacheRoot: URL = cacheRoot) -> [LibraryImage] {
        var images: [String: LibraryImage] = [:]
        for vm in cachedVMs where !vm.isLocal {
            guard let parsed = OCIImageReference(vm.Name) else { continue }
            let digest = parsed.cachedDigest(root: cacheRoot)
            let key = digest.map { "\(parsed.host)/\(parsed.repository)@\($0)" } ?? "cache:" + vm.Name
            var image = images[key] ?? LibraryImage(id: key, host: parsed.host, repository: parsed.repository, digest: digest)
            if !image.cachedReferences.contains(vm.Name) { image.cachedReferences.append(vm.Name) }
            image.guestDiskGB = vm.Disk
            if let digest {
                let digestDirectory = cacheRoot.appendingPathComponent(parsed.host.replacingOccurrences(of: ":", with: "%3A"))
                    .appendingPathComponent(parsed.repository).appendingPathComponent(digest)
                image.cacheSizeBytes = VMStorageUsage.allocatedBytes(at: digestDirectory)
            }
            images[key] = image
        }
        for item in registryImages where !item.isContainer {
            let host = RegistryImage.host
            let key = item.digest.map { "\(host)/\(item.repository)@\($0)" } ?? "registry:" + item.reference
            var image = images[key] ?? LibraryImage(id: key, host: host, repository: item.repository, digest: item.digest)
            image.layerBytes = item.layerBytes
            if !image.registryTags.contains(item.tag) { image.registryTags.append(item.tag) }
            images[key] = image
        }
        return images.values.sorted { $0.preferredReference.localizedStandardCompare($1.preferredReference) == .orderedAscending }
    }
}

enum VMStorageUsage {
    static func allocatedBytes(at directory: URL) -> Int64? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path),
              let enumerator = manager.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]) else {
            return nil
        }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    static func format(_ bytes: Int64?) -> String {
        guard let bytes else { return "Unknown" }
        if bytes == 0 { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }
}
