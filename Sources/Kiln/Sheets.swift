import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum CreationKind: String, CaseIterable {
    case macOS = "Install macOS"
    case linux = "Install Linux"
    case localClone = "Clone local VM"
    case image = "Use OCI image"

    var icon: String {
        switch self {
        case .macOS: return "apple.logo"
        case .linux: return "terminal"
        case .localClone: return "desktopcomputer"
        case .image: return "shippingbox"
        }
    }

    var description: String {
        switch self {
        case .macOS: return "Use the latest compatible macOS or choose an IPSW."
        case .linux: return "Get Ubuntu Desktop or Server, or choose an ARM64 ISO."
        case .localClone: return "Start with a Golden Image or another local VM."
        case .image: return "Create a VM from a published OCI image."
        }
    }
}

struct CreateVMSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var kind: CreationKind?
    @State private var emulate: Bool
    @State private var intel = true
    @State private var pc = EmulatedPC(name: "")
    @State private var startPC = false

    init(emulate: Bool = false, preset: BaseChoice? = nil) {
        _emulate = State(initialValue: emulate)
        if let preset {
            _kind = State(initialValue:preset.source == .apple ? .macOS : preset.source.installerEdition != nil ? .linux : .image)
            _ubuntuEdition = State(initialValue: preset.source.installerEdition ?? .desktop)
            var initial = UbuntuPlan()
            initial.choose(preset.source.installerEdition ?? .desktop)
            _plan = State(initialValue: initial)
            _step = State(initialValue:1)
            _source = State(initialValue:preset.source.image(preset.version))
            _cloneMode = State(initialValue:.standalone)
        }
    }

    @State private var step = 0
    @State private var name = ""
    @State private var source = ""
    @State private var cloneMode: CloneDiskMode = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? .stacked : .standalone
    @State private var allowHTTPRegistry = false
    @State private var includeShares = false
    @State private var ipsw = "latest"
    @State private var installerISO = ""
    @State private var ubuntuEdition: UbuntuEdition = .desktop
    @State private var quick = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    @State private var plan = UbuntuPlan()
    @State private var release: UbuntuRelease?
    @State private var saveLogin = false
    @State private var sharePackages = false
    @State private var protectUbuntu = false
    private var isQuick: Bool { !emulate && kind == .linux && quick }
    @State private var choosingUbuntu = false
    @State private var ubuntuLTS = false
    @State private var diskSize = "50"
    @State private var asif = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
    @State private var cpu = "4"
    @State private var memory = "4096"
    @State private var sharePath = ""
    @State private var shareName = ""
    @State private var shareReadOnly = false
    @State private var startAfterCreation = false
    @State private var createAdmin = true
    @State private var adminFullName = ""
    @State private var adminUsername = ""
    @State private var adminPassword = ""
    @State private var adminAutoLogin = true
    @State private var adminRemoteLogin = true

    /// Tart's first-boot provisioning needs macOS 27 on this Mac.
    private let hostCanProvision = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    private var provisionsAdmin: Bool { kind == .macOS && hostCanProvision && createAdmin }
    private var adminAccount: GuestProvisioning {
        GuestProvisioning(fullName: adminFullName, username: adminUsername, password: adminPassword,
                          automaticLogin: adminAutoLogin, remoteLogin: adminRemoteLogin)
    }

    private var selectedLocalSource: VM? {
        store.machines.first { $0.isTart && $0.Name == source.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private var subtitle: String {
        if step == 0 { return "Choose how to start." }
        if step == 2 { return "Review before creating." }
        if emulate { return "Configure your x86-64 PC." }
        switch kind {
        case .linux: return isQuick ? "Choose your Ubuntu environment. Kiln handles setup in the background." : "Choose an ARM64 installer and VM settings."
        case .macOS: return "Choose a macOS restore image and VM settings."
        case .localClone: return "Choose a source VM and clone settings."
        case .image: return "Choose an OCI image and clone settings."
        case nil: return "Configure your VM."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("New virtual machine").font(.title2.weight(.semibold))
                    Text(subtitle)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button(store.isBusy || choosingUbuntu ? "Hide" : "Cancel") { dismiss() }
            }
            HStack(spacing: 8) {
                ForEach(["Source", "Configure", "Review"].indices, id: \.self) { index in
                    Text(["Source", "Configure", "Review"][index])
                        .font(.caption.weight(index == step ? .semibold : .regular))
                        .foregroundStyle(index == step ? Color.accentColor : .secondary)
                    if index < 2 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if step == 0 {
                        Picker("Execution", selection: $emulate) {
                            Text("Virtualize  ·  ARM64").tag(false)
                            Text("Emulate  ·  x86-64").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().controlSize(.large)
                        if emulate { PCSystemPicker(pc: $pc, problem: store.pcStorage.setupMessage) }
                        else { sourceChoices }
                    } else if emulate {
                        pcConfiguration
                    } else if step == 1 {
                        if kind == .linux && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 {
                            Picker("Installation", selection: $quick) {
                                Text("Quick Install  ·  Ubuntu").tag(true)
                                Text("Manual  ·  Any ARM64 ISO").tag(false)
                            }.pickerStyle(.segmented).labelsHidden().disabled(choosingUbuntu)
                        }
                        if isQuick {
                            UbuntuQuickForm(downloads: store.ubuntuDownloads, plan: $plan, release: $release,
                                            saveLogin: $saveLogin, share: $sharePackages, golden: $protectUbuntu)
                        } else { configuration }
                    } else if isQuick { quickReview }
                    else { review }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(step)
            .disabled(store.isBusy)
            HStack {
                if step > 0 { Button("Back") { step -= 1 }.disabled(store.isBusy || choosingUbuntu) }
                if step > 0 && isQuick, let validationMessage {
                    Text(validationMessage).font(.caption).foregroundStyle(.secondary)
                }
                if store.isBusy { ProgressView().controlSize(.small) }
                if let stage = store.cloneWorkflowStage { Text(stage).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(step == 2 ? (isQuick ? "Install Ubuntu" : willWait ? "Queue installation" : "Create VM") : "Continue") {
                    if step == 2 { create() } else { step += 1 }
                }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.isBusy || (step == 0 ? (emulate ? store.pcStorage.setupMessage != nil : kind == nil) : !validConfiguration))
            }
        }
        .padding(24)
        .frame(width: 680, height: 590)
        .background(LibraryBackdrop())
    }

    @ViewBuilder private var pcConfiguration: some View {
        if step == 1 {
            PCSettingsForm(pc: $pc, creating: true)
                .onChange(of: pc.iso) { startPC = $0 != nil }
            Toggle("Start installation after creation", isOn: $startPC).disabled(pc.iso == nil)
        } else {
            reviewRow("Name", pc.name)
            reviewRow("Execution", "Emulated x86-64 · QEMU")
            reviewRow("Guest", "\(pc.system.rawValue) · \(pc.firmware.rawValue)")
            reviewRow("Installer", pc.iso ?? "Attach later")
            reviewRow("Resources", "\(pc.cpu) CPUs · \(pc.memory) MB RAM · \(pc.diskGB) GB disk")
            reviewRow("Network", pc.network ? "Shared (NAT)" : "Offline")
            reviewRow("After creation", startPC ? "Boot from installer" : "Leave stopped")
        }
        if let validationMessage { Label(validationMessage, systemImage: "info.circle").foregroundStyle(.secondary) }
    }

    private var sourceChoices: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                sourceButton(.macOS, scene: .bridge)
                sourceButton(.linux, scene: .desert)
            }
            HStack(spacing: 12) {
                sourceButton(.localClone)
                sourceButton(.image)
            }
            Label("Use Apple silicon for speed. Enable Intel apps in Configure for new installations.",
                  systemImage: "cpu").font(.callout).foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    private func sourceButton(_ item: CreationKind, scene: GuestArtwork? = nil) -> some View {
        let chosen = kind == item
        return Button {
            guard !chosen else { return }
            includeShares = false
            sharePath = ""
            shareName = ""
            allowHTTPRegistry = false
            kind = item
            source = item == .localClone ? store.cloneSources.first?.Name ?? "" : ""
            cloneMode = .standalone
            startAfterCreation = item == .linux && !installerISO.isEmpty
        } label: {
            VStack(spacing: 0) {
                if let scene {
                    GuestLandscape(artwork: scene).frame(height: 84).clipped()
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(item.rawValue, systemImage: item.icon).font(.headline)
                        Spacer()
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(chosen ? LibraryTheme.berry : Color.secondary)
                    }
                    Text(item.description).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
                }.padding(14)
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .strokeBorder(chosen ? LibraryTheme.berry : .secondary.opacity(0.25), lineWidth: chosen ? 2 : 1))
        }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("VM name", text: $name).textFieldStyle(.roundedBorder)
            if kind == .macOS || kind == .linux {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("Enable Intel apps (x86-64)", isOn: $intel)
                    Text(intel ? (kind == .linux ? "Share Rosetta and register it at each start using guest administrator access. Without a guest agent, finish setup in Overview." : "Check Rosetta at startup. If needed, use Overview to install it inside macOS and review Apple’s terms.") : "Run ARM64 apps with native virtualization.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).modifier(LibraryGlassSurface())
            }
            switch kind {
            case .macOS:
                VStack(alignment: .leading, spacing: 5) {
                    Text("macOS restore image").fontWeight(.medium)
                    HStack {
                        TextField("latest or IPSW URL", text: $ipsw).textFieldStyle(.roundedBorder)
                        Button("Choose IPSW…") { chooseFile(extension: "ipsw") { ipsw = $0 } }
                    }
                    Link("Apple downloads ↗",destination:BaseSource.apple.link)
                    Text("“latest” downloads the newest compatible macOS restore image.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                administratorAccount
                Divider()
            case .linux:
                VStack(alignment: .leading, spacing: 5) {
                    UbuntuInstallerPicker(downloads: store.ubuntuDownloads, edition: $ubuntuEdition,
                                          installer: $installerISO, startAfterCreation: $startAfterCreation,
                                          choosing: $choosingUbuntu, preferLTS: $ubuntuLTS)
                    Text("ARM Linux installer ISO").fontWeight(.medium).padding(.top, 6)
                    HStack {
                        TextField("Choose an .iso file", text: $installerISO).textFieldStyle(.roundedBorder)
                        Button("Choose ISO…") { chooseFile(extension: "iso") { installerISO = $0; startAfterCreation = true } }
                    }.disabled(choosingUbuntu)
                    Text("Choose ARM64 even for Intel app support. Eject the ISO after installation.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .localClone:
                Picker("Source VM", selection: $source) {
                    ForEach(store.cloneSources) { vm in Text(store.sourceLabel(vm)).tag(vm.Name) }
                }
                .onChange(of: source) { _ in
                    includeShares = false
                    if !store.supportsStacking(source) { cloneMode = .standalone }
                }
                cloneModePicker(selection: $cloneMode, supportsStacking: store.supportsStacking(source), golden: store.golden.image(source) != nil)
                CloneSharing(source: source, includeShares: $includeShares)
                Text(cloneMode.explanation).font(.caption).foregroundStyle(.secondary)
            case .image:
                Link("Browse Tart images ↗",destination:BaseSource.mac.link)
                TextField("OCI image, such as ghcr.io/org/image:tag", text: $source)
                    .textFieldStyle(.roundedBorder)
                cloneModePicker(selection: $cloneMode)
                if !source.hasPrefix("localhost:5001/") {
                    Toggle("Registry uses plain HTTP", isOn: $allowHTTPRegistry)
                }
                Text(cloneMode.explanation).font(.caption).foregroundStyle(.secondary)
            case nil: EmptyView()
            }
            if kind == .linux || kind == .macOS {
                HStack {
                    Menu("Presets") {
                        Button("Light · 2 CPU / 4 GB") { cpu = "2"; memory = "4096"; diskSize = "50" }
                        Button("Developer · 4 CPU / 8 GB") { cpu = "4"; memory = "8192"; diskSize = "80" }
                        Button("Build · 8 CPU / 16 GB") { cpu = "8"; memory = "16384"; diskSize = "120" }
                    }.fixedSize()
                    LabeledContent("CPUs") { TextField("4", text: $cpu).frame(width: 65).textFieldStyle(.roundedBorder) }
                    LabeledContent("Memory (MB)") { TextField("4096", text: $memory).frame(width: 90).textFieldStyle(.roundedBorder) }
                    LabeledContent("Disk (GB)") { TextField("50", text: $diskSize).frame(width: 70).textFieldStyle(.roundedBorder) }
                }
                Toggle("Use efficient ASIF disk", isOn: $asif)
                    .disabled(ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 26)
                Divider()
                Text("Optional shared folder").fontWeight(.medium)
                HStack {
                    TextField("Folder on this Mac", text: $sharePath).textFieldStyle(.roundedBorder)
                    Button("Choose…") { chooseFolder() }
                }
                if !sharePath.isEmpty {
                    HStack {
                        TextField("Name in VM", text: $shareName).textFieldStyle(.roundedBorder)
                        Toggle("Read only", isOn: $shareReadOnly)
                    }
                }
            }
            Toggle("Start after creation", isOn: provisionsAdmin ? .constant(true) : $startAfterCreation)
                .disabled((kind == .linux && installerISO.isEmpty) || provisionsAdmin)
            if provisionsAdmin {
                Text("The VM starts right away so macOS can create the administrator account on first boot.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = validationMessage {
                Label(message, systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var administratorAccount: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Toggle("Create an administrator account", isOn: $createAdmin).fontWeight(.medium)
                .disabled(!hostCanProvision)
            if provisionsAdmin {
                TextField("Full name", text: $adminFullName).textFieldStyle(.roundedBorder)
                HStack {
                    TextField("Username, such as admin", text: $adminUsername).textFieldStyle(.roundedBorder)
                    SecureField("Password", text: $adminPassword).textFieldStyle(.roundedBorder)
                }
                HStack(spacing: 18) {
                    Toggle("Log in automatically", isOn: $adminAutoLogin)
                    Toggle("Enable Remote Login (SSH)", isOn: $adminRemoteLogin)
                }
                Text("macOS creates this account on first boot instead of showing Setup Assistant, and makes it an administrator. The login is saved in this Mac's Keychain, so you can copy the password later from Guest login. Needs a macOS 27 or newer restore image.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(hostCanProvision
                     ? "You'll create the first account, which macOS makes an administrator, in Setup Assistant when the VM first starts."
                     : "Creating the account here needs macOS 27 on this Mac. Create it in Setup Assistant when the VM first starts; macOS makes that first account an administrator.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var quickReview: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Ubuntu \(plan.edition.rawValue) \(release?.version ?? "")", systemImage: plan.profile.icon)
                .font(.title2.bold()).foregroundStyle(LibraryTheme.berry)
            reviewRow("Name", plan.name)
            reviewRow("Profile", plan.profile.title)
            reviewRow("Resources", "\(plan.cpu) CPUs · \(plan.memory) GB RAM · \(plan.disk) GB disk")
            reviewRow("Account", plan.user + (saveLogin ? " · Save in Keychain" : "") + (plan.autologin ? " · Automatic login" : ""))
            reviewRow("Access", (plan.ssh ? "SSH enabled" : "SSH off") + (sharePackages ? " · Share packages" : ""))
            reviewRow("Updates", plan.updates ? "Packages and snaps" : "Installer defaults only")
            if plan.profile == .custom {
                reviewRow("Packages", plan.packages)
                if !plan.script.isEmpty { Text(plan.script).font(.caption.monospaced()).textSelection(.enabled) }
            }
            reviewRow("When ready", protectUbuntu ? "Lock base and create recovery copy" : "Leave stopped in Local VMs")
            Divider()
            Label("Kiln verifies the ISO in Downloads, installs to a new disk and checks the first boot. Track or cancel in Activity. Keep Kiln open.",
                  systemImage: "clock.badge.checkmark").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var willWait: Bool {
        !emulate && kind == .macOS && (store.macSlots.full || !store.macQueue.isEmpty)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            if willWait {
                Label("Kiln will start the installation automatically when a macOS slot opens. Track or cancel it in Activity.",
                      systemImage: "clock.badge.checkmark")
                    .foregroundStyle(LibraryTheme.berry).fixedSize(horizontal: false, vertical: true)
            }
            reviewRow("Name", name)
            reviewRow("Source", kind?.rawValue ?? "")
            if kind == .localClone || kind == .image {
                reviewRow("Base", source)
                reviewRow("Disk layout", kind == .localClone && cloneMode == .standalone && store.golden.image(source) != nil ? "Snapshot Clone" : cloneMode.rawValue)
                if cloneMode == .stacked && selectedLocalSource != nil {
                    Text("Kiln checks for a matching published base. If none exists, it publishes the stopped VM to the local registry before cloning. This may use substantial storage.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let vm = selectedLocalSource { reviewRow("Source storage", "About \(vm.Size) GB") }
                }
            } else {
                reviewRow("Execution", intel ? "ARM64 · Intel app setup requested" : "ARM64 · Native")
                reviewRow("Installer", kind == .linux ? (installerISO.isEmpty ? "Attach later" : installerISO) : ipsw)
                reviewRow("Resources", "\(cpu) CPUs · \(memory) MB RAM · \(diskSize) GB disk")
                if !sharePath.isEmpty { reviewRow("Shared folder", sharePath) }
                if kind == .macOS {
                    reviewRow("Administrator", provisionsAdmin ? "\(adminUsername), saved in Keychain" : "Create in Setup Assistant")
                }
            }
            reviewRow("After creation", provisionsAdmin ? "Start VM and create the administrator"
                      : startAfterCreation ? "Start VM" : "Leave stopped")
            if let free = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? NSNumber {
                reviewRow("Mac storage free", VMStorageUsage.format(free.int64Value))
            }
        }
    }

    private func reviewRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            Text(value).textSelection(.enabled)
        }.font(.subheadline)
    }

    private var validConfiguration: Bool { validationMessage == nil && (emulate || kind != .linux || !choosingUbuntu) }

    private var validationMessage: String? {
        if emulate {
            if startPC && pc.iso == nil { return "Choose an installer or leave the PC stopped." }
            return pc.problem ?? store.nameProblem(pc.name) ?? store.pcStorage.setupMessage
        }
        if isQuick {
            if release == nil { return "Waiting for Ubuntu release information." }
            return plan.problem ?? store.nameProblem(plan.name)
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanName.isEmpty { return "Name your new VM to continue." }
        if let problem = store.nameProblem(cleanName) { return problem }
        if kind == .localClone || kind == .image {
            if source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return kind == .localClone ? "Choose a source VM." : "Enter an OCI image reference."
            }
            if source.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("-") { return "Choose a valid source." }
            if kind == .localClone && selectedLocalSource == nil { return "Choose an available VM." }
            if kind == .localClone && selectedLocalSource?.Running == true {
                return "Stop the source VM before making a clone."
            }
            return nil
        }
        guard let size = Int(diskSize), size > 0, let cores = Int(cpu), cores > 0,
              let ram = Int(memory), ram > 0 else { return "Enter positive CPU, memory, and disk sizes." }
        if kind == .macOS && ipsw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Choose a macOS restore image or enter latest."
        }
        if provisionsAdmin, let problem = adminAccount.problem { return problem }
        if kind == .linux, !installerISO.isEmpty {
            let file = URL(fileURLWithPath: installerISO)
            if ["amd64", "x86_64", "x86-64"].contains(where: file.lastPathComponent.lowercased().contains) {
                return "This looks like an Intel installer. Choose Emulate or use an ARM64 ISO."
            }
            if file.pathExtension.lowercased() != "iso" || !FileManager.default.isReadableFile(atPath: installerISO) {
                return "Choose a readable ARM64 installer ISO."
            }
        }
        if kind == .linux && startAfterCreation && installerISO.isEmpty { return "Choose an ARM Linux installer ISO." }
        if !sharePath.isEmpty { return LibraryDrop.shareValidation(name: shareName, path: sharePath, existing: []) }
        return nil
    }

    private func chooseFile(extension fileExtension: String, set: (String) -> Void) {
        let panel = NSOpenPanel()
        if fileExtension == "iso" { panel.directoryURL = store.ubuntuDownloads.folder }
        if let type = UTType(filenameExtension: fileExtension) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        set(url.path)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sharePath = url.path
        if shareName.isEmpty { shareName = url.lastPathComponent }
    }

    private func create() {
        // Copy all inputs before disposing of the view. Never read @State from
        // the completion of a dismissed sheet or dismiss another sheet later.
        let library = store
        if isQuick {
            guard let release else { return }
            library.quickInstall(plan, release: release, saveLogin: saveLogin, share: sharePackages, protect: protectUbuntu)
            dismiss()
            return
        }
        let target = (emulate ? pc.name : name).trimmingCharacters(in:.whitespacesAndNewlines)
        if emulate {
            library.beginCreation(target)
            var machine = pc
            machine.name = target
            let start = startPC
            dismiss()
            Task {
                do {
                    try await library.createPC(machine,start:start)
                    library.endCreation(true,key:machine.key)
                } catch {
                    library.errorMessage = error.localizedDescription
                    library.endCreation(false)
                }
            }
            return
        }
        let request = CreationPlan(target:target,kind:kind,linuxISO:installerISO,intel:intel,
            share:sharePath.isEmpty ? nil : SharedDirectory(name:shareName,path:sharePath,readOnly:shareReadOnly),
            admin:provisionsAdmin ? adminAccount : nil, start:startAfterCreation)
        let configuration = ["set",target,"--cpu",cpu,"--memory",memory]
        if kind == .localClone || kind == .image {
            library.beginCreation(target)
            library.clone(source: source, as:target, mode:cloneMode,
                allowHTTP:kind == .image && (source.hasPrefix("localhost:5001/") || allowHTTPRegistry),
                includeShares:kind == .localClone && includeShares) { request.finish($0, library) }
        } else {
            var args = ["create",target,"--disk-size",diskSize]
            if asif { args += ["--disk-format","asif"] }
            args += kind == .linux ? ["--linux"] : ["--from-ipsw",ipsw]
            let install = args
            let perform: @MainActor (LibraryStore) -> Void = { store in
                store.beginCreation(target)
                store.run(install, refreshAfter: false) { success in
                    guard success else { store.endCreation(false); return }
                    store.run(configuration) { configured in
                        request.finish(configured, store)
                        if !configured { store.refresh() }
                    }
                }
            }
            if kind == .macOS { library.submitMac(target, action: "Install", perform: perform) }
            else { perform(library) }
        }
        dismiss()
    }
}

private struct CreationPlan {
    let target: String
    let kind: CreationKind?
    let linuxISO: String
    let intel: Bool
    let share: SharedDirectory?
    let admin: GuestProvisioning?
    let start: Bool

    @MainActor func finish(_ success: Bool, _ store: LibraryStore) {
        guard success else { store.endCreation(false); return }
        if kind == .macOS || kind == .linux {
            var settings = store.preferences.machines[target] ?? VMPreferences()
            settings.machineIdentity = LibraryStore.identity(target)
            settings.setIntelApps(intel,linux:kind == .linux)
            if kind == .linux && !linuxISO.isEmpty {
                var options = settings.runOptions ?? VMRunOptions()
                options.disks.append(VMDiskAttachment(path:linuxISO,isInstaller:true))
                settings.runOptions = options
            }
            if let share { settings.shares.append(share) }
            store.preferences.machines[target] = settings
            guard store.savePreferences() else { store.endCreation(false); return }
        }
        if let admin {
            do { try store.saveGuestLogin(admin.credentials,forName:target) }
            catch {
                store.errorMessage = "\(target) was created but its login couldn’t be saved in Keychain. Use First boot provisioning to retry."
                store.endCreation(false)
                return
            }
        }
        store.endCreation(true)
        if admin != nil || start { store.startNamedVM(target, provisioning:admin, first:kind == .macOS) }
    }
}

struct CloneVMSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let sourceIsLocal: Bool
    @State private var source: String
    @State private var name: String
    @State private var mode: CloneDiskMode
    @State private var allowHTTPRegistry = false
    @State private var includeShares = false

    init(sourceVM: VM, preferStacked: Bool = false) {
        sourceIsLocal = sourceVM.isTart
        _source = State(initialValue: sourceVM.Name)
        let baseName = sourceVM.isTart ? sourceVM.Name : String(sourceVM.Name.split(separator: "/").last?.split(separator: ":").first ?? "new-vm")
        _name = State(initialValue: "\(baseName)-clone")
        _mode = State(initialValue: (preferStacked || !sourceVM.isTart) && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? .stacked : .standalone)
        _allowHTTPRegistry = State(initialValue: sourceVM.Name.hasPrefix("localhost:5001/"))
    }

    init(image: LibraryImage) {
        sourceIsLocal = false
        _source = State(initialValue: image.pinnedReference ?? image.preferredReference)
        _name = State(initialValue: "\(image.name)-clone")
        _mode = State(initialValue: ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 ? .stacked : .standalone)
        _allowHTTPRegistry = State(initialValue: image.host == RegistryImage.host)
    }

    @FocusState private var editingName: Bool

    private var problem: String? {
        if let nameProblem = store.nameProblem(name) { return nameProblem }
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("-") { return "Enter a valid source." }
        if sourceIsLocal {
            guard let base = store.machines.first(where: { $0.isTart && $0.Name == source }) else {
                return "The source VM is no longer available."
            }
            if base.Running { return "Stop the source VM before cloning." }
            if mode == .stacked && !store.supportsStacking(source) { return "Choose a standalone copy for this VM." }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                if sourceIsLocal {
                    MachineArtwork(name: source)
                        .frame(width: 88, height: 54).clipShape(RoundedRectangle(cornerRadius: 11))
                } else {
                    Image(systemName: "shippingbox.fill").font(.largeTitle).foregroundStyle(LibraryTheme.berry)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(sourceIsLocal && store.golden.image(source) != nil ? "Clone Golden Image" : "Clone VM")
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                        if sourceIsLocal, let image = store.golden.image(source) { GoldenBadge(image: image) }
                    }
                    if sourceIsLocal {
                        Text("From \(source)").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }
            if !sourceIsLocal {
                LabeledContent("Source image") {
                    TextField("Registry image", text: $source).textFieldStyle(.roundedBorder)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("New VM name").font(.subheadline.weight(.medium))
                TextField("Name", text: $name).textFieldStyle(.roundedBorder).controlSize(.large).focused($editingName)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(LibraryTheme.berry).font(.callout)
                }
            }
            cloneModePicker(selection: $mode, supportsStacking: !sourceIsLocal || store.supportsStacking(source),
                            golden: sourceIsLocal && store.golden.image(source) != nil)
            if sourceIsLocal { CloneSharing(source: source, includeShares: $includeShares) }
            if !sourceIsLocal {
                Toggle("Use plain HTTP registry", isOn: $allowHTTPRegistry)
                    .help("For an HTTP registry such as localhost:5001. Passes --insecure to Tart.")
            }
            if mode == .stacked && sourceIsLocal {
                let sourceVM = store.machines.first { $0.isTart && $0.Name == source }
                let saved = store.preferences.machines[source]
                Text(saved?.publishedImageDigest == nil
                     ? "Kiln will check existing published images. If none matches, it will publish this base to the local registry. Source storage: about \(sourceVM?.Size ?? 0) GB."
                     : "Kiln will check and reuse this base image if unchanged, then create the clone. Source storage: about \(sourceVM?.Size ?? 0) GB.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Local image: \(saved?.publishedImageReference ?? LocalStackedClonePlan(sourceName: source).imageReference)")
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if let free = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? NSNumber {
                    Text("Mac storage free: \(VMStorageUsage.format(free.int64Value))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                if store.isBusy { ProgressView().controlSize(.small) }
                if let stage = store.cloneWorkflowStage { Text(stage).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(store.isBusy ? "Hide" : "Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(sourceIsLocal && store.golden.image(source) != nil && mode == .standalone ? "Create Snapshot Clone" : "Create Clone") {
                    let library = store
                    library.beginCreation(name.trimmingCharacters(in:.whitespacesAndNewlines))
                    library.clone(source:source, as:name, mode:mode, allowHTTP:allowHTTPRegistry, includeShares:includeShares) {
                        library.endCreation($0)
                    }
                    dismiss()
                }
                .buttonStyle(.borderedProminent).tint(LibraryTheme.action)
                .keyboardShortcut(.defaultAction)
                .disabled(store.isBusy || problem != nil)
            }
        }
        .onAppear {
            name = VMIdentity.availableCloneName(name, machines: store.machines)
            editingName = true
        }
        .padding(24)
        .frame(width: 590).fixedSize(horizontal: false, vertical: true)
    }
}

struct PublishImageSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let vm: VM
    let onPublished: (String) -> Void
    @State private var repositoryAndTag: String
    @State private var publishing = false
    @State private var problem: String?
    @State private var verified: String?

    init(vm: VM, version: Int? = nil, onPublished: @escaping (String) -> Void) {
        self.vm = vm
        self.onPublished = onPublished
        _repositoryAndTag = State(initialValue: LocalPublication.suggested(vm.Name, version: version))
    }

    var body: some View {
        let plan = try? LocalPublication(repositoryAndTag)
        VStack(alignment: .leading, spacing: 16) {
            Label("Publish to Local Registry", systemImage: "shippingbox.fill")
                .font(.title2.weight(.semibold))
            HStack {
                Text(vm.Name).font(.headline).lineLimit(1).truncationMode(.middle)
                if let image = store.golden.image(vm.key) { GoldenBadge(image: image) }
            }
            Text(store.golden.image(vm.key) != nil
                 ? "Snapshot Clones work directly from your Golden Image. Publish only if you want a separate OCI copy for tools or registry workflows."
                 : "Publish a separate OCI copy for other tools. You can clone this VM locally without publishing.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("localhost:5001/").font(.body.monospaced()).foregroundStyle(.secondary)
                TextField("repository:tag", text: $repositoryAndTag).textFieldStyle(.roundedBorder)
                    .disabled(publishing || verified != nil).onChange(of: repositoryAndTag) { _ in problem = nil }
            }
            if let verified {
                Label("Published and verified", systemImage: "checkmark.circle.fill").foregroundStyle(LibraryTheme.mint)
                Text(verified).font(.caption.monospaced()).textSelection(.enabled)
            } else if publishing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(store.operation?.stage ?? "Starting…").lineLimit(2)
                    Spacer()
                    if let summary = store.operation?.progressSummary { Text(summary).monospacedDigit() }
                }
            } else if let problem {
                ScrollView { Text(problem).foregroundStyle(.red).textSelection(.enabled) }.frame(maxHeight: 92)
            } else if plan == nil {
                Text("Use a lowercase repository and a tag, such as golden-gate:v1.").foregroundStyle(.red)
            } else {
                Text("Kiln starts the registry if needed. This uses extra disk space and includes accounts and files on the guest disk.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(verified == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(publishing)
                if let verified {
                    Button("Show in Library") { onPublished(verified); dismiss() }.buttonStyle(.borderedProminent)
                } else {
                    Button("Publish Image") {
                        guard let plan else { return }
                        problem = nil
                        publishing = true
                        Task {
                            defer { publishing = false }
                            do { verified = try await store.publish(vm, plan: plan) }
                            catch { problem = error.localizedDescription }
                        }
                    }.buttonStyle(.borderedProminent)
                        .disabled(store.isBusy || publishing || plan == nil || store.registryRuntimeBusy)
                }
            }
        }.padding(24).frame(width: 550).fixedSize(horizontal: false, vertical: true)
            .interactiveDismissDisabled(publishing)
    }
}

private struct CloneSharing: View {
    @EnvironmentObject var store: LibraryStore
    let source: String
    @Binding var includeShares: Bool

    var body: some View {
        Text("Saved logins and package access stay with the base. Enable them separately on the clone.").font(.caption).foregroundStyle(.secondary)
        if let shares = store.preferences.machines[source]?.shares, !shares.isEmpty {
            Toggle(isOn: $includeShares) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Copy shared folders and their permissions")
                    Text(shares.map { "\($0.name) (\($0.readOnly ? "read only" : "read/write"))" }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }
}

private func cloneModePicker(selection: Binding<CloneDiskMode>, supportsStacking: Bool = true, golden: Bool = false) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text("Disk layout").font(.subheadline.weight(.medium))
        HStack(spacing: 10) {
            ForEach(golden && (!supportsStacking || ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27) ? [.standalone] : CloneDiskMode.allCases) { mode in
                Button {
                    selection.wrappedValue = mode
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Image(systemName: selection.wrappedValue == mode ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(LibraryTheme.berry)
                            Text(mode == .standalone ? (golden ? "Snapshot Clone" : "Standalone copy") : "Stacked clone").fontWeight(.semibold)
                        }
                        Text(mode == .standalone
                             ? (golden ? "Share unchanged blocks on APFS. Save checkpoints or reset to this version anytime the VM is stopped." : "APFS can share unchanged disk blocks.")
                             : "Use a private overlay on a fixed OCI image. Requires a registry. No local checkpoints.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(11)
                    .background(selection.wrappedValue == mode ? LibraryTheme.berry.opacity(0.10) : Color(nsColor: .controlBackgroundColor),
                                in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .disabled(mode == .stacked && (!supportsStacking || ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27))
            }
        }
    }
}

struct AdvancedSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var command = ""
    @State private var host = ""
    @State private var username = ""
    @State private var password = ""
    @State private var insecureRegistry = false
    @State private var skipValidation = false
    @State private var showLogin = false

    private let examples = [
        "list --format json", "get <vm> --format json", "ip <vm>",
        "exec <vm> uname -a", "pull <image>", "push <vm> <remote-image>",
        "prune --entries caches", "run --disk /path/to/linux.iso <vm>",
        "--help"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tart commands").font(.title2.weight(.semibold))
                    Text(store.golden.images.isEmpty ? "Run any installed Tart subcommand with its native options. Arguments are passed directly to Tart." : "Golden Images are protected. Use the library for exports, attachments and commands with paths.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
            }
            HStack {
                Text("tart").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                TextField("command and arguments", text: $command)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit(execute)
                Button("Run", action: execute)
                    .buttonStyle(.borderedProminent)
                    .disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            HStack {
                Button("Registry login…") { showLogin = true }
                Text("Passwords go to Tart through standard input and are saved by Tart in Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Examples").font(.headline)
            ScrollView(.horizontal) {
                HStack {
                    ForEach(examples, id: \.self) { example in
                        Button(example) { command = example }
                            .font(.system(.caption, design: .monospaced))
                    }
                }
            }
            Divider()
            HStack {
                Text("Activity").font(.headline)
                Spacer()
                if store.isBusy { ProgressView().controlSize(.small) }
            }
            if store.activity.isEmpty {
                Text("Commands and their output will appear here.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(store.activity) { entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: entry.status == 0 ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .foregroundStyle(entry.status == 0 ? .green : .red)
                                    Text(entry.label)
                                        .font(.system(.subheadline, design: .monospaced))
                                        .textSelection(.enabled)
                                    Spacer()
                                    Text(entry.date, style: .time).font(.caption).foregroundStyle(.secondary)
                                }
                                if !entry.output.isEmpty {
                                    Text(entry.output)
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10)
                                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 780, height: 600)
        .sheet(isPresented: $showLogin) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Registry login").font(.title2.weight(.semibold))
                TextField("Registry host", text: $host)
                TextField("Username", text: $username)
                SecureField("Password or token", text: $password)
                Toggle("Allow insecure HTTP", isOn: $insecureRegistry)
                Toggle("Skip credential validation", isOn: $skipValidation)
                HStack {
                    Spacer()
                    Button("Cancel") { showLogin = false }
                    Button("Login") {
                        store.login(host: host, username: username, password: password, insecure: insecureRegistry, skipValidation: skipValidation)
                        password = ""
                        showLogin = false
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(host.isEmpty || username.isEmpty || password.isEmpty)
                }
            }
            .padding(24)
            .frame(width: 390)
        }
    }

    private func execute() {
        do {
            let args = try ArgumentTokenizer.parse(command)
            if args.contains("<vm>") || args.contains("<image>") || args.contains("<remote-image>") || args.contains("<name>") {
                store.errorMessage = "Replace the example placeholders with real values."
                return
            }
            store.runAdvanced(args)
        } catch {
            store.errorMessage = error.localizedDescription
        }
    }
}
