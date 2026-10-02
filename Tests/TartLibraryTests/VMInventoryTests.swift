import Foundation
import XCTest
@testable import TartLibrary

final class VMInventoryTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func fixture(_ name: String, stacked: Bool = false) throws -> URL {
        let directory = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"os":"darwin","cpuCount":4,"memorySize":4294967296,"diskFormat":"asif","display":{"width":1024,"height":768}}"#.utf8)
            .write(to: directory.appendingPathComponent("config.json"))
        for file in ["nvram.bin"] + (stacked ? ["manifest.json", "overlay.asif"] : ["disk.img"]) {
            try Data().write(to: directory.appendingPathComponent(file))
        }
        return directory
    }

    private func busy(_ arguments: [String]) -> CommandResult {
        CommandResult(arguments: arguments, output: "image info --plist /tmp/vm/disk.img: Resource temporarily unavailable", status: 1)
    }

    private func fallbackRunner(_ arguments: [String]) -> CommandResult {
        if arguments.contains("--source") {
            return CommandResult(arguments: arguments, output: #"[{"Source":"OCI","Name":"host/image:base","Disk":80,"Size":1,"Accessed":"2026-10-02T00:00:00Z","Running":false,"State":"stopped"}]"#, status: 0)
        }
        return busy(arguments)
    }

    func testBusyDiskFallbackDiscoversNewVMsRemovesDeletedVMsAndKeepsCache() throws {
        let first = try fixture("ci-first")
        // A stale control socket must not count as a live VM.
        try Data().write(to: first.appendingPathComponent("control.sock"))
        var inventory = try VMInventory.load(root: root, run: fallbackRunner, capacity: { _, _ in nil })
        XCTAssertEqual(inventory.map(\.Name), ["ci-first", "host/image:base"])
        XCTAssertEqual(inventory.first?.State, "stopped")
        XCTAssertNil(inventory.first?.Disk)
        XCTAssertEqual(inventory.first?.diskCapacityLabel, "Unavailable")

        let stacked = try fixture("ci-new-stacked", stacked: true)
        try Data().write(to: stacked.appendingPathComponent("state.vzvmsave"))
        try FileManager.default.removeItem(at: first)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("incomplete"), withIntermediateDirectories: true)
        inventory = try VMInventory.load(root: root, run: fallbackRunner, capacity: { _, _ in nil })
        XCTAssertEqual(inventory.map(\.Name), ["ci-new-stacked", "host/image:base"])
        XCTAssertEqual(inventory.first?.State, "suspended")
    }

    func testReadsRealTartStyleLockWithoutTakingOrReleasingIt() throws {
        let directory = try fixture("ci-running")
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
        XCTAssertEqual(try VMInventory.runningPID(at: directory), process.processIdentifier)
        let other = try fixture("ci-other")
        XCTAssertNil(try VMInventory.runningPID(at: other))
        let inventory = try VMInventory.load(root: root, run: fallbackRunner, capacity: { _, _ in nil })
        XCTAssertEqual(inventory.first(where: { $0.Name == "ci-running" })?.Running, true)
        XCTAssertEqual(inventory.first(where: { $0.Name == "ci-running" })?.State, "running")
        let details = try VMInventory.details(name: "ci-running", root: root, run: fallbackRunner)
        XCTAssertTrue(details.Running)
        XCTAssertEqual(details.CPU, 4)
        XCTAssertEqual(details.Memory, 4096)
        XCTAssertEqual(details.Display, "1024x768")
        XCTAssertNil(details.Disk)
        XCTAssertEqual(try VMInventory.state(at: directory), "running")
        try release.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(try VMInventory.state(at: directory), "stopped")
        XCTAssertNil(try VMInventory.runningPID(at: directory))
    }

    func testSuccessfulCLIInventoryDoesNotReadFilesystemOrInvokeFallback() throws {
        var calls = 0
        let machines = try VMInventory.load(root: root.appendingPathComponent("missing"), run: { args in
            calls += 1
            return CommandResult(arguments: args, output: "[]", status: 0)
        })
        XCTAssertTrue(machines.isEmpty)
        XCTAssertEqual(calls, 1)
    }

    func testFallbackReadsCapacityWithoutCallingGetOrChangingRecency() throws {
        let directory = try fixture("ci-stopped")
        let before = try directory.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
        let machines = try VMInventory.load(root: root, run: { args in
            XCTAssertNotEqual(args.first, "get")
            return self.fallbackRunner(args)
        }, capacity: { disk, format in
            XCTAssertEqual(disk.lastPathComponent, "disk.img")
            XCTAssertEqual(format, "asif")
            return 80
        })
        XCTAssertEqual(machines.first?.Disk, 80)
        let after = try directory.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
        XCTAssertEqual(before, after)
    }

    func testUnrelatedFailuresAndMalformedJSONAreNotSilentlyHidden() throws {
        XCTAssertThrowsError(try VMInventory.load(root: root, run: { args in
            CommandResult(arguments: args, output: "permission denied", status: 1)
        }))
        XCTAssertThrowsError(try VMInventory.load(root: root, run: { args in
            CommandResult(arguments: args, output: "not JSON", status: 0)
        }))
        _ = try fixture("ci-busy")
        XCTAssertThrowsError(try VMInventory.load(root: root, run: { args in
            args.contains("--source") ? CommandResult(arguments: args, output: "cache unavailable", status: 1) : self.busy(args)
        }, capacity: { _, _ in nil }))
    }
}
