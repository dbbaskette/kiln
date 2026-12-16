import AppKit
import Foundation

struct ActivityEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let arguments: [String]
    let output: String
    let status: Int32
    var storage = false
    var label: String { (storage ? "" : "tart ") + arguments.joined(separator:" ") }
}

struct OperationStatus {
    let title: String
    var stage: String
    var detail: String = ""
    let startedAt = Date()
    var finishedAt: Date? = nil
    var succeeded: Bool? = nil
    var progress: Double? = nil
    var progressSummary: String? = nil
    var retryArguments: [String]? = nil
}

extension OperationStatus {
    private static let percentage = try! NSRegularExpression(pattern: #"(\d{1,3})%"#)

    /// Folds a batch of command output into the status in one mutation.
    mutating func append(output: String) {
        // Tart can flush a percentage in two writes; finish its digits before scanning.
        let unfinishedDigits = String(detail.reversed().prefix(while: { ("0"..."9").contains($0) }).reversed())
        let text = unfinishedDigits + output
        detail = String((detail + output).suffix(8_000))
        guard let match = Self.percentage.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
              let range = Range(match.range(at: 1), in: text),
              let number = Double(text[range]), number <= 100 else { return }
        progress = number / 100
        progressSummary = "\(Int(number))%"
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var machines: [VM] = []
    @Published var revealName: String?
    @Published var selectedID: String?
    @Published private(set) var detailsByName: [String: VMDetails] = [:]
    /// False until the VM directory has been read once, so launch can tell "loading" from "empty".
    @Published private(set) var hasLoadedInventory = false
    @Published var operatingSystems: [String: String] = [:]
    var settingsDrafts: [String: VMSettingsDraft] = [:]
    let storage = StorageCenter()
    let ubuntuDownloads = UbuntuDownloads()
    @Published var storageBusy = false
    @Published var storageSelection: VM?
    @Published var creating: String?
    @Published var quickTask: Task<Void, Never>?
    @Published var completedVM: String?
    @Published var macOccupancy = MacOccupancy()
    @Published var macQueue: [MacRequest] = []
    @Published var activeMac: MacRequest?
    var macWaiter: Task<Void, Never>?
    var macGate: ContainerLock?
    var macProbe: () -> MacOccupancy = { MacOccupancy.read() }
    @Published var activity: [ActivityEntry] = []
    @Published var errorMessage: String?
    @Published var busyCount = 0
    @Published var preferences: LibraryPreferences
    let writePreferences: (LibraryPreferences) throws -> Void
    @Published var recordedParents: [String:String] = [:]
    @Published var inferredCloneSources: [String: String] = [:]
    @Published var diskLayouts: [String: VMDiskLayout] = [:]
    @Published var registryContainers: [RegistryImage] = []
    @Published var registryImages: [RegistryImage] = []
    @Published var libraryImages: [LibraryImage] = []
    @Published var allocatedStorage: [String: Int64] = [:]
    @Published var suspendableRunningNames: Set<String> = []
    @Published var registryError: String?
    @Published var refreshingRegistry = false
    @Published var registryRuntime = NativeRegistryStatus(state: .absent, address: nil, message: nil)
    @Published var registryRuntimeBusy = false
    @Published var cloneWorkflowStage: String?
    @Published var operation: OperationStatus?
    @Published var stopAfterCurrentCloneStep = false
    @Published var tartVersion = ""
    @Published var refreshing = false
    @Published var connectionVM: VM?
    @Published var artworkVM: VM?
    let artworkLibrary: ArtworkLibrary

    let goldenVault: GoldenVault
    @Published var preparingLinks: [UUID:String] = [:]
    @Published var linkedIssues: [UUID:String] = [:]
    @Published var checkingCI = Set<UUID>()
    @Published var ciIssues: [UUID:String] = [:]
    @Published var golden = GoldenCatalog()
    @Published var goldenProblem: String?
    @Published var snapshotVM: VM?
    @Published var disposableOrigins: [String: GoldenImage] = [:]
    @Published var goldenSheet: GoldenRequest?
    @Published var promoting: String?
    @Published var temporaryGuests: [String: String] = [:]
    let pcStorage: PCStorage
    @Published var intelLaunches: [String: IntelCompatibility.Launch] = [:]
    @Published var pcs: [String: EmulatedPC] = [:]
    @Published var vmPorts: [String: VMPortSession] = [:]
    @Published var pcProcesses: [UUID: Process] = [:]

    init(artworkLibrary: ArtworkLibrary = .shared, pcStorage: PCStorage = .standard, vault: GoldenVault? = nil,
         writePreferences: ((LibraryPreferences) throws -> Void)? = nil) {
        // A supplied vault is an isolated library, even when a demo VM has the same
        // name as a real VM. Never default it to the user's preference store.
        let persistent = vault == nil && !PreferenceFile.isTestHost
        preferences = persistent ? PreferenceFile.load() : LibraryPreferences()
        self.writePreferences = writePreferences ?? (persistent ? PreferenceFile.save : { _ in })
        self.pcStorage = pcStorage
        self.artworkLibrary = artworkLibrary
        goldenVault = vault ?? GoldenVault(root: CloneInference.vmRoot, pcStorage: pcStorage)
        do { golden = try goldenVault.load() }
        catch { goldenProblem = "Golden Images couldn’t be read. Changes are paused. " + error.localizedDescription }
        if let goldenProblem { errorMessage = goldenProblem }
        if persistent && PreferenceFile.needsRepair {
            errorMessage = "Some settings are unreadable. Library edits are paused to protect library.json. Restore a known good backup in ~/Library/Application Support/Tart Library."
        }
    }

    @Published var loginVM: VM?
    @Published var clipboardDisabledVMs: Set<String> = []
    @Published var clipboardEnabledVMs: Set<String> = []
    @Published var signingIn: Set<String> = []
    @Published var signInMessages: [String: String] = [:]

    func setSignInOnConnect(_ enabled: Bool, for vm: VM) {
        guard canModify(vm.key) else { return }
        var settings = preferences.machines[vm.key] ?? VMPreferences()
        settings.signInOnConnect = enabled
        preferences.machines[vm.key] = settings
        do { try writePreferences(preferences) }
        catch { errorMessage = error.localizedDescription }
    }

    func signIn(_ vm: VM, waitForAgent: Bool = false) {
        guard canModify(vm.key), checkIdentity(vm.Name), vm.isTart, vm.Running, !signingIn.contains(vm.Name) else { return }
        do {
            guard let id = preferences.machines[vm.key]?.credentialID,
                  let credentials = try GuestCredentialStore.load(id: id) else { loginVM = vm; return }
            guard let pid = try VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(vm.Name)) else {
                throw VMConnection.ConnectionError.stopped
            }
            signingIn.insert(vm.Name)
            signInMessages[vm.Name] = "Checking guest login…"
            Task.detached(priority: .userInitiated) {
                let message: String
                do {
                    message = try await GuestSignIn.signIn(vmName: vm.Name, credentials: credentials, waitForAgent: waitForAgent) { password in
                        try await GuestKeyboard.typePassword(password, vmName: vm.Name, expectedPID: pid)
                    }
                } catch { message = error.localizedDescription }
                await MainActor.run {
                    self.signingIn.remove(vm.Name)
                    self.signInMessages[vm.Name] = message
                }
            }
        } catch { signInMessages[vm.Name] = error.localizedDescription }
    }

    private func signInAfterStart(name: String) {
        Task {
            // Wait for launch inventory to identify this exact VM. Password
            // submission is never retried while waiting for the guest agent.
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if let vm = machines.first(where: { $0.isTart && $0.Name == name && $0.Running }) {
                    signIn(vm, waitForAgent: true)
                    return
                }
            }
            signInMessages[name] = "The VM did not become ready for automatic sign-in. Choose Connect after it starts."
        }
    }

    func saveGuestLogin(_ credentials: GuestCredentials, for vm: VM) throws {
        try saveGuestLogin(credentials, forName: vm.Name)
    }

