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

    private func settledStore() async -> LibraryStore {
        let store = LibraryStore()
        store.refresh()
        await wait(for: { store.hasLoadedInventory && !store.refreshing }, "the first full refresh")
        return store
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
