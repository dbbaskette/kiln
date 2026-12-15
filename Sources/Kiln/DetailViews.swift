import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VMDetailView: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM
    @Binding var tab: DetailTab
    let onClone: () -> Void
    let onPublish: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void
    let onNavigateToBase: (String) -> Void
    @State private var cloneSource = ""
    @State private var showExec = false
    @State private var showProvisioning = false
    @State private var showCloneOriginEditor = false
    @State private var confirmStop = false
    @State private var savedUsername: String?
    @State private var accountMessage: String?
    @State private var guestAccounts: [String]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 15) {
                let info = store.preferences.machines[vm.Name]
                let name = VMIdentity.displayName(vm.Name, preference: info?.displayName)
                HStack(spacing: 16) {
                    Button { store.artworkVM = vm } label: {
                        MachineArtwork(name: vm.Name)
                            .frame(width: 110, height: 74).clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain).help("Change artwork…").accessibilityLabel("Change artwork for \(vm.Name)")
                    .contextMenu { ArtworkMenu(vm: vm) }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 5) {
                            Text(name).font(.system(size: 24, weight: .bold, design: .rounded))
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            FavoriteButton(vm: vm)
                        }
                        HStack(spacing: 8) {
                            VMStateBadge(vm: vm)
                            if let relationship = store.relationship(for: vm) {
                                if store.machines.contains(where: { $0.isTart && $0.Name == relationship.sourceName }) {
                                    Button(relationship.label) { onNavigateToBase(relationship.sourceName) }.buttonStyle(.link)
                                } else { Text(relationship.label).foregroundStyle(.secondary) }
                            } else if let purpose = info?.purpose { Text(purpose).foregroundStyle(.secondary) }
                        }.font(.callout).lineLimit(1).truncationMode(.middle)
                        if name != vm.Name {
                            Text(vm.Name).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 9) { vmActions }.fixedSize()
                }

                if let origin = info?.snapshot { SnapshotLink(vm: vm, origin: origin) }
                if store.temporaryGuests[vm.key] != nil {
                    Label("Disposable session. Save your work outside this VM before shutdown.", systemImage: "bolt.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(LibraryTheme.berry)
                } else if info?.maintenanceFamily != nil {
                    HStack {
                        Label("Maintenance clone", systemImage: "wrench.and.screwdriver")
                        Spacer()
                        if vm.Running { Text("Shut down to promote this version.").foregroundStyle(.secondary) }
                        else { GoldenPromotionMenu(vm: vm) }
                    }
                }
                if vm.Running {
                    HStack {
                        Label(store.clipboardEnabledVMs.contains(vm.Name) ? "Clipboard sharing on"
                              : store.clipboardDisabledVMs.contains(vm.Name) ? "Clipboard sharing off"
                              : "Clipboard status unavailable", systemImage: "clipboard")
                        Spacer()
                        Button("Send File…") { store.sendFile(to: vm) }.disabled(store.isBusy)
                        Button("Clipboard settings") { tab = .boot }.buttonStyle(.link).foregroundStyle(LibraryTheme.berry)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Clipboard sharing defaults to on. The guest agent must be installed and running. Launch options apply on the next start.")
                }

                if let message = store.signInMessages[vm.Name] {
                    HStack(alignment: .top) {
                        if store.signingIn.contains(vm.Name) { ProgressView().controlSize(.small) }
                        Text(message).font(.callout).textSelection(.enabled)
                        Spacer()
                        Button("Guest login…") { store.loginVM = vm }
                    }
                }

                if vm.isTart {
                    detailNavigation
                    switch tab {
                    case .overview: ScrollView { overview.padding(22).modifier(LibraryGlassSurface()) }
                    case .general: SettingsView(vm: vm, section: .general)
                    case .compute: SettingsView(vm: vm, section: .compute)
                    case .storage: SettingsView(vm: vm, section: .storage)
                    case .network: SettingsView(vm: vm, section: .network)
                    case .boot: SettingsView(vm: vm, section: .boot)
                    case .sharing: ScrollView { SharingView(vm: vm) }
                    }
                } else {
                    ScrollView { overview }
                }
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(21)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(LibraryBackdrop())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: vm.State)
        .onAppear { cloneSource = store.relationship(for: vm)?.sourceName ?? "" }
        .onChange(of: vm.Name) { _ in
            cloneSource = store.relationship(for: vm)?.sourceName ?? ""
        }
        .onChange(of: store.inferredCloneSources) { _ in
            cloneSource = store.relationship(for: vm)?.sourceName ?? ""
        }
        .alert("Stop \(vm.Name)?", isPresented: $confirmStop) {
            Button("Stop VM", role: .destructive) { store.run(["stop", vm.Name]) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tart will stop this VM. Unsaved work may be lost. To shut down gracefully, use Shut Down inside the guest.")
        }
        .sheet(isPresented: $showExec) { VMExecSheet(vm: vm).environmentObject(store) }
        .sheet(isPresented: $showProvisioning) { VMProvisioningSheet(vm: vm).environmentObject(store) }
    }

    private var detailNavigation: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                ForEach(DetailTab.allCases, id: \.self) { item in
                    tabButton(item, showIcon: true)
                }
            }.fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 2) {
                ForEach(DetailTab.allCases, id: \.self) { item in
                    tabButton(item, showIcon: false)
                }
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(LibraryNavigationGlass())
    }

    private func tabButton(_ item: DetailTab, showIcon: Bool) -> some View {
        Button { tab = item } label: {
            HStack(spacing: 5) {
                if showIcon { Image(systemName: item.icon) }
                Text(item.rawValue).lineLimit(1).minimumScaleFactor(0.85)
            }
                .font(.system(size: showIcon ? 13 : 12, weight: tab == item ? .semibold : .medium))
                .padding(.horizontal, showIcon ? 9 : 3).padding(.vertical, 9)
                .frame(maxWidth: .infinity)
                .foregroundStyle(tab == item ? LibraryTheme.berry : Color.primary)
                .background(tab == item ? Color(nsColor: .controlBackgroundColor) : .clear,
                            in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(tab == item ? LibraryTheme.berry.opacity(0.25) : .clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .help(item.rawValue)
        .accessibilityAddTraits(tab == item ? .isSelected : [])
        .keyboardShortcut(KeyEquivalent(Character(String((DetailTab.allCases.firstIndex(of: item) ?? 0) + 1))), modifiers: .command)
    }

    private var vmActions: some View {
        Group {
            Button {
                if vm.Running { store.connect(vm) } else { store.start(vm) }
            } label: {
                Label(store.macButtonTitle(vm), systemImage: store.isQueued(vm.key) ? "clock" : vm.launchIcon)
                    .fontWeight(.semibold).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(LibraryTheme.action, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(store.signingIn.contains(vm.Name) || (!vm.Running && (store.isBusy || store.isQueued(vm.key))))
            .help(vm.Running ? "Connect to this VM's desktop" : "Start using saved launch options")
            if vm.Running {
                Button { confirmStop = true } label: { Label("Stop", systemImage: "stop.fill") }
                    .disabled(store.isBusy)
            } else {
                Button(action: onClone) { Label("Clone…", systemImage: "square.on.square") }
                    .disabled(store.isBusy)
            }
            Menu {
                if vm.Running {
                    Button("Screen Sharing & SSH…") { store.connectionVM = vm }
                    Button("Run command in guest…") { showExec = true }
                    if store.suspendableRunningNames.contains(vm.Name) {
                        Button("Suspend VM") { store.run(["suspend", vm.Name]) }.disabled(store.isBusy)
                    }
                } else {
                    Button("Start without a display") { store.start(vm, headless: true) }.disabled(store.isBusy)
                    Button("Start in recovery") { store.start(vm, recovery: true) }.disabled(store.isBusy)
                    if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27,
                       store.details?.OS.lowercased() == "darwin" {
                        Button("First boot provisioning…") { showProvisioning = true }.disabled(store.isBusy)
                    }
                    Divider()
                    GoldenPromotionMenu(vm: vm)
                    Button("Publish to registry…", action: onPublish).disabled(store.isBusy)
                    Button("Rename VM…", action: onRename).disabled(store.isBusy)
                }
                Button("Guest login…") { store.loginVM = vm }
                ArtworkMenu(vm: vm)
                Divider()
                Button("Show in Finder") {
                    NSWorkspace.shared.selectFile(CloneInference.vmRoot.appendingPathComponent(vm.Name).path,
                                                  inFileViewerRootedAtPath: "")
                }
                Button("Get IP address") { store.run(["ip", vm.Name], refreshAfter: false) }.disabled(store.isBusy)
                Divider()
                Button("Delete VM…", role: .destructive, action: onDelete).disabled(vm.Running || store.isBusy)
            } label: { Image(systemName: "ellipsis").frame(width: 18) }
            .menuIndicator(.hidden).fixedSize().accessibilityLabel("More actions").help("More actions")
        }
        .labelStyle(.titleAndIcon)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack {
                Text("Configuration").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Edit hardware") { tab = .compute }.buttonStyle(.link)
            }
            HStack(alignment: .top, spacing: 26) {
                metric("Processors", value: store.details.map { "\($0.CPU) cores" } ?? "Loading…")
                metric("Memory", value: store.details.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0.Memory) * 1_048_576, countStyle: .memory)
                } ?? "Loading…")
                // An ASIF disk's capacity comes from Tart's listing, which follows the first paint.
                metric("Guest disk", value: vm.Disk.map { "\($0) GB" } ?? (store.refreshing ? "Loading…" : "Not reported"))
            }
            if vm.Disk == nil, !store.refreshing {
                Text("Tart does not report guest capacity for this VM right now. Storage on this Mac is measured separately.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let details = store.details, vm.isTart {
                Divider()
                VStack(spacing: 12) {
                    detailRow("Operating system", details.OS.lowercased() == "darwin" ? "macOS" : details.OS.capitalized)
                    detailRow("Storage on this Mac", store.allocatedStorage[vm.Name].map { VMStorageUsage.format($0) }
                        ?? (vm.Size == 0 ? "<1 GB" : "\(vm.Size) GB"))
                    detailRow("Last accessed", accessText)
                    detailRow("Display", details.Display)
                    detailRow("Disk format", details.DiskFormat.uppercased())
                    if let layout = store.diskLayouts[vm.Name] {
                        detailRow("Disk backing", layout.label)
                    }
                }
            }
            if vm.isTart, let os = store.details?.OS.lowercased(), os == "darwin" || os == "linux" {
                Divider()
                IntelCompatibilityView(vm: vm, linux: os == "linux")
            }
            if vm.isTart {
                Divider()
                guestLoginSection
            }
            if vm.isTart, let shares = store.preferences.machines[vm.Name]?.shares, !shares.isEmpty {
                Divider()
                HStack {
                    Text("Shared folders").font(.title3.weight(.semibold))
                    Spacer()
                    Button("Manage folders") { tab = .sharing }.buttonStyle(.link)
                }
                ForEach(shares) { share in
                    HStack {
                        Label(share.name, systemImage: "folder")
                        Text(share.path).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(share.readOnly ? "Read only" : "Read & write").font(.caption).fixedSize()
                    }.help(share.path)
                }
            }
            if vm.isTart, let note = store.preferences.machines[vm.Name]?.note, !note.isEmpty {
                Divider()
                Text("Notes").font(.title3.weight(.semibold))
                Text(note).font(.subheadline).textSelection(.enabled)
            }
            if vm.isTart {
                Divider()
                let children = store.machines.filter { $0.isTart && store.relationship(for: $0)?.sourceName == vm.Name }
                if !children.isEmpty {
                    Text("Clones from this base").font(.title3.weight(.semibold))
                    ForEach(children) { child in
                        Button(child.Name) { onNavigateToBase(child.Name) }.buttonStyle(.link)
                    }
                }
                if let origin = store.preferences.machines[vm.key]?.snapshot {
                    detailRow("Golden version", origin.title)
                } else if let id = store.preferences.machines[vm.key]?.stackedGoldenID,
                          let image = store.golden.images.first(where: { $0.id == id }) {
                    detailRow("Golden version", image.name + " · " + image.label)
                } else if store.relationship(for: vm) != nil || store.diskLayouts[vm.Name] == .stacked || showCloneOriginEditor {
                    Text("Cloned from").font(.title3.weight(.semibold))
                    DisclosureGroup("Edit clone origin") {
                        VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        TextField("Local VM or remote image", text: $cloneSource)
                            .textFieldStyle(.roundedBorder)
                        Menu("Choose local VM") {
                            ForEach(store.machines.filter { $0.isTart && $0.Name != vm.Name }) { candidate in
                                Button(candidate.Name) { cloneSource = candidate.Name }
                            }
                        }
                        Button("Save") { store.setCloneSource(cloneSource, for: vm) }
                    }
                    Text(store.relationship(for: vm)?.isInferred == true
                         ? "This is inferred from matching Tart configuration and creation order. Save to confirm or change it."
                         : "This records where the VM came from. Tart does not record a clone's parent.")
                        .font(.caption).foregroundStyle(.secondary)
                        }.padding(.top, 10)
                    }
                } else {
                    HStack {
                        Text("Clone origin").font(.title3.weight(.semibold))
                        Spacer()
                        Button("Record origin…") { showCloneOriginEditor = true }.buttonStyle(.link)
                    }
                }
                if store.relationship(for: vm) != nil, let layout = store.diskLayouts[vm.Name] {
                    Text(layout == .stacked
                         ? "This VM uses an immutable base disk and a private writable overlay."
                         : "This VM has its own disk.img. The base link is provenance, not a disk file it needs to run.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let imageReference = store.preferences.machines[vm.Name]?.cloneImageReference {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Immutable OCI base").font(.caption).foregroundStyle(.secondary)
                        Text(imageReference).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }
    }

    /// The saved login, with the password masked at a fixed length and copied
    /// straight from Keychain. Only the username is kept in view state.
    private var guestLoginSection: some View {
        let credentialID = store.preferences.machines[vm.Name]?.credentialID
        return VStack(alignment: .leading, spacing: 10) {
            if let saved = store.preferences.pendingAccess?[vm.Name] {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Previous access paused", systemImage: "lock.shield").font(.headline)
                    Text("Only restore if this is the original VM. Review the saved login, network, package and disk settings before starting.")
                    Text("Login \(saved.credentialID == nil ? "none" : "saved") · \(saved.runOptions?.network.rawValue ?? "Shared") · \(saved.runOptions?.disks.count ?? 0) disks · Packages \(saved.runOptions?.sharedPackages == true ? "on" : "off")")
                    ForEach(saved.shares) { share in Text("\(share.path) · \(share.readOnly ? "Read only" : "Read/write")") }
                    HStack {
                        Button("Start fresh") { store.decideAccess(vm.Name, restore: false) }
                        Button("Restore previous access") { store.decideAccess(vm.Name, restore: true) }
                    }
                }.padding().modifier(LibraryGlassSurface())
            }
            HStack {
                Text("Guest login").font(.title3.weight(.semibold))
                Spacer()
                Button(credentialID == nil ? "Add login…" : "Edit…") { store.loginVM = vm }
            }
            if let credentialID {
                detailRow("Username", savedUsername ?? "…")
                if let warning = GuestAccounts.missingAccountMessage(username: savedUsername ?? "", accounts: guestAccounts) {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text("Password").foregroundStyle(.secondary)
                    Spacer()
                    Text("••••••••").accessibilityLabel("Hidden password")
                    Button {
                        do {
                            let username = try PasswordPasteboard.copySavedLogin(id: credentialID)
                            accountMessage = "Password for \(username) copied. " + PasswordPasteboard.copiedMessage
                        } catch { accountMessage = error.localizedDescription }
                    } label: { Label("Copy password", systemImage: "doc.on.doc") }
                        .help("Copy the password. It stays on this Mac and the clipboard clears after \(Int(PasswordPasteboard.clearAfter)) seconds.")
                }
                .font(.system(size: 13))
                if let accountMessage { Text(accountMessage).font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("No login is saved for this VM. Add the guest account's username and password to copy it here and sign in automatically.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: "\(vm.Name)|\(credentialID ?? "")|\(vm.Running)") {
            accountMessage = nil
            guestAccounts = nil
            savedUsername = credentialID.flatMap { try? GuestCredentialStore.load(id: $0)?.username }
            // Only a running guest can say which accounts it has; ask off the main thread.
            guard credentialID != nil, vm.Running else { return }
            let name = vm.Name
            guestAccounts = await Task.detached(priority: .utility) { GuestAccounts.list(vmName: name) }.value
        }
    }

    private var accessText: String {
        guard let date = ISO8601DateFormatter().date(from: vm.Accessed) else { return vm.Accessed }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 24, weight: .semibold, design: .rounded)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).textSelection(.enabled)
        }
        .font(.system(size: 13))
    }
}

