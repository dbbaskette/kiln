import SwiftUI

struct GoldenBadge: View {
    let image: GoldenImage
    var body: some View {
        Label("Golden \(image.label)", systemImage: "lock.fill")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(Color(red: 0.30, green: 0.16, blue: 0.01))
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Color(red: 1, green: 0.85, blue: 0.50), in: Capsule())
            .accessibilityLabel("Protected Golden Image \(image.label)")
    }
}

struct GoldenLibrary: View {
    @EnvironmentObject var store: LibraryStore
    let selected: GoldenImage?
    let search: String
    var images: [LibraryImage] = []
    var inspect: (LibraryImage) -> Void = { _ in }
    var clone: (LibraryImage) -> Void = { _ in }
    let create: (VM) -> Void
    let publish: (VM) -> Void
    let open: (VM) -> Void
    @State private var expanded = Set<UUID>()

    private var candidates: [VM] {
        store.machines.filter { store.promotionIssue($0, allowInstallerEjection: true) == nil }
    }

    var body: some View {
        let shelf = VMImageShelf(catalog: store.golden, preferences: store.preferences, images: images, search: search)
        let bases = selected.map { [$0] } ?? shelf.bases
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(selected == nil ? "Image Library" : "Golden Image")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                        Text(selected == nil ? "Choose Clone to start locally. No registry required." : "Create a Clone directly from this version. No publishing required.").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected == nil {
                        Menu {
                            ForEach(candidates) { vm in
                                Button(vm.Name) { store.preparePromotion(vm) }
                            }
                        } label: { Label("Promote VM", systemImage: "plus") }
                        .fixedSize().disabled(candidates.isEmpty || store.isBusy)
                        .help(candidates.isEmpty ? "Shut down a standalone VM to promote it." : "Choose a stopped VM")
                    }
                }
                if let issue = store.goldenProblem {
                    Label(issue, systemImage: "exclamationmark.triangle")
                } else if bases.isEmpty && shelf.separate.isEmpty {
                    if search.isEmpty {
                        GoldenIntro(candidates: candidates)
                    } else {
                        Text("No images match your search.").foregroundStyle(.secondary)
                    }
                }
                ForEach(bases) { image in
                    GoldenPanel(image: image, expanded: Binding(
                        get: { expanded.contains(image.id) || selected != nil },
                        set: { if $0 { expanded.insert(image.id) } else { expanded.remove(image.id) } }
                    ), detail: selected != nil, create: create, publish: publish, open: open,
                       copies: selected == nil && search.isEmpty
                         ? store.golden.versions(image.family).flatMap { shelf.copies[$0.id] ?? [] }
                         : shelf.copies[image.id] ?? [], sourceLabels: shelf.sourceLabels, inspect: inspect)
                }
                if selected == nil {
                    ForEach(shelf.separate) { item in
                        ImageCard(image: item, inspect: { inspect(item) }, clone: { clone(item) })
                    }
                }
            }.padding(24)
        }.background(LibraryBackdrop())
    }
}

private struct GoldenIntro: View {
    @EnvironmentObject var store: LibraryStore
    let candidates: [VM]
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            MachineArtwork(name: candidates.first?.key ?? "Golden Gate")
                .frame(height: 155).clipped().clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .bottomLeading) {
                    Label("Your first Golden Image", systemImage: "lock.shield.fill")
                        .font(.title2.bold()).foregroundStyle(.white).padding(17)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.56)).clipShape(RoundedRectangle(cornerRadius: 16))
                }
            Text("Choose a stopped VM with a standalone disk. Kiln verifies a recovery copy, then protects the original from starts, changes and deletion in Kiln.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Ready to promote").font(.headline)
            if candidates.isEmpty {
                Text("Shut down a local VM and disconnect data disks. You can eject installer ISOs when you promote. Temporary guests and linked clones can’t be promoted.")
                    .foregroundStyle(.secondary)
            }
            ForEach(candidates) { vm in
                HStack {
                    VMEmblem(running: false, size: 32, operatingSystem: store.operatingSystems[vm.key])
                    Text(vm.Name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(vm.diskCapacityLabel).foregroundStyle(.secondary)
                    Button("Promote…") { store.preparePromotion(vm) }.disabled(store.isBusy)
                }
                Divider()
            }
        }
    }
}

