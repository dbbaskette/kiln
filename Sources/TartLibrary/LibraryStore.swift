import AppKit
import Foundation

struct ActivityEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let arguments: [String]
    let output: String
    let status: Int32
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

@MainActor
final class LibraryStore: ObservableObject {
    @Published var machines: [VM] = []
    @Published var selectedID: String?
    @Published var details: VMDetails?
    @Published var operatingSystems: [String: String] = [:]
    var settingsDrafts: [String: VMSettingsDraft] = [:]
    @Published var activity: [ActivityEntry] = []
    @Published var errorMessage: String?
    @Published var busyCount = 0
    @Published var preferences = PreferenceFile.load()
    @Published var inferredCloneSources: [String: String] = [:]
    @Published var diskLayouts: [String: VMDiskLayout] = [:]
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
    @Published var loginVM: VM?
    @Published var clipboardDisabledVMs: Set<String> = []
    @Published var clipboardEnabledVMs: Set<String> = []
    @Published var signingIn: Set<String> = []
    @Published var signInMessages: [String: String] = [:]

    func setSignInOnConnect(_ enabled: Bool, for vm: VM) {
        var settings = preferences.machines[vm.Name] ?? VMPreferences()
        settings.signInOnConnect = enabled
        preferences.machines[vm.Name] = settings
        do { try PreferenceFile.save(preferences) }
        catch { errorMessage = error.localizedDescription }
    }