struct LibraryImageDetailView: View {
    @EnvironmentObject private var store: LibraryStore
    let image: LibraryImage
    let onClone: () -> Void

    @State private var removing: LibraryImage?
    @State private var removalIssue: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: "shippingbox.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 78, height: 78)
                    .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
                Text(image.name)
                    .font(.system(size: 29, weight: .semibold, design: .rounded))
                Label(image.subtitle, systemImage: "server.rack")
                    .foregroundStyle(.secondary)
                HStack {
                    Button { onClone() } label: { Label("Clone to local VM", systemImage: "square.on.square") }
                        .buttonStyle(LibraryPrimaryButtonStyle())
                    Button("Copy reference") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(image.pinnedReference ?? image.preferredReference, forType: .string)
                    }
                }.controlSize(.large)
                if let pin = image.pinnedReference {
                    if !image.isCached {
                        Button("Download to this Mac") {
                            store.run(["pull", pin] + (image.host == RegistryImage.host ? ["--insecure"] : []))
                        }.disabled(store.isBusy)
                    } else {
                        Button("Remove cached copy…", role: .destructive) {
                            if let issue = image.removalIssue() { removalIssue = issue }
                            else { removing = image }
                        }.disabled(store.isBusy)
                        if let removalIssue { Text(removalIssue).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                Text(image.origin(in: store.preferences.machines)).font(.headline)
                Text(image.storageLabel).font(.callout).foregroundStyle(.secondary)
                Divider()
                VStack(spacing: 12) {
                    detailRow("Reference", image.preferredReference)
                    if let digest = image.digest { detailRow("Digest", digest) }
                    detailRow("Published", image.isPublished ? "In local registry"
                              : store.registryRuntime.state == .running && store.registryError == nil ? "No" : "Registry offline")
                    detailRow("Cached", image.isCached ? "On this Mac" : "No")
                    if let size = image.cacheSizeBytes { detailRow("Cache storage", VMStorageUsage.format(size)) }
                    if let disk = image.guestDiskGB { detailRow("Guest disk", "\(disk) GB") }
                    detailRow("Registry", image.host)
                    detailRow("Repository", image.repository)
                    if !image.registryTags.isEmpty { detailRow("Tags", image.registryTags.sorted().joined(separator: ", ")) }
                    if !image.cachedReferences.isEmpty {
                        Divider()
                        Text("Cached references").font(.subheadline.weight(.semibold))
                        ForEach(image.cachedReferences.sorted(), id: \.self) { reference in
                            Text(reference).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        if let digest = image.digest {
                            let location = ImageLibrary.cacheRoot
                                .appendingPathComponent(image.host.replacingOccurrences(of: ":", with: "%3A"))
                                .appendingPathComponent(image.repository).appendingPathComponent(digest)
                            detailRow("Cache location", location.path)
                        }
                    }
                    let clones = image.linkedVMs(store.preferences.machines, local: Set(store.machines.filter(\.isLocal).map(\.key)))
                    if !clones.isEmpty { detailRow("Local clones", clones.joined(separator: ", ")) }
                }
                Text("Tags and digests can name the same OCI image. A stacked clone keeps the image as its immutable base and writes to a private overlay.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .onChange(of: image.id) { _ in removalIssue = nil }
        .alert("Remove this cached image?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { target in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Remove cache", role: .destructive) {
                if let issue = target.removalIssue() { removalIssue = issue }
                else if !store.isBusy, let pin = target.pinnedReference, target.id == image.id { store.run(["delete", pin]) }
            }
        } message: { target in
            Text("Tart will remove \(target.pinnedReference ?? target.name) and may collect unused local content. Registry copies stay published.")
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            Text(value).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.subheadline)
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "General"
    case compute = "Compute & display"
    case storage = "Storage"
    case network = "Network"
    case boot = "Boot & devices"
    var id: Self { self }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .compute: return "cpu"
        case .storage: return "internaldrive"
        case .network: return "network"
        case .boot: return "power"
        }
    }

    var summary: String {
        switch self {
        case .general: return "Give this VM a name and notes for your library."
        case .compute: return "Adjust guest hardware and display behavior."
        case .storage: return "Inspect disk use and manage the guest disk."
        case .network: return "Choose how this VM connects on its next run."
        case .boot: return "Choose attached media and devices for the next run."
        }
    }
}

private struct SettingsGlassField: ViewModifier {
    func body(content: Content) -> some View { content.textFieldStyle(.roundedBorder).labelsHidden() }
}

struct SettingsView: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM
    let section: SettingsSection
    @State private var displayName = ""
    @State private var note = ""
    @State private var purpose = ""
    @State private var cpu = ""
    @State private var memory = ""
    @State private var display = ""
    @State private var diskSize = ""
    @State private var refit = false
    @State private var runOptions = VMRunOptions()
    @State private var replaceDiskPath = ""
    @State private var confirmReplaceDisk = false

    @State private var baseline: VMSettingsDraft?
    @State private var savedMessage = ""
    private var draftKey: String { "\(vm.id)/\(section.rawValue)" }
    private var snapshot: VMSettingsDraft {
        switch section {
        case .general: return VMSettingsDraft(displayName: displayName, note: note, purpose: purpose)
        case .compute: return VMSettingsDraft(cpu: cpu, memory: memory, display: display, refit: refit)
        case .network: return VMSettingsDraft(runOptions: VMRunOptions().replacingNetwork(with: runOptions))
        case .boot: return VMSettingsDraft(runOptions: runOptions.replacingNetwork(with: VMRunOptions()))
        case .storage: return VMSettingsDraft()
        }
    }
    private var hasChanges: Bool { baseline.map { $0 != snapshot } ?? false }

    var body: some View {
        Form {
            Section {
                switch section {
                case .general: generalSection
                case .compute: computeSection
                case .storage: storageSection
                case .network: networkSection
                case .boot: bootSection
                }
            } header: {
                Label(section.rawValue, systemImage: section.icon).font(.headline)
            } footer: {
                Text(section.summary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .disabled(store.isBusy)
        .onAppear(perform: fill)
        .onChange(of: store.details?.CPU) { _ in refreshComputeIfClean() }
        .onChange(of: store.details?.Memory) { _ in refreshComputeIfClean() }
        .onChange(of: store.details?.Display) { _ in refreshComputeIfClean() }
        .onChange(of: snapshot) { _ in
            if hasChanges { savedMessage = "" }
            if baseline != nil { store.settingsDrafts[draftKey] = hasChanges ? snapshot : nil }
        }
        .onDisappear {
            if baseline != nil { store.settingsDrafts[draftKey] = hasChanges ? snapshot : nil }
        }
        .alert("Replace VM disk?", isPresented: $confirmReplaceDisk) {
            Button("Replace disk", role: .destructive) {
                store.run(["set", vm.Name, "--disk", replaceDiskPath])
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This replaces the current disk contents of \(vm.Name) with \(replaceDiskPath). The VM must be stopped.")
        }
    }

    private func labeledField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        LabeledContent {
            VStack(alignment: .leading, spacing: 6, content: content).frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text(title).frame(width: 130, alignment: .leading)
        }
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn).toggleStyle(.switch)
    }

    private func saveAction(_ title: String, canSave: Bool = true, action: @escaping () -> Void) -> some View {
        HStack {
            Label(hasChanges ? "Unsaved changes" : savedMessage.isEmpty ? "Up to date" : savedMessage,
                  systemImage: hasChanges ? "circle.fill" : "checkmark.circle")
                .font(.callout).foregroundStyle(hasChanges ? LibraryTheme.berry : .secondary)
            Spacer()
            Button("Revert") { store.settingsDrafts[draftKey] = nil; fill() }.disabled(!hasChanges)
            Button(title, action: action)
                .buttonStyle(LibraryPrimaryButtonStyle()).disabled(!hasChanges || !canSave)
                .keyboardShortcut("s", modifiers: .command)
        }
    }

    private func didSave(_ draft: VMSettingsDraft) {
        baseline = draft
        store.settingsDrafts[draftKey] = snapshot == draft ? nil : snapshot
        savedMessage = section == .general ? "Saved" : "Saved for next launch"
    }

    private func refreshComputeIfClean() {
        guard section == .compute, !hasChanges else { return }
        fillCompute()
        baseline = snapshot
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField("Display name") {
                TextField("Name shown in Kiln", text: $displayName)
                    .modifier(SettingsGlassField())
            }
            labeledField("Purpose") {
                TextField("Base, test, development…", text: $purpose)
                    .modifier(SettingsGlassField())
            }
            labeledField("Notes") {
                TextField("What is this VM for?", text: $note, axis: .vertical)
                    .lineLimit(2...4)
                    .modifier(SettingsGlassField())
            }
            Label("Tart commands use \(vm.Name)", systemImage: "terminal")
                .font(.caption.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled)
            saveAction("Save details") {
                if store.saveMetadata(displayName: displayName, note: note, purpose: purpose, for: vm) { didSave(snapshot) }
            }
        }
    }

    private var computeSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if vm.Running {
                Label("Stop this VM to change its hardware.", systemImage: "info.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 16) {
                labeledField("Processors") {
                    HStack(spacing: 8) {
                        TextField("CPUs", text: $cpu).modifier(SettingsGlassField())
                            .accessibilityLabel("Processors")
                        Stepper("Processors", value: Binding(
                            get: { Int(cpu) ?? 1 }, set: { cpu = "\($0)" }
                        ), in: 1...max(ProcessInfo.processInfo.processorCount, Int(cpu) ?? 1))
                        .labelsHidden()
                    }
                    Text("\(ProcessInfo.processInfo.processorCount) available on this Mac")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                labeledField("Memory (MB)") {
                    HStack(spacing: 8) {
                        TextField("Memory", text: $memory).modifier(SettingsGlassField())
                            .accessibilityLabel("Memory in megabytes")
                        Menu("Presets") {
                            ForEach([2, 4, 8, 16, 32], id: \.self) { gigabytes in
                                Button("\(gigabytes) GB") { memory = "\(gigabytes * 1024)" }
                            }
                        }.fixedSize()
                    }
                    Text(memoryDescription)
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .disabled(vm.Running || store.details == nil)
            labeledField("Display resolution") {
                HStack {
                    TextField("1920x1080", text: $display).modifier(SettingsGlassField())
                        .accessibilityLabel("Display resolution")
                    Menu("Presets") {
                        ForEach(["1024x768", "1280x800", "1920x1080", "2560x1440"], id: \.self) { resolution in
                            Button(resolution) { display = resolution }
                        }
                    }.fixedSize()
                }
            }.disabled(vm.Running || store.details == nil)
            settingToggle("Fit display to window", isOn: $refit)
                .disabled(vm.Running || store.details == nil)
            if store.details != nil, let message = hardwareInput.validationMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.system(size: 13)).foregroundStyle(LibraryTheme.berry)
            }
            saveAction("Save hardware", canSave: !vm.Running && store.details != nil && hardwareInput.validationMessage == nil) { saveCompute() }
            Divider()
            DisclosureGroup("Advanced identity") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Changing these values can affect software and network identity inside the guest.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("New MAC address") { store.run(["set", vm.Name, "--random-mac"]) }
                        Button("New serial") { store.run(["set", vm.Name, "--random-serial"]) }
                    }
                }.padding(.top, 10)
            }.disabled(vm.Running)
        }
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                storageMetric("Guest capacity", vm.diskCapacityLabel)
                storageMetric("On this Mac", VMStorageUsage.format(store.allocatedStorage[vm.Name]))
            }
            Button("Review storage & reclaim space…") { store.storageSelection = vm }.disabled(store.isBusy)
            Label(store.diskLayouts[vm.Name]?.label ?? "Unknown disk backing", systemImage: "internaldrive")
                .font(.subheadline).foregroundStyle(.secondary)
            if store.diskLayouts[vm.Name] == .stacked {
                Text("This VM uses an immutable OCI base and a private writable overlay. Disk resize and replacement are unavailable here.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Divider()
                labeledField("Increase guest capacity") {
                    HStack {
                        TextField("New size in GB", text: $diskSize)
                            .modifier(SettingsGlassField())
                        Button("Increase size") { resizeDisk() }
                            .disabled(vm.Running || vm.Disk == nil || Int(diskSize).map { $0 <= (vm.Disk ?? 0) } ?? true)
                    }
                }
                Text("Tart can increase the virtual disk only. The guest may need to expand its partition separately.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Replace disk from file…") { chooseReplacementDisk() }
                    .disabled(vm.Running)
            }
        }
    }

    private func storageMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var networkSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            launchTiming

            labeledField("Connection") {
                Picker("Connection", selection: $runOptions.network) {
                    ForEach(VMRunOptions.Network.allCases) { option in Text(option.rawValue).tag(option) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            labeledField("Guest socket ports") {
                TextField("Optional, e.g. 8080, 9000", text: $runOptions.vsockPorts)
                    .modifier(SettingsGlassField())
                    .help("Tart 2.43 or later creates vsock-<port>.sock in the VM folder for each guest port.")
            }
            Text(networkExplanation).font(.callout).foregroundStyle(.secondary)
            if runOptions.network == .bridged {
                labeledField("Mac network interface") {
                    TextField("en0 or Wi-Fi", text: $runOptions.bridgedInterface)
                        .modifier(SettingsGlassField())
                }
            }
            if runOptions.network == .softnet {
                labeledField("Softnet ports") {
                    TextField("2222:22,8080:80", text: $runOptions.exposedPorts)
                        .modifier(SettingsGlassField())
                }
                VStack(alignment: .leading, spacing: 14) {
                    labeledField("Allow CIDRs") {
                        TextField("192.168.0.0/24", text: $runOptions.softnetAllow)
                            .modifier(SettingsGlassField())
                    }
                    labeledField("Block CIDRs") {
                        TextField("10.0.0.0/8", text: $runOptions.softnetBlock)
                            .modifier(SettingsGlassField())
                    }
                }
                Text("Softnet exposes these ports on the default outgoing interface, possibly a VPN. Its rules still apply. Use TCP forwarding below for per-port access.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            settingToggle("Share public packages from this Mac", isOn: $runOptions.sharedPackages)
                .disabled(!runOptions.sharedPackages && (runOptions.network != .shared || runOptions.suspendable))
                .help("Requires Shared networking and suspension off")
            if runOptions.sharedPackages {
                Text("Use Shared networking. In a macOS guest, run . '/Volumes/My Shared Files/KilnPackages/setup.sh' in Terminal. On Linux, source setup.sh from the KilnPackages share.")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ForwardEditor(ports: $runOptions.forwards, running: vm.Running)
            Text("Kiln forwards TCP while this app and the VM are running. Start the VM from Kiln. The guest service must listen on its network address.")
                .font(.caption).foregroundStyle(.secondary)
            if let session = store.vmPorts[vm.key] {
                if !session.message.isEmpty { Text(session.message).foregroundStyle(.secondary) }
                ForEach(session.bindings) { binding in
                    EndpointActions(endpoint: ServiceEndpoint(binding, link: session.links[binding.host] ?? .automatic), showGuest: true)
                }
            }
            saveAction("Save network") { saveLaunchOptions() }
        }
    }

    private var bootSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            launchTiming

            Text("Attached media").font(.subheadline.weight(.semibold))
            if runOptions.disks.isEmpty {
                Label("No disks or installer media attached", systemImage: "opticaldisc")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            ForEach(runOptions.disks) { disk in
                HStack(spacing: 10) {
                    Image(systemName: disk.isInstaller ? "opticaldisc" : "externaldrive")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading) {
                        Text(URL(fileURLWithPath: disk.path).lastPathComponent)
                        Text(disk.readOnly ? "Read only" : "Writable").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(disk.isInstaller ? "Eject ISO" : "Remove") {
                        runOptions.disks.removeAll { $0.id == disk.id }
                    }
                }
                .padding(12)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            HStack {
                Button("Attach installer ISO…") { attachDisk(iso: true) }
                Button("Attach disk image…") { attachDisk(iso: false) }
            }
            Divider()
            Text("Guest devices").font(.subheadline.weight(.semibold))
            settingToggle("Share clipboard", isOn: Binding(get: { !runOptions.noClipboard }, set: { runOptions.noClipboard = !$0 }))
            Text("Requires the Tart guest agent on macOS or spice-vdagent on Linux. Changes apply on the next launch. CI runners that pass --no-clipboard override this UI setting. Password fields at the macOS login screen may not accept paste even when sharing is enabled.")
                .font(.caption).foregroundStyle(.secondary)
            settingToggle("Enable USB accessories", isOn: Binding(get: { !runOptions.noUSB }, set: { runOptions.noUSB = !$0 }))
            settingToggle("Enable audio", isOn: Binding(get: { !runOptions.noAudio }, set: { runOptions.noAudio = !$0 }))
            settingToggle("Open in Screen Sharing instead of a Tart window", isOn: $runOptions.vnc)
            Text("This option doesn't turn Screen Sharing on inside the guest. Turn it on first in the guest's System Settings → General → Sharing, or the VM will have no visible display. To view a guest that doesn't have it on, use Experimental VNC server under Advanced run options.")
                .font(.caption).foregroundStyle(.secondary)
            settingToggle("Nested virtualization", isOn: $runOptions.nested)
            if store.details?.OS.lowercased() == "linux" {
                settingToggle("Enable Intel apps", isOn: Binding(
                    get: { !runOptions.rosettaTag.isEmpty },
                    set: { runOptions.rosettaTag = $0 ? "rosetta" : "" }
                ))
                if !runOptions.rosettaTag.isEmpty {
                    labeledField("Rosetta mount tag") {
                        TextField("rosetta", text: $runOptions.rosettaTag).modifier(SettingsGlassField())
                    }
                    Text("Start the VM, then finish setup in Overview.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                settingToggle("Allow suspension", isOn: $runOptions.suspendable)
                Text("Suspension requires this mode at launch and changes the guest's available devices.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            DisclosureGroup("Advanced run options") {
                VStack(alignment: .leading, spacing: 9) {
                    settingToggle("Experimental VNC server", isOn: $runOptions.experimentalVNC)
                    settingToggle("Open serial console", isOn: $runOptions.serialConsole)
                    settingToggle("Send system shortcuts to VM", isOn: $runOptions.captureSystemKeys)
                    settingToggle("Disable trackpad", isOn: $runOptions.noTrackpad)
                    settingToggle("Disable pointer", isOn: $runOptions.noPointer)
                    settingToggle("Disable keyboard", isOn: $runOptions.noKeyboard)
                    labeledField("Root disk options") {
                        TextField("caching=cached", text: $runOptions.rootDiskOptions)
                            .modifier(SettingsGlassField())
                    }
                    Text("These flags are passed to Tart when the VM starts.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 10)
            }
            saveAction("Save devices") { saveLaunchOptions() }
        }
    }

    private var launchTiming: some View {
        Label(vm.Running ? "Saved changes apply the next time this VM starts." : "Used when you start this VM from Kiln.",
              systemImage: vm.Running ? "clock.arrow.circlepath" : "info.circle")
            .font(.callout).foregroundStyle(.secondary)
    }

    private var networkExplanation: String {
        switch runOptions.network {
        case .shared: return "Share your Mac's connection. A good default for most VMs."
        case .hostOnly: return "Connect to your Mac and other host-only guests without Internet access."
        case .bridged: return "Appear as a separate computer on your network using a Mac network interface."
        case .softnet: return "Use Softnet for network rules and its own port mappings. Requires Softnet on your Mac."
        }
    }

    private func fill() {
        let prefs = store.preferences.machines[vm.Name] ?? VMPreferences()
        displayName = prefs.displayName ?? ""
        note = prefs.note ?? ""
        purpose = prefs.purpose ?? ""
        runOptions = prefs.runOptions ?? VMRunOptions()
        refit = prefs.displayRefit ?? false
        fillCompute()
        baseline = snapshot
        if let draft = store.settingsDrafts[draftKey] {
            displayName = draft.displayName; note = draft.note; purpose = draft.purpose
            cpu = draft.cpu; memory = draft.memory; display = draft.display
            refit = draft.refit
            if section == .network { runOptions = runOptions.replacingNetwork(with: draft.runOptions) }
            if section == .boot { runOptions = draft.runOptions.replacingNetwork(with: runOptions) }
        }
    }

    private func saveLaunchOptions() {
        let latest = store.preferences.machines[vm.Name]?.runOptions ?? VMRunOptions()
        let merged = section == .network
            ? latest.replacingNetwork(with: runOptions)
            : runOptions.replacingNetwork(with: latest)
        if store.saveRunOptions(merged, for: vm) { didSave(snapshot) }
    }

    private func fillCompute() {
        guard let details = store.details else { return }
        cpu = "\(details.CPU)"
        memory = "\(details.Memory)"
        display = details.Display
    }

    private var hardwareInput: VMHardwareInput {
        VMHardwareInput(cpu: cpu, memory: memory, display: display)
    }

    private var memoryDescription: String {
        guard let value = Int64(memory), value > 0 else { return "1024 MB = 1 GB" }
        let bytes = value.multipliedReportingOverflow(by: 1_048_576)
        guard !bytes.overflow else { return "1024 MB = 1 GB" }
        return ByteCountFormatter.string(fromByteCount: bytes.partialValue, countStyle: .memory)
    }

    private func saveCompute() {
        guard var args = hardwareInput.arguments(for: vm.Name) else {
            store.errorMessage = hardwareInput.validationMessage
            return
        }
        let submitted = snapshot
        let changedRefit = baseline?.refit != refit
        if changedRefit { args.append(refit ? "--display-refit" : "--no-display-refit") }
        store.run(args) { success in
            if success {
                if changedRefit && !store.saveDisplayRefit(submitted.refit, for: vm) { return }
                didSave(submitted)
            }
        }
    }

    private func resizeDisk() {
        guard let currentSize = vm.Disk, let size = Int(diskSize), size > currentSize else {
            store.errorMessage = "Enter a size larger than the current guest capacity (\(vm.diskCapacityLabel))."
            return
        }
        store.run(["set", vm.Name, "--disk-size", "\(size)"])
    }

    private func chooseReplacementDisk() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        replaceDiskPath = url.path
        confirmReplaceDisk = true
    }

    private func attachDisk(iso: Bool) {
        let panel = NSOpenPanel()
        if iso, let type = UTType(filenameExtension: "iso") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runOptions.disks.append(VMDiskAttachment(path: url.path, readOnly: iso, isInstaller: iso))
    }
}

struct SharingView: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM
    @State private var shares: [SharedDirectory] = []
    @State private var name = ""
    @State private var path = ""
    @State private var readOnly = false
    @State private var dropTargeted = false
    @State private var savedMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: "folder")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 42, height: 42)
                        .background(Color.accentColor.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Shared folders").font(.system(size: 17, weight: .semibold))
                        Text("Changes apply on the next run from Kiln.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                Divider()
                if vm.Running {
                    Label("This VM is running. Adding or removing a folder here saves a change for its next launch; it does not change the current mounts.", systemImage: "clock.arrow.circlepath")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if shares.isEmpty {
                    Label("No folders configured for launch", systemImage: "folder.badge.plus")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(Color.primary.opacity(0.035),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                ForEach(shares) { share in
                    HStack(spacing: 10) {
                        Image(systemName: "folder").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(share.name).fontWeight(.medium)
                            Text(share.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Spacer()
                        if share.readOnly { Text("Read only").font(.caption).foregroundStyle(.secondary) }
                        Button(role: .destructive) {
                            let updated = shares.filter { $0.id != share.id }
                            if store.saveShares(updated, for: vm) { shares = updated; savedMessage = "Saved for next launch" }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove shared folder \(share.name)")
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.035),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                Text("Add a folder").font(.subheadline.weight(.semibold))
                Label("Drop a folder here, or choose one below.", systemImage: "square.and.arrow.down")
                    .font(.callout).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 7) {
                    Text("Name in VM").font(.subheadline.weight(.medium))
                    TextField("Folder name", text: $name).modifier(SettingsGlassField())
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text("Folder on this Mac").font(.subheadline.weight(.medium))
                    HStack {
                        TextField("Choose a folder", text: $path).modifier(SettingsGlassField())
                        Button("Choose…") { chooseFolder() }
                    }
                }
                HStack {
                    Text("Read only").font(.subheadline.weight(.medium))
                    Spacer()
                    Toggle("Read only", isOn: $readOnly).labelsHidden().toggleStyle(.switch)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(Color.primary.opacity(0.035),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                HStack {
                    Spacer()
                    Text(savedMessage).font(.callout).foregroundStyle(.secondary)
                    Button(vm.Running ? "Save folder for next launch" : "Add shared folder") { addShare() }
                        .buttonStyle(LibraryPrimaryButtonStyle())
                        .controlSize(.large)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || path.isEmpty)
                }
                DisclosureGroup("Access folders inside the VM") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Use shared folders to move files; Tart's display clipboard shares text. Changes to files in a mounted folder appear while the VM runs.")
                        Text("macOS: /Volumes/My Shared Files. Linux: mount the virtiofs tag using the folder's name.")
                    }
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .textSelection(.enabled).padding(.top, 8)
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(LibraryGlassSurface())
        }
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(dropTargeted ? LibraryTheme.berry : .clear, lineWidth: 3).allowsHitTesting(false) }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = LibraryDrop.folder(urls) else {
                store.errorMessage = "Drop one folder to configure a shared directory."
                return false
            }
            path = url.path
            if name.isEmpty { name = url.lastPathComponent }
            savedMessage = "Review the folder, then save to share it."
            return true
        } isTargeted: { dropTargeted = $0 }
        .onAppear { shares = store.preferences.machines[vm.Name]?.shares ?? [] }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        path = url.path
        if name.isEmpty { name = url.lastPathComponent }
    }

    private func addShare() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let message = LibraryDrop.shareValidation(name: cleanName, path: path, existing: shares) {
            store.errorMessage = message
            return
        }
        let updated = shares + [SharedDirectory(name: cleanName, path: path, readOnly: readOnly)]
        guard store.saveShares(updated, for: vm) else { return }
        shares = updated
        savedMessage = "Saved for next launch"
        name = ""; path = ""; readOnly = false
    }
}