private struct GoldenPanel: View {
    @EnvironmentObject var store: LibraryStore
    let image: GoldenImage
    @Binding var expanded: Bool
    let detail: Bool
    let create: (VM) -> Void
    let publish: (VM) -> Void
    let open: (VM) -> Void
    let copies: [LibraryImage]
    let sourceLabels: [String: String]
    let inspect: (LibraryImage) -> Void
    @State private var usage: GoldenVault.Usage?
    @State private var projects: [String] = []
    @State private var intact = false
    @State private var checked = false
    @State private var deleting: GoldenImage?
    @State private var newDefault: GoldenImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var live: VM? { store.machines.first { $0.key == image.key && $0.isLocal } }
    private var versions: [GoldenImage] { store.golden.versions(image.family) }
    private var children: [VM] {
        store.machines.filter { store.relationship(for: $0)?.sourceName == image.key }
    }
    private var available: Bool { intact && live?.State.lowercased() == "stopped" && !store.isBusy }
    private var system: String { image.os == "darwin" ? "macOS" : image.os.capitalized }
    private var hardware: String {
        "\(system)  ·  \(image.cpu) CPU  ·  \(VMAllocation.memory(image.memory)) RAM" +
            (image.capacity.map { "  ·  \($0) GB disk" } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                MachineArtwork(name: image.key)
                    .frame(width: 164, height: 104).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topLeading) { GoldenBadge(image: image).padding(8) }
                VStack(alignment: .leading, spacing: 5) {
                    Text(image.name).font(.system(size: 19, weight: .bold, design: .rounded))
                        .lineLimit(1).truncationMode(.middle).help(image.name)
                    Text(hardware).font(.callout).foregroundStyle(.secondary)
                    Text("Local · Protected base" + (store.allocatedStorage[image.key].map { " · " + GoldenSpace.size($0) + " on disk" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                    if !image.note.isEmpty { Text(image.note).lineLimit(2).help(image.note) }
                    if checked {
                        if usage == nil {
                            Label("Recovery copy unavailable", systemImage: "exclamationmark.triangle")
                        } else if !intact || live?.Running == true {
                            Label("Base missing or changed. Restore a copy below.", systemImage: "exclamationmark.triangle")
                        } else {
                            Label("Recovery copy verified \(image.created.formatted(date: .abbreviated, time: .omitted))",
                                  systemImage: "checkmark.shield.fill").foregroundStyle(LibraryTheme.mint)
                        }
                    } else { ProgressView().controlSize(.small) }
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    Button("Create Maintenance Clone…") { store.goldenSheet = GoldenRequest(action: .maintenance, image: image) }
                        .disabled(!available)
                    if let live, live.isTart {
                        Button("Publish to Registry…") { publish(live) }.disabled(!available || !store.preparingLinks.isEmpty)
                    }
                    Button("Restore as New VM…") { store.goldenSheet = GoldenRequest(action: .restore, image: image) }
                        .disabled(store.isBusy || usage == nil)
                    Button("Show Recovery Copy in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.goldenVault.snapshot(image)])
                    }.disabled(usage == nil)
                    Divider()
                    Button("Delete this version…", role: .destructive) { deleting = image }.disabled(!available || store.preparingLinks[image.id] != nil || store.checkingCI.contains(image.id))
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Image actions")
            }.padding(16)
            if intact {
                GoldenPreparationView(image: image, available: available)
            }
            Divider()
            HStack(spacing: 12) {
                if !detail {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        Label(versions.count == 1 ? "1 version" : "\(versions.count) versions",
                              systemImage: expanded ? "chevron.down" : "chevron.right")
                    }.buttonStyle(.plain).fixedSize().help("Show versions, storage and dependencies")
                }
                if detail || !children.isEmpty {
                    Text(children.count == 1 ? "1 clone" : "\(children.count) clones").foregroundStyle(.secondary).fixedSize()
                }
                Spacer()
                Button { store.goldenSheet = GoldenRequest(action: .quick, image: image) } label: {
                    Label("Disposable Clone", systemImage: "bolt.fill")
                }.disabled(!available).fixedSize().help("Start a temporary clone and delete it after shutdown")
                Button {
                    if let live { create(live) }
                } label: {
                    Label("Clone", systemImage: "square.3.layers.3d")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 13).padding(.vertical, 7)
                        .background(LibraryTheme.action, in: Capsule())
                }.buttonStyle(.plain).disabled(!available).opacity(available ? 1 : 0.55).fixedSize()
            }.lineLimit(1).padding(.horizontal, 16).padding(.vertical, 12)
            if !copies.isEmpty && (expanded || detail) {
                Divider()
                ForEach(copies) { item in
                    Button { inspect(item) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(LinkedBase.known(image, store.preferences.machines[image.key])?.pin == item.pinnedReference && item.pinnedReference != nil ? "Linked Clone backing image" : item.preferredReference)
                                    .lineLimit(1).truncationMode(.middle).help(item.preferredReference)
                                Text([sourceLabels[item.id], item.storageLabel].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.isPublished { Text("Registry").foregroundStyle(.blue) }
                            if item.isCached { Text("Cached").foregroundStyle(LibraryTheme.mint) }
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.font(.callout).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.horizontal, 16).padding(.vertical, 9)
                }
            }
            if expanded || (!intact && checked) {
                Divider()
                history.padding(16)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.10)))
        .task(id: store.refreshing) {
            let vault = store.goldenVault, item = image
            let result = await Task.detached(priority: .utility) {
                (vault.usage(item), vault.isIntact(item), vault.projects(using: item))
            }.value
            guard !Task.isCancelled else { return }
            usage = result.0
            intact = result.1
            projects = result.2
            checked = true
        }
        .sheet(item: $deleting) { GoldenDeleteSheet(image: $0) }
        .alert("Change the current version?", isPresented: Binding(get: { newDefault != nil }, set: { if !$0 { newDefault = nil } }),
               presenting: newDefault) { item in
            Button("Make Current") { store.makeCurrent(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("New copies from this family will use \(item.name) · \(item.label). Existing clones and saved CI settings stay pinned.")
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Version history").font(.headline)
                Spacer()
                if detail {
                    Button("Create Maintenance Clone…") {
                        store.goldenSheet = GoldenRequest(action: .maintenance, image: image)
                    }.disabled(!available)
                }
            }
            ForEach(versions) { version in
                HStack(spacing: 10) {
                    Image(systemName: store.golden.preferred(version) ? "checkmark.circle.fill" : "clock")
                        .foregroundStyle(store.golden.preferred(version) ? LibraryTheme.mint : Color.secondary)
                    Text(version.label).font(.callout.bold()).monospacedDigit()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(version.name).lineLimit(1).truncationMode(.middle)
                        Text(version.created.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                        if !version.note.isEmpty { Text(version.note).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if version.id != image.id, let vm = store.machines.first(where: { $0.key == version.key }) {
                        Button("View") { open(vm) }
                    }
                    if store.golden.preferred(version) {
                        Text("Current").foregroundStyle(LibraryTheme.mint).bold()
                    } else {
                        Button("Make Current") { newDefault = version }.disabled(store.isBusy)
                    }
                    Button("Restore…") { store.goldenSheet = GoldenRequest(action: .restore, image: version) }.disabled(store.isBusy)
                    Button(role: .destructive) { deleting = version } label: { Image(systemName: "trash") }
                        .disabled(store.isBusy).help("Delete this version…")
                }.font(.callout)
            }
            Divider()
            Text("Recovery copy · \(image.label)").font(.headline)
            if let usage {
                HStack {
                    Label(VMStorageUsage.format(usage.shared) + " shared", systemImage: "square.on.square")
                    Spacer()
                    Label(VMStorageUsage.format(usage.exclusive) + " exclusive", systemImage: "internaldrive")
                }.font(.callout)
                if let shared = usage.shared, usage.total > 0 {
                    GeometryReader { proxy in
                        Capsule().fill(LibraryTheme.berry.opacity(0.65)).overlay(alignment: .leading) {
                            Capsule().fill(LibraryTheme.mint).frame(width: proxy.size.width * CGFloat(shared) / CGFloat(usage.total))
                        }
                    }.frame(height: 6).accessibilityHidden(true)
                }
                Text("SHA-256  " + image.digest).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(image.digest)
            } else { Text("No storage data available.") }
            Divider()
            Text("Uses \(image.label)").font(.headline)
            if children.isEmpty && projects.isEmpty {
                Text("No linked clones or registered CI projects.").foregroundStyle(.secondary)
            }
            ForEach(children) { child in
                Button { open(child) } label: {
                    Label(child.Name + (store.relationship(for: child)?.isInferred == true ? " (inferred)" : ""),
                          systemImage: "arrow.turn.down.right")
                }.buttonStyle(.link)
            }
            ForEach(projects.indices, id: \.self) { i in Label(projects[i], systemImage: "folder") }
        }
    }
}

struct GoldenSheet: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) var dismiss
    let request: GoldenRequest
    @State private var name = ""
    @State private var note = ""
    @State private var linked = false
    @State private var verify = false
    private var supportsLinked: Bool {
        guard let vm = request.vm else { return false }
        return vm.isTart && store.supportsStacking(vm.key) && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }
    private var promoting: Bool { request.action == .promote || request.action == .upgrade }
    private var quick: Bool { request.action == .quick }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(request.action.rawValue, systemImage: quick ? "bolt.fill" : "lock.shield.fill")
                .font(.system(size: 22, weight: .bold, design: .rounded))
            HStack {
                Text(request.vm?.Name ?? request.image?.name ?? "").font(.headline).textSelection(.enabled)
                if let image = request.image { GoldenBadge(image: image) }
            }
            if promoting {
                if !request.installers.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Installer media", systemImage: "eject.fill")
                            .font(.headline).foregroundStyle(.tint)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 5) {
                                ForEach(request.installers.indices, id: \.self) { i in
                                    let path = request.installers[i].path
                                    Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "opticaldisc")
                                        .lineLimit(1).truncationMode(.middle).help(path)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: min(90, CGFloat(request.installers.count) * 23))
                        Text("Finish installing the OS first. Kiln will eject the media and keep your ISO files on this Mac.")
                            .foregroundStyle(.secondary)
                    }.padding(14)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                }
                VStack(alignment: .leading, spacing: 11) {
                    Label("Protect original and verify an APFS recovery copy", systemImage: "checkmark.shield.fill")
                        .foregroundStyle(LibraryTheme.mint).font(.headline)
                    Text("Use clones to work. Earlier versions stay protected.").foregroundStyle(.secondary)
                    if supportsLinked {
                        Divider()
                        DisclosureGroup(linked ? "Advanced · Linked Clones enabled" : "Advanced") {
                            VStack(alignment: .leading, spacing: 6) {
                                Toggle("Prepare Linked Clones", isOn: $linked)
                                Text("May publish all guest files and accounts to the local registry and use another disk’s worth of space. Regular clones need no preparation.")
                                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }.padding(.top, 6)
                        }
                    }
                    if request.vm?.isTart == true {
                        Toggle("Verify CI readiness", isOn: $verify)
                        Text("Boot a temporary clone, check its tools and remove it.").foregroundStyle(.secondary)
                    }
                }.font(.callout).padding(14).background(LibraryTheme.mint.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
                Text("Remove personal accounts and secrets first. Anything on the guest disk goes into every copy. Direct Tart commands outside Kiln can still change it.")
                    .foregroundStyle(.secondary)
                TextField("Version notes (optional)", text: $note).textFieldStyle(.roundedBorder)
            } else if quick {
                Text("Start a disposable copy. When its VM process exits, Kiln deletes the temporary disk and all changes. Keep Kiln open until shutdown for automatic cleanup.")
            } else {
                Text(request.action == .copy
                     ? "Keep a separate VM with a space-efficient APFS disk. Save checkpoints and reset to this exact Golden version after shutdown."
                     : request.action == .maintenance
                     ? "Update this copy and test it. Shut it down, then choose Promote as New Version."
                     : "Kiln verifies the recovery copy and gives the new VM its own identity. Existing machines stay untouched.")
                TextField("New VM name", text: $name).textFieldStyle(.roundedBorder)
                if let issue = store.nameProblem(name) { Text(issue).foregroundStyle(.red) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.confirmationTitle) {
                    if promoting { store.protect(request, note: String(note.prefix(240)), linked: linked && supportsLinked, verify: verify) }
                    else { store.copyGolden(request, name: name) }
                    dismiss()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(store.isBusy || (promoting && linked && supportsLinked && !store.preparingLinks.isEmpty) || (!promoting && !quick && store.nameProblem(name) != nil))
            }
        }.padding(24).frame(width: 510).fixedSize(horizontal: false, vertical: true)
            .onAppear {
                let suffix = request.action == .maintenance ? "-update" : request.action == .restore ? "-restored" : "-clone"
                name = VMIdentity.availableCloneName((request.image?.name ?? "VM") + suffix, machines: store.machines)
            }
    }
}

struct GoldenPromotionMenu: View {
    @EnvironmentObject var store: LibraryStore
    let vm: VM
    var body: some View {
        let upgrade = store.preferences.machines[vm.key]?.maintenanceFamily != nil
        Button {
            store.preparePromotion(vm, upgrade: upgrade)
        } label: {
            Label(upgrade ? "Promote as New Version…" : "Promote to Golden Image…", systemImage: "lock.shield")
        }.disabled(store.isBusy || vm.Running || store.temporaryGuests[vm.key] != nil)
    }
}
