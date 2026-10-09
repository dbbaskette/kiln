import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct TartLibraryApp: App {
    @NSApplicationDelegateAdaptor(RegistryAppDelegate.self) private var appDelegate
    @StateObject private var store = LibraryStore()
    @FocusedValue(\.libraryActions) private var libraryActions

    var body: some Scene {
        WindowGroup("Tart Library") {
            LibraryView()
                .environmentObject(store)
                .tint(LibraryTheme.berry)
                .accentColor(LibraryTheme.berry)
                .frame(minWidth: 960, minHeight: 640)
                .onAppear { store.startMonitoring() }
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Virtual Machine…") { libraryActions?.create() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(libraryActions == nil || store.isBusy)
                Button("Import Virtual Machine…") { libraryActions?.importVM() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(libraryActions == nil || store.isBusy)
                Divider()
                Button("Refresh library") { store.refresh() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(after: .textEditing) {
                Button("Search Library") { libraryActions?.search() }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(libraryActions == nil)
            }
        }
    }
}

private struct LibraryActions {
    let create: () -> Void
    let importVM: () -> Void
    let search: () -> Void
}

private struct LibraryActionsKey: FocusedValueKey {
    typealias Value = LibraryActions
}

private extension FocusedValues {
    var libraryActions: LibraryActions? {
        get { self[LibraryActionsKey.self] }
        set { self[LibraryActionsKey.self] = newValue }
    }
}

final class RegistryAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        if PreferenceFile.load().keepRegistryRunning != true && NativeRegistry.inspect().state == .running {
            _ = NativeRegistry.stop()
        }
    }
}

private enum LibraryFilter: String, CaseIterable {
    case all = "Local VMs"
    case running = "Running"
    case clones = "Clones"
    case images = "Images"

    var icon: String {
        switch self {
        case .all: return "square.stack.3d.up"
        case .running: return "play.circle"
        case .clones: return "square.on.square"
        case .images: return "shippingbox"
        }
    }
}

enum DetailTab: String, CaseIterable {
    case overview = "Overview"
    case general = "General"
    case compute = "Hardware"
    case storage = "Storage"
    case network = "Network"
    case boot = "Devices"
    case sharing = "Sharing"

    var icon: String {
        switch self {
        case .overview: return "rectangle.grid.1x2"
        case .general: return "info.circle"
        case .compute: return "cpu"
        case .storage: return "internaldrive"
        case .network: return "network"
        case .boot: return "power"
        case .sharing: return "folder"
        }
    }
}

struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @State private var filter: LibraryFilter = .all
    @State private var search = ""
    @State private var tab: DetailTab = .overview
    @State private var showCreate = false
    @State private var showClone = false
    @State private var showRename = false
    @State private var showDelete = false
    @State private var deleteVM: VM?
    @State private var renameVM: VM?
    @State private var showAdvanced = false
    @State private var showActivity = false
    @State private var showImageTools = false
    @State private var selectedImageID: String?
    @State private var cloneImage: LibraryImage?
    @State private var publishVM: VM?
    @State private var renameName = ""
    @State private var collapsedFamilies: Set<String> = []
    @State private var importURL: URL?
    @State private var showImport = false
    @State private var importTargeted = false
    @FocusState private var searchFocused: Bool

    private var filteredMachines: [VM] {
        let matches = store.machines.filter { vm in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = vm.isLocal
            case .running: matchesFilter = vm.isLocal && vm.Running
            case .clones: matchesFilter = store.relationship(for: vm) != nil
            case .images: matchesFilter = false
            }
            let metadata = store.preferences.machines[vm.Name]
            return matchesFilter && (search.isEmpty || vm.Name.localizedCaseInsensitiveContains(search)
                || metadata?.displayName?.localizedCaseInsensitiveContains(search) == true
                || metadata?.purpose?.localizedCaseInsensitiveContains(search) == true)
        }
        return matches.sorted { left, right in
            let leftBase = store.relationship(for: left)?.sourceName ?? left.Name
            let rightBase = store.relationship(for: right)?.sourceName ?? right.Name
            if leftBase != rightBase { return leftBase.localizedStandardCompare(rightBase) == .orderedAscending }
            if left.Name == leftBase { return true }
            if right.Name == rightBase { return false }
            return left.Name.localizedStandardCompare(right.Name) == .orderedAscending
        }
    }

    private var familyRows: [VMFamilyRow] {
        let parents = Dictionary(uniqueKeysWithValues: filteredMachines.compactMap { vm in
            store.relationship(for: vm).map { (vm.Name, $0.sourceName) }
        })
        return VMFamilies.rows(filteredMachines, parents: parents, collapsed: search.isEmpty ? collapsedFamilies : [])
    }

    private func toggleFamily(_ vm: VM) {
        if collapsedFamilies.contains(vm.Name) { collapsedFamilies.remove(vm.Name) }
        else { collapsedFamilies.insert(vm.Name) }
        if !familyRows.contains(where: { $0.id == store.selectedID }) { store.selectedID = vm.id }
    }

    private var filteredImages: [LibraryImage] {
        store.libraryImages.filter {
            search.isEmpty || $0.preferredReference.localizedCaseInsensitiveContains(search)
                || $0.cachedReferences.contains(where: { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    private var selectedImage: LibraryImage? {
        store.libraryImages.first { $0.id == selectedImageID }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    PastryMascot(size: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tart Library").font(.system(size: 19, weight: .semibold, design: .rounded))
                        Text("Virtual machines & images").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)

                VStack(spacing: 3) {
                    ForEach(LibraryFilter.allCases, id: \.self) { item in
                        Button {
                            filter = item
                            search = ""
                            if item != .images {
                                let candidates = store.machines.filter { vm in
                                    switch item {
                                    case .all: return vm.isLocal
                                    case .running: return vm.isLocal && vm.Running
                                    case .clones: return vm.isLocal && store.relationship(for: vm) != nil
                                    case .images: return false
                                    }
                                }
                                if !candidates.contains(where: { $0.id == store.selectedID }) {
                                    store.selectedID = candidates.first?.id
                                }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: item.icon).frame(width: 19)
                                Text(item.rawValue).lineLimit(1)
                                Spacer()
                                Text("\(count(for: item))")
                                    .font(.caption.weight(.semibold)).monospacedDigit()
                                    .padding(.horizontal, 7).padding(.vertical, 3)
                                    .background(filter == item ? LibraryTheme.berry.opacity(0.12) : Color.primary.opacity(0.045), in: Capsule())
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .background(filter == item ? LibraryTheme.berry.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: filter == item ? .semibold : .regular))
                        .accessibilityAddTraits(filter == item ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 14)
                Divider()
                HStack {
                    Text(filter.rawValue).font(.subheadline.weight(.semibold))
                    Spacer()
                    if filter == .images {
                        Button("Image tools…") { showImageTools = true }
                            .font(.caption)
                    }
                    if filter == .images ? store.refreshingRegistry : store.refreshing {
                        ProgressView().controlSize(.mini)
                    }
                }
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(filter == .images ? "Search images" : "Search VMs", text: $search)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .accessibilityLabel(filter == .images ? "Search images" : "Search virtual machines")
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear search")
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 14).padding(.bottom, 12)
                Divider()
                if filter == .images {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(store.registryRuntime.state == .running ? .green : .secondary)
                            .frame(width: 7, height: 7)
                        Text(registryStatusLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if store.registryRuntimeBusy { ProgressView().controlSize(.mini) }
                        Button(store.registryRuntime.state == .running ? "Stop" : "Start") {
                            if store.registryRuntime.state == .running { store.stopRegistry() }
                            else { store.startRegistry() }
                        }
                        .disabled(store.registryRuntimeBusy || store.registryRuntime.state == .unavailable)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    Toggle("Keep registry available after quitting", isOn: Binding(
                        get: { store.preferences.keepRegistryRunning == true },
                        set: { store.setKeepRegistryRunning($0) }
                    ))
                    .font(.caption)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    .disabled(store.registryRuntimeBusy || store.registryRuntime.state == .unavailable)
                    if filteredImages.isEmpty {
                        // Cached images arrive with Tart's listing, after the VM list.
                        let loading = store.refreshing && store.libraryImages.isEmpty
                        emptyState(
                            loading ? "Loading images…" : "No images yet",
                            message: loading ? "Reading Tart's image cache."
                                : store.registryError == nil
                                ? "Publish a local VM or pull an OCI image to add it here."
                                : "Cached images still appear here. \(store.registryError ?? "")",
                            icon: "shippingbox"
                        )
                        Button("Show local VMs") { filter = .all; search = "" }
                            .padding(.bottom, 24)
                        Spacer(minLength: 0)
                    } else {
                        List(selection: $selectedImageID) {
                            ForEach(filteredImages) { image in
                                LibraryImageRow(image: image)
                                    .tag(image.id)
                                    .contextMenu {
                                        Button("Clone to local VM…") { cloneImage = image }
                                    }
                            }
                        }
                        .listStyle(.sidebar)
                    }
                } else if !store.hasLoadedInventory {
                    // The first read takes milliseconds; don't call the library empty before it lands.
                    Spacer(minLength: 0)
                } else if filteredMachines.isEmpty {
                    emptyState(
                        search.isEmpty && filter == .running ? "No VMs running"
                            : search.isEmpty && filter == .clones ? "No clones yet"
                            : store.machines.isEmpty ? "No virtual machines yet" : "No matching VMs",
                        message: search.isEmpty && filter == .running ? "Start a VM from Local VMs."
                            : search.isEmpty && filter == .clones ? "Clone a local VM or image to make a test copy."
                            : store.machines.isEmpty ? "Create a VM or clone a Tart image to get started."
                            : "Try a different search or library filter."
                    )
                    if search.isEmpty {
                        Button(filter == .running ? "Browse local VMs" : "New VM…") {
                            if filter == .running { filter = .all } else { showCreate = true }
                        }.padding(.bottom, 24)
                    } else {
                        Button("Clear search") { search = "" }.padding(.bottom, 24)
                    }
                    Spacer(minLength: 0)
                } else {
                    List(selection: $store.selectedID) {
                        ForEach(familyRows) { row in
                            HStack(spacing: 5) {
                                if row.hasChildren {
                                    Button { toggleFamily(row.vm) } label: {
                                        Image(systemName: search.isEmpty && collapsedFamilies.contains(row.vm.Name) ? "chevron.right" : "chevron.down")
                                            .font(.system(size: 10, weight: .semibold)).frame(width: 14, height: 28)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Toggle clones of \(row.vm.Name)")
                                    .disabled(!search.isEmpty)
                                }
                                VMRow(vm: row.vm, relationship: store.relationship(for: row.vm),
                                      preferences: store.preferences.machines[row.vm.Name],
                                      operatingSystem: store.operatingSystems[row.vm.Name], isBase: row.hasChildren)
                            }
                            .padding(.leading, CGFloat(min(row.depth, 4)) * 16)
                            .tag(row.id)
                            .contextMenu { machineMenu(for: row.vm) }
                            .help(row.vm.Name)
                        }
                    }
                    .listStyle(.sidebar)
                    .onChange(of: store.selectedID) { _ in
                        tab = .overview
                        store.loadDetails()
                    }
                }
                Divider()
                HStack {
                    Button { showAdvanced = true } label: { Label("Tart commands", systemImage: "terminal") }
                        .buttonStyle(.plain)
                    Spacer()
                    Text("v\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "local"))")
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Tart CLI \(store.tartVersion)")
                }
                .font(.caption).padding(16)
            }
            .overlay {
                if importTargeted {
                    RoundedRectangle(cornerRadius: 18).stroke(LibraryTheme.berry, lineWidth: 3)
                        .padding(5).allowsHitTesting(false)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard !store.isBusy, let url = LibraryDrop.importFile(urls) else {
                    store.errorMessage = "Drop one .tvm file to import a virtual machine."
                    return false
                }
                importURL = url; showImport = true
                return true
            } isTargeted: { importTargeted = $0 }
            .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 440)
            .background(LibraryBackdrop())
        } detail: {
            if filter == .images, let image = selectedImage {
                LibraryImageDetailView(image: image) { cloneImage = image }
            } else if filter == .images {
                emptyState("Select an image", message: "Choose a cached or published image to see its references.", icon: "shippingbox")
            } else if let vm = store.selectedVM, filteredMachines.contains(where: { $0.id == vm.id }) {
                VMDetailView(vm: vm, tab: $tab, onClone: {
                    showClone = true
                }, onPublish: {
                    publishVM = vm
                }, onRename: {
                    renameVM = vm
                    renameName = vm.Name
                    showRename = true
                }, onDelete: { deleteVM = vm; showDelete = true }, onNavigateToBase: { name in
                    filter = .all
                    search = ""
                    store.selectedID = "local:\(name)"
                })
                .id(vm.id)
            } else if store.hasLoadedInventory {
                emptyState("Select a virtual machine", message: "Choose a VM from the library to see its settings and controls.")
            } else {
                Color.clear
            }
        }
        .navigationSplitViewStyle(.balanced)
        .focusedSceneValue(\.libraryActions, LibraryActions(
            create: { showCreate = true }, importVM: importVM, search: { searchFocused = true }
        ))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let operation = store.operation {
                LibraryOperationStrip(operation: operation) { showActivity = true }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showActivity = true } label: {
                    Label("Activity", systemImage: store.operation?.finishedAt == nil && store.operation != nil
                          ? "arrow.triangle.2.circlepath.circle.fill" : "clock.arrow.circlepath")
                }.help("Activity and operation progress")

                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh library")
                Button { importVM() } label: { Label("Import", systemImage: "square.and.arrow.down") }
                    .help("Import a .tvm file")
                    .disabled(store.isBusy)
                Button { showCreate = true } label: { Label("New VM", systemImage: "plus") }
                    .labelStyle(.titleAndIcon)
                    .disabled(store.isBusy)
            }
        }
        .onChange(of: filter) { _ in selectVisibleItem() }
        .onChange(of: search) { _ in selectVisibleItem() }
        .onChange(of: store.machines) { _ in selectVisibleItem() }
        .onChange(of: store.libraryImages) { _ in
            if filter == .images { selectVisibleItem() }
        }
        .sheet(item: $store.connectionVM) { vm in ConnectionSheet(vm: vm) }
        .sheet(item: $store.loginVM) { vm in GuestLoginSheet(vm: vm).environmentObject(store) }
        .sheet(isPresented: $showImport) {
            if let importURL { ImportVMSheet(url: importURL).environmentObject(store) }
        }
        .sheet(isPresented: $showCreate) { CreateVMSheet().environmentObject(store) }
        .sheet(isPresented: $showClone) {
            if let vm = store.selectedVM {
                CloneVMSheet(
                    sourceVM: vm,
                    preferStacked: vm.isLocal && store.details?.OS.lowercased() == "darwin"
                        && store.diskLayouts[vm.Name] == .standalone
                ).environmentObject(store)
            }
        }
        .sheet(item: $cloneImage) { image in
            CloneVMSheet(image: image).environmentObject(store)
        }
        .sheet(item: $publishVM) { vm in
            PublishImageSheet(vm: vm) { reference in
                filter = .images
                search = ""
                selectedImageID = store.libraryImages.first(where: { $0.preferredReference == reference })?.id
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showAdvanced) { AdvancedSheet().environmentObject(store) }
        .sheet(isPresented: $showActivity) { OperationPanel().environmentObject(store) }
        .sheet(isPresented: $showImageTools) { ImageToolsSheet().environmentObject(store) }
        .alert("Rename VM", isPresented: $showRename, presenting: renameVM) { vm in
            TextField("VM name", text: $renameName)
            Button("Rename") { store.rename(vm, to: renameName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete VM?", isPresented: $showDelete, presenting: deleteVM) { vm in
            Button("Delete VM", role: .destructive) { store.delete(vm) }
            Button("Cancel", role: .cancel) {}
        } message: { vm in
            Text("Delete \(vm.Name) and its disk files? This cannot be undone. Other VMs are kept. Stacked clones may still need the immutable OCI image.")
        }
        .alert("Unable to complete action", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private var registryStatusLabel: String {
        switch store.registryRuntime.state {
        case .running: return store.registryError == nil ? "Running · localhost:5001" : "Container running"
        case .stopped: return "Stopped"
        case .absent: return "Ready to create"
        case .unavailable: return "Apple container unavailable"
        }
    }

    private func count(for filter: LibraryFilter) -> Int {
        switch filter {
        case .all: return store.machines.filter(\.isLocal).count
        case .running: return store.machines.filter { $0.isLocal && $0.Running }.count
        case .clones: return store.machines.filter { store.relationship(for: $0) != nil }.count
        case .images: return store.libraryImages.count
        }
    }

    private func selectVisibleItem() {
        if filter == .images {
            if !filteredImages.contains(where: { $0.id == selectedImageID }) {
                selectedImageID = filteredImages.first?.id
            }
        } else if !familyRows.contains(where: { $0.id == store.selectedID }) {
            store.selectedID = familyRows.first?.id
        }
    }

    private func emptyState(_ title: String, message: String, icon: String = "desktopcomputer") -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 38)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }

    @ViewBuilder
    private func machineMenu(for vm: VM) -> some View {
        if vm.isLocal {
            if vm.Running {
                Button("Connect") { store.connect(vm) }
                Button("Connection options…") { store.connectionVM = vm }
            } else {
                Button("Start VM") { store.start(vm) }.disabled(store.isBusy)
            }
            Button("Clone…") { store.selectedID = vm.id; showClone = true }.disabled(store.isBusy || vm.Running)
            Button("Guest login…") { store.selectedID = vm.id; store.loginVM = vm }
            Button("Publish to registry…") { store.selectedID = vm.id; publishVM = vm }.disabled(store.isBusy || vm.Running)
            Button("Rename…") { renameVM = vm; renameName = vm.Name; showRename = true }.disabled(store.isBusy || vm.Running)
            Button("Export…") { exportVM(vm) }.disabled(store.isBusy || vm.Running)
            Button("Show in Finder") { NSWorkspace.shared.selectFile(CloneInference.vmRoot.appendingPathComponent(vm.Name).path, inFileViewerRootedAtPath: "") }
            Divider()
            Button("Delete…", role: .destructive) { deleteVM = vm; showDelete = true }.disabled(store.isBusy || vm.Running)
        } else {
            Button("Clone to local VM…") { store.selectedID = vm.id; showClone = true }
        }
    }

    private func importVM() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "tvm")!]
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importURL = url
        showImport = true
    }

    private func exportVM(_ vm: VM) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(vm.Name).tvm"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.run(["export", vm.Name, url.path], refreshAfter: false)
    }
}

private struct VMRow: View {
    let vm: VM
    let relationship: CloneRelationship?
    let preferences: VMPreferences?
    let operatingSystem: String?
    let isBase: Bool

    var body: some View {
        HStack(spacing: 12) {
            if relationship != nil {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .frame(width: 10)
                    .accessibilityHidden(true)
            }
            VMEmblem(running: vm.Running, cloned: relationship != nil, size: 36, operatingSystem: operatingSystem)
            VStack(alignment: .leading, spacing: 3) {
                Text(VMIdentity.displayName(vm.Name, preference: preferences?.displayName))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                Text(relationship.map { "\($0.isInferred ? "Likely clone" : "Clone") · \($0.sourceName)" } ?? (preferences?.purpose.flatMap { $0.isEmpty ? nil : $0 } ?? "Local VM"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if isBase { Text("Base").foregroundStyle(LibraryTheme.violet) }
                    if vm.Running { Label("Running", systemImage: "circle.fill").foregroundStyle(LibraryTheme.mint) }
                }.font(.system(size: 10, weight: .medium))
                if VMIdentity.displayName(vm.Name, preference: preferences?.displayName) != vm.Name {
                    Text(vm.Name).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)

        }
        .padding(.vertical, 9)

    }
}

private struct LibraryImageRow: View {
    let image: LibraryImage

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "shippingbox.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(image.name).lineLimit(1).fontWeight(.medium)
                Text(image.subtitle)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
    }
}
