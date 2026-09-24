import Foundation
import XCTest
@testable import TartLibrary

final class CloneInferenceTests: XCTestCase {
    func testMatchingMacOSConfigsIdentifyOldestBase() throws {
        let base = Data("""
        {"os":"darwin","ecid":"same-id","hardwareModel":"same-model","cpuCount":4,"macAddress":"one"}
        """.utf8)
        let cloned = Data("""
        {"hardwareModel":"same-model","macAddress":"two","cpuCount":4,"ecid":"same-id","os":"darwin"}
        """.utf8)
        let changed = Data("""
        {"os":"darwin","ecid":"different-id","hardwareModel":"same-model","cpuCount":4,"macAddress":"three"}
        """.utf8)
        let first = try XCTUnwrap(CloneInference.fingerprint(for: base))
        let second = try XCTUnwrap(CloneInference.fingerprint(for: cloned))
        let independent = try XCTUnwrap(CloneInference.fingerprint(for: changed))
        let start = Date(timeIntervalSince1970: 1_000)
        let candidates = [
            CloneCandidate(name: "test-2", fingerprint: second, createdAt: start.addingTimeInterval(20)),
            CloneCandidate(name: "base", fingerprint: first, createdAt: start),
            CloneCandidate(name: "independent", fingerprint: independent, createdAt: start.addingTimeInterval(5)),
            CloneCandidate(name: "test-1", fingerprint: second, createdAt: start.addingTimeInterval(10))
        ]
        XCTAssertEqual(CloneInference.infer(candidates: candidates), ["test-1": "base", "test-2": "base"])
    }

    func testDoesNotInferLinuxOrAmbiguousCreationOrder() throws {
        let linux = Data("""
        {"os":"linux","cpuCount":4,"macAddress":"one"}
        """.utf8)
        XCTAssertNil(CloneInference.fingerprint(for: linux))
        let fingerprint = Data("same".utf8)
        let at = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(CloneInference.infer(candidates: [
            CloneCandidate(name: "a", fingerprint: fingerprint, createdAt: at),
            CloneCandidate(name: "b", fingerprint: fingerprint, createdAt: at)
        ]).isEmpty)
    }

    func testDiskLayoutsDistinguishIndependentAndStackedDisks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let standalone = root.appendingPathComponent("standalone")
        let stacked = root.appendingPathComponent("stacked")
        try FileManager.default.createDirectory(at: standalone, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stacked, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: standalone.appendingPathComponent("disk.img").path, contents: Data())
        FileManager.default.createFile(atPath: stacked.appendingPathComponent("manifest.json").path, contents: Data())
        FileManager.default.createFile(atPath: stacked.appendingPathComponent("overlay.asif").path, contents: Data())
        XCTAssertEqual(VMDiskLayout.inspect(name: "standalone", root: root), .standalone)
        XCTAssertEqual(VMDiskLayout.inspect(name: "stacked", root: root), .stacked)
    }
}
