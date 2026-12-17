import Foundation

struct GoldenRequest: Identifiable {
    enum Action: String {
        case promote = "Promote to Golden Image"
        case upgrade = "Promote as New Version"
        case maintenance = "Create Maintenance Clone"
        case restore = "Restore as New VM"
        case quick = "Disposable Clone"
        case copy = "Clone"
    }
    let id = UUID()
    let action: Action
    var vm: VM?
    var image: GoldenImage?
    var identity: String?
    var installers: [VMDiskAttachment] = []

    var confirmationTitle: String {
        guard !installers.isEmpty else { return action.rawValue }
        return installers.count == 1 ? "Eject ISO & Promote" : "Eject ISOs & Promote"
    }
}

private extension VMDiskAttachment {
    var canEjectForPromotion: Bool {
        isInstaller && readOnly && path.hasPrefix("/") && URL(fileURLWithPath: path).pathExtension.lowercased() == "iso"
    }
}

extension LibraryStore {
    var cloneSources: [VM] {
        let catalog = golden
        func rank(_ vm: VM) -> Int {
            guard let image = catalog.image(vm.key) else { return 1 }
            return catalog.preferred(image) ? 0 : 2
        }
        return machines.filter(\.isTart).sorted { lhs, rhs in
            rank(lhs) == rank(rhs) ? lhs.Name.localizedStandardCompare(rhs.Name) == .orderedAscending : rank(lhs) < rank(rhs)
        }
    }

    func sourceLabel(_ vm: VM) -> String {
        guard let image = golden.image(vm.key) else { return vm.Name }
        return "\(vm.Name) · Golden \(image.label)" + (golden.preferred(image) ? " · Current" : "")
    }

    func canModify(_ key: String) -> Bool {
        guard !storageBusy else { errorMessage = "Wait for storage maintenance to finish."; return false }
        guard goldenProblem == nil, golden.image(key) == nil, promoting != key else {
            errorMessage = goldenProblem ?? "This Golden Image is protected. Create a clone to make changes."
            return false
        }
        return true
    }

    private func promotionMedia(_ vm: VM) -> [VMDiskAttachment] {
        if let pc = pcs[vm.key], let path = pc.iso {
            // QEMU always mounts this drive as a read-only CD-ROM.
            return [VMDiskAttachment(id: pc.id, path: path, isInstaller: true)]
        }
        return preferences.machines[vm.key]?.runOptions?.disks ?? []
    }

    // Storage maintenance also uses this preflight and never ejects media.
    func promotionIssue(_ vm: VM, allowInstallerEjection: Bool = false) -> String? {
        if let goldenProblem { return goldenProblem }
        if !vm.isLocal || golden.image(vm.key) != nil { return "Choose a local VM that isn’t already protected." }
        if isQueued(vm.key) { return "Cancel the queued start before promoting this VM." }
        if vm.State.lowercased() != "stopped" || vm.Running || startingVMs[vm.key] != nil || pendingSkillChecks.contains(vm.key) {
            return "Shut down the VM completely before promoting it."
        }
        if temporaryGuests[vm.key] != nil || vm.Name.range(of: #"^(kiln-[a-f0-9]{32}-[a-f0-9]{8}$|lci-.*-[a-f0-9]{16}$|.*-test-\d{14}-\d+-[a-f0-9]{8}$|kiln-quick-)"#, options: .regularExpression) != nil {
            return "This is a disposable VM. Make a permanent copy first."
        }
        if vm.isTart && diskLayouts[vm.key] != .standalone { return "Convert the Linked Clone to an independent disk in Review Storage first." }
        let media = promotionMedia(vm)
        let blocked = !media.isEmpty && (!allowInstallerEjection || !media.allSatisfy(\.canEjectForPromotion))
        if vm.isEmulated {
            guard pcs[vm.key] != nil else { return "Refresh the library to read the PC settings." }
            if blocked || preferences.machines[vm.key]?.runOptions?.disks.isEmpty == false {
                return "Detach external disks and eject the installer in PC settings first."
            }
        } else if blocked {
            return "Remove external disks in Settings → Boot & devices and save. Kiln can eject read-only installer ISOs during promotion."
        }
        if detailsByName[vm.key] == nil { return "Refresh the library to read the hardware settings." }
        return nil
    }

    func preparePromotion(_ vm: VM, upgrade: Bool = false) {
        if let issue = checkpointRemovalIssue(vm) { errorMessage = issue; return }
        if let issue = promotionIssue(vm, allowInstallerEjection: true) { errorMessage = issue; return }
        let dir = vm.pcID.map(pcStorage.directory) ?? goldenVault.root.appendingPathComponent(vm.Name)
        let update = upgrade || preferences.machines[vm.key]?.maintenanceFamily != nil
        goldenSheet = GoldenRequest(action: update ? .upgrade : .promote, vm: vm, identity: ToolCatalog.vm(dir),
                                    installers: promotionMedia(vm))
    }

