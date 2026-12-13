import Foundation
import XCTest
@testable import TartLibrary

final class LocalInventoryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func fixture(_ name: String, os: String = "darwin", format: String = "raw",
                         display: String = #"{"width":1024,"height":768}"#,
                         stacked: Bool = false, diskBytes: UInt64 = 0) throws -> URL {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"os":"\#(os)","cpuCount":4,"memorySize":4294967296,"diskFormat":"\#(format)","display":\#(display)}"#.utf8)
            .write(to: directory.appendingPathComponent("config.json"))
        for file in ["nvram.bin"] + (stacked ? ["manifest.json", "overlay.asif"] : ["disk.img"]) {
            try Data().write(to: directory.appendingPathComponent(file))
        }
        if diskBytes > 0 {
            // Sparse: gives the disk a capacity without writing any blocks.
            let handle = try FileHandle(forWritingTo: directory.appendingPathComponent("disk.img"))
            try handle.truncate(atOffset: diskBytes)
            try handle.close()
        }
        return directory
    }

    private func vm(_ name: String, source: String = "local", disk: Int? = nil, state: String = "stopped") -> VM {
        VM(Source: source, Name: name, Disk: disk, Size: 1, Accessed: "2026-10-02T00:00:00Z",
           Running: state == "running", State: state)
    }

    // MARK: Reading the VM directory

    func testReadsNamesStateAndConfigurationFromDisk() throws {
        try fixture("ci-raw", os: "linux", diskBytes: 3_000_000_000)
        let suspended = try fixture("ci-stacked", format: "asif", stacked: true)
        try Data().write(to: suspended.appendingPathComponent("state.vzvmsave"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("incomplete"), withIntermediateDirectories: true)

        let inventory = VMInventory.loadLocal(root: root)

        XCTAssertEqual(inventory.machines.map(\.Name), ["ci-raw", "ci-stacked"])
        XCTAssertEqual(inventory.machines.map(\.State), ["stopped", "suspended"])
        XCTAssertEqual(inventory.machines.map(\.Running), [false, false])
        XCTAssertTrue(inventory.machines.allSatisfy(\.isLocal))
        XCTAssertEqual(inventory.machines.first?.Disk, 3)
        XCTAssertNil(inventory.machines.last?.Disk, "ASIF capacity needs diskutil, which this path never runs.")
        XCTAssertEqual(inventory.details["ci-raw"]?.OS, "linux")
        XCTAssertEqual(inventory.details["ci-raw"]?.CPU, 4)
        XCTAssertEqual(inventory.details["ci-raw"]?.Memory, 4096)
        XCTAssertEqual(inventory.details["ci-raw"]?.Display, "1024x768")
        XCTAssertEqual(inventory.directoryNames, ["ci-raw", "ci-stacked", "incomplete"])
    }

    func testRunningStateComesFromTartsLock() throws {
        let directory = try fixture("ci-running")
        try fixture("ci-idle")
        let process = Process()
        let ready = Pipe()
        let release = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", "import fcntl,sys; f=open(sys.argv[1], 'r+'); fcntl.lockf(f, fcntl.LOCK_EX); print('ready', flush=True); sys.stdin.readline()", directory.appendingPathComponent("config.json").path]
        process.standardOutput = ready
        process.standardInput = release
        try process.run()
        defer {
            try? release.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        XCTAssertEqual(String(data: ready.fileHandleForReading.availableData, encoding: .utf8), "ready\n")

        let inventory = VMInventory.loadLocal(root: root)

        XCTAssertEqual(inventory.machines.map(\.State), ["stopped", "running"])
        XCTAssertEqual(inventory.machines.map(\.Running), [false, true])
        XCTAssertEqual(inventory.details["ci-running"]?.Running, true)
    }

    func testUnreadableVMIsSkippedWithoutFailingTheOthers() throws {
        try fixture("ci-good")
        let broken = try fixture("ci-broken")
        try Data("not JSON".utf8).write(to: broken.appendingPathComponent("config.json"))

        let inventory = VMInventory.loadLocal(root: root)

        XCTAssertEqual(inventory.machines.map(\.Name), ["ci-good"])
        XCTAssertTrue(inventory.directoryNames.contains("ci-broken"))
    }

    func testMissingVMDirectoryIsAnEmptyLibrary() {
        XCTAssertEqual(VMInventory.loadLocal(root: root.appendingPathComponent("missing")), VMInventory.LocalInventory())
    }

    func testDisplayKeepsTheUnitTartStores() throws {
        try fixture("ci-px", display: #"{"width":1920,"height":1200,"unit":"px"}"#)
        XCTAssertEqual(VMInventory.loadLocal(root: root).details["ci-px"]?.Display, "1920x1200px")
    }

    func testKnownStorageIsReusedAndOnlyNewVMsAreMeasured() throws {
        try fixture("ci-known")
        try fixture("ci-new")

        let inventory = VMInventory.loadLocal(root: root, reusingStorage: ["ci-known": 5_000_000_000, "ci-gone": 1])

        XCTAssertEqual(inventory.allocatedStorage["ci-known"], 5_000_000_000)
        XCTAssertEqual(inventory.machines.first(where: { $0.Name == "ci-known" })?.Size, 5)
        XCTAssertNotNil(inventory.allocatedStorage["ci-new"], "A VM with no known size is measured.")
        XCTAssertEqual(inventory.machines.first(where: { $0.Name == "ci-new" })?.Size, 0)
        XCTAssertNil(inventory.allocatedStorage["ci-gone"])
    }

    // MARK: Combining with Tart's own listing

    func testMergePrefersLiveStateAndFillsCapacityOnlyTartKnows() {
        var local = VMInventory.LocalInventory()
        local.machines = [vm("base", state: "running")]
        local.directoryNames = ["base"]

        let merged = VMInventory.merge(local: local, enriched: [
            vm("base", disk: 80), vm("host/image:base", source: "OCI", disk: 80)
        ])

        XCTAssertEqual(merged.map(\.Name), ["base", "host/image:base"])
        XCTAssertEqual(merged[0].State, "running")
        XCTAssertTrue(merged[0].Running)
        XCTAssertEqual(merged[0].Disk, 80)
        XCTAssertFalse(merged[1].isLocal)
    }

    func testMergeKeepsAVMOnlyTartCouldReadWhileItsFolderExists() {
        var local = VMInventory.LocalInventory()
        local.machines = [vm("base")]
        local.directoryNames = ["base", "odd"]

        let merged = VMInventory.merge(local: local, enriched: [vm("base"), vm("odd"), vm("deleted")])

        XCTAssertEqual(merged.map(\.Name), ["base", "odd"])
    }

    func testMergeBeforeTartAnswersIsTheLocalInventory() {
        var local = VMInventory.LocalInventory()
        local.machines = [vm("a"), vm("b", state: "suspended")]
        local.directoryNames = ["a", "b"]

        XCTAssertEqual(VMInventory.merge(local: local, enriched: []), local.machines)
    }

    func testLastKnownCapacitySurvivesAListingThatOmitsIt() {
        let carried = VMInventory.carryingCapacity(
            [vm("base", state: "running"), vm("new")],
            from: [vm("base", disk: 80)]
        )

        XCTAssertEqual(carried.map(\.Disk), [80, nil])
        XCTAssertEqual(carried[0].State, "running")
    }

    // MARK: Snapshot used by the two-second tick

    func testSnapshotDescribesTheLibraryWithoutRunningTart() throws {
        try fixture("ci-linux", os: "linux")
        try fixture("ci-stacked", format: "asif", stacked: true)

        let snapshot = InventorySnapshot.capture(root: root, enriched: [vm("host/image:base", source: "OCI", disk: 80)])

        XCTAssertEqual(snapshot.machines.map(\.Name), ["ci-linux", "ci-stacked", "host/image:base"])
        XCTAssertEqual(snapshot.operatingSystems, ["ci-linux": "linux", "ci-stacked": "darwin"])
        XCTAssertEqual(snapshot.diskLayouts, ["ci-linux": .standalone, "ci-stacked": .stacked])
        XCTAssertEqual(Set(snapshot.allocatedStorage.keys), ["ci-linux", "ci-stacked"])
        XCTAssertEqual(Set(snapshot.details.keys), ["ci-linux", "ci-stacked"])
        XCTAssertTrue(snapshot.clipboardDisabled.isEmpty)
        XCTAssertTrue(snapshot.clipboardEnabled.isEmpty)
    }

    func testSnapshotOfAnUnchangedLibraryIsEqualSoIdleTicksPublishNothing() throws {
        try fixture("ci-linux", os: "linux")
        try fixture("ci-stacked", format: "asif", stacked: true)

        let first = InventorySnapshot.capture(root: root)
        let second = InventorySnapshot.capture(root: root, storage: first.allocatedStorage)

        XCTAssertEqual(first, second)
        for machine in first.machines {
            let accessed = try XCTUnwrap(ISO8601DateFormatter().date(from: machine.Accessed))
            XCTAssertEqual(accessed, Calendar.current.startOfDay(for: accessed))
        }
    }

    /// Read-only comparison against this Mac's real library and installed Tart.
    func testLiveLibraryMatchesTartListing() throws {
        guard ProcessInfo.processInfo.environment["TART_TEST_LIVE_INVENTORY"] == "1" else {
            throw XCTSkip("Set TART_TEST_LIVE_INVENTORY=1 to compare the directory reader with `tart list` on this Mac.")
        }
        var started = Date()
        let listed = try VMInventory.load()
        let tartSeconds = Date().timeIntervalSince(started)
        started = Date()
        let first = InventorySnapshot.capture(enriched: listed)
        let captureSeconds = Date().timeIntervalSince(started)
        print(String(format: "tart list: %.0f ms; directory snapshot: %.2f ms; %d local, %d cached",
                     tartSeconds * 1000, captureSeconds * 1000,
                     listed.filter(\.isLocal).count, listed.filter { !$0.isLocal }.count))

        let tart = listed.filter(\.isLocal).sorted { $0.Name < $1.Name }
        let direct = VMInventory.loadLocal().machines
        XCTAssertEqual(direct.map(\.Name), tart.map(\.Name))
        XCTAssertEqual(direct.map(\.State), tart.map(\.State))
        XCTAssertEqual(direct.map(\.Running), tart.map(\.Running))
        for (mine, theirs) in zip(direct, tart) where mine.Disk != nil {
            XCTAssertEqual(mine.Disk, theirs.Disk, "Capacity of \(mine.Name)")
        }
        XCTAssertEqual(first.machines.map(\.id), tart.map(\.id) + listed.filter { !$0.isLocal }.map(\.id))
        XCTAssertEqual(first.machines.filter(\.isLocal).map(\.Disk), tart.map(\.Disk))

        // Reading the library must not itself change what the next read sees.
        Thread.sleep(forTimeInterval: 1.1)
        XCTAssertEqual(InventorySnapshot.capture(enriched: listed, storage: first.allocatedStorage), first)
    }

    func testSnapshotReusesStorageBetweenTicks() throws {
        try fixture("ci-linux", os: "linux")

        let snapshot = InventorySnapshot.capture(root: root, storage: ["ci-linux": 7_000_000_000])

        XCTAssertEqual(snapshot.allocatedStorage, ["ci-linux": 7_000_000_000])
        XCTAssertEqual(snapshot.machines.first?.Size, 7)
    }
}
