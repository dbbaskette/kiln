import Combine
import Foundation
import XCTest
@testable import Kiln

/// Drives the real store against a throwaway Tart home and a stub `tart`
/// binary, so nothing here touches this Mac's VMs or registry.
@MainActor
final class StorePipelineTests: XCTestCase {
    private var home: URL!
    private var log: URL!
    private var cancellables: Set<AnyCancellable> = []

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("vms"), withIntermediateDirectories: true)
        log = home.appendingPathComponent("tart.log")
        try Data().write(to: log)
        let listing = home.appendingPathComponent("list.json")
        try Data(#"""
        [{"Source":"local","Name":"ci-asif","Disk":80,"Size":1,"Accessed":"2026-10-02T00:00:00Z","Running":false,"State":"stopped"},
         {"Source":"OCI","Name":"host/image:base","Disk":80,"Size":1,"Accessed":"2026-10-02T00:00:00Z","Running":false,"State":"stopped"}]
        """#.utf8).write(to: listing)
        let tart = try script("tart", """
        #!/bin/sh
        echo "$1" >> "$TART_STUB_LOG"
        case "$1" in
          diagnostics) [ -f /dev/fd/1 ] && [ -f /dev/fd/2 ] || exit 7
                       dd if=/dev/zero bs=1024 count=70 2>/dev/null; echo end-of-log >&2 ;;
          --version) echo "9.9.9" ;;
          list) sleep 0.4; cat "$TART_STUB_LIST"; echo list-end >> "$TART_STUB_LOG" ;;
          clone) cp -R "$TART_HOME/vms/$2" "$TART_HOME/vms/$3" ;;
          delete) case "$2" in kiln-quick-*) mv "$TART_HOME/vms/$2" "$TART_HOME/removed" ;; *) exit 2 ;; esac ;;
          run) sleep 0.25; echo run-end >> "$TART_STUB_LOG"
               if [ -f "$TART_HOME/fail" ]; then echo 'Error Domain=VZErrorDomain Code=1 "The virtual machine failed to start."'; exit 1; fi ;;
          chatter) i=0; while [ $i -lt 60 ]; do i=$((i+1)); echo "pushing disk… $((i*100/60))%"; sleep 0.01; done ;;
        esac
        """)
        setenv("TART_HOME", home.path, 1)
        setenv("TART_BINARY", tart.path, 1)
        setenv("TART_STUB_LOG", log.path, 1)
        setenv("TART_STUB_LIST", listing.path, 1)
        try fixture("ci-asif", format: "asif")
        try fixture("ci-raw", format: "raw")
    }

    override func tearDownWithError() throws {
        cancellables.removeAll()
        for name in ["TART_HOME", "TART_BINARY", "TART_STUB_LOG", "TART_STUB_LIST"] { unsetenv(name) }
        try FileManager.default.removeItem(at: home)
    }

    private func script(_ name: String, _ body: String) throws -> URL {
        let url = home.appendingPathComponent(name)
        try Data(body.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @discardableResult
    private func fixture(_ name: String, format: String) throws -> URL {
        let directory = home.appendingPathComponent("vms").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"os":"linux","cpuCount":4,"memorySize":4294967296,"diskFormat":"\#(format)","display":{"width":1024,"height":768}}"#.utf8)
            .write(to: directory.appendingPathComponent("config.json"))
        for file in ["nvram.bin", "disk.img"] { try Data().write(to: directory.appendingPathComponent(file)) }
        return directory
    }

    private func tartCalls(_ command: String) throws -> Int {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").filter { $0 == command }.count
    }

    private func wait(_ seconds: TimeInterval = 6, for condition: () throws -> Bool,
                      _ message: String, file: StaticString = #filePath, line: UInt = #line) async rethrows {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for \(message)", file: file, line: line)
    }

    private func settledStore(_ fixture: LibraryStore? = nil) async -> LibraryStore {
        let store = fixture ?? LibraryStore()
        store.refresh()
        await wait(for: { store.hasLoadedInventory && !store.refreshing }, "the first full refresh")
        return store
    }

    private func makeMac(_ name: String) throws {
        let config = try fixture(name, format: "asif").appendingPathComponent("config.json")
        try String(contentsOf: config, encoding: .utf8).replacingOccurrences(of: "linux", with: "darwin")
            .write(to: config, atomically: true, encoding: .utf8)
    }

    func testPreviewCannotReconcileOrWriteTheLiveLibrary() throws {
        guard PreferenceFile.isTestHost else { return XCTFail("XCTest must be isolated") }
        XCTAssertThrowsError(try PreferenceFile.save(LibraryPreferences()))
        XCTAssertTrue(PreferenceFile.load().machines.isEmpty)
        let preview = home.appendingPathComponent("preview")
        let vault = GoldenVault(root: preview, pcStorage: PCStorage(root: preview))
        let store = LibraryStore(vault: vault)
        let vm = VM(Source: "local", Name: "ci-asif", Disk: 80, Size: 1, Accessed: "", Running: false, State: "stopped")
        store.preferences.machines[vm.key] = VMPreferences(machineIdentity: "demo")
        store.apply(InventorySnapshot(machines: [vm]))
        XCTAssertEqual(store.preferences.machines[vm.key]?.machineIdentity, "demo")
        try store.writePreferences(store.preferences)
    }

    func testGuestDiagnosticsSurviveWithoutAPipeAndReturnOnlyTheTail() async throws {
        let finished = expectation(description: "guest exit")
        let error = TartProcess.launchVM(["diagnostics"]) { result in
            XCTAssertTrue(result.succeeded)
            XCTAssertEqual(result.output.utf8.count, 65536)
            XCTAssertTrue(result.output.hasSuffix("end-of-log\n"))
            finished.fulfill()
        }
        XCTAssertNil(error)
        await fulfillment(of: [finished], timeout: 5)
    }

    func testMacQueueWakesWhileHiddenAndPreservesFIFO() async throws {
        try makeMac("one")
        try makeMac("two")
        try makeMac("cancel")
        let store = LibraryStore()
        store.preferences = LibraryPreferences()
        var live = MacOccupancy(names: ["marketing", "meetings"], systemCount: 2)
        store.macProbe = { live }
        store.startNamedVM("one", headless: true)
        store.startNamedVM("one")
        store.startNamedVM("cancel")
        store.startNamedVM("two", recovery: true)
        XCTAssertEqual(store.macQueue.map(\.name), ["one","cancel","two"])
        store.cancelMac(store.macQueue[1].id)
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(store.macSlots.full)
        XCTAssertEqual(try tartCalls("run"), 0)
        live.names.removeLast()
        store.checkMacQueue()
        XCTAssertEqual(store.macQueue.count, 2, "External guest still occupies the other slot")
        live.systemCount = 1
        try await wait(for: { try self.tartCalls("run") == 1 }, "automatic start")
        live.names.append("one")
        store.checkMacQueue()
        XCTAssertEqual(store.macQueue.map(\.name), ["two"])
        try await wait(for: { try self.tartCalls("run-end") == 1 && store.startingVMs.isEmpty && !store.refreshing }, "first shutdown")
        XCTAssertTrue(store.activity.contains { $0.arguments.contains("--no-graphics") && $0.arguments.last == "one" })
        live.names = ["one"]
        try await wait(for: { try self.tartCalls("run-end") == 2 && store.startingVMs.isEmpty && !store.refreshing }, "second shutdown")
        XCTAssertTrue(store.macQueue.isEmpty)
        XCTAssertNil(store.macGate)
        XCTAssertTrue(store.activity.contains { $0.arguments.last == "two" && $0.arguments.contains("--recovery") })
    }

    func testMacQueueRevalidatesTargetAndDoesNotDelayLinux() async throws {
        try makeMac("replaced")
        let store = LibraryStore()
        store.preferences = LibraryPreferences()
        store.macProbe = { MacOccupancy(systemCount: 2) }
        store.startNamedVM("replaced")
        store.startNamedVM("ci-raw")
        try await wait(for: { try self.tartCalls("run-end") == 1 && store.startingVMs.isEmpty && !store.refreshing }, "Linux launch")
        let folder = home.appendingPathComponent("vms/replaced")
        try FileManager.default.moveItem(at: folder, to: home.appendingPathComponent("old"))
        try makeMac("replaced")
        store.macProbe = { MacOccupancy() }
        store.checkMacQueue()
        await wait(for: { store.macQueue.isEmpty }, "invalidation of replaced VM")
        XCTAssertEqual(try tartCalls("run"), 1)
        XCTAssertTrue(store.activity.contains { $0.output.contains("Skipped") })
    }

    func testMacQueueHandlesInstallCapacityRaceWithoutRetryingDiskErrors() async throws {
        let store = LibraryStore()
        store.macProbe = { MacOccupancy() }
        let gate = try ContainerLock(home.appendingPathComponent("kiln-mac-start.lock"))
        var calls = 0
        store.submitMac("New Mac", action: "Install") { library in
            calls += 1
            let error = CommandResult(arguments: ["create","New Mac"], output: "The virtual machine failed to start.", status: 1)
            XCTAssertFalse(library.retryMacIfFull(error, name: "New Mac"))
            if calls == 1 {
                library.macProbe = { MacOccupancy(systemCount: 2) }
                XCTAssertTrue(library.retryMacIfFull(error, name: "New Mac"))
            }
        }
        XCTAssertEqual(calls, 0)
        gate.unlock()
        store.checkMacQueue()
        XCTAssertEqual(store.macQueue.first?.retries, 1)
        store.macProbe = { MacOccupancy() }
        store.checkMacQueue()
        XCTAssertEqual(calls, 1, "Respect backoff")
        store.macQueue[0].earliest = .distantPast
        store.checkMacQueue()
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(store.macQueue.isEmpty)
        XCTAssertNil(store.activeMac)
    }

    func testMacInstallAndNewNameConflict() async throws {
        let store = LibraryStore()
        store.macProbe = { MacOccupancy(names: ["a","b"]) }
        store.runAdvanced(["create","test-mac","--from-ipsw","latest"])
        store.runAdvanced(["create","conflict","--from-ipsw","latest"])
        XCTAssertEqual(try tartCalls("create"), 0)
        XCTAssertNil(store.creating)
        XCTAssertNotNil(store.nameProblem("TEST-MAC"))
        try makeMac("conflict")
        store.macProbe = { MacOccupancy(names: ["a"]) }
        try await wait(for: { try self.tartCalls("create") == 1 && !store.isBusy && !store.refreshing }, "queued IPSW")
        store.checkMacQueue()
        XCTAssertTrue(store.macQueue.isEmpty)
        XCTAssertEqual(store.completedVM, "test-mac")
        XCTAssertEqual(try tartCalls("create"), 1)
        XCTAssertTrue(store.errorMessage?.contains("already exists") == true)
    }

    func testMacOwnerResolution() throws {
        XCTAssertEqual(MacOccupancy.owner("marketing-studio-test-20261214202010-88197-a9e2a175"), "Marketing Studio · CI")
        let id = String(repeating: "c", count: 32)
        let dir = home.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(["id":id,"name":"Notes"]).write(to: dir.appendingPathComponent("run.json"))
        XCTAssertEqual(MacOccupancy.owner("kiln-" + id + "-12345678", runs: home), "Notes · Kiln")
        for prefix in ["kiln-ci-", "tart-ci-"] {
            let vm = prefix + "cccccccccc-test-20261214202010-88197-a9e2a175"
            XCTAssertEqual(MacOccupancy.owner(vm, runs: home), "Notes · Kiln")
            XCTAssertTrue(BuildWorker.matches(vm, run: id))
            XCTAssertFalse(BuildWorker.matches(vm, run: String(repeating: "d", count: 32)))
            XCTAssertFalse(BuildWorker.matches(vm, run: "cccccccccc"))
            XCTAssertFalse(BuildWorker.matches(vm + "/other", run: id))
            XCTAssertFalse(BuildWorker.matches(vm + "\n", run: id))
        }
    }

    func testPromotionConfirmsMediaAndPreservesInstallerAndLaunchOptions() async throws {
        let settings = home.appendingPathComponent("library.json")
        let store = await settledStore(LibraryStore(writePreferences: {
            try JSONEncoder().encode($0).write(to: settings)
        }))
        let vm = try XCTUnwrap(store.machines.first { $0.Name == "ci-asif" })
        let iso = home.appendingPathComponent("Ubuntu 26.ISO")
        let payload = Data("installer".utf8)
        try payload.write(to: iso)
        var options = VMRunOptions()
        options.disks = [VMDiskAttachment(path: iso.path, isInstaller: true)]
        options.noAudio = true
        options.rosettaTag = "rosetta"
        store.preferences = LibraryPreferences()
        store.preferences.machines[vm.key] = VMPreferences(machineIdentity: LibraryStore.identity(vm.Name), runOptions: options)
        let draft = "\(vm.id)/\(SettingsSection.boot.rawValue)"
        store.settingsDrafts[draft] = VMSettingsDraft(runOptions: options)
        XCTAssertNotNil(store.promotionIssue(vm)) // Storage maintenance still requires manual ejection.
        store.preparePromotion(vm)
        let request = try XCTUnwrap(store.goldenSheet)
        XCTAssertEqual(request.confirmationTitle, "Eject ISO & Promote")
        XCTAssertEqual(request.installers, options.disks)
        store.goldenSheet = nil
        XCTAssertEqual(store.preferences.machines[vm.key]?.runOptions, options)
        XCTAssertFalse(FileManager.default.fileExists(atPath: settings.path))
        store.preparePromotion(vm)
        store.protect(try XCTUnwrap(store.goldenSheet), note: "Ubuntu")
        await wait(for: { !store.isBusy }, "promotion with installer")
        let image = try XCTUnwrap(store.golden.image(vm.key), store.errorMessage ?? "")
        XCTAssertTrue(store.goldenVault.isIntact(image))
        options.disks = []
        XCTAssertEqual(try PreferenceFile.read(settings).machines[vm.key]?.runOptions, options)
        XCTAssertEqual(store.settingsDrafts[draft]?.runOptions, options)
        XCTAssertEqual(try Data(contentsOf: iso), payload)
    }

    func testPromotionRejectsDataDisksAndUnconfirmedChanges() async throws {
        let store = await settledStore(LibraryStore(writePreferences: { _ in XCTFail("Unexpected write") }))
        let vm = try XCTUnwrap(store.machines.first { $0.Name == "ci-raw" })
        let iso = VMDiskAttachment(path: "/tmp/a.iso", isInstaller: true)
        store.preferences = LibraryPreferences()
        store.preferences.machines[vm.key] = VMPreferences(machineIdentity: LibraryStore.identity(vm.Name), runOptions: VMRunOptions())
        for disk in [VMDiskAttachment(path: "/tmp/disk.img"), VMDiskAttachment(path: "/tmp/data.iso"),
                     VMDiskAttachment(path: "/tmp/a.iso", readOnly: false, isInstaller: true),
                     VMDiskAttachment(path: "/tmp/data.img", isInstaller: true)] {
            store.preferences.machines[vm.key]?.runOptions?.disks = [iso, disk]
            store.preparePromotion(vm)
            XCTAssertNil(store.goldenSheet)
            XCTAssertEqual(store.preferences.machines[vm.key]?.runOptions?.disks, [iso, disk])
        }
        store.preferences.machines[vm.key]?.runOptions?.disks = [iso]
        store.preparePromotion(vm)
        let replacement = VMDiskAttachment(path: iso.path, isInstaller: true)
        store.preferences.machines[vm.key]?.runOptions?.disks = [replacement]
        store.protect(try XCTUnwrap(store.goldenSheet), note: "")
        XCTAssertTrue(store.errorMessage?.contains("changed") == true)
        store.preparePromotion(vm)
        try Data().write(to: home.appendingPathComponent("vms/ci-raw/state.vzvmsave"))
        store.protect(try XCTUnwrap(store.goldenSheet), note: "")
        XCTAssertFalse(store.isBusy)
        XCTAssertTrue(store.golden.images.isEmpty)
        XCTAssertEqual(store.preferences.machines[vm.key]?.runOptions?.disks, [replacement])
    }

    func testPromotionRestoresMediaOnSaveAndVaultFailures() async throws {
        var fail = true
        var writes: [[VMDiskAttachment]] = []
        let store = await settledStore(LibraryStore(writePreferences: { library in
            if fail { throw PCError("Read only") }
            writes.append(library.machines["ci-asif"]?.runOptions?.disks ?? [])
        }))
        let vm = try XCTUnwrap(store.machines.first { $0.Name == "ci-asif" })
        var options = VMRunOptions()
        options.disks = ["a.iso", "b.iso"].map { VMDiskAttachment(path: "/tmp/" + $0, isInstaller: true) }
        store.preferences = LibraryPreferences()
        store.preferences.machines[vm.key] = VMPreferences(machineIdentity: LibraryStore.identity(vm.Name),
                                                            maintenanceFamily: UUID(), runOptions: options)
        store.preparePromotion(vm)
        let request = try XCTUnwrap(store.goldenSheet)
        XCTAssertEqual(request.action, .upgrade)
        XCTAssertEqual(request.confirmationTitle, "Eject ISOs & Promote")
        store.protect(request, note: "")
        XCTAssertFalse(store.isBusy)
        XCTAssertEqual(store.preferences.machines[vm.key]?.runOptions, options)
        fail = false
        store.protect(request, note: "") // No matching maintenance family in this vault.
        await wait(for: { !store.isBusy }, "rollback")
        XCTAssertEqual(writes, [[], options.disks])
        XCTAssertEqual(store.preferences.machines[vm.key]?.runOptions, options)
        XCTAssertTrue(store.golden.images.isEmpty)
    }

    func testPCPromotionEjectsCDFromSourceAndRecoveryCopy() async throws {
        let storage = PCStorage(root: home.appendingPathComponent("PCs"))
        let pc = EmulatedPC(name: "Test PC", iso: "/tmp/installer.iso")
        let dir = storage.directory(pc.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(pc).write(to: dir.appendingPathComponent("machine.json"))
        for file in ["disk.qcow2", "nvram.fd"] { try Data().write(to: dir.appendingPathComponent(file)) }
        let store = await settledStore(LibraryStore(pcStorage: storage, writePreferences: { _ in XCTFail("Unexpected write") }))
        let vm = try XCTUnwrap(store.machines.first { $0.pcID == pc.id })
        store.preparePromotion(vm)
        let request = try XCTUnwrap(store.goldenSheet)
        XCTAssertEqual(request.confirmationTitle, "Eject ISO & Promote")
        XCTAssertEqual(try storage.read(pc.id), pc)
        store.protect(request, note: "")
        await wait(for: { !store.isBusy }, "PC promotion")
        let image = try XCTUnwrap(store.golden.image(vm.key), store.errorMessage ?? "")
        XCTAssertNil(try storage.read(pc.id).iso)
        XCTAssertNil(store.pcs[vm.key]?.iso)
        let file = store.goldenVault.snapshot(image).appendingPathComponent("machine.json")
        XCTAssertNil(try JSONDecoder().decode(EmulatedPC.self, from: Data(contentsOf: file)).iso)
    }

    func testProtectedStartAndQuickLaunchOnlyDeleteSessionCopy() async throws {
        let store = await settledStore()
        store.preferences = LibraryPreferences()
        let base = try XCTUnwrap(store.machines.first { $0.Name == "ci-asif" })
        store.preparePromotion(base)
        let request = try XCTUnwrap(store.goldenSheet)
        store.protect(request, note: "CI")
        await wait(for: { !store.isBusy }, "promotion")
        let image = try XCTUnwrap(store.golden.image(base.key))
        store.start(base)
        store.delete(base)
        store.runAdvanced(["set", "ci-asif", "--memory", "2048"])
        store.runAdvanced(["prune", "--entries", "vms"])
        XCTAssertEqual(try tartCalls("run"), 0)
        XCTAssertEqual(try tartCalls("delete"), 0)
        XCTAssertEqual(try tartCalls("set"), 0)
        XCTAssertEqual(try tartCalls("prune"), 0)
        store.errorMessage = nil
        store.copyGolden(GoldenRequest(action: .quick, image: image), name: "")
        try await wait(for: { try self.tartCalls("delete") == 1 && !store.refreshing &&
            FileManager.default.fileExists(atPath: self.home.appendingPathComponent("removed").path) }, "quick launch cleanup")
        XCTAssertTrue(store.goldenVault.isIntact(image))
        XCTAssertNil(store.errorMessage)
        XCTAssertEqual(try tartCalls("clone"), 1)
        XCTAssertEqual(try tartCalls("run"), 1)
        XCTAssertTrue(store.temporaryGuests.isEmpty)
        let reloaded = LibraryStore()
        XCTAssertEqual(reloaded.golden, store.golden)
    }

    func testFirstBootDrainsInspectionAndReplaysRefreshOnce() async throws {
        let store = LibraryStore()
        store.preferences = LibraryPreferences()
        store.refresh()
        let account = GuestProvisioning(fullName: "Demo", username: "demo", password: UUID().uuidString,
                                       automaticLogin: true, remoteLogin: false)
        store.startNamedVM("ci-asif", provisioning: account)
        store.startNamedVM("ci-asif", provisioning: account)
        store.refresh()
        try await wait(for: { try self.tartCalls("run") == 1 }, "the queued launch")
        store.refresh()
        store.refresh()
        try await wait(for: { try self.tartCalls("run-end") == 1 && !store.refreshing }, "deferred inventory")
        let events = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").filter { $0 != "--version" }
        XCTAssertEqual(events, ["list", "list-end", "run", "run-end", "list", "list-end"])
        XCTAssertFalse(store.activity.contains { $0.arguments.joined().contains(account.password) })
    }

    func testConfigurationLaunchPrecedesRefreshAndFailureUnblocksInventory() async throws {
        let store = LibraryStore()
        store.preferences = LibraryPreferences()
        let placeholder = UUID().uuidString
        try Data().write(to: home.appendingPathComponent("fail"))
        store.run(["set", "ci-asif", "--cpu", "4"]) { success in
            XCTAssertTrue(success)
            store.run(["run", "--provisioning-opts", "password=\(placeholder)", "ci-asif"])
        }
        try await wait(for: { try self.tartCalls("list-end") == 1 && !store.refreshing }, "refresh after failure")
        let events = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").filter { $0 != "--version" }
        XCTAssertEqual(events, ["set", "run", "run-end", "list", "list-end"])
        XCTAssertTrue(store.errorMessage?.contains("First boot provisioning") == true)
        XCTAssertTrue(store.activity.first?.output.contains("VZErrorDomain") == true)
        let other = CommandResult(arguments: ["run", "--provisioning-opts", "password=\(placeholder)", "vm"],
                                  output: "Invalid option \(placeholder)", status: 1)
        XCTAssertEqual(other.vmLaunchError, "Invalid option <redacted>")
    }

    func testLibraryAndDetailsAppearBeforeTartAnswers() async throws {
        let store = LibraryStore()
        store.refresh()
        await wait(for: { store.hasLoadedInventory }, "the VM directory to be read")

        XCTAssertTrue(store.refreshing, "Tart's listing is still in flight.")
        XCTAssertEqual(store.machines.map(\.Name), ["ci-asif", "ci-raw"])
        XCTAssertEqual(store.selectedVM?.Name, "ci-asif")
        XCTAssertEqual(store.details?.CPU, 4, "Selecting a VM needs no `tart get`.")
        XCTAssertNil(store.machines.first?.Disk)

        await wait(for: { !store.refreshing }, "Tart's listing")
        XCTAssertEqual(store.machines.map(\.Name), ["ci-asif", "ci-raw", "host/image:base"])
        XCTAssertEqual(store.machines.first?.Disk, 80, "Tart supplies the ASIF capacity.")
        XCTAssertEqual(store.tartVersion, "9.9.9")
        XCTAssertEqual(try tartCalls("list"), 1)
        XCTAssertEqual(try tartCalls("get"), 0)
    }

    func testBurstOfRefreshRequestsAsksTartTwiceAndForItsVersionOnce() async throws {
        let store = LibraryStore()
        for _ in 0..<10 { store.refresh() }
        await wait(for: { store.hasLoadedInventory && !store.refreshing }, "the refreshes to drain")

        XCTAssertEqual(try tartCalls("list"), 2, "One pass in flight, then one for everything requested meanwhile.")
        XCTAssertEqual(try tartCalls("--version"), 1)
    }

    func testPassesOverAnUnchangedLibraryPublishNothing() async throws {
        let store = await settledStore()
        try await Task.sleep(nanoseconds: 500_000_000)
        var publishes = 0
        store.objectWillChange.sink { publishes += 1 }.store(in: &cancellables)

        for _ in 0..<5 {
            store.refreshLocalState()
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        XCTAssertEqual(publishes, 0)
    }

    func testPollingNoticesAVMStartingWithoutAskingTart() async throws {
        let store = await settledStore()
        let listings = try tartCalls("list")
        store.setPolling(true)
        defer { store.setPolling(false) }

        let config = home.appendingPathComponent("vms/ci-raw/config.json")
        let process = Process()
        let ready = Pipe()
        let release = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", "import fcntl,sys; f=open(sys.argv[1], 'r+'); fcntl.lockf(f, fcntl.LOCK_EX); print('ready', flush=True); sys.stdin.readline()", config.path]
        process.standardOutput = ready
        process.standardInput = release
        try process.run()
        defer {
            try? release.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        XCTAssertEqual(String(data: ready.fileHandleForReading.availableData, encoding: .utf8), "ready\n")

        await wait(for: { store.machines.first(where: { $0.Name == "ci-raw" })?.Running == true }, "the running state")
        XCTAssertEqual(try tartCalls("list"), listings, "Running state is read from the VM's lock, not from Tart.")
    }

    func testNewVMFolderIsNoticedAndTartIsAskedAboutIt() async throws {
        let store = await settledStore()
        let listings = try tartCalls("list")
        store.setPolling(true)
        defer { store.setPolling(false) }
        try await Task.sleep(nanoseconds: 200_000_000)

        try fixture("ci-new", format: "raw")

        await wait(for: { store.machines.contains { $0.Name == "ci-new" } }, "the new VM")
        // Only the folder watcher asks Tart again; the two-second tick never does.
        try await wait(for: { try tartCalls("list") > listings }, "Tart to be asked about the change")
        // Let that listing finish before the stub and its Tart home are removed.
        try await Task.sleep(nanoseconds: 700_000_000)
    }

    func testVerboseCommandOutputIsBatchedAndEndsComplete() async throws {
        let store = await settledStore()
        var publishes = 0
        store.$operation.dropFirst().sink { _ in publishes += 1 }.store(in: &cancellables)

        store.run(["chatter"], refreshAfter: false)
        await wait(for: { store.operation?.finishedAt != nil }, "the command to finish")

        XCTAssertEqual(store.operation?.progress, 1)
        XCTAssertTrue(store.operation?.detail.hasSuffix("100%\n") == true)
        XCTAssertLessThanOrEqual(publishes, 25, "Sixty lines of output must not mean sixty redraws.")
    }
}