    // Only change the attachment list. Other launch options, including Intel support, stay intact.
    private func setPromotionMedia(_ disks: [VMDiskAttachment], for vm: VM, identity: String) throws {
        if var pc = pcs[vm.key] {
            try requireStopped(pc)
            pc.iso = disks.first?.path
            try pcStorage.update(pc)
            pcs[vm.key] = pc
            return
        }
        let dir = goldenVault.root.appendingPathComponent(vm.Name)
        guard vm.isTart, try VMInventory.state(at: dir) == "stopped",
              preferences.machines[vm.key]?.machineIdentity == identity,
              let previous = preferences.machines[vm.key]?.runOptions?.disks else {
            throw PCError("The VM changed or started. Refresh before continuing.")
        }
        preferences.machines[vm.key]?.runOptions?.disks = disks
        do { try writePreferences(preferences) }
        catch {
            preferences.machines[vm.key]?.runOptions?.disks = previous
            throw PCError("Couldn’t save the installer settings. \(error.localizedDescription)")
        }
    }

    func protect(_ request: GoldenRequest, note: String, linked: Bool = false, verify: Bool = false) {
        guard !isBusy, let vm = request.vm, let identity = request.identity,
              let live = machines.first(where: { $0.key == vm.key }), let details = detailsByName[vm.key] else {
            errorMessage = "The VM is unavailable. Refresh before promoting it."
            return
        }
        if let issue = checkpointRemovalIssue(live) { errorMessage = issue; return }
        if let issue = promotionIssue(live, allowInstallerEjection: true) { errorMessage = issue; return }
        let dir = live.pcID.map(pcStorage.directory) ?? goldenVault.root.appendingPathComponent(live.Name)
        guard live.Name == vm.Name, ToolCatalog.vm(dir) == identity, promotionMedia(live) == request.installers else {
            errorMessage = "The VM or its attached media changed. Review the selection again."
            return
        }
        if let pc = pcs[vm.key] {
            do { try requireStopped(pc) } catch { errorMessage = error.localizedDescription; return }
        } else if !checkIdentity(vm.key) { return }
        let parent = preferences.machines[vm.key]?.maintenanceFamily
        let upgrade = request.action == .upgrade
        if upgrade && parent == nil { errorMessage = "Choose a maintenance clone."; return }
        let vault = goldenVault
        let installers = request.installers
        if !installers.isEmpty {
            guard canModify(vm.key) else { return }
            do { try setPromotionMedia([], for: live, identity: identity) }
            catch { errorMessage = error.localizedDescription; return }
        }
        promoting = vm.key
        busyCount += 1
        beginOperation("Protect \(vm.Name)", stage: "Verifying the APFS recovery copy…")
        Task {
            defer { promoting = nil; busyCount -= 1 }
            do {
                golden = try await Task.detached(priority: .userInitiated) {
                    try vault.promote(live, identity: identity, details: details,
                                      parent: upgrade ? parent : nil, note: note)
                }.value
                if !installers.isEmpty {
                    let key = "\(vm.id)/\(SettingsSection.boot.rawValue)"
                    settingsDrafts[key]?.runOptions.disks.removeAll { disk in installers.contains(disk) }
                }
                finishOperation(true)
                revealName = vm.key
                if let image = golden.image(vm.key) {
                    if linked && image.supportsLinked { prepareLinked(image) }
                    if verify && image.pcID == nil { verifyCI(image) }
                }
            } catch {
                finishOperation(false)
                let failure = error.localizedDescription
                errorMessage = failure
                guard !installers.isEmpty else { return }
                // Restore only our own ejection, never overwrite replacement media.
                do {
                    guard ToolCatalog.vm(dir) == identity, promotionMedia(live).isEmpty,
                          try vault.load().image(vm.key) == nil else { throw PCError("The VM changed.") }
                    try setPromotionMedia(installers, for: live, identity: identity)
                } catch {
                    errorMessage = "\(failure) Couldn’t reattach the installer. \(error.localizedDescription) The ISO files are unchanged."
                }
            }
        }
    }

    func makeCurrent(_ image: GoldenImage) {
        do { golden = try goldenVault.select(image) }
        catch { errorMessage = error.localizedDescription }
    }