    /// By name, for a VM created moments ago that the library hasn't listed yet.
    func saveGuestLogin(_ credentials: GuestCredentials, forName name: String) throws {
        guard canModify(name), checkIdentity(name) else { throw ContainerIssue("Review the machine identity first.") }
        guard credentials.isValid else { throw GuestLogin.LoginError(message: "Enter a valid guest username and a nonempty password without line breaks.") }
        var settings = preferences.machines[name] ?? VMPreferences()
        // Editing a clone's login must not change its base or siblings.
        let shared = settings.credentialID.map { id in preferences.machines.contains { $0.key != name && $0.value.credentialID == id } } ?? false
        let id = shared ? UUID().uuidString : (settings.credentialID ?? UUID().uuidString)
        try GuestCredentialStore.save(credentials, id: id)
        settings.credentialID = id
        settings.machineIdentity = Self.identity(name)
        preferences.machines[name] = settings
        try writePreferences(preferences)
    }

    func useGuestLogin(from source: String, for vm: VM) throws {
        guard canModify(vm.key), checkIdentity(source), checkIdentity(vm.Name), let id = preferences.machines[source]?.credentialID else { return }
        var settings = preferences.machines[vm.key] ?? VMPreferences()
        settings.credentialID = id
        settings.machineIdentity = Self.identity(vm.Name)
        preferences.machines[vm.key] = settings
        try writePreferences(preferences)
    }

    func forgetGuestLogin(for vm: VM) throws {
        guard canModify(vm.key) else { return }
        guard let id = preferences.machines[vm.key]?.credentialID else { return }
        preferences.machines[vm.key]?.credentialID = nil
        try writePreferences(preferences)
        if !preferences.machines.values.contains(where: { $0.credentialID == id }),
           preferences.pendingAccess?.values.contains(where: { $0.credentialID == id }) != true {
            try GuestCredentialStore.delete(id: id)
        }
    }

    func connect(_ vm: VM) {
        guard canModify(vm.key) else { return }
        guard vm.isLocal, vm.Running else { return }
        if vm.isEmulated { showPC(vm); return }
        do {
            if try !VMConnection.openDisplay(name: vm.Name) { connectionVM = vm; return }
            if preferences.machines[vm.key]?.credentialID != nil,
               preferences.machines[vm.key]?.signInOnConnect != false { signIn(vm) }
        } catch { errorMessage = error.localizedDescription }
    }

    var selectedVM: VM? { machines.first { $0.id == selectedID } }
    var details: VMDetails? {
        guard let vm = selectedVM, vm.isLocal else { return nil }
        return detailsByName[vm.key]
    }
    var isBusy: Bool { busyCount > 0 || creating != nil }
    private let registryProxy = RegistryProxy()
    private var registryRequestID = 0
    private var imageRequestID = 0
    private var inspectingRegistry = false