    func signIn(_ vm: VM, waitForAgent: Bool = false) {
        guard vm.Running, !signingIn.contains(vm.Name) else { return }
        do {
            guard let id = preferences.machines[vm.Name]?.credentialID,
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
                if let vm = machines.first(where: { $0.Name == name && $0.Running }) {
                    signIn(vm, waitForAgent: true)
                    return
                }
            }
            signInMessages[name] = "The VM did not become ready for automatic sign-in. Choose Connect after it starts."
        }
    }

    func saveGuestLogin(_ credentials: GuestCredentials, for vm: VM) throws {
        guard credentials.isValid else { throw GuestLogin.LoginError(message: "Enter a valid guest username and a nonempty password without line breaks.") }
        var settings = preferences.machines[vm.Name] ?? VMPreferences()
        // Editing a clone's login must not change its base or siblings.
        let shared = settings.credentialID.map { id in preferences.machines.contains { $0.key != vm.Name && $0.value.credentialID == id } } ?? false
        let id = shared ? UUID().uuidString : (settings.credentialID ?? UUID().uuidString)
        try GuestCredentialStore.save(credentials, id: id)
        settings.credentialID = id
        preferences.machines[vm.Name] = settings
        try PreferenceFile.save(preferences)
    }

    func useGuestLogin(from source: String, for vm: VM) throws {
        guard let id = preferences.machines[source]?.credentialID else { return }
        var settings = preferences.machines[vm.Name] ?? VMPreferences()
        settings.credentialID = id
        preferences.machines[vm.Name] = settings
        try PreferenceFile.save(preferences)
    }

    func forgetGuestLogin(for vm: VM) throws {
        guard let id = preferences.machines[vm.Name]?.credentialID else { return }
        preferences.machines[vm.Name]?.credentialID = nil
        try PreferenceFile.save(preferences)
        if !preferences.machines.values.contains(where: { $0.credentialID == id }) {
            try GuestCredentialStore.delete(id: id)
        }
    }

    func connect(_ vm: VM) {
        guard vm.isLocal, vm.Running else { return }
        do {
            if try !VMConnection.openDisplay(name: vm.Name) { connectionVM = vm; return }
            if preferences.machines[vm.Name]?.credentialID != nil,
               preferences.machines[vm.Name]?.signInOnConnect != false { signIn(vm) }
        } catch { errorMessage = error.localizedDescription }
    }

    var selectedVM: VM? { machines.first { $0.id == selectedID } }
    var isBusy: Bool { busyCount > 0 }
    private let registryProxy = RegistryProxy()
    private var registryRequestID = 0
    private var imageRequestID = 0
    private lazy var registrySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        return URLSession(configuration: config)
    }()

    func relationship(for vm: VM) -> CloneRelationship? {
        guard vm.isLocal else { return nil }
        let settings = preferences.machines[vm.Name]
        if settings?.suppressCloneInference == true { return nil }
        if let recorded = settings?.cloneSource, !recorded.isEmpty {
            return CloneRelationship(sourceName: recorded, isInferred: false)
        }
        if let inferred = inferredCloneSources[vm.Name] {
            return CloneRelationship(sourceName: inferred, isInferred: true)
        }
        return nil
    }

    func refresh() {
        refreshRegistryRuntime()
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let inventory = Result { try VMInventory.load() }
            let version = TartProcess.run(["--version"])
            let decoded = try? inventory.get()
            let clipboardOptions = Dictionary(uniqueKeysWithValues: (decoded ?? []).filter {
                $0.isLocal && $0.Running
            }.compactMap { vm -> (String, Bool)? in
                VMRuntimeOptions.clipboardDisabled(name: vm.Name).map { (vm.Name, $0) }
            })
            let clipboardDisabled = Set(clipboardOptions.filter { $0.value }.keys)
            let clipboardEnabled = Set(clipboardOptions.filter { !$0.value }.keys)
            let operatingSystems = Dictionary(uniqueKeysWithValues: (decoded ?? []).filter(\.isLocal).compactMap { vm in
                VMIdentity.operatingSystem(name: vm.Name).map { (vm.Name, $0) }
            })
            let inferred = decoded.map { CloneInference.infer(machines: $0) } ?? [:]
            let layouts = decoded.map { machines in
                Dictionary(uniqueKeysWithValues: machines.filter(\.isLocal).map { ($0.Name, VMDiskLayout.inspect(name: $0.Name)) })
            } ?? [:]
            let storage = decoded.map { machines in
                Dictionary(uniqueKeysWithValues: machines.filter(\.isLocal).compactMap { vm -> (String, Int64)? in
                    guard let size = VMStorageUsage.allocatedBytes(at: CloneInference.vmRoot.appendingPathComponent(vm.Name)) else { return nil }
                    return (vm.Name, size)
                })
            } ?? [:]
            DispatchQueue.main.async {
                self.refreshing = false
                self.tartVersion = version.output.trimmingCharacters(in: .whitespacesAndNewlines)
                if let decoded {
                    self.machines = decoded
                    self.operatingSystems = operatingSystems
                    self.clipboardDisabledVMs = clipboardDisabled
                    self.clipboardEnabledVMs = clipboardEnabled
                    self.inferredCloneSources = inferred
                    self.diskLayouts = layouts
                    self.allocatedStorage = storage
                    self.suspendableRunningNames = self.suspendableRunningNames.filter { name in
                        decoded.contains { $0.isLocal && $0.Name == name && $0.Running }
                    }
                    self.rebuildImages()
                    if self.selectedID == nil || !decoded.contains(where: { $0.id == self.selectedID }) {
                        self.selectedID = decoded.first(where: \.isLocal)?.id ?? decoded.first?.id
                    }
                    self.loadDetails()
                } else if case .failure(let error) = inventory {
                    self.errorMessage = error.localizedDescription
                    self.record(CommandResult(arguments: ["list", "--format", "json"], output: error.localizedDescription, status: 1))
                }
            }
        }
    }

    func refreshRegistryRuntime() {
        guard !registryRuntimeBusy else { return }
        registryRuntimeBusy = true
        DispatchQueue.global(qos: .utility).async {
            let status = NativeRegistry.inspect()
            DispatchQueue.main.async { self.applyRegistryStatus(status) }
        }
    }

    func startRegistry() { changeRegistryState(start: true) }
    func stopRegistry() { changeRegistryState(start: false) }

    func setKeepRegistryRunning(_ enabled: Bool) {
        guard !registryRuntimeBusy else { return }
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
        guard !registryRuntimeBusy else { return }
        registryRuntimeBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            let status = start ? NativeRegistry.start() : NativeRegistry.stop()
            DispatchQueue.main.async { self.applyRegistryStatus(status) }
        }
    }

    private func applyRegistryStatus(_ status: NativeRegistryStatus) {
        registryRuntime = status
        registryRuntimeBusy = false
        if status.state == .running {
            do {
                if preferences.keepRegistryRunning == true { registryProxy.stop() }
                else { try registryProxy.start(socketPath: NativeRegistry.socketPath) }
                registryError = nil
                refreshRegistry()
            } catch {
                registryError = "Could not open localhost:5001: \(error.localizedDescription)"
            }
        } else {
            registryProxy.stop()
            registryRequestID += 1
            refreshingRegistry = false
            if let message = status.message, !message.isEmpty { registryError = message }
            else if status.state != .running { registryError = "Registry is stopped." }
            registryImages = []
            rebuildImages()
        }
    }

    func refreshRegistry() {
        guard !refreshingRegistry else { return }
        refreshingRegistry = true
        registryRequestID += 1
        let requestID = registryRequestID
        Task {
            do {
                let images = try await RegistryCatalog.list(session: registrySession)
                guard requestID == registryRequestID else { return }
                registryImages = images
                registryError = nil
                rebuildImages()
            } catch {
                guard requestID == registryRequestID else { return }
                registryImages = []
                rebuildImages()
                registryError = registryRuntime.state == .running
                    ? "The container is running, but localhost:5001 cannot reach its Unix socket. \(error.localizedDescription)"
                    : error.localizedDescription
            }
            refreshingRegistry = false
        }
    }

    private func rebuildImages() {
        imageRequestID += 1
        let requestID = imageRequestID
        let cachedVMs = machines.filter { !$0.isLocal }
        let published = registryImages
        DispatchQueue.global(qos: .utility).async {
            let images = ImageLibrary.group(cachedVMs: cachedVMs, registryImages: published)
            DispatchQueue.main.async {
                guard requestID == self.imageRequestID else { return }
                self.libraryImages = images
            }
        }
    }

    private var detailsID: String?

    func loadDetails() {
        if detailsID != selectedID { details = nil; detailsID = selectedID }
        guard let vm = selectedVM, vm.isLocal else { return }
        let id = vm.id
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try VMInventory.details(name: vm.Name) }
            DispatchQueue.main.async {
                guard self.selectedID == id else { return }
                switch result {
                case .success(let details): self.details = details
                case .failure(let error): self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func run(_ arguments: [String], refreshAfter: Bool = true, completion: ((Bool) -> Void)? = nil) {
        guard !arguments.isEmpty else { return }
        if arguments[0] == "login" {
            errorMessage = "Use Registry login in Tart commands to enter credentials securely."
            return
        }
        if arguments[0] == "run" {
            let launchError = TartProcess.launchVM(arguments) { result in
                self.record(result)
                if !result.succeeded { self.errorMessage = result.output }
                self.refresh()
            }
            if let launchError {
                record(launchError)
                errorMessage = launchError.output
                completion?(false)
            } else {
                record(CommandResult(arguments: arguments, output: "VM launched. Tart opened its display window.", status: 0))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.refresh() }
                completion?(true)
            }
            return
        }
        busyCount += 1
        beginOperation("tart \(arguments[0])", stage: "Running…")
        if arguments[0] != "delete" && arguments[0] != "login" {
            operation?.retryArguments = arguments
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = TartProcess.run(arguments) { chunk in
                DispatchQueue.main.async { self.updateOperationOutput(chunk) }
            }
            DispatchQueue.main.async {
                self.busyCount -= 1
                self.record(result)
                self.finishOperation(result.succeeded)
                if !result.succeeded { self.errorMessage = result.output.isEmpty ? "Tart exited with status \(result.status)." : result.output }
                if result.succeeded && refreshAfter { self.refresh() }
                completion?(result.succeeded)
            }
        }
    }

    private func beginOperation(_ title: String, stage: String) {
        operation = OperationStatus(title: title, stage: stage)
    }

    private func updateOperationOutput(_ chunk: String) {
        guard operation?.finishedAt == nil else { return }
        let combined = (operation?.detail ?? "") + chunk
        operation?.detail = String(combined.suffix(8_000))
        if let regex = try? NSRegularExpression(pattern: #"(\d{1,3})%"#),
           let match = regex.matches(in: combined, range: NSRange(combined.startIndex..., in: combined)).last,
           let range = Range(match.range(at: 1), in: combined) {
            if let number = Double(combined[range]), number <= 100 {
                operation?.progress = number / 100
                operation?.progressSummary = "\(Int(number))%"
            }
        }
    }

    private func finishOperation(_ success: Bool) {
        operation?.finishedAt = Date()
        operation?.succeeded = success
        operation?.stage = success ? "Completed" : "Failed"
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
                if !result.succeeded { self.errorMessage = result.output }
            }
        }
    }

    func start(_ vm: VM, headless: Bool = false, recovery: Bool = false, provisioning: GuestProvisioning? = nil) {
        startNamedVM(vm.Name, headless: headless, recovery: recovery, provisioning: provisioning)
    }

    func startNamedVM(_ name: String, headless: Bool = false, recovery: Bool = false, provisioning: GuestProvisioning? = nil) {
        let settings = preferences.machines[name] ?? VMPreferences()
        do {
            var args = try (settings.runOptions ?? VMRunOptions()).arguments(
                vmName: name, shares: settings.shares, headless: headless, recovery: recovery
            )
            if let provisioning {
                guard provisioning.isValid else {
                    errorMessage = "Enter a full name, a valid username, and a password without commas."
                    return
                }
                args.insert(contentsOf: ["--provisioning-opts", provisioning.tartValue], at: args.count - 1)
            }
            run(args) { success in
                if success && settings.runOptions?.suspendable == true { self.suspendableRunningNames.insert(name) }
                if success, !headless, !recovery, provisioning == nil,
                   settings.credentialID != nil, settings.signInOnConnect != false {
                    self.signInAfterStart(name: name)
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func clone(source: String, as name: String, mode: CloneDiskMode, allowHTTP: Bool = false, completion: ((Bool) -> Void)? = nil) {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if mode == .stacked, let localVM = machines.first(where: { $0.isLocal && $0.Name == trimmedSource }) {
            cloneLocalStacked(localVM, as: name, completion: completion)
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
                var newPreferences = self.preferences.machines[source] ?? VMPreferences()
                newPreferences.cloneSource = source
                newPreferences.cloneImageReference = mode == .stacked && source.contains("@sha256:") ? source : nil
                newPreferences.publishedImageFingerprint = nil
                newPreferences.publishedImageDigest = nil
                newPreferences.publishedImageReference = nil
                newPreferences.suppressCloneInference = false
                self.preferences.machines[target] = newPreferences
                self.savePreferences()
                self.selectedID = "local:\(target)"
            }
            completion?(success)
        }
    }

    private func cloneLocalStacked(_ vm: VM, as name: String, completion: ((Bool) -> Void)?) {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isBusy else {
            errorMessage = "Wait for the current Tart operation to finish."
            completion?(false)
            return
        }
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else {
            errorMessage = CloneInputError.unsupportedHost.localizedDescription
            completion?(false)
            return
        }
        guard !target.isEmpty, !target.contains("/") else {
            errorMessage = "Enter a local name for the clone."
            completion?(false)
            return
        }
        guard !machines.contains(where: { $0.isLocal && $0.Name == target }) else {
            errorMessage = "A local VM named \(target) already exists."
            completion?(false)
            return
        }
        guard vm.State.lowercased() == "stopped" else {
            errorMessage = "Stop \(vm.Name) before creating a stacked clone from it."
            completion?(false)
            return
        }
        let plan = LocalStackedClonePlan(sourceName: vm.Name)
        busyCount += 1
        stopAfterCurrentCloneStep = false
        beginOperation("Create stacked clone", stage: "Checking source VM…")
        updateCloneStage("Checking source VM…")
        Task {
            var success = false
            defer {
                busyCount -= 1
                cloneWorkflowStage = nil
                finishOperation(success)
                if success { refresh() }
                completion?(success)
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
                    ? "A stacked base must be a stopped macOS VM."
                    : getResult.output
                return
            }

            guard VMDiskLayout.inspect(name: vm.Name) == .standalone else {
                errorMessage = "A stacked clone needs a standalone macOS base image."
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
            registryRuntimeBusy = true
            let status = await Task.detached(priority: .userInitiated) { NativeRegistry.start() }.value
            applyRegistryStatus(status)
            guard status.state == .running, registryError == nil else {
                errorMessage = registryError ?? status.message ?? "Could not start the local registry."
                return
            }

            updateCloneStage("Waiting for local registry…")
            var registryReady = false
            for attempt in 0..<5 {
                do {
                    try await RegistryCatalog.ping(session: registrySession)
                    registryReady = true
                    registryError = nil
                    break
                } catch {}
                if attempt < 4 { try? await Task.sleep(nanoseconds: 500_000_000) }
            }
            guard registryReady else {
                errorMessage = "The local registry started but did not respond on localhost:5001."
                return
            }
            guard continueClone() else { return }

            var repository = plan.repository
            var digest: String?
            if let saved = preferences.machines[vm.Name],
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
                    var sourceSettings = preferences.machines[vm.Name] ?? VMPreferences()
                    sourceSettings.publishedImageFingerprint = fingerprint
                    sourceSettings.publishedImageDigest = digest
                    sourceSettings.publishedImageReference = candidate.preferredReference
                    preferences.machines[vm.Name] = sourceSettings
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
                var sourceSettings = preferences.machines[vm.Name] ?? VMPreferences()
                sourceSettings.publishedImageFingerprint = fingerprint
                sourceSettings.publishedImageDigest = digest
                sourceSettings.publishedImageReference = plan.imageReference
                preferences.machines[vm.Name] = sourceSettings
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

            updateCloneStage("Creating stacked clone…")
            let cloneResult = await Task.detached(priority: .userInitiated) {
                TartProcess.run(cloneArguments) { chunk in
                    DispatchQueue.main.async { self.updateOperationOutput(chunk) }
                }
            }.value
            record(cloneResult)
            guard cloneResult.succeeded else {
                errorMessage = cloneResult.output.isEmpty ? "Could not create the stacked clone." : cloneResult.output
                return
            }

            var settings = preferences.machines[vm.Name] ?? VMPreferences()
            settings.cloneSource = vm.Name
            settings.cloneImageReference = pinnedReference
            settings.publishedImageFingerprint = nil
            settings.publishedImageDigest = nil
            settings.publishedImageReference = nil
            settings.suppressCloneInference = false
            preferences.machines[target] = settings
            savePreferences()
            selectedID = "local:\(target)"
            success = true
        }
    }

    private func updateCloneStage(_ stage: String) {
        cloneWorkflowStage = stage
        operation?.stage = stage
    }

    private func continueClone() -> Bool {
        guard !stopAfterCurrentCloneStep else {
            errorMessage = "Stopped before creating the clone. Any completed base publication remains available."
            return false
        }
        return true
    }

    func publish(_ vm: VM, as reference: String, allowHTTP: Bool, completion: ((Bool) -> Void)? = nil) {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reference.contains("/"), !reference.hasPrefix("/") else {
            errorMessage = "Enter a registry image reference, such as localhost:5001/golden-gate:base."
            completion?(false)
            return
        }
        let localRegistry = reference.hasPrefix("localhost:5001/") || reference.hasPrefix("127.0.0.1:5001/")
        let transferOptions = localRegistry ? ["--concurrency", "1", "--chunk-size", "4", "--populate-cache"] : []
        run(["push"] + (allowHTTP ? ["--insecure"] : []) + transferOptions + [vm.Name, reference], refreshAfter: false) { success in
            if success { self.refreshRegistry() }
            completion?(success)
        }
    }

    func rename(_ vm: VM, to name: String) {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { errorMessage = "Enter a VM name."; return }
        run(["rename", vm.Name, target]) { success in
            if success {
                self.preferences.machines[target] = self.preferences.machines.removeValue(forKey: vm.Name)
                for (name, var settings) in self.preferences.machines where settings.cloneSource == vm.Name {
                    settings.cloneSource = target
                    self.preferences.machines[name] = settings
                }
                self.savePreferences()
                self.selectedID = "local:\(target)"
            }
        }
    }

    func delete(_ vm: VM) {
        run(["delete", vm.Name]) { success in
            if success {
                self.preferences.machines.removeValue(forKey: vm.Name)
                self.savePreferences()
            }
        }
    }

    @discardableResult
    func saveShares(_ shares: [SharedDirectory], for vm: VM) -> Bool {
        var value = preferences.machines[vm.Name] ?? VMPreferences()
        value.shares = shares
        return persistMachine(value, for: vm)
    }

    @discardableResult
    func saveMetadata(displayName: String, note: String, purpose: String, for vm: VM) -> Bool {
        var value = preferences.machines[vm.Name] ?? VMPreferences()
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
        do { _ = try options.arguments(vmName: vm.Name, shares: preferences.machines[vm.Name]?.shares ?? []) }
        catch { errorMessage = error.localizedDescription; return false }
        var value = preferences.machines[vm.Name] ?? VMPreferences()
        value.runOptions = options
        return persistMachine(value, for: vm)
    }

    @discardableResult
    func saveDisplayRefit(_ enabled: Bool, for vm: VM) -> Bool {
        var value = preferences.machines[vm.Name] ?? VMPreferences()
        value.displayRefit = enabled
        return persistMachine(value, for: vm)
    }

    func setCloneSource(_ source: String, for vm: VM) {
        var value = preferences.machines[vm.Name] ?? VMPreferences()
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        value.cloneSource = trimmed.isEmpty ? nil : trimmed
        value.cloneImageReference = nil
        value.suppressCloneInference = trimmed.isEmpty
        preferences.machines[vm.Name] = value
        savePreferences()
    }

    private func persistMachine(_ value: VMPreferences, for vm: VM) -> Bool {
        let previous = preferences.machines[vm.Name]
        preferences.machines[vm.Name] = value
        guard savePreferences() else { preferences.machines[vm.Name] = previous; return false }
        return true
    }

    @discardableResult
    func savePreferences() -> Bool {
        do { try PreferenceFile.save(preferences); return true }
        catch { errorMessage = "Could not save library settings: \(error.localizedDescription)"; return false }
    }

    private func record(_ result: CommandResult) {
        let safe = result.redactedForActivity
        activity.insert(ActivityEntry(arguments: safe.arguments, output: safe.output, status: safe.status), at: 0)
        if activity.count > 100 { activity.removeLast() }
    }
}
