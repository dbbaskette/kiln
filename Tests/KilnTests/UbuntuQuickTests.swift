import XCTest
@testable import Kiln

final class UbuntuQuickTests: XCTestCase {
    // Opt-in production bridge test. Never run with a real library.
    func testLiveUbuntu() async throws {
        guard let home = ProcessInfo.processInfo.environment["KILN_DISPOSABLE_UBUNTU"],
              home == ProcessInfo.processInfo.environment["TART_HOME"],
              home.hasPrefix("/private/tmp/kiln-quick-"),
              try FileManager.default.contentsOfDirectory(atPath: home).isEmpty else {
            throw XCTSkip("Requires a new isolated TART_HOME")
        }
        let media = UbuntuInstaller(release: UbuntuRelease(version: "26.04.1", lts: true), edition: .desktop)
        let source = try await media.verified(to: UbuntuInstaller.downloads) { print($0.label) }
        var plan = UbuntuPlan(name: "Kiln Desktop Test", password: UUID().uuidString)
        plan.iso = source.file.path
        plan.checksum = source.checksum
        plan.autologin = true
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("CI/ubuntu_quick.py")
        try await UbuntuWorker.run(plan, script: script) { line in
            print(line)
            fflush(stdout)
        }
        let inventory = VMInventory.loadLocal()
        let vm = try XCTUnwrap(inventory.machines.first)
        XCTAssertEqual(vm.Name, plan.name)
        XCTAssertFalse(vm.Running)
        XCTAssertEqual(vm.State.lowercased(), "stopped")
        XCTAssertEqual(inventory.details[vm.key]?.OS, "linux")
        XCTAssertTrue(TartProcess.run(["delete",plan.name]).succeeded)
        XCTAssertTrue(VMInventory.loadLocal().machines.isEmpty)
    }

    func testPlansAndPrivatePreset() throws {
        var plan = UbuntuPlan(name: "Test", user: "tester", password: UUID().uuidString)
        XCTAssertNil(plan.problem)
        plan.choose(.server)
        XCTAssertEqual(plan.memory, 4)
        plan.profile = .ci
        plan.choose(.desktop)
        XCTAssertEqual(plan.profile, .ci)
        XCTAssertNil(plan.problem)
        XCTAssertEqual(plan.memory, 8)
        plan.profile = .custom
        plan.packages = "curl;touch /tmp/no"
        XCTAssertNotNil(plan.problem)
        plan.packages = "curl jq"
        plan.script = "a private script"
        let data = try JSONEncoder().encode(UbuntuPreset(plan))
        let text = String(decoding: data, as: UTF8.self)
        for secret in [plan.password, plan.script, plan.user] { XCTAssertFalse(text.contains(secret)) }
        XCTAssertNil(plan.problem)
        plan.name = "../outside"
        XCTAssertNotNil(plan.problem)
    }

    func testBridgeReceivesProgressAndTransmitsOnlyViaStdin() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try """
        import sys,json
        assert len(sys.argv)==1
        request=json.load(sys.stdin)
        assert request["password"]=="private-password" and request["profile"]=="clean"
        print("ready")
        """.write(to: file, atomically: true, encoding: .utf8)
        let ready = expectation(description: "Guest stage")
        try await UbuntuWorker.run(UbuntuPlan(password: "private-password"), script: file) { line in
            XCTAssertEqual(line, "ready")
            ready.fulfill()
        }
        await fulfillment(of: [ready], timeout: 5)
    }

    func testProvenanceRequiresVerifiedDigestAndRepository() throws {
        let tag = "localhost:5001/demo:current"
        let local = VM(Source: "oci", Name: tag, Disk: 50, Size: 1, Accessed: "", Running: false, State: "stopped")
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let images = ImageLibrary.group(cachedVMs: [local], registryImages: [RegistryImage(repository: "demo", tag: "current")], cacheRoot: cache)
        XCTAssertEqual(images.count, 2)
        let digest = "sha256:" + String(repeating: "b", count: 64)
        let plan = LocalStackedClonePlan(sourceName: "mac")
        let item = LibraryImage(id: "a", host: RegistryImage.host, repository: plan.repository, digest: digest, registryTags: ["base"])
        var source = VMPreferences(publishedImageDigest: digest, publishedImageReference: tag)
        XCTAssertFalse(item.origin(in: ["mac":source]).contains("mac"))
        source.publishedImageReference = plan.imageReference
        XCTAssertTrue(item.origin(in: ["mac":source]).contains("Linked"))
        XCTAssertEqual(item.linkedVMs(["child":VMPreferences(cloneImageReference: item.pinnedReference)], local: ["child"]), ["child"])
    }

    func testStackedCacheGuard() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let digest = "sha256:" + String(repeating: "b", count: 64)
        let item = LibraryImage(id: "a", host: "ghcr.io", repository: "demo", digest: digest, cachedReferences: ["ghcr.io/demo:tag"])
        let root = temp.appendingPathComponent("vms")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temp.appendingPathComponent("ghcr.io/demo/" + digest), withIntermediateDirectories: true)
        XCTAssertNil(item.removalIssue(root: root, cache: temp))
        let dir = root.appendingPathComponent("stack")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["overlay.asif","manifest.json"] { try Data().write(to: dir.appendingPathComponent(name)) }
        XCTAssertNotNil(item.removalIssue(root: root, cache: temp))
    }
}