    // Inventory pipeline. The VM directory is read directly, which takes about
    // a millisecond; `tart list` takes seconds and only adds cached images and
    // the disk capacities it alone can read.
    private var enrichedMachines: [VM] = []
    private var appliedSnapshot: InventorySnapshot?
    private var storageIsStale = true
    private var runningNames: Set<String> = []
    private var nativeDetailNames: Set<String> = []
    private var fetchedDetails: [String: VMDetails] = [:]
    private var fetchingDetails: Set<String> = []
    // Tart's list/get can open an ASIF disk through diskutil. Virtualization
    // needs exclusive access during startup. Keep the cheap directory poll live.
    private(set) var startingVMs: [String: UUID] = [:]
    private var inspectionDeferred = false
    private var reportedInventoryFailure = false
    private var lastBackgroundRefresh = Date.distantPast
    private lazy var localRefresh = RefreshCoalescer { [unowned self] finished in self.runLocalPass(finished) }
    private lazy var tartRefresh = RefreshCoalescer { [unowned self] finished in self.runTartPass(finished) }
    private var monitorObservers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var directoryDebounce: Task<Void, Never>?
    private var pendingOutput = ""
    private var outputFlushScheduled = false
    lazy var registrySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        return URLSession(configuration: config)
    }()

    func relationship(for vm: VM) -> CloneRelationship? {
        guard vm.isLocal else { return nil }
        let settings = preferences.machines[vm.key]
        if let image = disposableOrigins[vm.key] {
            return CloneRelationship(sourceName: image.key, isInferred: false)
        }
        if settings?.suppressCloneInference == true { return nil }
        if let recorded = settings?.cloneSource, !recorded.isEmpty {
            return CloneRelationship(sourceName: recorded, isInferred: false)
        }
        if let parent = recordedParents[vm.Name] {
            return CloneRelationship(sourceName: parent, isInferred: false, copyOnWrite: true)
        }
        if let inferred = inferredCloneSources[vm.Name] {
            return CloneRelationship(sourceName: inferred, isInferred: true)
        }
        return nil
    }

    /// Re-reads everything: on launch, after an action, and from the Refresh command.
    func refresh() {
        if !refreshing { refreshing = true }
        requestFullRefresh()
    }

    /// Re-reads the VM directory only. Cheap enough to run every two seconds.
    func refreshLocalState() { localRefresh.request() }

    private func requestFullRefresh() {
        storageIsStale = true
        localRefresh.request()
        tartRefresh.request()
        refreshRegistryRuntime()
    }

    private func runLocalPass(_ finished: @escaping () -> Void) {
        // The maintenance helper owns Tart’s config lock. Its PID is not a VM.
        guard !storageBusy else { finished(); return }
        let enriched = enrichedMachines
        let pcStorage = pcStorage
        let storage = storageIsStale ? nil : allocatedStorage
        storageIsStale = false
        Task {
            let (snapshot, occupancy) = await Task.detached(priority: .userInitiated) {
                var snapshot = InventorySnapshot.capture(enriched: enriched, storage: storage)
                pcStorage.appendInventory(to: &snapshot)
                return (snapshot, MacOccupancy.read())
            }.value
            updateMacOccupancy(occupancy)
            apply(snapshot)
            finished()
            endRefreshIfSettled()
        }
    }

    /// The progress indicator stays up until Tart's answer has been merged into the list.
    private func endRefreshIfSettled() {
        if refreshing, !inspectionDeferred, tartRefresh.isIdle, localRefresh.isIdle { refreshing = false }
    }

    private func runTartPass(_ finished: @escaping () -> Void) {
        guard startingVMs.isEmpty, !storageBusy else {
            inspectionDeferred = true
            finished()
            return
        }
        lastBackgroundRefresh = Date()
        let needsVersion = tartVersion.isEmpty
        let userRequested = refreshing
        if goldenProblem == nil {
            do {
                let catalog = try goldenVault.load()
                if catalog != golden { golden = catalog }
            } catch {
                goldenProblem = "Check the Golden Image catalog. " + error.localizedDescription
            }
        }
        Task {
            let (inventory, version) = await Task.detached(priority: .userInitiated) {
                (Result { try VMInventory.load() }, needsVersion ? TartProcess.run(["--version"]) : nil)
            }.value
            if let version, version.succeeded {
                tartVersion = version.output.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            switch inventory {
            case .success(let listed):
                reportedInventoryFailure = false
                let carried = VMInventory.carryingCapacity(listed, from: enrichedMachines)
                let imagesChanged = carried.filter { !$0.isLocal } != enrichedMachines.filter { !$0.isLocal }
                if carried != enrichedMachines {
                    enrichedMachines = carried
                    localRefresh.request()
                }
                if imagesChanged || userRequested { rebuildImages() }
            case .failure(let error):
                // Say so once, or whenever the user asked; not on every background pass.
                if userRequested || !reportedInventoryFailure {
                    reportedInventoryFailure = true
                    errorMessage = error.localizedDescription
                    record(CommandResult(arguments: ["list", "--format", "json"], output: error.localizedDescription, status: 1))
                }
            }
            finished()
            endRefreshIfSettled()
            loadDetails()
        }
    }

    /// Publishes only what changed, so a pass over an unchanged library redraws nothing.
    func apply(_ snapshot: InventorySnapshot) {
        if snapshot != appliedSnapshot {
            appliedSnapshot = snapshot
            if goldenVault.root == CloneInference.vmRoot {
                for vm in snapshot.machines where vm.isTart && preferences.machines[vm.key] != nil && preferences.machines[vm.key]?.machineIdentity != Self.identity(vm.Name) {
                    _ = checkIdentity(vm.Name)
                }
            }
            if pcs != snapshot.pcs { pcs = snapshot.pcs }
            if machines != snapshot.machines { machines = snapshot.machines }
            if operatingSystems != snapshot.operatingSystems { operatingSystems = snapshot.operatingSystems }
            if clipboardDisabledVMs != snapshot.clipboardDisabled { clipboardDisabledVMs = snapshot.clipboardDisabled }
            if clipboardEnabledVMs != snapshot.clipboardEnabled { clipboardEnabledVMs = snapshot.clipboardEnabled }
            if recordedParents != snapshot.recordedParents { recordedParents = snapshot.recordedParents }
            if inferredCloneSources != snapshot.inferredCloneSources { inferredCloneSources = snapshot.inferredCloneSources }
            if diskLayouts != snapshot.diskLayouts { diskLayouts = snapshot.diskLayouts }
            if allocatedStorage != snapshot.allocatedStorage { allocatedStorage = snapshot.allocatedStorage }

            let local = Set(snapshot.machines.filter(\.isLocal).map(\.key))
            let running = Set(snapshot.machines.filter { $0.isLocal && $0.Running }.map(\.key))
            // Forget a suspendable launch once its VM is seen to stop, not
            // before it has been seen to start.
            let stopped = runningNames.subtracting(running)
            for name in stopped where intelLaunches[name] != nil { intelLaunches[name] = nil }
            let inspected = snapshot.clipboardEnabled.union(snapshot.clipboardDisabled)
            let pending = suspendableRunningNames.subtracting(inspected).filter { local.contains($0) && !stopped.contains($0) }
            let suspendable = pending.union(snapshot.suspendable)
            if suspendableRunningNames != suspendable { suspendableRunningNames = suspendable }
            runningNames = running
            if !stopped.isEmpty { storage.stopped(stopped, self) }

            nativeDetailNames = Set(snapshot.details.keys)
            fetchedDetails = fetchedDetails.filter { local.contains($0.key) && snapshot.details[$0.key] == nil }
            let details = snapshot.details.merging(fetchedDetails) { read, _ in read }
            if detailsByName != details { detailsByName = details }
        }
        if selectedID == nil || !machines.contains(where: { $0.id == selectedID }) {
            let first = machines.first(where: \.isLocal)?.id ?? machines.first?.id
            if selectedID != first { selectedID = first }
        }
        if !hasLoadedInventory { hasLoadedInventory = true }
    }

    // MARK: Monitoring

    /// Starts keeping the library current. Polling runs only while the app is on screen.
    func startMonitoring() {
        storage.monitor(self)
        guard monitorObservers.isEmpty else { return }
        for name in [NSApplication.didChangeOcclusionStateNotification,
                     NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            monitorObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.updateMonitoring() }
            })
        }
        refresh()
        updateMonitoring()
    }

    private func updateMonitoring() {
        setPolling(NSApplication.shared.isActive || NSApplication.shared.occlusionState.contains(.visible))
    }

    /// Polls and watches the VM folder while the app is on screen, and does
    /// neither otherwise.
    func setPolling(_ onScreen: Bool) {
        guard onScreen else {
            pollTimer?.invalidate()
            pollTimer = nil
            directoryWatcher?.cancel()
            directoryWatcher = nil
            return
        }
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        // Nothing was watched while hidden, so catch up with Tart too unless it just answered.
        if Date().timeIntervalSince(lastBackgroundRefresh) >= 10 { requestFullRefresh() }
        tick()
    }

    private func tick() {
        watchVMDirectory()
        refreshLocalState()
        // Tart's listing and the registry check start processes; once a minute is enough.
        if Date().timeIntervalSince(lastBackgroundRefresh) >= 60 { requestFullRefresh() }
    }

    private func watchVMDirectory() {
        guard directoryWatcher == nil else { return }
        // Tart creates this folder with its first VM; until then each tick retries.
        let descriptor = open(CloneInference.vmRoot.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let source else { return }
            let replaced = !source.data.isDisjoint(with: [.rename, .delete])
            Task { @MainActor in self?.vmDirectoryChanged(source, replaced: replaced) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        directoryWatcher = source
    }

    private func vmDirectoryChanged(_ source: DispatchSourceFileSystemObject, replaced: Bool) {
        if replaced, directoryWatcher === source {
            source.cancel()
            directoryWatcher = nil
        }
        refreshLocalState()
        // One clone or delete makes several changes; ask Tart once they settle.
        directoryDebounce?.cancel()
        directoryDebounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.requestFullRefresh()
        }
    }

    func refreshRegistryRuntime() {
        guard !registryRuntimeBusy, !inspectingRegistry else { return }
        inspectingRegistry = true
        DispatchQueue.global(qos: .utility).async {
            let status = NativeRegistry.inspect()
            DispatchQueue.main.async {
                self.inspectingRegistry = false
                // A start or stop that began meanwhile reports its own, newer status.
                guard !self.registryRuntimeBusy else { return }
                self.applyRegistryStatus(status)
            }
        }
    }

    func startRegistry() { changeRegistryState(start: true) }
    func stopRegistry() { changeRegistryState(start: false) }

    func setKeepRegistryRunning(_ enabled: Bool) {
        guard !registryRuntimeBusy, preparingLinks.isEmpty else { return }
        registryRuntimeBusy = true
        if enabled { registryProxy.stop() }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let status: NativeRegistryStatus
                if enabled {
                    status = NativeRegistry.start()
                    guard status.state == .running else {
                        throw BackgroundRegistry.Error.launchctl(status.message ?? "Local registry did not start.")
                    }
                    try BackgroundRegistry.enable()
                } else {
                    try BackgroundRegistry.disable()
                    status = NativeRegistry.inspect()
                }
                DispatchQueue.main.async {
                    self.preferences.keepRegistryRunning = enabled
                    self.savePreferences()
                    self.applyRegistryStatus(status)
                }
            } catch {
                let status = NativeRegistry.inspect()
                DispatchQueue.main.async {
                    self.applyRegistryStatus(status)
                    self.registryError = error.localizedDescription
                }
            }
        }
    }

    private func changeRegistryState(start: Bool) {
        guard !registryRuntimeBusy, preparingLinks.isEmpty else { return }
        registryRuntimeBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let status = start ? NativeRegistry.start() : NativeRegistry.stop()
            DispatchQueue.main.async { self.applyRegistryStatus(status) }
        }
    }

    private func applyRegistryStatus(_ status: NativeRegistryStatus) {
        if registryRuntime != status { registryRuntime = status }
        if registryRuntimeBusy { registryRuntimeBusy = false }
        if status.state == .running {
            registryError = status.message
            if status.message != nil { return }
            do {
                if preferences.keepRegistryRunning == true { registryProxy.stop() }
                else { try registryProxy.start(socketPath: NativeRegistry.socketPath) }
                // The catalog request below clears or replaces any earlier error.
                refreshRegistry()
            } catch {
                registryError = "Could not open localhost:5001: \(error.localizedDescription)"
            }
        } else {
            registryProxy.stop()
            registryRequestID += 1
            if refreshingRegistry { refreshingRegistry = false }
            let message = status.message.flatMap { $0.isEmpty ? nil : $0 } ?? "Registry is stopped."
            if registryError != message { registryError = message }
            if !registryContainers.isEmpty { registryContainers = [] }
            if !registryImages.isEmpty {
                registryImages = []
                rebuildImages()
            }
        }
    }

    func refreshRegistry() {
        guard !refreshingRegistry else { return }
        refreshingRegistry = true
        registryRequestID += 1
        let requestID = registryRequestID
        Task {
            do {
                let catalog = try await RegistryCatalog.list(session: registrySession)
                guard requestID == registryRequestID else { return }
                let containers = catalog.filter(\.isContainer)
                if containers != registryContainers { registryContainers = containers }
                let images = catalog.filter { !$0.isContainer }
                if registryImages != images {
                    registryImages = images
                    rebuildImages()
                }
                if registryError != nil { registryError = nil }
            } catch {
                guard requestID == registryRequestID else { return }
                if !registryContainers.isEmpty { registryContainers = [] }
                if !registryImages.isEmpty {
                    registryImages = []
                    rebuildImages()
                }
                let message = registryRuntime.state == .running
                    ? "The container is running, but localhost:5001 cannot reach its Unix socket. \(error.localizedDescription)"
                    : error.localizedDescription
                if registryError != message { registryError = message }
            }
            refreshingRegistry = false
        }
    }

    private func rebuildImages() {
        imageRequestID += 1
        let requestID = imageRequestID
        let cachedVMs = enrichedMachines.filter { !$0.isLocal }
        let published = registryImages
        DispatchQueue.global(qos: .utility).async {
            let images = ImageLibrary.group(cachedVMs: cachedVMs, registryImages: published)
            DispatchQueue.main.async {
                guard requestID == self.imageRequestID, self.libraryImages != images else { return }
                self.libraryImages = images
            }
        }
    }

    /// Details come from each VM's config file as part of every inventory pass.
    /// This asks Tart only about a VM it lists but whose config could not be read here.
    func loadDetails() {
        guard hasLoadedInventory, let vm = selectedVM, vm.isTart,
              !nativeDetailNames.contains(vm.Name), !fetchingDetails.contains(vm.Name) else { return }
        guard startingVMs.isEmpty, !storageBusy else { inspectionDeferred = true; return }
        fetchingDetails.insert(vm.Name)
        let name = vm.Name
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try VMInventory.details(name: name) }
            }.value
            fetchingDetails.remove(name)
            switch result {
            case .success(let details):
                guard !nativeDetailNames.contains(name) else { return }
                fetchedDetails[name] = details
                if detailsByName[name] != details { detailsByName[name] = details }
            case .failure(let error):
                if selectedVM?.Name == name { errorMessage = error.localizedDescription }
            }
        }
    }

    private func finishStartup(_ name: String, token: UUID) {
        guard startingVMs[name] == token else { return }
        startingVMs[name] = nil
        finishMac(name)
        if startingVMs.isEmpty && inspectionDeferred {
            inspectionDeferred = false
            tartRefresh.request()
        }
    }

    private func launchAfterInspection(_ arguments: [String], bridge: ToolBridge?, portSession: VMPortSession?,
                                       onLaunch: ((pid_t) -> Void)?, completion: ((Bool) -> Void)?) {
        guard let name = arguments.last, startingVMs[name] == nil else {
            bridge?.close()
            portSession?.stop()
            completion?(false)
            return
        }
        let token = UUID()
        startingVMs[name] = token
        let identity = Self.identity(name)
        busyCount += 1
        Task { [self] in
            defer { busyCount -= 1 }
            // Drain an existing list/get before opening the VM. A hung inspector
            // should produce a retryable error, never an unsafe concurrent boot.
            let deadline = ContinuousClock.now + .seconds(20)
            while !tartRefresh.isIdle || !localRefresh.isIdle || !fetchingDetails.isEmpty {
                if ContinuousClock.now >= deadline {
                    bridge?.close()
                    portSession?.stop()
                    finishStartup(name, token: token)
                    errorMessage = "Tart is still inspecting disks. Try starting the VM again after refresh finishes."
                    completion?(false)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard Self.identity(name) == identity, golden.image(name) == nil, promoting != name else {
                bridge?.close()
                portSession?.stop()
                finishStartup(name, token: token)
                errorMessage = "The selected VM changed. Refresh before starting."
                completion?(false)
                return
            }
            // Another program can start a guest while disk inspection drains.
            if let item = activeMac, item.name == name, item.identity != nil {
                let current = macProbe()
                if current.full || current.names.contains(name) {
                    bridge?.close()
                    portSession?.stop()
                    macQueue.insert(item, at: 0)
                    finishStartup(name, token: token)
                    completion?(false)
                    return
                }
            }
            let launchError = TartProcess.launchVM(arguments, onStart: onLaunch) { result in
                bridge?.close()
                portSession?.stop()
                if let portSession, self.vmPorts[name] === portSession { self.vmPorts[name] = nil }
                self.record(result)
                let retrying = self.startingVMs[name] == token && self.retryMacIfFull(result, name: name)
                if !result.succeeded && !retrying { self.errorMessage = result.vmLaunchError }
                self.suspendableRunningNames.remove(name)
                self.cleanQuickGuest(name)
                self.refresh()
                self.finishStartup(name, token: token)
            }
            if let launchError {
                bridge?.close()
                portSession?.stop()
                finishStartup(name, token: token)
                record(launchError)
                errorMessage = launchError.vmLaunchError
                completion?(false)
            } else {
                record(CommandResult(arguments: arguments, output: "Tart started. Waiting for the VM.", status: 0))
                // The config lock precedes Virtualization opening the disk.
                // Allow startup to settle before resuming full inspections.
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    self?.finishStartup(name, token: token)
                }
                for delay in [0.3, 0.8, 1.5, 3.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        guard self?.startingVMs[name] == token else { return }
                        self?.refreshLocalState()
                    }
                }
                completion?(true)
            }
        }
    }

    func runAdvanced(_ arguments: [String]) {
        if let command = arguments.first, ["delete", "rename"].contains(command),
           arguments.dropFirst().contains(where: { name in
               preferences.machines.contains { $0.value.snapshot != nil && $0.key.caseInsensitiveCompare(name) == .orderedSame }
           }) {
            errorMessage = "Use the VM menu to rename or delete a Clone so its history stays linked."
            return
        }
        if let problem = golden.commandProblem(arguments, advanced: true) {
            errorMessage = problem
            return
        }
        if arguments.first == "run", let name = arguments.last,
           VMIdentity.operatingSystem(name: name) == "darwin", let id = Self.identity(name) {
            submitMac(name, action: "Start", identity: id) { store in
                if let issue = store.golden.commandProblem(arguments, advanced: true) { store.errorMessage = issue; return }
                store.run(arguments)
            }
        } else if arguments.first == "create", arguments.count > 1, !arguments.contains("--linux"),
                  !arguments[1].hasPrefix("-") {
            submitMac(arguments[1], action: "Install") { store in
                if let issue = store.golden.commandProblem(arguments, advanced: true) { store.errorMessage = issue; return }
                store.beginCreation(arguments[1])
                store.run(arguments) { store.endCreation($0) }
            }
        } else { run(arguments) }
    }

    func run(_ arguments: [String], refreshAfter: Bool = true, completion: ((Bool) -> Void)? = nil) {
        run(arguments, refreshAfter: refreshAfter, onLaunch: nil, completion: completion)
    }

    private func run(_ arguments: [String], refreshAfter: Bool = true, bridge: ToolBridge? = nil, portSession: VMPortSession? = nil, onLaunch: ((pid_t) -> Void)?, completion: ((Bool) -> Void)? = nil) {
        guard !arguments.isEmpty else { return }
        if storageBusy {
            bridge?.close()
            portSession?.stop()
            errorMessage = "Finish storage maintenance first."
            completion?(false)
            return
        }
        if let issue = goldenProblem ?? golden.commandProblem(arguments) ?? (promoting == nil ? nil : "Wait for Golden Image verification to finish.") {
            errorMessage = issue
            bridge?.close()
            portSession?.stop()
            completion?(false)
            return
        }
        if !preparingLinks.isEmpty && ["prune","delete","push","pull"].contains(arguments[0]) {
            errorMessage = "Wait for Linked Clone preparation to finish."
            completion?(false)
            return
        }
        if arguments[0] == "prune" || (arguments[0] == "delete" && arguments.dropFirst().contains(where: { $0.contains("/") })) {
            let root = CloneInference.vmRoot
            guard !golden.images.contains(where: { image in
                guard FileManager.default.fileExists(atPath: goldenVault.seedFolder(image).path) else { return false }
                guard arguments[0] == "delete", let pin = LinkedBase.known(image, preferences.machines[image.key]) else { return true }
                return arguments.dropFirst().contains { $0 == pin.pin || $0.hasPrefix(RegistryImage.host + "/" + pin.repository + ":") }
            }) else {
                errorMessage = "Keep Tart cache files while Golden Images have prepared Linked Clones. You can release unused registry space under Image Library → Storage."
                completion?(false)
                return
            }
            guard let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil),
                  dirs.filter({ !$0.lastPathComponent.hasPrefix(".") }).allSatisfy({
                      ToolCatalog.vm($0) != nil && VMDiskLayout.inspect(name: $0.lastPathComponent, root: root) == .standalone
                  }) else {
                errorMessage = "Keep cached images while a linked or unverified VM is present."
                completion?(false)
                return
            }
        }
        if arguments[0] == "login" {
            errorMessage = "Use Registry login in Tart commands to enter credentials securely."
            return
        }
        if arguments[0] == "run" {
            launchAfterInspection(arguments, bridge: bridge, portSession: portSession, onLaunch: onLaunch, completion: completion)
            return
        }
        busyCount += 1
        if let creating, arguments[0] == "set" {
            operation?.stage = "Configuring \(creating)…"
            operation?.progress = nil
        } else {
            beginOperation(creating.map { "Create • " + $0 } ?? "tart \(arguments[0])",
                           stage: creating == nil ? "Running…" : arguments[0] == "clone" ? "Cloning disk…" : "Preparing disk and installing…")
        }
        if completion == nil && ["list", "get", "ip", "pull"].contains(arguments[0]) {
            operation?.retryArguments = arguments
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = TartProcess.run(arguments) { chunk in
                DispatchQueue.main.async { self.updateOperationOutput(chunk) }
            }
            DispatchQueue.main.async {
                self.busyCount -= 1
                self.record(result)
                if arguments.first == "create", let name = self.creating, self.retryMacIfFull(result, name: name) {
                    self.creating = nil
                    self.operation = nil
                    self.finishMac(name)
                    return
                }
                if self.creating == nil { self.finishOperation(result.succeeded) }
                if !result.succeeded { self.errorMessage = result.output.isEmpty ? "Tart exited with status \(result.status)." : result.output }
                completion?(result.succeeded)
                if result.succeeded && refreshAfter { self.refresh() }
            }
        }
    }

    func beginCreation(_ name: String) {
        creating = name
        completedVM = nil
        beginOperation("Create • " + name,stage:"Beginning setup…")
    }

    func endCreation(_ success: Bool, key: String? = nil) {
        guard let name = creating else { return }
        creating = nil
        finishMac(name)
        let target = key ?? name
        if revealName == target { revealName = nil }
        completedVM = success ? target : nil
        finishOperation(success)
        operation?.stage = success ? "\(name) is ready in Local VMs" : "Couldn’t finish creating \(name)"
        logStorage("Create • " + name, operation?.stage ?? "",success)
        JobNotice.send("Create • " + name,success:success)
    }

    func endStorageInspection() {
        storageIsStale = true
        storageBusy = false
        inspectionDeferred = false
    }

    func waitForDiskReaders() async throws {
        let deadline = ContinuousClock.now + .seconds(25)
        while !tartRefresh.isIdle || !localRefresh.isIdle || !fetchingDetails.isEmpty {
            guard ContinuousClock.now < deadline else { throw PCError("Disk inspection is busy. Try again shortly.") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func beginOperation(_ title: String, stage: String) {
        pendingOutput = ""
        operation = OperationStatus(title: title, stage: stage)
    }

    private func updateOperationOutput(_ chunk: String) {
        guard operation?.finishedAt == nil else { return }
        pendingOutput += chunk
        guard !outputFlushScheduled else { return }
        outputFlushScheduled = true
        // A transfer prints many times a second; redraw at most five.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.flushOperationOutput() }
    }

    private func flushOperationOutput() {
        outputFlushScheduled = false
        guard !pendingOutput.isEmpty else { return }
        let output = pendingOutput
        pendingOutput = ""
        guard var status = operation, status.finishedAt == nil else { return }
        status.append(output: output)
        operation = status
    }

    func finishOperation(_ success: Bool) {
        flushOperationOutput()
        guard var status = operation else { return }
        status.finishedAt = Date()
        status.succeeded = success
        status.stage = success ? "Completed" : "Failed"
        operation = status
    }

    func retryOperation() {
        guard operation?.finishedAt != nil, operation?.succeeded == false,
              let arguments = operation?.retryArguments else { return }
        run(arguments)
    }

    func login(host: String, username: String, password: String, insecure: Bool, skipValidation: Bool) {
        var args = ["login", host, "--username", username, "--password-stdin"]
        if insecure { args.append("--insecure") }
        if skipValidation { args.append("--no-validate") }
        busyCount += 1
        DispatchQueue.global(qos: .userInitiated).async {
            let result = TartProcess.run(args, input: password + "\n")
            DispatchQueue.main.async {
                self.busyCount -= 1
                self.record(result)
                if !result.succeeded { self.errorMessage = result.redactedForActivity.output }
            }
        }
    }

    func sendFile(to vm: VM) {
        guard vm.isTart, vm.Running, !isBusy else { return }
        let panel = NSOpenPanel()
        panel.message = "Send regular files to the guest’s Tart Inbox. Existing files are kept."
        panel.allowsMultipleSelection = true
        panel.prompt = "Send to \(vm.Name)"
        guard panel.runModal() == .OK else { return }
        sendFiles(panel.urls, to: vm)
    }

    func sendFiles(_ files: [URL], to vm: VM, clipboardPID: pid_t? = nil) {
        guard vm.isTart, vm.Running, !isBusy, !files.isEmpty, files.allSatisfy(GuestTransfer.regular) else {
            errorMessage = "Choose regular files and a running Tart VM."
            return
        }
        busyCount += 1
        beginOperation("Send \(files.count) files to \(vm.Name)", stage: "Transferring…")
        Task {
            var failures = 0
            for (index, url) in files.enumerated() {
                if let clipboardPID, (try? GuestClipboard.session(vm.Name)) != clipboardPID {
                    failures += files.count - index
                    break
                }
                updateOperationOutput("\(index + 1) of \(files.count)")
                let result = await Task.detached(priority: .userInitiated) {
                    GuestTransfer.send(url, to: vm.Name)
                }.value
                if clipboardPID == nil { record(result) }
                if !result.succeeded { failures += 1 }
            }
            busyCount -= 1
            finishOperation(failures == 0)
            if failures > 0 { errorMessage = "\(failures) of \(files.count) transfers failed. Check the guest agent, file names and available space." }
        }
    }

    func start(_ vm: VM, headless: Bool = false, recovery: Bool = false, provisioning: GuestProvisioning? = nil) {
        if vm.isEmulated {
            if let pc = pcs[vm.key] { startPC(pc) }
            return
        }
        startNamedVM(vm.Name, headless: headless, recovery: recovery, provisioning: provisioning)
    }

    func setIntelApps(_ enabled: Bool, vm: VM, linux: Bool) {
        guard vm.isTart else { return }
        var settings = preferences.machines[vm.key] ?? VMPreferences()
        settings.setIntelApps(enabled, linux: linux)
        guard persistMachine(settings, for: vm) else { return }
        intelLaunches[vm.key] = nil
        if linux {
            settingsDrafts["\(vm.id)/\(SettingsSection.boot.rawValue)"]?.runOptions.rosettaTag = settings.runOptions?.rosettaTag ?? ""
        }
    }

    private(set) var pendingSkillChecks = Set<String>()

    func startNamedVM(_ name: String, headless: Bool = false, recovery: Bool = false,
                      provisioning: GuestProvisioning? = nil, first: Bool = false) {
        if VMIdentity.operatingSystem(name: name) == "darwin" {
            guard canModify(name), checkIdentity(name), let id = Self.identity(name) else { return }
            let title = recovery ? "Recovery" : provisioning != nil ? "First boot" : headless ? "Headless start" : "Start"
            submitMac(name, action: title, identity: id, first: first) { store in
                store.prepareNamedVM(name, headless: headless, recovery: recovery, provisioning: provisioning)
            }
        } else {
            prepareNamedVM(name, headless: headless, recovery: recovery, provisioning: provisioning)
        }
    }

    private func prepareNamedVM(_ name: String, headless: Bool, recovery: Bool, provisioning: GuestProvisioning?) {
        guard canModify(name), startingVMs[name] == nil, checkIdentity(name), !pendingSkillChecks.contains(name) else { return }
        guard !recovery, provisioning == nil,
              FileManager.default.fileExists(atPath:ToolCatalog.root.appendingPathComponent("skills/library.json").path),
              let target = ToolCatalog.vm(CloneInference.vmRoot.appendingPathComponent(name))
        else {
            launchNamedVM(name,headless:headless,recovery:recovery,provisioning:provisioning,skillMount:nil)
            return
        }
        pendingSkillChecks.insert(name)
        Task {
            defer {
                pendingSkillChecks.remove(name)
                if let item = activeMac, item.name == name { finishMacIfIdle(item.id) }
            }
            do {
                let mount = try await Task.detached(priority:.userInitiated) {
                    try SkillMount.resolve([target],resources:Bundle.main.resourceURL)
                }.value
                guard ToolCatalog.vm(CloneInference.vmRoot.appendingPathComponent(name)) == target, checkIdentity(name) else {
                    throw ContainerIssue("The selected VM changed. Refresh before starting.")
                }
                launchNamedVM(name,headless:headless,recovery:false,provisioning:nil,skillMount:mount)
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func launchNamedVM(_ name:String, headless:Bool, recovery:Bool, provisioning:GuestProvisioning?, skillMount:URL?) {
        let settings = preferences.machines[name] ?? VMPreferences()
        do {
            if let problem = settings.unavailableAttachment { errorMessage = problem; return }
            var options = settings.runOptions ?? VMRunOptions()
            if let problem = goldenVault.attachmentProblem(options, shares: settings.shares, catalog: golden) {
                errorMessage = problem
                return
            }
            let os = operatingSystems[name] ?? VMIdentity.operatingSystem(name: name)
            if os == "darwin" { options.rosettaTag = "" }
            let tag = options.rosettaTag.trimmingCharacters(in: .whitespacesAndNewlines)
            var args = try options.arguments(
                vmName: name, shares: settings.shares, headless: headless, recovery: recovery
            )
            if let provisioning {
                if let problem = provisioning.problem {
                    errorMessage = problem
                    return
                }
                args.insert(contentsOf: ["--provisioning-opts", provisioning.tartValue], at: args.count - 1)
            }
            let bindings = try PortBinding.plan(recovery ? [] : options.forwards)
            try PortBinding.checkAvailable(bindings)
            let sharing = options.sharedPackages && !recovery && provisioning == nil
            var session = bindings.isEmpty && !sharing ? nil : VMPortSession()
            if sharing {
                guard options.network == .shared, !options.suspendable,
                      !settings.shares.contains(where: { $0.name == "KilnPackages" }) else {
                    throw ContainerIssue("Package sharing needs Shared networking, suspension off and the KilnPackages share name available.")
                }
                let packages = try PackageSession(resources: Bundle.main.resourceURL)
                session?.packages = packages
                args.insert(contentsOf: ["--dir", "KilnPackages:" + packages.directory.path + ":ro"], at: args.count - 1)
            }
            if let mount = skillMount {
                guard !options.suspendable, !settings.shares.contains(where: { $0.name.lowercased() == "kilnskills" }) else {
                    throw ContainerIssue("Skill sharing needs suspension off and the KilnSkills share name available.")
                }
                args.insert(contentsOf: ["--dir", "KilnSkills:" + mount.path + ":ro"], at: args.count-1)
            }
            var bridge: ToolBridge?
            if !recovery, provisioning == nil, let target = ToolCatalog.vm(CloneInference.vmRoot.appendingPathComponent(name)),
               let session = try ToolBridge.open([target]) {
                guard !settings.shares.contains(where: { $0.name == "StudioMCP" }), !options.suspendable else {
                    session.close()
                    throw ContainerIssue("MCP requires the StudioMCP share name and a non-suspendable VM.")
                }
                bridge = session
                args.insert(contentsOf: ["--dir", "StudioMCP:" + session.directory.path], at: args.count-1)
            }
            if let bridge, bridge.wantsHTTP, options.network == .shared {
                if session == nil { session = VMPortSession() }
                session?.tools = bridge
            }
            run(args, bridge:bridge, portSession: session, onLaunch: { [self] pid in
                if let session {
                    session.links = Dictionary(uniqueKeysWithValues: options.forwards.map { ($0.host, $0.linkKind) })
                    self.vmPorts[name] = session
                    session.start(name: name, pid: pid, bridged: options.network == .bridged, bindings: bindings) { [weak self] error in
                        guard let self, self.vmPorts[name] === session else { return }
                        self.objectWillChange.send()
                        if let error { self.errorMessage = error }
                    }
                }
                guard !recovery, settings.intelApps == true, os == "darwin" || (os == "linux" && !tag.isEmpty) else { return }
                self.prepareIntelApps(name: name, pid: pid, linux: os == "linux", tag: tag)
            }) { success in
                if success && settings.runOptions?.suspendable == true { self.suspendableRunningNames.insert(name) }
                if success, !headless, !recovery, provisioning == nil,
                   settings.credentialID != nil, settings.signInOnConnect != false {
                    self.signInAfterStart(name: name)
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func setArtwork(_ choice: ArtworkChoice, image: ArtworkLibrary.Prepared?, fit: Bool, for vm: VM) throws {
        guard canModify(vm.key), machines.contains(where: { $0.isLocal && $0.id == vm.id }) else {
            throw ArtworkLibrary.ArtworkError.unavailableVM
        }
        preferences = try artworkLibrary.replacing(name: vm.key, in: preferences, choice: choice,
                                                   image: image, fit: fit, save: writePreferences)
    }

    func toggleFavorite(_ vm: VM) {
        var settings = preferences.machines[vm.key] ?? VMPreferences()
        settings.favorite = settings.favorite != true
        _ = persistMachine(settings, for: vm)
    }

    func nameProblem(_ name: String) -> String? {
        if isQueued(name.trimmingCharacters(in: .whitespacesAndNewlines)) { return "That name is already queued." }
        return LibraryDrop.importNameValidation(name, existing: Set(machines.filter(\.isLocal).map(\.Name) + golden.images.map(\.name)))
    }

    func supportsStacking(_ name: String) -> Bool {
        operatingSystems[name] == "darwin" && diskLayouts[name] == .standalone
    }

    func clone(source: String, as name: String, mode: CloneDiskMode, allowHTTP: Bool = false, includeShares: Bool = false, completion: ((Bool) -> Void)? = nil) {
        if let problem = nameProblem(name) { errorMessage = problem; completion?(false); return }
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if diskLayouts[trimmedSource] == .stacked {
            errorMessage = "Convert this Linked Clone to an independent disk in Review Storage first."
            completion?(false)
            return
        }
        let origin = golden.image(trimmedSource)
        if let image = origin, !goldenVault.isIntact(image) {
            errorMessage = "The Golden Image has changed. Restore a copy from version history."
            completion?(false)
            return
        }
        if machines.contains(where: { $0.isTart && $0.Name == trimmedSource }), !checkIdentity(trimmedSource) {
            completion?(false)
            return
        }
        if mode == .stacked, let localVM = machines.first(where: { $0.isTart && $0.Name == trimmedSource }) {
            cloneLocalStacked(localVM, as: name, includeShares: includeShares, completion: completion)
            return
        }
        let request = CloneRequest(source: source, name: name, mode: mode, allowHTTP: allowHTTP)
        let arguments: [String]
        do { arguments = try request.arguments() }
        catch { errorMessage = error.localizedDescription; completion?(false); return }
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        run(arguments) { success in
            if success {
                let base = self.preferences.machines[source] ?? VMPreferences()
                self.preferences.machines[target] = base.cloneSettings(
                    source: source, pinnedImage: mode == .stacked && source.contains("@sha256:") ? source : nil,
                    includeShares: includeShares)
                self.preferences.machines[target]?.machineIdentity = Self.identity(target)
                if mode == .standalone, let origin, self.golden.image(source) == origin,
                   self.goldenVault.isIntact(origin) {
                    self.preferences.machines[target]?.snapshot = SnapshotOrigin(origin)
                }
                if self.creating == nil { self.revealName = target }
                guard self.savePreferences() else { completion?(false); return }
            }
            completion?(success)
        }
    }

    private func cloneLocalStacked(_ vm: VM, as name: String, includeShares: Bool, completion: ((Bool) -> Void)?) {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busyCount == 0, creating == nil || creating == target else {
            errorMessage = "Wait for the current Tart operation to finish."
            completion?(false)
            return
        }
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else {
            errorMessage = CloneInputError.unsupportedHost.localizedDescription
            completion?(false)
            return
        }
        guard vm.State.lowercased() == "stopped" else {
            errorMessage = "Stop \(vm.Name) before creating a linked clone from it."
            completion?(false)
            return
        }
        guard preparingLinks.isEmpty, !storageBusy, goldenProblem == nil else {
            errorMessage = "Wait for preparation or storage maintenance to finish and check the Golden Image catalog."
            completion?(false)
            return
        }
        if let image = golden.image(vm.key) {
            clonePrepared(image, target: target, includeShares: includeShares, completion: completion)
            return
        }
        guard (try? goldenVault.load().image(vm.key) == nil) == true else {
            errorMessage = "Refresh the Golden Image catalog before cloning."
            completion?(false)
            return
        }
        let plan = LocalStackedClonePlan(sourceName: vm.Name)
        busyCount += 1
        stopAfterCurrentCloneStep = false
        beginOperation("Create linked clone", stage: "Checking source VM…")
        updateCloneStage("Checking source VM…")
        Task {
            var success = false
            defer {
                busyCount -= 1
                cloneWorkflowStage = nil
                finishOperation(success)
                completion?(success)
                if success { refresh() }
            }

            let getResult = await Task.detached(priority: .userInitiated) {
                TartProcess.run(["get", vm.Name, "--format", "json"])
            }.value
            record(getResult)
            guard getResult.succeeded,
                  let data = getResult.output.data(using: .utf8),
                  let details = try? JSONDecoder().decode(VMDetails.self, from: data),
                  details.OS.lowercased() == "darwin", details.State.lowercased() == "stopped" else {
                errorMessage = getResult.succeeded
                    ? "A linked base must be a stopped macOS VM."
                    : getResult.output
                return
            }

            guard VMDiskLayout.inspect(name: vm.Name) == .standalone else {
                errorMessage = "A linked clone needs a standalone macOS base image."
                return
            }

            updateCloneStage("Checking whether the base image changed…")
            let fingerprint: String
            do {
                fingerprint = try await Task.detached(priority: .userInitiated) {
                    try LocalVMRevision.fingerprint(name: vm.Name)
                }.value
            } catch {
                errorMessage = "Could not read the local VM disk: \(error.localizedDescription)"
                return
            }
            guard continueClone() else { return }

            updateCloneStage("Starting local registry…")
            do { try await ensureLocalRegistry() }
            catch { errorMessage = error.localizedDescription; return }
            guard continueClone() else { return }

            var repository = plan.repository
            var digest: String?
            if let saved = preferences.machines[vm.key],
               saved.publishedImageFingerprint == fingerprint,
               let savedDigest = saved.publishedImageDigest {
                updateCloneStage("Checking existing OCI base…")
                let parsed = OCIImageReference(saved.publishedImageReference ?? plan.imageReference)
                if parsed?.host == RegistryImage.host { repository = parsed?.repository ?? plan.repository }
                let available = try? await RegistryCatalog.manifestDigest(
                    repository: repository, reference: savedDigest, session: registrySession
                )
                if available == savedDigest {
                    digest = savedDigest
                }
            }
            if digest == nil {
                updateCloneStage("Checking cached published bases…")
                let availableImages = (try? await RegistryCatalog.list(session: registrySession)) ?? registryImages
                let candidates = ImageLibrary.group(cachedVMs: machines.filter { !$0.isLocal }, registryImages: availableImages)
                for candidate in candidates where candidate.isPublished && candidate.isCached && candidate.host == RegistryImage.host {
                    guard let candidateDigest = candidate.digest else { continue }
                    let candidateRoot = ImageLibrary.cacheRoot
                        .appendingPathComponent(candidate.host.replacingOccurrences(of: ":", with: "%3A"))
                        .appendingPathComponent(candidate.repository)
                    let candidateFingerprint = try? await Task.detached(priority: .utility) {
                        try LocalVMRevision.fingerprint(name: candidateDigest, root: candidateRoot)
                    }.value
                    guard candidateFingerprint == fingerprint else { continue }
                    let available = try? await RegistryCatalog.manifestDigest(
                        repository: candidate.repository, reference: candidateDigest, session: registrySession
                    )
                    guard available == candidateDigest else { continue }
                    digest = candidateDigest
                    repository = candidate.repository
                    var sourceSettings = preferences.machines[vm.key] ?? VMPreferences()
                    sourceSettings.publishedImageFingerprint = fingerprint
                    sourceSettings.publishedImageDigest = digest
                    sourceSettings.machineIdentity = Self.identity(vm.key)
                    sourceSettings.publishedImageReference = candidate.preferredReference
                    preferences.machines[vm.key] = sourceSettings
                    savePreferences()
                    break
                }
            }
            if digest == nil {
                updateCloneStage("Publishing base image…")
                let pushResult = await Task.detached(priority: .userInitiated) {
                    TartProcess.run(plan.pushArguments) { chunk in
                        DispatchQueue.main.async { self.updateOperationOutput(chunk) }
                    }
                }.value
                record(pushResult)
                guard pushResult.succeeded else {
                    errorMessage = pushResult.output.isEmpty ? "Could not publish the base image." : pushResult.output
                    return
                }
                guard continueClone() else { return }
                refreshRegistry()

                updateCloneStage("Resolving immutable image digest…")
                do { digest = try await RegistryCatalog.manifestDigest(repository: plan.repository, reference: "base", session: registrySession) }
                catch {
                    errorMessage = "Base image was published, but its digest could not be read: \(error.localizedDescription)"
                    return
                }
                var sourceSettings = preferences.machines[vm.key] ?? VMPreferences()
                sourceSettings.publishedImageFingerprint = fingerprint
                sourceSettings.publishedImageDigest = digest
                sourceSettings.machineIdentity = Self.identity(vm.key)
                sourceSettings.publishedImageReference = plan.imageReference
                preferences.machines[vm.key] = sourceSettings
                savePreferences()
            }
            guard let digest else { return }
            guard continueClone() else { return }
            let pinnedReference = "\(RegistryImage.host)/\(repository)@\(digest)"
            let cloneArguments: [String]
            do {
                cloneArguments = try CloneRequest(source: pinnedReference, name: target, mode: .stacked, allowHTTP: true).arguments()
            } catch {
                errorMessage = error.localizedDescription
                return
            }

            updateCloneStage("Creating linked clone…")
            let cloneResult = await Task.detached(priority: .userInitiated) {
                TartProcess.run(cloneArguments) { chunk in
                    DispatchQueue.main.async { self.updateOperationOutput(chunk) }
                }
            }.value
            record(cloneResult)
            guard cloneResult.succeeded else {
                errorMessage = cloneResult.output.isEmpty ? "Could not create the linked clone." : cloneResult.output
                return
            }

            let base = preferences.machines[vm.key] ?? VMPreferences()
            preferences.machines[target] = base.cloneSettings(
                source: vm.Name, pinnedImage: pinnedReference, includeShares: includeShares)
            preferences.machines[target]?.machineIdentity = Self.identity(target)
            if creating == nil { revealName = target }
            guard savePreferences() else { return }
            success = true
        }
    }

    func updateCloneStage(_ stage: String) {
        cloneWorkflowStage = stage
        operation?.stage = stage
    }

    func continueClone() -> Bool {
        guard !stopAfterCurrentCloneStep else {
            errorMessage = "Stopped before creating the clone. Any completed base publication remains available."
            return false
        }
        return true
    }

    func ensureLocalRegistry() async throws {
        guard !registryRuntimeBusy else { throw PCError("The registry is changing state. Try again shortly.") }
        registryRuntimeBusy = true
        let status = await Task.detached(priority: .userInitiated) { NativeRegistry.start() }.value
        applyRegistryStatus(status)
        guard status.state == .running, registryError == nil else {
            throw PCError(registryError ?? status.message ?? "Could not start the local registry.")
        }
        for attempt in 0..<5 {
            do {
                try await RegistryCatalog.ping(session: registrySession)
                registryError = nil
                return
            } catch {
                if attempt < 4 { try await Task.sleep(nanoseconds: 500_000_000) }
            }
        }
        throw PCError("The registry started but did not respond on localhost:5001.")
    }

    func publish(_ vm: VM, plan: LocalPublication) async throws -> String {
        let target = plan.image
        let version = golden.image(vm.key)
        guard vm.isTart, !isBusy, !storageBusy, !registryRuntimeBusy, preparingLinks.isEmpty, !isQueued(vm.key),
              startingVMs[vm.key] == nil, goldenProblem == nil, temporaryGuests[vm.key] == nil,
              let identity = Self.identity(vm.key), checkIdentity(vm.key) else {
            throw PCError("Wait for active operations and check the VM identity.")
        }
        func checkSource() throws {
            guard Self.identity(vm.key) == identity, try VMInventory.state(at: goldenVault.cloneFolder(vm)) == "stopped",
                  try goldenVault.load().image(vm.key) == version,
                  version.map(goldenVault.isIntact) ?? true else {
                throw PCError("The source changed or is in use. Check the VM and shut it down first.")
            }
        }
        try checkSource()
        busyCount += 1
        defer { busyCount -= 1 }
        beginOperation("Publish · " + vm.Name, stage: "Starting the local registry…")
        do {
            try await ensureLocalRegistry()
            operation?.stage = "Checking the destination…"
            try await plan.checkAvailable(session: registrySession)
            try checkSource()
            operation?.stage = "Publishing " + target.reference
            let result = await Task.detached(priority: .userInitiated) {
                TartProcess.run(plan.arguments(for: vm.Name, cache: version?.supportsLinked == true)) { chunk in
                    DispatchQueue.main.async { self.updateOperationOutput(chunk) }
                }
            }.value
            record(result)
            guard result.succeeded else {
                throw PCError(result.output.isEmpty ? "Tart could not publish the VM." : String(result.redactedForActivity.output.suffix(700)))
            }
            operation?.stage = "Verifying the published image…"
            // A catalog request started during startup may predate the push.
            registryRequestID += 1
            refreshingRegistry = false
            defer { refreshRegistry() }
            let digest: String
            do { digest = try await RegistryCatalog.manifestDigest(for: target, session: registrySession) }
            catch { throw PCError("Upload completed, but verification failed. " + error.localizedDescription) }
            try checkSource()
            let pin = RegistryImage.host + "/" + target.repository + "@" + digest
            var saved = preferences.machines[vm.key] ?? VMPreferences()
            var publications = saved.explicitPublications ?? [:]
            publications[target.reference] = digest
            saved.explicitPublications = publications
            if let version {
                var links = saved.goldenPublications ?? [:]
                links[pin] = version.id
                saved.goldenPublications = links
                saved.publishedImageReference = target.reference
                saved.publishedImageDigest = digest
                saved.publishedImageFingerprint = version.digest
            }
            saved.machineIdentity = identity
            try persistPublication(saved, key: vm.key)
            var verified = target
            verified.digest = digest
            registryImages.removeAll { $0.reference == target.reference }
            registryImages.append(verified)
            rebuildImages()
            finishOperation(true)
            operation?.detail = "Verified " + pin
            return pin
        } catch {
            finishOperation(false)
            operation?.detail = error.localizedDescription
            throw error
        }
    }

    func persistPublication(_ saved: VMPreferences, key: String) throws {
        var next = preferences
        next.machines[key] = saved
        do { try writePreferences(next) }
        catch { throw PCError("Published, but the source link could not be saved. " + error.localizedDescription) }
        preferences = next
    }

    func rename(_ vm: VM, to name: String) {
        guard canModify(vm.key), temporaryGuests[vm.key] == nil else { return }
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = nameProblem(target) { errorMessage = problem; return }
        if vm.isEmulated {
            guard var pc = pcs[vm.key] else { return }
            pc.name = target
            savePC(pc)
            return
        }
        run(["rename", vm.Name, target]) { success in
            if success {
                self.preferences.machines[target] = self.preferences.machines.removeValue(forKey: vm.Name)
                self.preferences.machines[target]?.machineIdentity = Self.identity(target)
                for (name, var settings) in self.preferences.machines where settings.cloneSource == vm.Name {
                    settings.cloneSource = target
                    self.preferences.machines[name] = settings
                }
                self.savePreferences()
                if self.creating == nil { self.revealName = target }
            }
        }
    }

    func delete(_ vm: VM) {
        if let issue = checkpointRemovalIssue(vm) { errorMessage = issue; return }
        guard canModify(vm.key), temporaryGuests[vm.key] == nil else { return }
        if vm.isEmulated {
            guard let pc = pcs[vm.key] else { return }
            do {
                try requireStopped(pc)
                try FileManager.default.trashItem(at: pcStorage.directory(pc.id), resultingItemURL: nil)
                let previous = preferences.machines.removeValue(forKey: vm.key)
                if savePreferences() { artworkLibrary.removeIfUnused(previous?.artworkID, in: preferences) }
                refreshLocalState()
            } catch { errorMessage = error.localizedDescription }
            return
        }
        run(["delete", vm.Name]) { success in
            if success {
                let previous = self.preferences.machines.removeValue(forKey: vm.Name)
                self.preferences.pendingAccess?[vm.Name] = nil
                if self.savePreferences() {
                    self.artworkLibrary.removeIfUnused(previous?.artworkID, in: self.preferences)
                }
            }
        }
    }

    @discardableResult
    func saveShares(_ shares: [SharedDirectory], for vm: VM) -> Bool {
        var value = preferences.machines[vm.key] ?? VMPreferences()
        value.shares = shares
        return persistMachine(value, for: vm)
    }

    @discardableResult
    func saveMetadata(displayName: String, note: String, purpose: String, for vm: VM) -> Bool {
        var value = preferences.machines[vm.key] ?? VMPreferences()
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        value.displayName = name.isEmpty ? nil : name
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        value.note = cleanNote.isEmpty ? nil : cleanNote
        let cleanPurpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        value.purpose = cleanPurpose.isEmpty ? nil : cleanPurpose
        return persistMachine(value, for: vm)
    }

    @discardableResult
    func saveRunOptions(_ options: VMRunOptions, for vm: VM) -> Bool {
        do { _ = try options.arguments(vmName: vm.Name, shares: preferences.machines[vm.key]?.shares ?? []) }
        catch { errorMessage = error.localizedDescription; return false }
        var value = preferences.machines[vm.key] ?? VMPreferences()
        if (value.runOptions?.rosettaTag ?? "") != options.rosettaTag, operatingSystems[vm.key] == "linux" {
            value.intelApps = !options.rosettaTag.isEmpty
        }
        value.runOptions = options
        return persistMachine(value, for: vm)
    }

    @discardableResult
    func saveDisplayRefit(_ enabled: Bool, for vm: VM) -> Bool {
        var value = preferences.machines[vm.key] ?? VMPreferences()
        value.displayRefit = enabled
        return persistMachine(value, for: vm)
    }

    func setCloneSource(_ source: String, for vm: VM) {
        guard preferences.machines[vm.key]?.snapshot == nil, preferences.machines[vm.key]?.stackedGoldenID == nil,
              temporaryGuests[vm.key] == nil else { return }
        var value = preferences.machines[vm.key] ?? VMPreferences()
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        value.cloneSource = trimmed.isEmpty ? nil : trimmed
        // Editing the family label does not change the physical backing image.
        value.suppressCloneInference = trimmed.isEmpty
        _ = persistMachine(value, for: vm)
    }

    private func persistMachine(_ value: VMPreferences, for vm: VM) -> Bool {
        guard canModify(vm.key) else { return false }
        let previous = preferences.machines[vm.key]
        var value = value
        if vm.isTart {
            guard checkIdentity(vm.Name) else { return false }
            value.machineIdentity = Self.identity(vm.Name)
        }
        preferences.machines[vm.key] = value
        guard savePreferences() else { preferences.machines[vm.key] = previous; return false }
        return true
    }

    @discardableResult
    func savePreferences() -> Bool {
        do { try writePreferences(preferences); return true }
        catch { errorMessage = "Could not save library settings: \(error.localizedDescription)"; return false }
    }

    func record(_ result: CommandResult) {
        let safe = result.redactedForActivity
        activity.insert(ActivityEntry(arguments: safe.arguments, output: String(safe.output.suffix(65_536)), status: safe.status), at: 0)
        if activity.count > 100 { activity.removeLast() }
    }
}
