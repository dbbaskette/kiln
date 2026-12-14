import Foundation
import XCTest
@testable import Kiln

final class LiveMacQueueTests: XCTestCase {
    /// The shared macOS test runner owns two disposable guests. This test
    /// submits a third private clone through the same path as the Start button.
    @MainActor func testLiveSlotHandoff() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let release = env["KILN_SLOT_RELEASE"], let base = env["KILN_SLOT_BASE"],
              env["TART_NO_AUTO_PRUNE"] == "1" else { throw XCTSkip("Needs two disposable slot fixtures") }
        let first = URL(fileURLWithPath: release)
        let occupancy = MacOccupancy.read()
        guard occupancy.names.count == 2, occupancy.names.contains(first.lastPathComponent),
              occupancy.names.allSatisfy({ $0.hasPrefix("kiln-slot-") }),
              FileManager.default.fileExists(atPath: first.appendingPathComponent("ready").path)
        else { return XCTFail("Expected two owned fixtures") }
        let name = "kiln-queue-probe-" + UUID().uuidString.lowercased()
        let folder = CloneInference.vmRoot.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: folder.path) else { return XCTFail("Fixture already exists") }
        let clone = TartProcess.run(["clone", base, name], timeout: 120)
        guard clone.succeeded else { return XCTFail("Could not create fixture") }
        let identity = try XCTUnwrap(LibraryStore.identity(name))
        defer {
            if LibraryStore.identity(name) == identity {
                if (try? VMInventory.runningPID(at: folder)) != nil {
                    XCTAssertTrue(TartProcess.run(["stop",name], timeout: 45).succeeded)
                }
                if LibraryStore.identity(name) == identity, (try? VMInventory.state(at: folder)) == "stopped" {
                    XCTAssertTrue(TartProcess.run(["delete",name], timeout: 45).succeeded)
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        }
        let store = LibraryStore()
        store.preferences = LibraryPreferences()
        store.startNamedVM(name, headless: true)
        XCTAssertEqual(store.macQueue.map(\.name), [name])
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(try VMInventory.state(at: folder), "stopped")
        XCTAssertEqual(store.macQueue.count, 1)
        print("Queued \(name) behind \(occupancy.names) at \(occupancy.summary)")
        try Data().write(to: first.appendingPathComponent("release"))
        for _ in 0..<60 {
            if try VMInventory.runningPID(at: folder) != nil { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertTrue(store.macQueue.isEmpty)
        XCTAssertNotNil(try VMInventory.runningPID(at: folder))
        for _ in 0..<90 {
            if await Task.detached(operation: {
                TartProcess.run(["exec",name,"/usr/bin/true"], timeout: 5).succeeded
            }).value {
                print("Automatic launch verified by the guest agent for \(name)")
                return
            }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail("Guest did not become ready")
    }
}
