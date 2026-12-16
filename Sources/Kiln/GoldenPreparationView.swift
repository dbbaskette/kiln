import SwiftUI

struct GoldenSpace {
    var base, recovery, cache, content: DiskFootprint?
    var registry: Int64?
    var changes: Int64?
    var count = 0

    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "Unknown" }
        if bytes == 0 { return "0 B" }
        let gib = Double(bytes) / 1_073_741_824
        return gib >= 1 ? String(format: "%.2f GiB", gib) : String(format: "%.1f MiB", gib * 1024)
    }

    static func read(_ image: GoldenImage, vault: GoldenVault, linked: LinkedBase?, overlays: [String]) -> Self {
        var usage = Self()
        let disk = image.pcID == nil ? "disk.img" : "disk.qcow2"
        usage.base = DiskFootprint.read(vault.folder(image).appendingPathComponent(disk))
        usage.recovery = DiskFootprint.read(vault.snapshot(image).appendingPathComponent(disk))
        usage.count = overlays.count
        let changes = overlays.compactMap { DiskFootprint.read(vault.root.appendingPathComponent($0 + "/overlay.asif"))?.allocated }
        if changes.count == overlays.count { usage.changes = changes.reduce(0,+) }
        guard let linked else { return usage }
        usage.cache = DiskFootprint.read(vault.cacheFolder(linked).appendingPathComponent("disk.img"))
        if let seed = vault.readySeed(image, base: linked) {
            usage.content = DiskFootprint.read(vault.tartCache.appendingPathComponent("content/sha256/" + seed.content))
        }
        // The local registry may be stopped. Count each linked blob once and
        // leave reachability/reclaimability to the locked storage worker.
        let root = ContainerPaths.standard.registry.appendingPathComponent("data/docker/registry/v2")
        func blob(_ digest: String) -> URL {
            let key = String(digest.dropFirst(7))
            return root.appendingPathComponent("blobs/sha256/\(key.prefix(2))/\(key)/data")
        }
        let link = root.appendingPathComponent("repositories/\(linked.repository)/_manifests/revisions/sha256/\(linked.digest.dropFirst(7))/link")
        struct Descriptor: Decodable { let digest: String }
        struct Manifest: Decodable { let config: Descriptor; let layers: [Descriptor] }
        let url = blob(linked.digest)
        guard DiskFootprint.read(link) != nil, DiskFootprint.read(url) != nil,
              let length = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, length < 16*1024*1024,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url)) else { return usage }
        var bytes: Int64 = 0
        for key in Set(manifest.layers.map(\.digest) + [manifest.config.digest, linked.digest]) {
            guard key.range(of: #"\Asha256:[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
                  let data = DiskFootprint.read(blob(key)) else { return usage }
            bytes += data.allocated
        }
        usage.registry = bytes
        return usage
    }
}

