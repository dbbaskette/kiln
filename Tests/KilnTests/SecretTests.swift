import XCTest

@testable import Kiln

final class SecretTests: XCTestCase {
    func testKeychainLifecycle() throws {
        guard ProcessInfo.processInfo.environment["TART_TEST_KEYCHAIN"] == "1" else {
            throw XCTSkip("Needs a disposable Keychain item.")
        }
        let store = SecretVault(service: "dev.local.tartstudio.test." + UUID().uuidString)
        let grant = SecretGrant(scope: "ci", target: UUID().uuidString, label: "Fixture")
        let initial = SecretInfo(reference: "fixture/" + UUID().uuidString)
        let first = try SecretVault.generate()
        try store.add(initial, value: first)
        defer { if let info = try? store.list().first { try? store.delete(info) } }
        let item = try XCTUnwrap(store.list().first)
        XCTAssertEqual(item.id, initial.id)
        XCTAssertThrowsError(try store.checkRuntimeAccess(item.id))
        XCTAssertThrowsError(try store.resolve(item.reference, for: grant.id))
        XCTAssertThrowsError(try store.add(item, value: first))
        try store.update(item, grants: [grant])
        let allowed = try XCTUnwrap(store.list().first)
        try store.checkRuntimeAccess(item.id)
        XCTAssertTrue(SecretUse.read(item.id).isEmpty)
        XCTAssertTrue(try store.resolve(item.reference, for: grant.id) == first)
        XCTAssertThrowsError(try store.resolve(item.reference, for: "agent:" + grant.target))
        XCTAssertThrowsError(try store.update(item, grants: []))
        let rotated = try SecretVault.generate()
        try store.update(allowed, value: rotated)
        XCTAssertTrue(try store.resolve(item.reference, for: grant.id) == rotated)
        XCTAssertEqual(SecretUse.read(item.id).first?.count, 2)
        try store.update(try XCTUnwrap(store.list().first), grants: [])
        XCTAssertThrowsError(try store.resolve(item.reference, for: grant.id))
        try store.delete(try XCTUnwrap(store.list().first))
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertTrue(SecretUse.read(item.id).isEmpty)
    }

    func testImport() throws {
        let rows = try SecretImportRow.parse(
            "# Ignore\nexport API_TOKEN='x=y'\nPORT=8000\nSAVED=value\nBLANK=\n", existing: ["SAVED"])
        XCTAssertEqual(rows.map(\.selected), [true, false, false, false])
        XCTAssertTrue(rows[0].value == "x=y")
        XCTAssertTrue(rows[2].blocked)
        XCTAssertTrue(rows[3].blocked)
        XCTAssertThrowsError(try SecretImportRow.parse("A=a\nA=b", existing: []))
        XCTAssertThrowsError(try SecretImportRow.parse("broken", existing: []))
    }

    func testScopeAndExpiry() throws {
        let grant = SecretGrant(scope: "environment", target: "one", label: "demo")
        var info = SecretInfo(reference: "dev/token", grants: [grant])
        try info.authorize("environment:one")
        for name in ["ci:one", "agent:one", "environment:two", "container:one"] {
            XCTAssertThrowsError(try info.authorize(name))
        }
        info.expires = Date.distantPast
        XCTAssertThrowsError(try info.authorize(grant.id))
    }
    func testReferencesAndConflicts() throws {
        var spec = ContainerRecipe.shell.spec
        spec.secretBindings = [.init(key: "DB_PASSWORD", reference: "shared/postgres")]
        XCTAssertNil(spec.problem)
        let json = try JSONEncoder().encode(spec)
        XCTAssertTrue(String(decoding: json, as: UTF8.self).contains("DB_PASSWORD"))
        XCTAssertEqual(try JSONDecoder().decode(ContainerSpec.self, from: json), spec)
        spec.environment = ["DB_PASSWORD_FILE=/tmp/test"]
        XCTAssertNotNil(spec.problem)
        spec.environment = []
        spec.secretBindings?.append(.init(key: "OTHER", reference: "../test"))
        XCTAssertNotNil(spec.problem)
        XCTAssertFalse(SecretBinding.validKey("X\n"))
        XCTAssertTrue(SecretBinding.sensitive("DB_Password"))
        XCTAssertFalse(SecretBinding.sensitive("PORT"))
    }
    func testCopiedContainerCannotBorrowAccess() {
        let spec = ContainerRecipe.shell.spec
        let store = ContainerPaths(
            root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertThrowsError(try spec.secretIdentity(paths: store))
    }
    func testCIIdentityRequiresMatchingLeaseAndProject() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = ContainerPaths(root: home.appendingPathComponent("Containers"))
        let run = String(repeating: "a", count: 32)
        let project = "6746d59d741e4d0ebf4a537e28d75b72"
        let folder = home.appendingPathComponent("CI/runs/" + run)
        try ContainerPaths.makeFolder(folder)
        defer { try? FileManager.default.removeItem(at: home) }
        var spec = ContainerRecipe.shell.spec
        spec.secretContext = SecretContext(project: project, run: run, purpose: "ci")
        try ContainerPaths.makeFolder(paths.folder(spec.id))
        try Data(run.utf8).write(to: paths.folder(spec.id).appendingPathComponent("ci-owner"))
        let record: [String: Any] = [
            "id": run, "mode": "full", "project": project, "owned": [spec.id.uuidString], "path": "/tmp/fixture",
        ]
        try JSONSerialization.data(withJSONObject: record).write(to: folder.appendingPathComponent("run.json"))
        let lease = try ContainerLock(folder.appendingPathComponent("lease"))
        defer { lease.unlock() }
        XCTAssertEqual(try spec.validatedIdentity(paths: paths, home: home), "ci:" + project)
        spec.secretContext = SecretContext(project: project, run: run, purpose: "agent")
        XCTAssertThrowsError(try spec.validatedIdentity(paths: paths, home: home))
        spec.secretContext = SecretContext(project: project, run: run, purpose: "ci")
        lease.unlock()
        XCTAssertThrowsError(try spec.validatedIdentity(paths: paths, home: home))
    }

    func testStreamMasking() {
        let value = UUID().uuidString
        let input = Data("one\(value)two\(value)\(value)end".utf8)
        for i in 0...input.count {
            var filter = SecretFilter([value])
            let result =
                filter.push(input.prefix(i)) + filter.push(input.dropFirst(i)) + filter.push(Data(), final: true)
            XCTAssertTrue(String(decoding: result, as: UTF8.self) == "one[hidden]two[hidden][hidden]end")
        }
    }
}
