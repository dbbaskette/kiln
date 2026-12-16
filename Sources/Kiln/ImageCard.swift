import SwiftUI

extension LibraryImage {
    func origin(in settings: [String: VMPreferences]) -> String {
        if let pin = pinnedReference, let owner = settings.first(where: { $0.value.linkedBase?.pin == pin }) {
            return "Linked clone backing image for " + owner.key
        }
        if let digest, let source = settings.first(where: { entry in
            guard let value = entry.value.publishedImageReference, let ref = OCIImageReference(value) else { return false }
            return entry.value.publishedImageDigest == digest && ref.host == host && ref.repository == repository
        }) {
            if source.value.publishedImageReference == LocalStackedClonePlan(sourceName: source.key).imageReference {
                return "Linked clone backing image for " + source.key
            }
            return "Published from " + source.key
        }
        if let digest, let publisher = settings.first(where: { entry in
            entry.value.explicitPublications?.contains(where: { record in
                guard let ref = OCIImageReference(record.key) else { return false }
                return ref.host == host && ref.repository == repository && record.value == digest
            }) == true
        }) { return "Published from " + publisher.key }
        return isPublished ? "Published to your local registry" : "Downloaded to this Mac"
    }

    func linkedVMs(_ settings: [String: VMPreferences], local: Set<String>) -> [String] {
        guard let pin = pinnedReference else { return [] }
        return settings.filter { local.contains($0.key) && ($0.value.cloneImageReference == pin || $0.value.cloneSource == pin) }.keys.sorted()
    }

    var storageLabel: String {
        var labels = [String]()
        if isPublished { labels.append("Registry layers  " + VMStorageUsage.format(layerBytes)) }
        if isCached { labels.append("Cache  " + VMStorageUsage.format(cacheSizeBytes)) }
        return labels.joined(separator: "   ·   ")
    }

    // Limit destructive operations to a digest directory in Tart's cache.
    // A tag can change between the confirmation and the command.
    func removalIssue(root: URL = CloneInference.vmRoot, cache: URL = ImageLibrary.cacheRoot) -> String? {
        guard let pin = pinnedReference, isCached,
              pin.range(of: #"^[a-zA-Z0-9.-]+(:[0-9]+)?/[a-z0-9][a-z0-9_./-]*@sha256:[a-f0-9]{64}$"#, options: .regularExpression) != nil,
              !pin.hasPrefix("-"), !pin.contains(".."), !pin.contains("/./"), !pin.contains("//"),
              let digest, let directories = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return "Refresh the library to verify the cache digest and VM inventory."
        }
        let dir = cache.appendingPathComponent(host.replacingOccurrences(of: ":", with: "%3A"))
            .appendingPathComponent(repository).appendingPathComponent(digest)
        guard ToolCatalog.vm(dir) != nil,
              dir.resolvingSymlinksInPath().path == cache.resolvingSymlinksInPath().appendingPathComponent(host.replacingOccurrences(of: ":", with: "%3A"))
                .appendingPathComponent(repository).appendingPathComponent(digest).path else { return "The cached image changed." }
        for folder in directories where !folder.lastPathComponent.hasPrefix(".") {
            let name = folder.lastPathComponent
            guard ToolCatalog.vm(folder) != nil, VMDiskLayout.inspect(name: name, root: root) == .standalone else {
                return "Keep the cache while \(name) has a linked or unverified disk."
            }
        }
        return nil
    }
}

struct ImageCard: View {
    @EnvironmentObject var store: LibraryStore
    let image: LibraryImage
    let inspect: () -> Void
    let clone: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "shippingbox.fill").font(.title).foregroundStyle(LibraryTheme.violet)
                VStack(alignment: .leading) {
                    Text(image.name).font(.headline)
                    Text(image.preferredReference).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(image.preferredReference)
                }
                Spacer()
                if image.isPublished { badge("Registry", .blue) }
                if image.isCached { badge("Cached", LibraryTheme.mint) }
            }
            Text(image.origin(in: store.preferences.machines)).font(.callout)
            let linked = image.linkedVMs(store.preferences.machines, local: Set(store.machines.filter(\.isLocal).map(\.key)))
            if !linked.isEmpty { Text("Used by " + linked.joined(separator: ", ")).font(.callout) }
            HStack {
                Text(image.storageLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Details", action: inspect)
                Button("Clone…", action: clone).disabled(store.isBusy)
            }
        }.padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func badge(_ label: String, _ color: Color) -> some View {
        Text(label).font(.caption.bold()).foregroundStyle(color).padding(.horizontal, 9).padding(.vertical, 5)
            .background(color.opacity(0.12), in: Capsule())
    }
}