    func copyGolden(_ request: GoldenRequest, name: String, admitted: String? = nil) {
        guard !isBusy, let image = request.image else { return }
        let quick = request.action == .quick
        let target = admitted ?? (quick ? "kiln-quick-" + UUID().uuidString.lowercased() : name.trimmingCharacters(in: .whitespacesAndNewlines))
        if quick, admitted == nil, image.pcID == nil, VMIdentity.operatingSystem(name: image.name) == "darwin" {
            submitMac(target, action: "Disposable Clone · " + image.name) { store in
                guard store.golden.image(image.key) == image else { store.errorMessage = "Golden Image changed."; return }
                store.copyGolden(request, name: name, admitted: target)
            }
            return
        }
        if let issue = nameProblem(target) { errorMessage = issue; return }
        let maintenance = request.action == .maintenance
        if request.action != .restore {
            guard let live = machines.first(where: { $0.key == image.key }), live.State.lowercased() == "stopped",
                  goldenVault.isIntact(image) else { errorMessage = "Stop the base or restore a verified copy first."; return }
        }
        if request.action != .restore && image.pcID == nil {
            // Quick sessions deliberately bypass inherited shares, ports, MCP,
            // saved credentials and other per-VM settings.
            if quick {
                run(["clone", image.name, target]) { [self] ok in
                    guard ok, let identity = Self.identity(target) else { finishMac(target); return }
                    temporaryGuests[target] = identity
                    disposableOrigins[target] = image
                    revealName = target
                    run(["run", target]) { if !$0 { self.finishMac(target); self.cleanQuickGuest(target) } }
                }
            } else {
                clone(source: image.name, as: target, mode: .standalone) { [self] ok in
                    if ok && maintenance {
                        preferences.machines[target]?.maintenanceFamily = image.family
                        savePreferences()
                    }
                }
            }
            return
        }
        busyCount += 1
        let vault = goldenVault
        beginOperation("Create \(target)", stage: "Checking the recovery copy…")
        Task {
            defer { busyCount -= 1 }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try vault.restore(image, as: target)
                }.value
                let dir = result.pc.map { pcStorage.directory($0.id) } ?? vault.root.appendingPathComponent(target)
                guard let identity = ToolCatalog.vm(dir) else { throw PCError("The new VM changed. Refresh the library.") }
                if quick, let pc = result.pc {
                    temporaryGuests[pc.key] = identity
                    disposableOrigins[pc.key] = image
                    startPC(pc)
                    if pcProcesses[pc.id] == nil { cleanQuickGuest(pc.key, pc: pc) }
                } else {
                    preferences.machines[result.key] = VMPreferences(machineIdentity: identity, cloneSource: image.key,
                        snapshot: SnapshotOrigin(image), maintenanceFamily: maintenance ? image.family : nil)
                    guard savePreferences() else { finishOperation(false); refresh(); return }
                }
                revealName = result.key
                finishOperation(true)
                refresh()
            } catch {
                finishOperation(false)
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Only remove this session's uniquely named copy, after the observed
    /// process exits and its identity and stopped state are rechecked.
    func cleanQuickGuest(_ key: String, pc: EmulatedPC? = nil) {
        guard let identity = temporaryGuests.removeValue(forKey: key) else { return }
        disposableOrigins[key] = nil
        let vault = goldenVault
        let storage = pcStorage
        let name = pc?.name ?? key
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    let directory = pc.map { storage.directory($0.id) } ?? vault.root.appendingPathComponent(name)
                    guard name.hasPrefix("kiln-quick-"), ToolCatalog.vm(directory) == identity,
                          try vault.load().image(key) == nil else { throw PCError("The temporary VM’s identity changed.") }
                    if let pc {
                        guard storage.processID(pc) == nil, try storage.read(pc.id) == pc else { throw PCError("PC changed or still running.") }
                        try FileManager.default.removeItem(at: directory)
                    } else {
                        guard try VMInventory.state(at: directory) == "stopped", ToolCatalog.vm(directory) == identity else {
                            throw PCError("The VM changed or is still running.")
                        }
                        let result = TartProcess.run(["delete", name], timeout: 60)
                        guard result.succeeded, !FileManager.default.fileExists(atPath: directory.path) else {
                            throw PCError("Tart could not remove the temporary disk.")
                        }
                    }
                }.value
            } catch { errorMessage = "Check \(name) manually. \(error.localizedDescription)" }
            refresh()
        }
    }
}

extension GoldenVault {
    func projects(using image: GoldenImage, at location: URL? = nil) -> [String] {
        (try? checkedProjects(using: image, at: location)) ?? []
    }

    func checkedProjects(using image: GoldenImage, at location: URL? = nil) throws -> [String] {
        let directory = location ?? projectDirectory
        guard image.pcID == nil else { return [] }
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        let fallback = FileManager.default.fileExists(atPath: root.appendingPathComponent("tanzu-brand-golden-gate-base/config.json").path)
            ? "tanzu-brand-golden-gate-base" : (FileManager.default.fileExists(atPath: root.appendingPathComponent("Golden Gate/config.json").path) ? "Golden Gate" : "macos-base")
        return try files.compactMap { path -> String? in
            guard path.pathExtension == "json" else { return nil }
            let data = try Data(contentsOf: path)
            guard let record = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let config = record["config"] as? [String: Any],
                  let steps = config["steps"] as? [[String: Any]] else {
                throw PCError("Cannot verify dependencies in \(path.lastPathComponent).")
            }
            let env = ProcessInfo.processInfo.environment
            let mac = config["base"] as? String ?? [env["KILN_CI_BASE"], env["TART_CI_BASE"]]
                .compactMap { $0 }.first { !$0.isEmpty } ?? fallback
            let linux = config["linuxBase"] as? String ?? "Ubuntu Server"
            let dependent = steps.contains { step in
                switch step["platform"] as? String {
                case "macos": return mac.caseInsensitiveCompare(image.name) == .orderedSame
                case "linux-vm": return linux.caseInsensitiveCompare(image.name) == .orderedSame
                case "stack": return (step["bases"] as? [String])?.contains(image.name) == true
                default: return false
                }
            }
            return dependent ? record["name"] as? String ?? path.lastPathComponent : nil
        }.sorted()
    }
}
