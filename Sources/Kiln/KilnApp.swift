import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
enum KilnMain {
    @MainActor static func main() {
        guard CommandLine.arguments.dropFirst().first == "--protect-builder" else {
            KilnApp.main()
            return
        }
        do {
            guard CommandLine.arguments.count == 3 else { throw PCError("Expected a builder name.") }
            let name = CommandLine.arguments[2]
            let inventory = VMInventory.loadLocal()
            let root = CloneInference.vmRoot
            guard let vm = inventory.machines.first(where: { $0.Name == name }),
                  let details = inventory.details[name], details.OS == "linux",
                  let identity = ToolCatalog.vm(root.appendingPathComponent(name)) else {
                throw PCError("Choose a local Linux builder.")
            }
            let vault = GoldenVault(root: root, pcStorage: .standard)
            _ = try vault.promote(vm, identity: identity, details: details, parent: nil,
                                  note: GoldenImage.builderNote)
        } catch {
            fputs("Builder protection failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}

struct KilnApp: App {
    @NSApplicationDelegateAdaptor(RegistryAppDelegate.self) private var appDelegate
    @StateObject private var store = LibraryStore()
    @StateObject private var monitor = ActivityMonitor()
    @StateObject private var dashboard = RemoteDashboard()
    @FocusedValue(\.libraryActions) private var libraryActions

    init() {
        AISettingsKeys.migrate(in: .standard)
    }

    var body: some Scene {
        WindowGroup("Kiln", id:"library") {
            LibraryView(activity: monitor.desk)
                .environmentObject(store)
                .tint(LibraryTheme.berry)
                .accentColor(LibraryTheme.berry)
                .frame(minWidth: 960, minHeight: 640)
                .onAppear { store.startMonitoring() }
                .task { await monitor.poll() }
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandMenu("Navigate") {
                ForEach(StudioDestination.allCases) { destination in
                    Button {
                        libraryActions?.navigate(destination)
                    } label: {
                        Label(destination.rawValue, systemImage: destination.icon)
                    }
                    .keyboardShortcut(destination.key, modifiers: [.command, .control])
                    .disabled(libraryActions == nil)
                }
                Divider()
                Button("Search all of Kiln…") {
                    libraryActions?.palette()
                }.keyboardShortcut("k",modifiers:[.command]).disabled(libraryActions == nil)
                Button("Kiln Guide…") { libraryActions?.guide() }
                    .disabled(libraryActions == nil)
            }
            CommandGroup(replacing: .help) {
                Button("Kiln Guide…") { libraryActions?.guide() }
                    .keyboardShortcut("?", modifiers: .command)
                    .disabled(libraryActions == nil)
                Link("Getting started online", destination: GuideTopic.manual)
            }
            CommandGroup(replacing: .newItem) {
                Button(libraryActions?.createTitle ?? "New Virtual Machine…") { libraryActions?.create() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(libraryActions?.canCreate != true || store.isBusy)
                Button("Import Virtual Machine…") { libraryActions?.importVM() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(libraryActions == nil || store.isBusy)
                Divider()
                Button("Refresh") { libraryActions?.refresh() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(after: .textEditing) {
                Button("Search Library") { libraryActions?.search() }
                    .keyboardShortcut("f", modifiers: .command)
                    .disabled(libraryActions == nil)
            }
        }
        Settings {
            KilnSettings(dashboard: dashboard).tint(LibraryTheme.berry)
        }
        MenuBarExtra("Kiln", systemImage: "flame.fill") {
            StudioMenu(desk:monitor.desk,store:store)
        }
    }
}

private struct LibraryActions {
    let canCreate: Bool
    let createTitle: String
    let refresh: () -> Void
    let create: () -> Void
    let importVM: () -> Void
    let search: () -> Void
    let navigate: (StudioDestination) -> Void
    let guide: () -> Void
    let palette: () -> Void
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
        if PreferenceFile.load().keepRegistryRunning != true {
            try? ContainerRuntime.stop(ContainerSpec.registryID)
        }
    }
}

private enum LibraryFilter: String, CaseIterable {
    case all = "Local VMs"
    case favorites = "Favorites"
    case running = "Running"
    case clones = "Clones"
    case storage = "Storage"
    case images = "Image Library"
    case containers = "Containers"
    case ci = "Kiln"

    var icon: String {
        switch self {
        case .all: return "square.stack.3d.up"
        case .favorites: return "star"
        case .running: return "play.circle"
        case .clones: return "square.on.square"
        case .storage: return "internaldrive"
        case .images: return "shippingbox"
        case .containers: return "cube.transparent"
        case .ci: return "point.3.connected.trianglepath.dotted"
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

enum WorkspaceRoute {
    static func restore(_ route: String, project: String) -> String {
        if route == "repository" { return project.isEmpty ? "Dashboard" : "repository" }
        // Restore destinations only, never actions, guest IDs or a pending launch.
        guard StudioTool.find(route) != nil, route != "discover" else { return "live" }
        return route
    }
}

struct LibraryView: View {
    @EnvironmentObject private var store: LibraryStore
    @StateObject private var ci: CIDesk
    @StateObject private var containers: ContainerDesk
    private let previewContainers: Bool
    private let sampleLog: String
    private let activity: CIDesk?
    @State private var showGallery: Bool
    private let resources: LibraryResources
    init(showGallery: Bool = true, showGolden: Bool = false, showStorage: Bool = false, resources: LibraryResources = .app, previewContainers: ContainerDesk? = nil, sampleLog: String = "", previewCI: CIDesk? = nil, activity: CIDesk? = nil) {
        self.activity = activity
        _ci = StateObject(wrappedValue: previewCI ?? CIDesk())
        self.sampleLog = sampleLog
        self.resources = resources
        self.previewContainers = previewContainers != nil
        _containers = StateObject(wrappedValue: previewContainers ?? ContainerDesk())
        _filter = State(initialValue: showStorage ? .storage : showGolden ? .images : previewCI != nil ? .ci : previewContainers == nil ? .all : .containers)
        _showGallery = State(initialValue: showGallery)
    }
    @AppStorage("kiln.workspace.route") private var lastRoute = "live"
    @AppStorage("kiln.workspace.project") private var lastProject = ""
    @State private var restored = false
    private struct Location: Equatable {
        let route, project, query, filter: String
        let run: String?
    }
    @State private var trail: [Location] = []
    @State private var previous: Location?
    @State private var returning: Location?
    private var location: Location {
        Location(route: workspaceRoute, project: ci.overviewScope, query: search, filter: ci.filter, run: ci.selectedRun)
    }
    private func remember(_ point: Location) {
        guard restored else { return }
        if let destination = returning {
            returning = nil
            search = destination.query
            previous = destination
        } else {
            if let old = previous, old.route != point.route ||
                (point.route == "repository" && old.project != point.project) {
                trail = Array(trail.suffix(29)) + [old]
            }
            previous = point
        }
    }
    private func back() {
        if ci.investigation != nil { ci.investigation = nil; return }
        if ci.focusedRun != nil { ci.focusedRun = nil; return }
        guard ci.unsaved == nil, let target = trail.popLast() else { return }
        returning = target
        ci.overviewScope = target.project
        if target.route == "repository" {
            openPage(ci.studioProject?.id ?? "Dashboard")
        } else {
            openPage(target.route)
        }
        ci.filter = target.filter
        ci.selectedRun = target.run
        search = target.query
    }
    @State private var sidebarVisible = true
    private var workspaceRoute: String {
        switch filter {
        case .ci: return ci.project != nil ? "repository" : ci.guideTopic
        case .containers: return containers.page.route
        case .all: return "vms"
        case .images: return "images"
        default: return filter.rawValue.lowercased()
        }
    }
    private func restoreWorkspace() {
        guard activity != nil, !restored else { return }
        restored = true
        ci.overviewScope = lastProject
        let destination = WorkspaceRoute.restore(lastRoute, project: lastProject)
        if destination == "repository" {
            ci.select(lastProject)
            filter = .ci
        } else {
            openPage(destination)
        }
    }
    @State private var cloudRefresh = 0
    @State private var cloudCreate = 0
    @State private var createClusterOnOpen = false
    @State private var selectedCluster = ""
    @State private var pendingDeployment: ContainerImage?
    private var cloudPage: Bool { filter == .ci && (ci.area == .kubernetes || ci.selection == "infrastructure") }
    @State private var filter: LibraryFilter = .all
    @State private var search = ""
    @State private var tab: DetailTab = .overview
    @State private var showCreate = false
    @State private var showDiscover = false
    @State private var cloneVM: VM?
    @State private var showRename = false
    @State private var showDelete = false
    @State private var stopVM: VM?
    @State private var deleteVM: VM?
    @State private var renameVM: VM?
    @State private var showAdvanced = false
    @State private var showGuide = false
    @State private var guideRoute: String?
    @State private var palette = false
    @State private var pendingPage: String?
    @State private var showActivity = false
    @State private var dismissedOperation: Date?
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
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.machines.filter { vm in
            guard vm.isLocal else { return false }
            let metadata = store.preferences.machines[vm.key]
            switch filter {
            case .all, .storage: break
            case .favorites: guard metadata?.favorite == true else { return false }
            case .running: guard vm.Running else { return false }
            case .clones: guard store.relationship(for: vm) != nil else { return false }
            case .images, .containers, .ci: return false
            }
            guard !query.isEmpty else { return true }
            return machineIndex(vm).containsSearchTerms(query)
        }.sorted { $0.Name.localizedStandardCompare($1.Name) == .orderedAscending }
    }

    private func machineIndex(_ vm: VM) -> String {
        let metadata = store.preferences.machines[vm.key]
        let os = store.operatingSystems[vm.key]
        let intel = metadata?.wantsIntelApps(linux: os == "linux") == true
        let engine = vm.isEmulated ? "QEMU emulated x86-64 Intel" : "ARM64 Tart virtualized" + (intel ? " Intel Rosetta x86-64" : "")
        let source = store.relationship(for: vm).map { "clone " + $0.sourceName }
        let ports = metadata?.runOptions?.forwards.map { "\($0.host) \($0.guest)" }.joined(separator: " ")
        let fields: [String?] = [vm.Running ? "running" : vm.State, vm.Name, engine, metadata?.displayName,
                                 metadata?.purpose, metadata?.note, source, os == "darwin" ? "macOS darwin" : os, ports]
        return fields.compactMap { $0 }.joined(separator: " ")
    }

    private func familyRows(_ machines: [VM]) -> [VMFamilyRow] {
        let parents = Dictionary(uniqueKeysWithValues: machines.compactMap { vm in
            store.relationship(for: vm).map { (vm.Name, $0.sourceName) }
        })
        return VMFamilies.rows(machines, parents: parents, collapsed: search.isEmpty ? collapsedFamilies : [])
    }

    private func open(_ vm: VM) {
        if filter == .storage { filter = .all }
        var current = vm
        var seen = Set<String>()
        while let parent = store.relationship(for: current)?.sourceName, seen.insert(parent).inserted,
              let ancestor = store.machines.first(where: { $0.isTart && $0.Name == parent }) {
            collapsedFamilies.remove(parent)
            current = ancestor
        }
        store.selectedID = vm.id
        tab = .overview
        showGallery = false
    }

    private func revealIfReady() {
        guard let name = store.revealName,
              let vm = store.machines.first(where: { $0.isLocal && $0.key == name }) else { return }
        filter = .all
        search = ""
        open(vm)
        store.revealName = nil
    }

    private func toggleFamily(_ vm: VM) {
        if collapsedFamilies.contains(vm.Name) { collapsedFamilies.remove(vm.Name) }
        else { collapsedFamilies.insert(vm.Name) }
        if !familyRows(filteredMachines).contains(where: { $0.id == store.selectedID }) { store.selectedID = vm.id }
    }

    private var imageShelf: VMImageShelf {
        VMImageShelf(catalog: store.golden, preferences: store.preferences, images: store.libraryImages, search: search)
    }

    private var filteredImages: [LibraryImage] {
        store.libraryImages.filter { search.isEmpty || $0.searchIndex.containsSearchTerms(search) }
    }

    private var selectedImage: LibraryImage? {
        store.libraryImages.first { $0.id == selectedImageID }
    }

    private var paletteWorkloads: [StudioTool] {
        let vms = store.machines.filter(\.isLocal).map { vm -> StudioTool in
            let metadata = store.preferences.machines[vm.key]
            let name = metadata?.displayName?.isEmpty == false ? metadata?.displayName ?? vm.Name : vm.Name
            let engine = vm.isEmulated ? "QEMU" : "Tart"
            let status = vm.Running ? "running" : vm.State
            return StudioTool(.machines, "machine:" + vm.id, name, "desktopcomputer",
                              "\(engine) · \(status) · \(vm.Name)", machineIndex(vm))
        }
        let guests = containers.items.map { item in
            StudioTool(.containers, "workload:" + item.id.uuidString, item.spec.name, "cube",
                       item.status.phase.rawValue.capitalized + " · " + item.spec.image,
                       item.status.phase.rawValue + " " + item.searchTerms)
        }
        let images = store.libraryImages.map { image in
            StudioTool(.machines, "base:" + image.id, image.preferredReference, "shippingbox",
                       "VM image · " + image.subtitle, image.searchIndex)
        }
        let localOCI = containers.images.map { item in
            StudioTool(.containers, "oci:" + item.id, item.reference, "shippingbox",
                       "OCI · " + item.architecture.rawValue, item.digest + " image")
        }
        return vms + guests + images + localOCI
    }

    private var area: StudioArea {
        switch filter {
        case .ci: return ci.area
        case .containers: return .containers
        default: return .machines
        }
    }

    private var guideTopic: String {
        switch filter {
        case .ci: return ci.guideTopic
        case .containers: return containers.page.route
        case .images: return "images"
        case .storage: return "storage"
        default:
            if !showGallery { return "VM settings and sharing" }
            if filter == .all && filteredMachines.isEmpty { return "Choose a first task" }
            return filter == .all ? "vms" : filter.rawValue.lowercased()
        }
    }

    private var createTitle: String {
        if cloudPage { return area == .kubernetes ? "New Cluster…" : "New Infrastructure Machine…" }
        if filter == .ci { return "Add Project…" }
        if filter == .containers { return containers.page == .builds ? "Build Image…" : "New Container…" }
        return "New Virtual Machine…"
    }

    private var searchLabel: String? {
        switch filter {
        case .containers: return containers.page == .builds ? "Search builds" : containers.showImages ? "Search images" : "Search containers"
        case .images: return "Search images"
        case .ci:
            switch ci.selection {
            case "k8s-helm": return "Find releases"
            case _ where area == .kubernetes: return "Find resources"
            case "infrastructure": return "Find a machine"
            case "migration", "stacks", "templates", "kits": return nil
            case "github": return "Search runner jobs"
            case "Dashboard": return "Find project, job or branch"
            case "failures": return "Find failures and delays"
            case "insights": return "Find projects or agents"
            case "pipelines": return "Find pipelines"
            case "skill-library": return "Search skills"
            case "live": return "Search workloads"
            case "network": return "Search services or ports"
            case "packages": return "Search packages"
            case "security": return "Search findings"
            case "skills": return "Search tasks"
            case "mcp": return "Find tools or recipients"
            case "secrets": return "Search secrets"
            case "verify": return "Search review"
            case "Dependencies": return "Search dependencies"
            case "Artifacts": return "Search artifacts"
            case "lab", "Resources", "Performance", "Checkpoints", "Environments", "Data services": return nil
            default: return "Search runs"
            }
        default: return "Search VMs"
        }
    }

    @ViewBuilder private var sidebarSearch: some View {
        if let label = searchLabel {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(label, text: $search)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .onSubmit {
                            if filter == .containers, containers.page == .workloads, let item = containers.matches(search).first {
                                containers.selection = item.id
                                searchFocused = false
                            } else if filter != .ci, filter != .images, let match = filteredMachines.first, filteredMachines.count == 1 {
                                open(match)
                                searchFocused = false
                            }
                        }
                        .onExitCommand { search = ""; searchFocused = false }
                        .accessibilityLabel(label)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear search")
                    }
                }
                .padding(8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                .padding(.horizontal, 14).padding(.bottom, 10)
        } else {
            Button { palette = true } label: {
                HStack {
                    Label("Find a tool", systemImage:"magnifyingglass")
                    Spacer()
                    Text("⌘K")
                }.foregroundStyle(.secondary).padding(8)
                .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9))
            }.buttonStyle(.plain).padding(.horizontal,14).padding(.bottom,10)
        }
    }

    var body: some View {
        let filteredMachines = self.filteredMachines
        // Keep navigation outside the detail view's native split/list layout.
        // Empty lists and toolbars must not change the window's titlebar inset.
        HStack(spacing: 0) {
            if sidebarVisible {
                librarySidebar
                Divider()
            }
            libraryDetail.frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .onAppear { restoreWorkspace() }
        .onChange(of: location) { remember($0) }
        .onChange(of: workspaceRoute) { route in
            if restored { lastRoute = route }
        }
        .onChange(of: ci.studioID) { project in
            if restored { lastProject = project ?? "" }
        }
        .onOpenURL { url in
            guard let page = StudioPalette.destination(url) else { return }
            openPage(page)
        }
        .onReceive(NotificationCenter.default.publisher(for: .studioRoute)) { event in
            guard let page = event.object as? String else { return }
            openPage(page)
        }
        .onChange(of: ci.selection) { _ in if filter == .ci && returning == nil { search = "" } }

        .sheet(isPresented: $palette, onDismiss: { if filter != .ci { ci.releaseHistory() } }) { StudioPalette(desk: ci, workloads: paletteWorkloads, select: openPage)
            .task { if !previewContainers { await containers.refresh(); containers.library() } } }
        .focusedSceneValue(\.libraryActions, LibraryActions(
            canCreate: ci.unsaved == nil && (filter != .ci || area == .projects || cloudPage)
                && (filter != .containers || (ContainerRuntime.problem == nil && (containers.page != .builds || !containers.building))),
            createTitle: createTitle, refresh: refreshLibrary,
            create: {
                if cloudPage { cloudCreate += 1 }
                else if filter == .ci {
                    if ci.unsaved == nil { ci.add() }
                }
                else if filter == .containers && containers.page == .builds { containers.requestBuild() }
                else if filter == .containers { containers.new(ContainerRecipe.custom.spec) }
                else { showCreate = true }
            }, importVM: importVM, search: { if searchLabel == nil { palette = true } else { sidebarVisible = true; searchFocused = true } },
            navigate: navigate, guide: { showGuide = true }, palette: { palette = true }
        ))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let first = store.macQueue.first {
                    MacQueueStrip(first: first) { showActivity = true }
                }
                if let operation = store.operation, dismissedOperation != operation.startedAt,
                   operation.finishedAt == nil || store.macQueue.isEmpty {
                    LibraryOperationStrip(operation: operation, showActivity: { showActivity = true },
                                          dismiss: { dismissedOperation = operation.startedAt })
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { sidebarVisible.toggle() } label: {
                    Label("Toggle sidebar", systemImage: "sidebar.left")
                }.keyboardShortcut("s", modifiers: [.command, .control]).help("Toggle sidebar")
            }
            ToolbarItem(placement: .navigation) {
                Button(action: back) {
                    Label("Back", systemImage: "chevron.backward")
                }.help("Back").keyboardShortcut("[", modifiers: .command)
                    .disabled(ci.unsaved != nil || (trail.isEmpty && ci.investigation == nil && ci.focusedRun == nil))
            }
            ToolbarItem(placement: .navigation) {
                Button { openPage("live") } label: {
                    Label("What’s Running", systemImage: "waveform.path.ecg")
                }.help("What’s Running on this Mac").keyboardShortcut("0", modifiers: [.command,.shift])
            }
            ToolbarItem(placement: .navigation) {
                if filter == .storage || filter == .images || filter == .containers || filter == .ci || !showGallery {
                    Button {
                        if filter == .images, selectedImageID != "overview" {
                            selectedImageID = "overview"
                            return
                        }
                        if filter == .storage || filter == .images || filter == .containers || filter == .ci { openPage("vms") }
                        showGallery = true
                    } label: {
                        Label("VM Library", systemImage: filter == .ci || filter == .containers ? "desktopcomputer" : "chevron.backward")
                    }.labelStyle(.iconOnly).keyboardShortcut("0", modifiers: .command)
                        .help(filter == .images && selectedImageID != "overview" ? "Image Library (⌘0)" : "VM Library (⌘0)")
                } else {
                    Button { showGallery = false } label: {
                        Label("Show details", systemImage: "rectangle.split.2x1")
                    }.keyboardShortcut("0", modifiers: .command)
                        .disabled(filteredMachines.isEmpty).help("Show details (⌘0)")
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showActivity = true } label: {
                    HStack(spacing: 7) {
                        MacSlotIndicator()
                        Image(systemName: store.operation?.finishedAt == nil && store.operation != nil
                              ? "arrow.triangle.2.circlepath.circle.fill" : "clock.arrow.circlepath")
                    }
                }.help("Activity and operation progress (⌘⇧A)").keyboardShortcut("a",modifiers:[.command,.shift])

                Button { showGuide = true } label: {
                    Label("Kiln Guide", systemImage: "questionmark.circle")
                }.help("Help for this screen")
                Button(action: refreshLibrary) { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help(cloudPage ? "Refresh " + area.rawValue : "Refresh library")
                if filter == .ci {
                    if ci.area == .projects { Button { ci.add() } label: { Label("Add Project", systemImage: "folder.badge.plus") }.labelStyle(.titleAndIcon) }
                } else if filter == .containers {
                    if containers.page != .builds {
                        Button { containers.new(ContainerRecipe.custom.spec) } label: { Label("New Container", systemImage: "plus") }
                            .labelStyle(.titleAndIcon).disabled(!previewContainers && ContainerRuntime.problem != nil)
                    }
                } else {
                    Button { importVM() } label: { Label("Import", systemImage: "square.and.arrow.down") }
                        .help("Import a .tvm file")
                        .disabled(store.isBusy)
                    Button { showCreate = true } label: { Label("New VM", systemImage: "plus") }
                        .labelStyle(.titleAndIcon)
                        .disabled(store.isBusy)
                }
            }
        }
        .task { if !previewContainers { await containers.refresh() } }
        .onChange(of: filter) { _ in selectVisibleItem() }
        .onChange(of: area) { if $0 != .kubernetes { pendingDeployment = nil } }
        .onChange(of: containers.page) { page in
            if filter == .containers { search = containers.consumeSearch(for: page) }
        }
        .onChange(of: search) { value in
            if filter == .images && !value.isEmpty { selectedImageID = "overview" }
            if !value.isEmpty && filter != .images && filter != .containers && filter != .ci { showGallery = true }
            selectVisibleItem()
        }
        .onChange(of: store.machines) { _ in selectVisibleItem(); revealIfReady() }
        .onChange(of: store.macQueue.count) { if $0 > 0 { showDiscover = false } }
        .onChange(of: store.creating) { if $0 != nil { showDiscover = false } }
        .onChange(of: store.revealName) { _ in revealIfReady() }
        .onChange(of: filteredMachines.map(\.id)) { _ in selectVisibleItem() }
        .onChange(of: store.golden) { _ in
            if filter == .images { selectVisibleItem() }
        }
        .onChange(of: store.libraryImages) { _ in
            if filter == .images { selectVisibleItem() }
        }
        .sheet(item: $store.storageSelection) { vm in
            DiskReview(center: store.storage, vm: vm).environmentObject(store)
        }
        .sheet(item: $store.snapshotVM) { vm in
            if let origin = store.preferences.machines[vm.key]?.snapshot {
                SnapshotSheet(vm: vm, origin: origin).environmentObject(store)
            }
        }
        .sheet(item: $store.goldenSheet) { request in GoldenSheet(request: request).environmentObject(store) }
        .sheet(item: $store.connectionVM) { vm in ConnectionSheet(vm: vm) }
        .sheet(item: $store.artworkVM) { vm in
            ArtworkPicker(vm: vm, preferences: store.preferences.machines[vm.key]).environmentObject(store)
        }
        .sheet(item: $store.loginVM) { vm in GuestLoginSheet(vm: vm).environmentObject(store) }
        .sheet(isPresented: $showImport) {
            if let importURL { ImportVMSheet(url: importURL).environmentObject(store) }
        }
        .sheet(isPresented: $showDiscover) {
            VStack(spacing:12) {
                BaseGallery()
                HStack {
                    Link("Tart quick start ↗",destination:BaseSource.mac.link)
                    Spacer()
                    Button("Done") { showDiscover = false }.keyboardShortcut(.cancelAction)
                }
            }.padding(20).frame(minWidth:690,idealWidth:780,minHeight:530,idealHeight:620)
                .background(LibraryBackdrop()).environmentObject(store)
        }
        .sheet(isPresented: $showCreate) { CreateVMSheet().environmentObject(store) }
        .sheet(item: $cloneVM) { vm in
            CloneVMSheet(sourceVM: vm)
                .environmentObject(store)
        }
        .sheet(item: $cloneImage) { image in
            CloneVMSheet(image: image).environmentObject(store)
        }
        .sheet(item: $publishVM) { vm in
            PublishImageSheet(vm: vm, version: store.golden.image(vm.key)?.version) { reference in
                filter = .images
                search = ""
                selectedImageID = store.golden.image(vm.key)?.id.uuidString ?? reference
            }
            .environmentObject(store)
        }
        .sheet(isPresented: $showAdvanced) { AdvancedSheet().environmentObject(store) }
        .sheet(isPresented: $showGuide, onDismiss: {
            if let route = guideRoute {
                guideRoute = nil
                openPage(route)
            }
        }) {
            StudioGuide(resources: resources, initial: guideTopic) { route in
                guideRoute = route
                showGuide = false
            }
        }
        .sheet(isPresented: $showActivity) { OperationPanel().environmentObject(store) }
        .sheet(isPresented: $showImageTools) { ImageToolsSheet().environmentObject(store) }
        .alert("Discard unsaved changes?", isPresented: Binding(get: { pendingPage != nil },
            set: { if !$0 { pendingPage = nil } }), presenting:pendingPage) { page in
            Button("Discard", role:.destructive) { ci.unsaved = nil; openPage(page) }
            Button("Stay",role:.cancel) {}
        } message: { _ in Text("Save the changes in \(ci.unsaved ?? "this view") before leaving to keep them.") }
        .alert("Rename VM", isPresented: $showRename, presenting: renameVM) { vm in
            TextField("VM name", text: $renameName)
            Button("Rename") { store.rename(vm, to: renameName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Stop \(stopVM?.Name ?? "VM")?", isPresented: Binding(
            get: { stopVM != nil }, set: { if !$0 { stopVM = nil } }
        ), presenting: stopVM) { vm in
            Button("Stop VM", role: .destructive) {
                if store.machines.contains(where: { $0.id == vm.id && $0.Running }) { store.stopMachine(vm) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Unsaved work may be lost. To shut down gracefully, use Shut Down inside the guest.")
        }
        .alert("Delete VM?", isPresented: $showDelete, presenting: deleteVM) { vm in
            Button("Delete VM", role: .destructive) { store.delete(vm) }
            Button("Cancel", role: .cancel) {}
        } message: { vm in
            Text(vm.isEmulated ? "Move \(vm.Name) and its virtual disk to the Trash? The original installer is kept." : "Delete \(vm.Name) and its disk files? This cannot be undone. Other VMs are kept. Linked clones may still need the immutable OCI image.")
        }
        .alert("Unable to complete action", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK") { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private var librarySidebar: some View {
        let filteredMachines = self.filteredMachines
        return HStack(spacing: 0) {
            StudioRail(selected: area, activity: filter == .ci && area == .projects ? ci : (activity ?? ci), choose: navigate) { palette = true }
            Divider()
            VStack(spacing: 0) {
            HStack(spacing: 9) {
                Button { openPage("live") } label: {
                    HStack(spacing: 6) {
                        KilnMark(size: 50, artwork: resources.brandMark)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Kiln")
                                .font(.system(size: 23, weight: .heavy, design: .rounded))
                                .foregroundStyle(LinearGradient(colors: [Color.orange, LibraryTheme.berry],
                                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                            Text("Powered by Tart")
                                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                        }.fixedSize()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("What’s Running")
                    .help("What’s Running and recent projects")
                Spacer()
                if filter == .containers ? containers.loading : filter == .images ? store.refreshingRegistry : store.refreshing {
                    ProgressView().controlSize(.mini)
                }
                SettingsButton().labelStyle(.iconOnly).buttonStyle(.plain)
                    .foregroundStyle(.secondary).help("Settings (⌘,)")
            }.padding(.horizontal, 15).frame(height: 74)
            sidebarSearch.frame(height: 44, alignment: .top)
            if area == .machines {
            VStack(spacing: 1) {
                ForEach([LibraryFilter.all, .images, .favorites, .running, .clones, .storage], id: \.self) { item in
                    Button {
                        if item == .images { selectedImageID = "overview" }
                        filter = item
                        search = ""
                        showGallery = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon).frame(width: 19)
                            Text(item.rawValue).lineLimit(1).minimumScaleFactor(0.9)
                            Spacer()
                            Text("\(count(for: item))")
                                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(filter == item ? LibraryTheme.berry : Color.primary)
                        .contentShape(Rectangle())
                        .background(filter == item ? LibraryTheme.berry.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: filter == item ? .semibold : .regular))
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10)
            Button { showDiscover = true } label: {
                Label("Discover VMs…",systemImage:"safari")
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.horizontal,23).padding(.vertical,7).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(LibraryTheme.berry).padding(.bottom,6)
            }
            Divider()
            HStack {
                Text(filter == .ci ? area.rawValue : filter == .containers ? "Containers" : filter == .images ? "Images" : "Machines").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if filter == .ci {
                    if let project = ci.studioProject, ci.area != .manage, ci.area != .stacks, ci.area != .kubernetes, ci.selection != nil, !ci.agentSelected, !["mcp","security","Dashboard","pipelines","failures","insights"].contains(ci.selection ?? "") {
                        Text(project.name).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary).help(project.path)
                    }
                } else if filter == .containers {
                    if containers.page != .builds {
                        Button("New…") { containers.new(ContainerRecipe.custom.spec) }.font(.caption)
                            .disabled(!previewContainers && ContainerRuntime.problem != nil)
                    }
                } else if filter == .images {
                    Button("Image tools…") { showImageTools = true }.font(.caption)
                } else if !collapsedFamilies.isEmpty {
                    Button("Expand all") { collapsedFamilies.removeAll() }.buttonStyle(.link).font(.caption)
                }
            }.padding(.horizontal, 14).frame(height: 40)
            if filter == .ci {
                StudioSidebar(desk: ci, area: area, open: openPage)
            } else if filter == .containers {
                ContainerSidebar(desk: containers, search: search, open: openPage)
            } else if filter == .images {
                let shelf = imageShelf
                Menu {
                    Text(registryStatusLabel)
                    Button(store.registryRuntime.state == .running ? "Stop Registry" : "Start Registry") {
                        if store.registryRuntime.state == .running { store.stopRegistry() }
                        else { store.startRegistry() }
                    }.disabled(store.registryRuntimeBusy || store.isBusy || store.registryRuntime.state == .unavailable)
                    Toggle("Keep available after quitting", isOn: Binding(
                        get: { store.preferences.keepRegistryRunning == true },
                        set: { store.setKeepRegistryRunning($0) }
                    )).disabled(store.registryRuntimeBusy || store.isBusy || store.registryRuntime.state == .unavailable)
                    if let error = store.registryError, error != "Registry is stopped." { Text(error) }
                } label: { Label("Local Registry", systemImage: "server.rack") }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .help(registryStatusLabel + ". Optional for local clones.")
                List(selection: $selectedImageID) {
                    Label("All images", systemImage: "square.grid.2x2").tag("overview")
                    ForEach(shelf.bases) { item in
                        Label(item.name, systemImage: "lock.fill").lineLimit(1).help(item.name).tag(item.id.uuidString)
                    }
                    ForEach(shelf.separate) { image in
                        LibraryImageRow(image: image).tag(image.id)
                            .contextMenu { Button("Clone to local VM…") { cloneImage = image } }
                    }
                }.listStyle(.inset).scrollContentBackground(.hidden)
            } else if !store.hasLoadedInventory {
                // The first read takes milliseconds; don't call the library empty before it lands.
                Spacer(minLength: 0)
            } else if filteredMachines.isEmpty {
                Text(search.isEmpty ? "No machines in this view" : "No matches")
                    .font(.callout).foregroundStyle(.secondary).padding(12)
                Spacer(minLength: 0)
            } else {
                List(selection: Binding<String?>(
                    get: { showGallery ? nil : store.selectedID },
                    set: { id in
                        guard let id else { return }
                        if filter == .storage { filter = .all }
                        store.selectedID = id
                        showGallery = false
                    }
                )) {
                    ForEach(familyRows(filteredMachines)) { row in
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
                                  preferences: store.preferences.machines[row.vm.key],
                                  operatingSystem: store.operatingSystems[row.vm.key], isBase: row.hasChildren)
                        }
                        .padding(.leading, CGFloat(min(row.depth, 4)) * 16 + (row.hasChildren ? 0 : 19))
                        .tag(row.id)
                        .listRowSeparator(.hidden)
                        .contextMenu { machineMenu(for: row.vm) }
                        .help(row.vm.Name)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .onChange(of: store.selectedID) { _ in
                    tab = .overview
                    store.loadDetails()
                }
            }
            Divider()
            HStack {
                if area == .machines {
                    Button { showAdvanced = true } label: { Label("Tart commands", systemImage: "terminal") }
                        .buttonStyle(.plain)
                } else {
                    Button { showGuide = true } label: { Label("Kiln Guide", systemImage: "book") }
                        .buttonStyle(.plain).help("Help for this screen (⌘?)")
                }
                Spacer()
                Text(resources.version)
                    .font(.caption).foregroundStyle(.secondary)
                    .help("Tart CLI \(store.tartVersion)")
            }
            .font(.caption).padding(10)
            }.frame(maxWidth:.infinity)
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
        .frame(width: 318)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.bar)
    }

    @ViewBuilder private var libraryDetail: some View {
        let filteredMachines = self.filteredMachines
        if filter == .storage {
            StorageDashboard(center:store.storage,query:search,open:openPage,cacheTools:{ showImageTools = true })
        } else if cloudPage {
            // Switching Kubernetes resources keeps the current cluster and namespace.
            CloudDesk(manage: area == .manage, search: search, route: ci.selection ?? "kubernetes",
                      refreshRequest: cloudRefresh, createRequest: cloudCreate, pendingBuild: $pendingDeployment,
                      selected: $selectedCluster, preview: ci.preview, sample: ci.previewCluster,
                      containerSample: ci.previewPods, open: openPage, createOnOpen: createClusterOnOpen).id(area)
                .onAppear { createClusterOnOpen = false }
        } else if filter == .ci, ci.selection == "migration" {
            MigrationDesk(open:openPage)
        } else if filter == .ci, ci.selection == "live" {
            LiveWorkloads(store: store, containers: containers, desk: ci, query: search,
                          refreshRequest: cloudRefresh, selectedCluster: $selectedCluster, open: openPage)
        } else if filter == .ci, ci.selection == "network" {
            NetworkPanel(store: store, containers: containers, desk: ci, query: search, openVM: { vm in
                openPage("vms")
                open(vm)
                if vm.isTart { tab = .network }
            }, openContainer: { id in
                openPage("containers")
                containers.selection = id
            })
        } else if filter == .ci {
            CIWorkspace(desk: ci, query: search)
        } else if filter == .containers {
            ContainerWorkspace(desk: containers, search: search, preview: previewContainers, sampleLog: sampleLog, sidebarVisible: sidebarVisible, published: store.registryContainers, deploy: { image in
                pendingDeployment = image
                openPage("kubernetes")
            }) { image in
                ci.pendingImage = image
                openPage("kits")
            }
        } else if filter == .images, let image = selectedImage {
            LibraryImageDetailView(image: image) { cloneImage = image }
        } else if filter == .images {
            goldenLibrary(store.golden.images.first { $0.id.uuidString == selectedImageID })
        } else if showGallery && filter == .clones && !filteredMachines.isEmpty {
            CloneTree(machines: filteredMachines, select: open, create: createFromBase) { vm in machineMenu(for: vm) }
        } else if showGallery && !filteredMachines.isEmpty {
            VMGallery(title: search.isEmpty ? filter.rawValue : "Search results",
                      machines: filteredMachines, select: open, stop: { stopVM = $0 }) { vm in machineMenu(for: vm) }
        } else if filteredMachines.isEmpty && store.hasLoadedInventory {
            VStack(spacing: 16) {
                if !search.isEmpty {
                    emptyState("No results", message: "Try another name, note, guest OS, or base VM.", icon: "magnifyingglass")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Clear search") { search = "" }
                } else if filter == .all {
                    emptyState("Create your first VM", message: "Install macOS or Linux, clone an image, or import a Tart archive.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Discover bases…") { showDiscover = true }
                        Button("Import…", action: importVM)
                        Button("New VM…") { showCreate = true }.buttonStyle(LibraryPrimaryButtonStyle())
                    }.disabled(store.isBusy)
                } else {
                    emptyState(filter == .favorites ? "No favorites yet" : filter == .running ? "No VMs running" : "No clones yet",
                               message: filter == .favorites ? "Select the star on a VM to keep it here." :
                                   filter == .running ? "Start a VM from the library to see it here." : "Clone a stopped VM or an image to make a test copy.",
                               icon: filter.icon)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Browse local VMs") { filter = .all; showGallery = true }
                }
            }
        } else if let vm = store.selectedVM, let image = store.golden.image(vm.key),
                  filteredMachines.contains(where: { $0.id == vm.id }) {
            goldenLibrary(image).id(image.id)
        } else if let vm = store.selectedVM, let pc = store.pcs[vm.key],
                  filteredMachines.contains(where: { $0.id == vm.id }) {
            PCDetailView(vm: vm, pc: pc, stop: { stopVM = vm }) { machineMenu(for: vm) }
                .id(vm.id)
        } else if let vm = store.selectedVM, vm.isTart, filteredMachines.contains(where: { $0.id == vm.id }) {
            VMDetailView(vm: vm, tab: $tab, onClone: {
                cloneVM = vm
            }, onPublish: {
                publishVM = vm
            }, onRename: {
                renameVM = vm
                renameName = vm.Name
                showRename = true
            }, onDelete: { deleteVM = vm; showDelete = true }, onNavigateToBase: { name in
                filter = .all
                search = ""
                if let source = store.machines.first(where: { $0.isLocal && $0.key == name }) { open(source) }
            })
            .id(vm.id)
        } else if store.hasLoadedInventory {
            emptyState("Select a virtual machine", message: "Choose a VM from the library to see its settings and controls.")
        } else {
            Color.clear
        }
    }

    private func navigate(_ destination: StudioArea) {
        openPage(destination.first)
    }

    private func openPage(_ page: String) {
        if page == "activity" { showActivity = true; return }
        if ci.unsaved != nil && !(ci.selection == "lab" && (page == "lab" || StudioTool.find(page)?.subpage == true)) {
            if page != ci.selection { pendingPage = page }
            return
        }
        searchFocused = false
        search = ""
        showGallery = true
        if page.hasPrefix("machine:") {
            guard let vm = store.machines.first(where: { $0.isLocal && "machine:" + $0.id == page }) else { return }
            filter = .all
            open(vm)
            return
        }
        if page.hasPrefix("workload:") {
            guard let item = containers.items.first(where: { "workload:" + $0.id.uuidString == page }) else { return }
            filter = .containers
            containers.showImages = false
            containers.selection = item.id
            return
        }
        if page.hasPrefix("oci:") {
            guard let item = containers.images.first(where: { "oci:" + $0.id == page }) else { return }
            search = containers.revealImage(digest: item.digest)
            filter = .containers
            return
        }
        if page.hasPrefix("base:") {
            filter = .images
            selectedImageID = String(page.dropFirst(5))
            return
        }
        if page.hasPrefix("job:") {
            ci.select("runs")
            ci.openRun(String(page.dropFirst(4)))
            filter = .ci
            return
        }
        switch page {
        case "discover": showDiscover = true
        case "new-vm": filter = .all; showCreate = true
        case "new-cluster": createClusterOnOpen = true; ci.select("kubernetes"); filter = .ci
        case "vms": filter = .all
        case "clones": filter = .clones
        case "favorites": filter = .favorites
        case "running": filter = .running
        case "storage": filter = .storage
        case "images": selectedImageID = "overview"; filter = .images
        case "builds": containers.page = .builds; filter = .containers
        case "containers", "catalog":
            containers.showImages = page == "catalog"
            filter = .containers
        default:
            if page == "security", let id = ci.studioID {
                ci.security(project:id)
            } else {
                ci.select(page)
            }
            filter = .ci
        }
    }

    private func refreshLibrary() {
        if cloudPage { cloudRefresh += 1 }
        else if filter == .storage { store.storage.scan(store); store.refresh() }
        else if filter == .ci {
            if ci.selection == "live" { cloudRefresh += 1; return }
            if ci.selection == "network" {
                store.refreshLocalState()
                store.refreshRegistryRuntime()
                Task { await containers.refresh() }
            }
            Task { await ci.refresh() }
        }
        else if filter == .containers {
            if containers.page == .builds { containers.historyRevision += 1 }
            containers.library()
            store.refreshRegistryRuntime()
            Task { await containers.refresh() }
        }
        else { store.refresh() }
    }

    private var registryStatusLabel: String {
        switch store.registryRuntime.state {
        case .running: return store.registryError == nil ? "Running · localhost:5001" : "Container running"
        case .stopped: return "Stopped"
        case .absent: return "Ready to create"
        case .unavailable: return "Bundled runtime unavailable"
        }
    }

    private func count(for filter: LibraryFilter) -> Int {
        switch filter {
        case .all, .storage: return store.machines.filter(\.isLocal).count
        case .favorites: return store.machines.filter { $0.isLocal && store.preferences.machines[$0.key]?.favorite == true }.count
        case .running: return store.machines.filter { $0.isLocal && $0.Running }.count
        case .clones: return store.machines.filter { store.relationship(for: $0) != nil }.count
        case .images:
            let shelf = VMImageShelf(catalog: store.golden, preferences: store.preferences, images: store.libraryImages)
            return shelf.bases.count + shelf.separate.count
        case .containers: return containers.items.count
        case .ci: return ci.snapshot.projects.count
        }
    }

    private func selectVisibleItem() {
        guard filter != .containers && filter != .ci else { return }
        if filter == .images {
            if selectedImageID == "overview" { return }
            if !filteredImages.contains(where: { $0.id == selectedImageID }),
               !imageShelf.bases.contains(where: { $0.id.uuidString == selectedImageID }) {
                selectedImageID = "overview"
            }
        } else {
            let rows = familyRows(filteredMachines)
            if !rows.contains(where: { $0.id == store.selectedID }) { store.selectedID = rows.first?.id }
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

    private func createFromBase(_ vm: VM) {
        if vm.isEmulated { store.goldenSheet = GoldenRequest(action: .copy, image: store.golden.image(vm.key)) }
        else { cloneVM = vm }
    }

    private func goldenLibrary(_ image: GoldenImage?) -> some View {
        GoldenLibrary(selected: image, search: search, images: store.libraryImages, inspect: { selectedImageID = $0.id },
                      clone: { cloneImage = $0 }, create: createFromBase, publish: { publishVM = $0 }) { vm in
            filter = .all
            search = ""
            open(vm)
        }
    }

    @ViewBuilder
    private func machineMenu(for vm: VM) -> some View {
        if let image = store.golden.image(vm.key) {
            Group {
                Button("Clone…") { createFromBase(vm) }
                Button("Disposable Clone…") { store.goldenSheet = GoldenRequest(action: .quick, image: image) }
                Button("Create Maintenance Clone…") { store.goldenSheet = GoldenRequest(action: .maintenance, image: image) }
                if vm.isTart {
                    Button("Publish to registry…") { publishVM = vm }
                    Button("Export…") { exportVM(vm) }
                }
            }.disabled(store.isBusy || vm.Running)
            Button("Version History") { open(vm) }
            Button("Restore as New VM…") { store.goldenSheet = GoldenRequest(action: .restore, image: image) }
                .disabled(store.isBusy)
        } else if vm.isLocal {
            if vm.Running {
                Button("Connect") { store.connect(vm) }
                if vm.isTart {
                    Button("Send File…") { store.sendFile(to: vm) }.disabled(store.isBusy)
                    Button("Connection options…") { store.connectionVM = vm }
                }
                Button("Stop…") { stopVM = vm }.disabled(store.isBusy)
            } else {
                Button(store.macButtonTitle(vm)) { store.start(vm) }.disabled(store.isBusy || store.isQueued(vm.key))
            }
            Button(store.preferences.machines[vm.key]?.favorite == true ? "Remove from Favorites" : "Add to Favorites") {
                store.toggleFavorite(vm)
            }
            ArtworkMenu(vm: vm)
            Divider()
            if store.preferences.machines[vm.key]?.snapshot != nil {
                Button(CheckpointLabels.action) { store.snapshotVM = vm }
            }
            Button("Review storage…") { store.storageSelection = vm }.disabled(store.isBusy)
            GoldenPromotionMenu(vm: vm)
            Button("Rename…") { renameVM = vm; renameName = vm.Name; showRename = true }.disabled(store.isBusy || vm.Running || store.temporaryGuests[vm.key] != nil)
            if vm.isTart {
                if store.diskLayouts[vm.key] == .stacked {
                    Button("Convert to Independent Clone…") { store.storageSelection = vm }.disabled(store.isBusy)
                } else {
                    Button("Clone…") { cloneVM = vm }.disabled(store.isBusy || vm.Running)
                }
                Button("Guest login…") { store.loginVM = vm }
                Button("Publish to registry…") { publishVM = vm }.disabled(store.isBusy || vm.Running)
                Button("Export…") { exportVM(vm) }.disabled(store.isBusy || vm.Running)
            }
            Button("Show in Finder") {
                let folder = vm.pcID.map(store.pcStorage.directory) ?? CloneInference.vmRoot.appendingPathComponent(vm.Name)
                NSWorkspace.shared.activateFileViewerSelecting([folder])
            }
            Divider()
            Button("Delete…", role: .destructive) { deleteVM = vm; showDelete = true }.disabled(store.isBusy || vm.Running)
        } else {
            Button("Clone to local VM…") { cloneVM = vm }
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
    @EnvironmentObject var store: LibraryStore
    let vm: VM
    let relationship: CloneRelationship?
    let preferences: VMPreferences?
    let operatingSystem: String?
    let isBase: Bool

    var body: some View {
        HStack(spacing: 9) {
            VMEmblem(running: vm.Running, size: 30, operatingSystem: operatingSystem)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(VMIdentity.displayName(vm.Name, preference: preferences?.displayName))
                        .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    if store.golden.image(vm.key) != nil {
                        Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.orange).accessibilityLabel("Protected")
                    }
                    if preferences?.favorite == true {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.orange).accessibilityLabel("Favorite")
                    }
                }
                HStack(spacing: 4) {
                    if vm.Running {
                        Circle().fill(LibraryTheme.mint).frame(width: 6, height: 6)
                        Text("Running").fixedSize()
                        if vm.isEmulated || relationship != nil || isBase || preferences?.purpose?.isEmpty == false { Text("·") }
                    }
                    if relationship != nil && store.golden.image(vm.key) == nil { Image(systemName: "arrow.turn.down.right") }
                    if let image = store.golden.image(vm.key) {
                        Text("Golden " + image.label + (store.golden.preferred(image) ? " · Current" : ""))
                    } else {
                    Text(vm.isEmulated ? "x86-64 · Emulated" : relationship?.label
                         ?? (isBase ? "Base VM" : preferences?.purpose ?? (vm.Running ? "" : vm.State.capitalized)))
                        .lineLimit(1).truncationMode(.middle)
                }
                }.font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 5).contentShape(Rectangle())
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
