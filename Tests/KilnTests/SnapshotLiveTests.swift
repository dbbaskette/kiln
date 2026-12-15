import XCTest
@testable import Kiln

/// Opt-in only. The isolated Ubuntu lab has a boot service which reads
/// /opt/proof, exchanges a value via virtiofs, syncs, then powers down.
final class SnapshotLiveTests: XCTestCase {
    @MainActor
    func testLiveSnapshotRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["KILN_LIVE_SNAPSHOTS"], path == env["TART_HOME"],
              path.range(of: #"^/private/tmp/kiln-snapshots-[a-zA-Z0-9]+/live$"#, options: .regularExpression) != nil,
              realpath(path, nil).map({ ptr in defer { free(ptr) }; return String(cString: ptr) }) == path else {
            throw XCTSkip("Requires an isolated Ubuntu proof guest")
        }
        let root = CloneInference.vmRoot
        let lab = root.deletingLastPathComponent()
        let vault = GoldenVault(root: root, pcStorage: PCStorage(root: lab.appendingPathComponent("pc")),
                                projectDirectory: lab.appendingPathComponent("projects"))
        let fm = FileManager.default
        let base = try XCTUnwrap(VMInventory.loadLocal().machines.first { $0.Name == "kiln-lab-base" })
        let image: GoldenImage
        if let saved = try vault.load().image(base.key) { image = saved }
        else {
            let identity = try XCTUnwrap(ToolCatalog.vm(vault.cloneFolder(base)))
            let catalog = try vault.promote(base, identity: identity, details: VMInventory.details(name: base.Name), parent: nil, note: "Lab")
            image = try XCTUnwrap(catalog.image(base.key))
        }
        let store = LibraryStore(vault: vault, writePreferences: { _ in })
        store.preferences = LibraryPreferences()
        store.machines = [base]
        let child = "lab-" + UUID().uuidString
        let quick = "kiln-quick-" + UUID().uuidString
        defer {
            for key in [child, quick] where fm.fileExists(atPath: root.appendingPathComponent(key).path) {
                if (try? VMInventory.state(at: root.appendingPathComponent(key))) == "running" {
                    _ = TartProcess.run(["stop", key, "--timeout", "10"], timeout: 30)
                }
                XCTAssertTrue(TartProcess.run(["delete", key], timeout: 60).succeeded)
            }
        }

        func boot(_ name: String, read: String, write: String) async throws {
            let proof = lab.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: proof, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: proof) }
            try write.write(to: proof.appendingPathComponent("write"), atomically: true, encoding: .utf8)
            let args = ["run", "--no-graphics", "--no-audio", "--no-clipboard",
                        "--dir=" + proof.path + ":tag=proof", name]
            let launched = await withCheckedContinuation { continuation in
                store.run(args) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(launched, store.errorMessage ?? "VM did not launch")
            for _ in 0..<2100 {
                if store.errorMessage != nil { break }
                if fm.fileExists(atPath: proof.appendingPathComponent("result").path),
                   (try? VMInventory.state(at: root.appendingPathComponent(name))) != "running",
                   store.startingVMs[name] == nil, !store.refreshing,
                   store.activity.contains(where: { $0.arguments == args && $0.output != "Tart started. Waiting for the VM." }),
                   store.machines.first(where: { $0.Name == name })?.Running != true { break }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            XCTAssertNil(store.errorMessage)
            XCTAssertNotEqual(try? VMInventory.state(at: root.appendingPathComponent(name)), "running")
            let actual = try String(contentsOf: proof.appendingPathComponent("result"), encoding: .utf8)
            XCTAssertEqual(actual.trimmingCharacters(in: .newlines), read)
            print("Guest read \(read), wrote \(write) and shut down.")
        }

        let ok = await withCheckedContinuation { continuation in
            store.clone(source: base.Name, as: child, mode: .standalone) { continuation.resume(returning: $0) }
        }
        XCTAssertTrue(ok, store.errorMessage ?? "Clone failed")
        let vm = try XCTUnwrap(VMInventory.loadLocal().machines.first { $0.Name == child })
        store.machines = [base, vm]
        let origin = try XCTUnwrap(store.preferences.machines[child]?.snapshot)
        XCTAssertEqual(origin.baseID, image.id)
        let footprint = try XCTUnwrap(DiskFootprint.read(vault.cloneFolder(vm).appendingPathComponent("disk.img")))
        print("Disk allocated \(footprint.allocated), shared \(String(describing: footprint.shared))")
        if let shared = footprint.shared { XCTAssertGreaterThan(shared, 0) }
        try await boot(child, read: "original", write: "first")
        try await store.runSnapshot(.save("Known good"), vm: vm, origin: origin)
        let point = try XCTUnwrap(vault.checkpoints(origin).first)
        XCTAssertNotNil(store.checkpointRemovalIssue(vm))
        store.runAdvanced(["delete", child])
        XCTAssertNotNil(store.errorMessage)
        store.errorMessage = nil
        try await boot(child, read: "first", write: "second")
        try await store.runSnapshot(.rollback(point), vm: vm, origin: origin)
        try await boot(child, read: "first", write: "third")
        try await store.runSnapshot(.reset, vm: vm, origin: origin)
        try await boot(child, read: "original", write: "fourth")
        let history = try vault.checkpoints(origin)
        XCTAssertEqual(history.count, 3)
        for item in history { try await store.runSnapshot(.delete(item), vm: vm, origin: origin) }
        XCTAssertTrue(try vault.checkpoints(origin).isEmpty)

        XCTAssertTrue(TartProcess.run(["clone", base.Name, quick], timeout: 120).succeeded)
        store.temporaryGuests[quick] = try XCTUnwrap(LibraryStore.identity(quick))
        store.disposableOrigins[quick] = image
        try await boot(quick, read: "original", write: "temporary")
        // The actual app launch callback must remove only this disposable guest.
        for _ in 0..<300 where LibraryStore.identity(quick) != nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertNil(LibraryStore.identity(quick), store.errorMessage ?? "Disposable VM survived shutdown")
        XCTAssertTrue(vault.isIntact(image))
    }
}
