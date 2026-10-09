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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top, spacing: 20) {
                    VMEmblem(running: vm.Running, cloned: store.relationship(for: vm) != nil, size: 64)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(store.preferences.machines[vm.Name]?.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? vm.Name)
                            .font(.system(size: 25, weight: .semibold, design: .rounded))
                            .lineLimit(2).minimumScaleFactor(0.85)
                            .textSelection(.enabled)
                        if store.preferences.machines[vm.Name]?.displayName?.isEmpty == false {
                            Text(vm.Name).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        if let purpose = store.preferences.machines[vm.Name]?.purpose, !purpose.isEmpty {
                            Text(purpose).font(.caption.weight(.medium)).foregroundStyle(Color.accentColor)
                        }
                        VMStateBadge(vm: vm)
                        if let relationship = store.relationship(for: vm) {
                            if store.machines.contains(where: { $0.isLocal && $0.Name == relationship.sourceName }) {
                                Button(relationship.label) {
                                    onNavigateToBase(relationship.sourceName)
                                }
                                .buttonStyle(.link)
                                .font(.subheadline)
                            } else {
                                Text(relationship.label).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }

                ViewThatFits(in: .horizontal) {
                    vmActions
                    vmActions.fixedSize(horizontal: false, vertical: true)
                }

                if vm.Running {
                    HStack {
                        Label(store.clipboardEnabledVMs.contains(vm.Name) ? "Clipboard sharing on"
                              : store.clipboardDisabledVMs.contains(vm.Name) ? "Clipboard sharing off"
                              : "Clipboard status unavailable", systemImage: "clipboard")
                        Spacer()
                        Button("Clipboard settings") { tab = .boot }.buttonStyle(.link)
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

                if store.clipboardDisabledVMs.contains(vm.Name) {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "clipboard").foregroundStyle(LibraryTheme.berry)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Clipboard sharing is off for this run").font(.callout.weight(.semibold))
                            Text("The launcher used --no-clipboard. Remove that option on the next launch, or use a saved guest login for this test VM.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Guest login…") { store.loginVM = vm }.buttonStyle(.link).font(.caption)
                        }
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LibraryTheme.berry.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                }

                if vm.isLocal {
                    detailNavigation
                    switch tab {
                    case .overview: overview.padding(22).modifier(LibraryGlassSurface())
                    case .general: SettingsView(vm: vm, section: .general)
                    case .compute: SettingsView(vm: vm, section: .compute)
                    case .storage: SettingsView(vm: vm, section: .storage)
                    case .network: SettingsView(vm: vm, section: .network)
                    case .boot: SettingsView(vm: vm, section: .boot)
                    case .sharing: SharingView(vm: vm)
                    }
                } else {
                    overview
                }
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(26)
            .frame(maxWidth: .infinity, alignment: .top)
        }
        .background(LibraryBackdrop())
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
            HStack(spacing: 4) {
                ForEach(DetailTab.allCases, id: \.self, content: tabButton)
            }.fixedSize(horizontal: true, vertical: false)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 6) {
                ForEach(DetailTab.allCases, id: \.self, content: tabButton)
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 13))
    }

    private func tabButton(_ item: DetailTab) -> some View {
        Button { tab = item } label: {
            Label(item.rawValue, systemImage: item.icon)
                .font(.system(size: 13, weight: tab == item ? .semibold : .medium))
                .padding(.horizontal, 9).padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .foregroundStyle(tab == item ? LibraryTheme.berry : Color.secondary)
                .background(tab == item ? Color(nsColor: .controlBackgroundColor) : .clear,
                            in: RoundedRectangle(cornerRadius: 9))
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(tab == item ? LibraryTheme.berry.opacity(0.25) : .clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == item ? .isSelected : [])
    }

    private var vmActions: some View {
        HStack(spacing: 10) {
            Button {
                if vm.Running { store.connect(vm) } else { store.start(vm) }
            } label: {
                Label(vm.Running ? "Open desktop" : vm.State.lowercased() == "suspended" ? "Resume VM" : "Start VM",
                      systemImage: vm.Running ? "macwindow" : "play.fill")
            }
            .buttonStyle(LibraryPrimaryButtonStyle())
            .disabled(store.signingIn.contains(vm.Name) || (!vm.Running && store.isBusy))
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
                    Button("Publish to registry…", action: onPublish).disabled(store.isBusy)
                    Button("Rename VM…", action: onRename).disabled(store.isBusy)
                }
                Button("Guest login…") { store.loginVM = vm }
                Divider()
                Button("Show in Finder") {
                    NSWorkspace.shared.selectFile(CloneInference.vmRoot.appendingPathComponent(vm.Name).path,
                                                  inFileViewerRootedAtPath: "")
                }
                Button("Get IP address") { store.run(["ip", vm.Name], refreshAfter: false) }.disabled(store.isBusy)
                Divider()
                Button("Delete VM…", role: .destructive, action: onDelete).disabled(vm.Running || store.isBusy)
            } label: { Label("More", systemImage: "ellipsis") }
            .fixedSize()
            Spacer(minLength: 0)
        }
        .controlSize(.large)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 19) {
            Text("Configuration").font(.system(size: 17, weight: .semibold))
            HStack(alignment: .top, spacing: 26) {
                metric("Processors", value: store.details.map { "\($0.CPU) cores" } ?? "Loading…")
                metric("Memory", value: store.details.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0.Memory) * 1_048_576, countStyle: .memory)
                } ?? "Loading…")
                metric("Guest disk", value: vm.Disk.map { "\($0) GB" } ?? "Not reported")
            }
            if vm.Disk == nil {
                Text("Tart does not report guest capacity for this VM right now. Storage on this Mac is measured separately.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let details = store.details, vm.isLocal {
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
            if vm.isLocal, let shares = store.preferences.machines[vm.Name]?.shares, !shares.isEmpty {
                Divider()
                Text("Shared folders").font(.title3.weight(.semibold))
                ForEach(shares) { share in
                    Label("\(share.name) — \(share.path)", systemImage: "folder")
                        .font(.subheadline)
                        .lineLimit(1)
                }
            }
            if vm.isLocal, let note = store.preferences.machines[vm.Name]?.note, !note.isEmpty {
                Divider()
                Text("Notes").font(.title3.weight(.semibold))
                Text(note).font(.subheadline).textSelection(.enabled)
            }
            if vm.isLocal {
                Divider()
                let children = store.machines.filter { $0.isLocal && store.relationship(for: $0)?.sourceName == vm.Name }
                if !children.isEmpty {
                    Text("Clones from this base").font(.title3.weight(.semibold))
                    ForEach(children) { child in
                        Button(child.Name) { onNavigateToBase(child.Name) }.buttonStyle(.link)
                    }
                }
                if store.relationship(for: vm) != nil || store.diskLayouts[vm.Name] == .stacked || showCloneOriginEditor {
                    Text("Cloned from").font(.title3.weight(.semibold))
                    DisclosureGroup("Edit clone origin") {
                        VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        TextField("Local VM or remote image", text: $cloneSource)
                            .textFieldStyle(.roundedBorder)
                        Menu("Choose local VM") {
                            ForEach(store.machines.filter { $0.isLocal && $0.Name != vm.Name }) { candidate in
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
                    Text("Base VM").font(.title3.weight(.semibold))
                    Button("Record a clone origin…") { showCloneOriginEditor = true }.buttonStyle(.link)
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
                    if let source = store.preferences.machines.first(where: { $0.value.publishedImageDigest == image.digest && image.digest != nil })?.key {
                        detailRow("Published from", source)
                    }
                    let clones = store.preferences.machines.filter { $0.value.cloneImageReference == image.pinnedReference && image.pinnedReference != nil }.keys.sorted()
                    if !clones.isEmpty { detailRow("Local clones", clones.joined(separator: ", ")) }
                }
                Text("Tags and digests can name the same OCI image. A stacked clone keeps the image as its immutable base and writes to a private overlay.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 920, alignment: .leading)
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .top)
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

    var tabTitle: String {
        switch self {
        case .compute: return "Compute"
        case .boot: return "Boot"
        default: return rawValue
        }
    }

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
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .textBackgroundColor).opacity(colorScheme == .dark ? 0.46 : 0.74),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09), lineWidth: 1)
            }
    }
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
    @State private var refitTouched = false
    @State private var runOptions = VMRunOptions()
    @State private var replaceDiskPath = ""
    @State private var confirmReplaceDisk = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 13) {
                    Image(systemName: section.icon)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 42, height: 42)
                        .background(Color.accentColor.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(section.rawValue).font(.system(size: 17, weight: .semibold))
                        Text(section.summary).font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                Divider()
                switch section {
                case .general: generalSection
                case .compute: computeSection
                case .storage: storageSection
                case .network: networkSection
                case .boot: bootSection
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(LibraryGlassSurface())
        }
        .onAppear(perform: fill)
        .onChange(of: store.details?.CPU) { _ in fillCompute() }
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
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 13, weight: .medium))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func saveAction(_ title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button(title, action: action)
                .buttonStyle(LibraryPrimaryButtonStyle())
                .controlSize(.large)
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField("Display name") {
                TextField("Name shown in Tart Library", text: $displayName)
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
                store.saveMetadata(displayName: displayName, note: note, purpose: purpose, for: vm)
            }
        }
    }

    private var computeSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            if vm.Running {
                Label("Stop this VM to change its hardware.", systemImage: "info.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 14) {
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
                .onChange(of: refit) { _ in refitTouched = true }
            if store.details != nil, let message = hardwareInput.validationMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.system(size: 13)).foregroundStyle(LibraryTheme.berry)
            }
            saveAction("Save hardware") { saveCompute() }
                .disabled(vm.Running || store.isBusy || store.details == nil || hardwareInput.validationMessage != nil)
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
            Text(networkExplanation).font(.callout).foregroundStyle(.secondary)
            if runOptions.network == .bridged {
                labeledField("Mac network interface") {
                    TextField("en0 or Wi-Fi", text: $runOptions.bridgedInterface)
                        .modifier(SettingsGlassField())
                }
            }
            if runOptions.network == .softnet {
                labeledField("Expose ports") {
                    TextField("2222:22,8080:80", text: $runOptions.exposedPorts)
                        .modifier(SettingsGlassField())
                }
                HStack(alignment: .top, spacing: 14) {
                    labeledField("Allow CIDRs") {
                        TextField("192.168.0.0/24", text: $runOptions.softnetAllow)
                            .modifier(SettingsGlassField())
                    }
                    labeledField("Block CIDRs") {
                        TextField("10.0.0.0/8", text: $runOptions.softnetBlock)
                            .modifier(SettingsGlassField())
                    }
                }
                Text("Exposed ports are reachable from your network. Softnet allow and block rules still apply.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            saveAction("Save network") { store.saveRunOptions(runOptions, for: vm) }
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
                        store.saveRunOptions(runOptions, for: vm)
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
            settingToggle("Enable audio", isOn: Binding(get: { !runOptions.noAudio }, set: { runOptions.noAudio = !$0 }))
            settingToggle("Use Screen Sharing (VNC)", isOn: $runOptions.vnc)
            settingToggle("Nested virtualization", isOn: $runOptions.nested)
            if store.details?.OS.lowercased() == "linux" {
                labeledField("Rosetta mount tag") {
                    TextField("Optional", text: $runOptions.rosettaTag)
                        .modifier(SettingsGlassField())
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
            saveAction("Save boot options") { store.saveRunOptions(runOptions, for: vm) }
        }
    }

    private var launchTiming: some View {
        Label(vm.Running ? "Saved changes apply the next time this VM starts." : "Used when you start this VM from Tart Library.",
              systemImage: vm.Running ? "clock.arrow.circlepath" : "info.circle")
            .font(.callout).foregroundStyle(.secondary)
    }

    private var networkExplanation: String {
        switch runOptions.network {
        case .shared: return "Share your Mac's connection. A good default for most VMs."
        case .hostOnly: return "Connect to your Mac and other host-only guests without Internet access."
        case .bridged: return "Appear as a separate computer on your network using a Mac network interface."
        case .softnet: return "Use Softnet for port forwarding and network rules. Requires Softnet on your Mac."
        }
    }

    private func fill() {
        let prefs = store.preferences.machines[vm.Name] ?? VMPreferences()
        displayName = prefs.displayName ?? ""
        note = prefs.note ?? ""
        purpose = prefs.purpose ?? ""
        runOptions = prefs.runOptions ?? VMRunOptions()
        refit = prefs.displayRefit ?? false
        refitTouched = false
        fillCompute()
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
        if refitTouched { args.append(refit ? "--display-refit" : "--no-display-refit") }
        store.run(args) { success in if success && refitTouched { store.saveDisplayRefit(refit, for: vm) } }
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
        store.saveRunOptions(runOptions, for: vm)
    }
}

struct SharingView: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM
    @State private var shares: [SharedDirectory] = []
    @State private var name = ""
    @State private var path = ""
    @State private var readOnly = false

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
                        Text("Changes apply on the next run from Tart Library.")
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
                            shares.removeAll { $0.id == share.id }
                            store.saveShares(shares, for: vm)
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove shared folder \(share.name)")
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.035),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                Text("Add a folder").font(.subheadline.weight(.semibold))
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
        guard !cleanName.isEmpty, !cleanName.contains(":"), !path.isEmpty,
              FileManager.default.fileExists(atPath: path) else {
            store.errorMessage = TartInputError.invalidShare.localizedDescription
            return
        }
        shares.append(SharedDirectory(name: cleanName, path: path, readOnly: readOnly))
        store.saveShares(shares, for: vm)
        name = ""; path = ""; readOnly = false
    }
}
