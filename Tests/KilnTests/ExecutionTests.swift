import XCTest
import AppKit
@testable import Kiln

final class ExecutionTests: XCTestCase {
    func testIntelSettingsAndInheritance() throws {
        var prefs = try JSONDecoder().decode(VMPreferences.self, from: Data(#"{"shares":[]}"#.utf8))
        XCTAssertFalse(prefs.wantsIntelApps(linux: false))
        prefs.setIntelApps(true, linux: true)
        let args = try XCTUnwrap(prefs.runOptions).arguments(vmName: "test", shares: [])
        XCTAssertEqual(args.suffix(3), ["--rosetta", "rosetta", "test"])
        prefs.runOptions?.rosettaTag = "custom"
        prefs.setIntelApps(true, linux: true)
        XCTAssertEqual(prefs.cloneSettings(source: "test", pinnedImage: nil, includeShares: false).runOptions?.rosettaTag, "custom")
        prefs.setIntelApps(false, linux: true)
        XCTAssertFalse(prefs.wantsIntelApps(linux: true))
        prefs.setIntelApps(true, linux: false)
        XCTAssertTrue(prefs.cloneSettings(source: "test", pinnedImage: nil, includeShares: false).wantsIntelApps(linux: false))
        XCTAssertFalse(try XCTUnwrap(prefs.runOptions).arguments(vmName: "mac", shares: []).contains("--rosetta"))
    }

    func testCompatibilityIsNeverAssumed() {
        typealias Intel = IntelCompatibility
        for tag in ["", "x;echo bad", "a\n", "$(date)", "-h", "../other", "two words"] {
            XCTAssertNil(Intel.linuxSetup(tag: tag))
        }
        XCTAssertTrue(Intel.attached("tag", arguments: ["--rosetta=tag"]))
        XCTAssertEqual(Intel.check(name: "vm", linux: true, tag: "tag", setup: true, arguments: []) { _ in
            XCTFail("Must not run setup against an unattached guest")
            return CommandResult(arguments: [], output: "", status: 1)
        }, .restart)
        var outputs = ["setup", "ok", "registered\n"]
        let state = Intel.check(name: "vm", linux: true, tag: "tag", setup: true, arguments: ["--rosetta", "tag"]) { args in
            XCTAssertEqual(args.prefix(3), ["exec","vm","/bin/sh"])
            return CommandResult(arguments: args, output: outputs.removeFirst(), status: 0)
        }
        XCTAssertEqual(state, .registered)
        XCTAssertTrue(outputs.isEmpty)
        for (output, expected) in [("x86_64\n", Intel.State.verified), ("arm64", .setup)] {
            XCTAssertEqual(Intel.check(name: "mac", linux: false, tag: "", setup: true, arguments: []) { args in
                XCTAssertFalse(args.contains("--install-rosetta"))
                return CommandResult(arguments: args, output: output, status: 0)
            }, expected)
        }
    }

    @MainActor func testIdenticalNamesKeepSeparateIdentity() {
        let pc = EmulatedPC(name: "same")
        let mac = VM(Source: "local", Name: pc.name, Disk: 10, Size: 1, Accessed: "", Running: false, State: "stopped")
        let intel = VM(Source: "qemu", Name: pc.name, Disk: 30, Size: 1, Accessed: "", Running: false, State: "stopped", pcID: pc.id)
        XCTAssertEqual(intel.key, pc.key)
        XCTAssertFalse(intel.isTart)
        XCTAssertTrue(intel.isLocal)
        XCTAssertNotEqual(mac.id, intel.id)
        let rows = VMFamilies.rows([mac, intel], parents: [mac.Name: "base"], collapsed: [])
        XCTAssertEqual(rows.count, 2)
        let store = LibraryStore()
        store.preferences = LibraryPreferences()
        store.preferences.machines[mac.key] = VMPreferences(cloneSource: "base")
        store.apply(InventorySnapshot(pcs: [pc.key: pc], machines: [mac,intel]))
        XCTAssertNotNil(store.relationship(for: mac))
        XCTAssertNil(store.relationship(for: intel))
        XCTAssertNotNil(store.nameProblem("SAME"))
    }

    func testInputValidation() {
        var pc = EmulatedPC(name: "test")
        XCTAssertNil(pc.problem)
        pc.cpu = -1
        XCTAssertNotNil(pc.problem)
        pc.cpu = 1
        pc.iso = "/not-real.iso"
        XCTAssertNotNil(pc.problem)
        pc.iso = "/ubuntu-arm64.iso"
        XCTAssertTrue(pc.problem?.contains("ARM") == true)
        pc.iso = nil
        pc.name = "../vm"
        XCTAssertNotNil(pc.problem)
    }

    func testLiveEmulation() throws {
        guard ProcessInfo.processInfo.environment["TART_TEST_QEMU"] == "1" else { throw XCTSkip("Opt in to QEMU smoke tests") }
        let storage = PCStorage(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try FileManager.default.createDirectory(at: storage.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: storage.root) }
        let iso = storage.root.appendingPathComponent("test, read only.iso")
        try Data(count: 2048 * 32).write(to: iso)
        for firmware in EmulatedPC.Firmware.allCases {
            var pc = EmulatedPC(name: "PC, test", firmware: firmware, cpu: 1, memory: 512, diskGB: 2, iso: iso.path, network: firmware == .uefi)
            if pc.network { pc.forwards = [.init(host:Int.random(in:40500...45000), guest:80)] }
            let folder = storage.directory(pc.id)
            try storage.create(pc)
            XCTAssertThrowsError(try storage.create(pc))
            XCTAssertEqual(try storage.read(pc.id), pc)
            let arguments = try storage.arguments(pc)
            XCTAssertTrue(arguments.contains("cocoa"))
            XCTAssertTrue(arguments.contains(where: { $0.contains("test,, read only.iso") && $0.contains("readonly=on") }))
            try String(getpid()).write(to: folder.appendingPathComponent("qemu.pid"), atomically: true, encoding: .utf8)
            XCTAssertNil(storage.processID(pc))
            let process = try storage.launch(pc, display: false)
            defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
            for _ in 0..<40 where process.isRunning && storage.processID(pc) == nil { Thread.sleep(forTimeInterval: 0.1) }
            Thread.sleep(forTimeInterval: 1)
            let log = try String(contentsOf: folder.appendingPathComponent("last-run.log"), encoding: .utf8)
            guard process.isRunning, storage.processID(pc) == process.processIdentifier else {
                XCTFail("QEMU failed to start or match its pid for \(firmware) \(log)")
                return
            }
            if let forward = pc.forwards?.first {
                let actual = try XCTUnwrap(VMRuntimeOptions.processArguments(process.processIdentifier))
                XCTAssertEqual(PortBinding.qemuBindings(actual),try PortBinding.plan([forward]))
                XCTAssertThrowsError(try PortBinding.checkAvailable(PortBinding.plan([forward])))
            }
            var inventory = InventorySnapshot()
            storage.appendInventory(to: &inventory)
            XCTAssertEqual(inventory.machines.first { $0.id == pc.key }?.Running, true)
            XCTAssertThrowsError(try storage.update(pc))
            XCTAssertThrowsError(try storage.launch(pc, display: false))
            process.terminate()
            process.waitUntilExit()
            XCTAssertNil(storage.processID(pc))
            pc.iso = nil
            pc.name = "Renamed"
            try storage.update(pc)
            XCTAssertEqual(try storage.read(pc.id), pc)
            XCTAssertTrue(FileManager.default.fileExists(atPath: iso.path))
        }
    }

    @MainActor func testLiveDisplay() async throws {
        guard ProcessInfo.processInfo.environment["TART_TEST_PC_DISPLAY"] == "1" else { throw XCTSkip("Needs a graphical session") }
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = PCStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let pc = EmulatedPC(name: "Temporary display check", cpu: 1, memory: 512, diskGB: 1, network: false)
        let owner = LibraryStore(pcStorage: storage)
        try await owner.createPC(pc, start: true)
        let process = try XCTUnwrap(owner.pcProcesses[pc.id])
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let reopened = LibraryStore(pcStorage: storage)
        var snapshot = InventorySnapshot()
        storage.appendInventory(to: &snapshot)
        reopened.apply(snapshot)
        let vm = try XCTUnwrap(reopened.machines.first)
        XCTAssertTrue(vm.Running, owner.errorMessage ?? "Display failed")
        let app = try XCTUnwrap(NSRunningApplication(processIdentifier: process.processIdentifier))
        XCTAssertEqual(app.activationPolicy, .regular)
        reopened.connect(vm)
        XCTAssertNil(reopened.errorMessage)
        reopened.stopMachine(vm)
        for _ in 0..<40 where process.isRunning { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertFalse(process.isRunning)
        XCTAssertNil(reopened.errorMessage)
        XCTAssertNil(owner.errorMessage)
    }

    func testBootInstaller() throws {
        guard let path = ProcessInfo.processInfo.environment["TART_TEST_BOOT_ISO"] else { throw XCTSkip("Needs a test installer") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = PCStorage(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let pc = EmulatedPC(name: "Installer", cpu: 2, memory: 1024, diskGB: 2, iso: path, network: false)
        try storage.create(pc)
        let process = Process()
        process.executableURL = try XCTUnwrap(storage.prefix).appendingPathComponent("bin/qemu-system-x86_64")
        process.currentDirectoryURL = storage.directory(pc.id)
        var args = try storage.arguments(pc, display: false)
        let monitor = try XCTUnwrap(args.firstIndex(of: "-monitor"))
        args[monitor + 1] = "stdio"
        process.arguments = args
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        let image = storage.directory(pc.id).appendingPathComponent("boot.png")
        for _ in 0..<5 {
            Thread.sleep(forTimeInterval: 7)
            XCTAssertTrue(process.isRunning)
            guard process.isRunning else { return }
            try input.fileHandleForWriting.write(contentsOf: Data("screendump boot.png -f png\n".utf8))
            Thread.sleep(forTimeInterval: 0.6)
            if let data = try? Data(contentsOf: image), data.starts(with: [137,80,78,71]) {
                try data.write(to: URL(fileURLWithPath: path + ".boot.png"), options: .atomic)
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: image.path))
    }

    func testLiveMacProbe() throws {
        guard let name = ProcessInfo.processInfo.environment["TART_TEST_TRANSFER_VM"],
              name.hasPrefix("tart-workspace-test-") else { throw XCTSkip("Needs a disposable macOS guest") }
        let pid = try XCTUnwrap(VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(name)))
        let state = IntelCompatibility.checkGuest(name: name, pid: pid, linux: false, tag: "", setup: false)
        print("macOS Intel probe", state)
        XCTAssertTrue([.verified, .setup].contains(state))
    }

    @MainActor func testLiveLinuxTranslation() async throws {
        guard let name = ProcessInfo.processInfo.environment["TART_TEST_LINUX_TRANSLATION"],
              name.hasPrefix("tart-workspace-linux-test-") else { throw XCTSkip("Needs a disposable ARM Linux guest") }
        let pid = try XCTUnwrap(VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(name)))
        let store = LibraryStore()
        var prefs = VMPreferences()
        prefs.setIntelApps(true, linux: true)
        store.preferences = LibraryPreferences()
        store.preferences.machines[name] = prefs
        store.prepareIntelApps(name: name, pid: pid, linux: true, tag: "rosetta")
        for _ in 0..<100 where store.intelLaunches[name]?.state == .checking {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        let status = store.intelLaunches[name]?.state
        print("Linux Intel probe", String(describing: status))
        XCTAssertEqual(status, .registered)
    }
}