struct GoldenPreparationView: View {
    @EnvironmentObject private var store: LibraryStore
    let image: GoldenImage
    let available: Bool
    @State private var expanded = false
    @State private var usage: GoldenSpace?
    @State private var review: RegistryPlan?
    @State private var confirm = false
    @State private var showPrepare = false
    @State private var confirmStop = false
    @State private var confirmRetire = false
    @State private var working = false
    @State private var problem: String?
    @State private var released = false
    private var prefs: VMPreferences { store.preferences.machines[image.key] ?? VMPreferences() }
    private var linked: LinkedBase? { LinkedBase.known(image, prefs) }
    private var ready: Bool { linked.flatMap { store.goldenVault.readySeed(image, base: $0) } != nil }
    private var overlays: [String] {
        store.machines.filter { machine in
            guard machine.isTart, let settings = store.preferences.machines[machine.key] else { return false }
            return settings.stackedGoldenID == image.id || (linked != nil && settings.cloneImageReference == linked?.pin)
        }.map(\.key)
    }
    private var busy: Bool { !available || working || !store.preparingLinks.isEmpty || store.registryRuntimeBusy }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { controls }
                VStack(alignment: .leading, spacing: 10) { controls }
            }
            if let issue = store.linkedIssues[image.id] ?? store.ciIssues[image.id] {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(3).help(issue)
            }
            if expanded {
                if let usage { breakdown(usage) }
                else { ProgressView().controlSize(.small) }
            }
        }.font(.callout).padding(.horizontal,16).padding(.vertical,11)
        .background(LinearGradient(colors: [LibraryTheme.mint.opacity(0.08),LibraryTheme.berry.opacity(0.045)],
                                   startPoint: .leading, endPoint: .trailing))
        .task(id: "\(expanded)-\(store.refreshing)-\(linked?.pin ?? "")-\(ready)-\(released)") {
            guard expanded else { return }
            let vault = store.goldenVault, item = image, base = linked, names = overlays
            let result = await Task.detached(priority: .utility) {
                GoldenSpace.read(item, vault: vault, linked: base, overlays: names)
            }.value
            if !Task.isCancelled { usage = result }
        }
        .alert("Remove Linked Clone preparation?", isPresented: $confirmRetire) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Move template to Trash", role: .destructive) {
                do {
                    guard !busy, let linked else { throw PCError("Review this version again.") }
                    try store.goldenVault.retireTemplate(image,base:linked,preferences:store.preferences)
                    store.linkedIssues[image.id] = nil
                    problem = nil
                    store.refresh()
                } catch { problem = error.localizedDescription }
            }
        } message: {
            Text("Remove the empty overlay template for \(image.name) only. Registry data and Tart caches remain. The next Linked Clone will take longer.")
        }
        .alert("Stop the local registry?", isPresented: $confirmStop) {
            Button("Cancel", role:.cancel) {}.keyboardShortcut(.defaultAction)
            Button("Stop Registry") { store.stopRegistry() }
        } message: {
            Text("This interrupts registry access for all clients. Let any uploads or downloads finish first. Running VMs stay on.")
        }
        .alert("Prepare Linked Clones for \(image.name)?", isPresented: $showPrepare) {
            Button("Cancel", role: .cancel) {}
            Button("Prepare") { store.prepareLinked(image) }
        } message: {
            Text("Kiln reuses verified local files first. If needed, it publishes this guest, including accounts and files, to your local registry. Allow up to another disk’s worth of storage. You can still make regular clones.")
        }
        .alert("Release \(GoldenSpace.size(review?.bytes)) of registry space?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Remove registry copy", role: .destructive) { if let review { release(review) } }
        } message: {
            Text("Remove only Kiln’s automatic upload for \(image.name) · \(image.label). The protected VM, recovery copy, cached disk and prepared template stay here. Other tools using this registry tag will lose access.\n\(linked?.tag ?? "")")
        }
    }

    @ViewBuilder private var controls: some View {
        if image.supportsLinked {
            if let stage = store.preparingLinks[image.id] {
                HStack { ProgressView().controlSize(.small); Text(stage) }
            } else if ready {
                Label("Linked Clones ready", systemImage: "bolt.circle.fill").foregroundStyle(LibraryTheme.mint).bold()
                    .help("Prepared locally. No registry connection needed to clone.")
            } else {
                Menu("Advanced") {
                    Button { showPrepare = true } label: {
                        Label(store.linkedIssues[image.id] == nil ? "Prepare Linked Clones…" : "Retry Linked Clone preparation…", systemImage: "link")
                    }
                }.menuStyle(.borderlessButton).fixedSize().disabled(busy)
            }
        }
        if image.pcID == nil { ReadinessControl(image: image, available: available).id(image.id) }
        Spacer(minLength: 0)
        Button { expanded.toggle() } label: {
            Label("Storage", systemImage: expanded ? "chevron.up.circle.fill" : "internaldrive")
        }.buttonStyle(.plain).foregroundStyle(.secondary)
    }

    @ViewBuilder private func breakdown(_ space: GoldenSpace) -> some View {
        Divider()
        Text("Disk usage · \(image.label)").font(.headline)
        row("Protected disk", space.base?.allocated, "internaldrive")
        row("Recovery · private blocks", space.recovery?.exclusive, "shield")
        if let cache = space.cache { row("Tart cache · private blocks", cache.exclusive, "square.on.square") }
        if let content = space.content { row("Backing disk · private blocks", content.exclusive, "link") }
        if let size = space.registry { row("Registry layers", size, "shippingbox") }
        else if linked != nil { Text("Registry copy unavailable or removed").foregroundStyle(.secondary) }
        if space.count > 0 { row("Linked changes · \(space.count) VM\(space.count == 1 ? "" : "s")", space.changes, "square.stack.3d.up") }
        Text("APFS shares unchanged blocks. Private bytes are unique to each file. Registry layers can serve several images. These rows aren’t a total.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if let linked, linked.automatic(image, settings: prefs), space.registry != nil {
            if !overlays.isEmpty {
                Label("Kept for " + overlays.joined(separator: ", "), systemImage: "lock.fill").foregroundStyle(.secondary)
            } else if store.registryRuntime.state == .running {
                Button("Stop Registry to Review Space…") { confirmStop = true }.disabled(busy)
                    .help("Stops local registry access for all clients. Running VMs stay on.")
            } else {
                Button("Review registry cleanup…") { release(nil) }.disabled(busy)
            }
        }
        if linked != nil, overlays.isEmpty, FileManager.default.fileExists(atPath:store.goldenVault.seedFolder(image).path) {
            Button("Remove Linked Clone preparation…") { confirmRetire = true }.disabled(busy)
        }
        if working { ProgressView().controlSize(.small) }
        if let problem { Text(problem).foregroundStyle(.red).textSelection(.enabled) }
        if released { Label("Registry copy removed", systemImage: "checkmark.circle").foregroundStyle(LibraryTheme.mint) }
    }

    private func row(_ title: String, _ amount: Int64?, _ icon: String) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(LibraryTheme.mint).frame(width:18)
            Text(title)
            Spacer()
            Text(GoldenSpace.size(amount)).monospacedDigit().bold()
        }
    }

    private func release(_ plan: RegistryPlan?) {
        guard !busy, let base = linked, base.automatic(image, settings: prefs), overlays.isEmpty else { return }
        working = true
        problem = nil
        store.busyCount += 1
        store.storageBusy = true
        Task {
            defer { working = false; store.endStorageInspection(); store.busyCount -= 1; store.refresh() }
            do {
                try store.goldenVault.checkLinked(image)
                let result = try await StorageWorker.call(RegistryPlan.self, [
                    "action": plan == nil ? "review-linked" : "release-linked", "repo":base.repository,
                    "version":image.id.uuidString,"digest":base.digest,"token": plan?.token ?? ""
                ])
                if plan == nil { review = result; confirm = true }
                else {
                    released = true
                    store.logStorage("Registry · " + image.name, GoldenSpace.size(result.bytes) + " released", true)
                    store.refreshRegistry()
                }
            } catch { problem = error.localizedDescription }
        }
    }
}
