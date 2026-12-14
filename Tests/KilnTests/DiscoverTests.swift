import XCTest

@testable import Kiln

final class DiscoverTests: XCTestCase {
  private func fixture() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    return root
  }

  func testGoldenGatePreparedImages() {
    let version = BaseSource.preferredVersion(host: 27)
    XCTAssertEqual(version, "Golden Gate")
    XCTAssertTrue(BaseSource.macVersions.contains(version))
    XCTAssertEqual(BaseSource.preferredVersion(host: 26), "Tahoe")
    XCTAssertEqual(BaseSource.preferredVersion(host: 15), "Sequoia")
    for (source, variant) in [(BaseSource.mac, "base"), (.vanilla, "vanilla"), (.xcode, "xcode")] {
      XCTAssertEqual(source.image(version), "ghcr.io/cirruslabs/macos-golden-gate-\(variant):latest")
    }
  }

  func testCatalogKeepsRestoreImagesSeparateFromClones() {
    XCTAssertEqual(BaseSource.apple.image("Tahoe"), "")
    XCTAssertEqual(BaseSource.linux.image("Tahoe"), "")
    XCTAssertEqual(BaseSource.xcode.image("Tahoe"), "ghcr.io/cirruslabs/macos-tahoe-xcode:latest")
    XCTAssertEqual(BaseSource.mac.image("Sequoia"), "ghcr.io/cirruslabs/macos-sequoia-base:latest")
    XCTAssertTrue(BaseSource.allCases.allSatisfy { $0.link.scheme == "https" })
  }

  func testDetectionNeverRunsCodeOrGrantsAccess() throws {
    let folder = try fixture()
    for (file, kind) in [
      ("package.json", KitRecipe.Runtime.node), ("pom.xml", .java), ("Cargo.toml", .rust),
      ("go.mod", .go), ("pyproject.toml", .python),
    ] {
      let path = folder.appendingPathComponent(file)
      try Data("invalid".utf8).write(to: path)
      let model = KitRecipe.detect(folder)
      XCTAssertEqual(model.runtime, kind)
      let source = try model.source()
      XCTAssertFalse(source.contains("/src"))
      XCTAssertFalse(source.contains("skills"))
      XCTAssertFalse(source.contains("packages"))
      XCTAssertFalse(source.contains("mcp"))
      try FileManager.default.removeItem(at: path)
    }
  }

  func testMixedKitIncludesOnlyProfilePinAndNoPasswordValue() throws {
    var model = KitRecipe()
    model.base = "clean-mac"
    model.profile = SkillProfile(
      name: "review", stamp: String(repeating: "a", count: 64),
      members: ["test": "private-skill-id"])
    model.postgres = true
    let source = try model.source()
    XCTAssertFalse(source.contains("private-skill-id"))
    XCTAssertTrue(source.contains("$DB_PASSWORD"))
    let config = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: Data(source.utf8)) as? [String: Any])
    let services = try XCTUnwrap(config["services"] as? [String: [String: Any]])
    let access = try XCTUnwrap(services["work"]?["x-kiln"] as? [String: Any])
    XCTAssertEqual(access["skills"] as? [String: String], model.profile?.pin)
    let kiln = try XCTUnwrap(config["x-kiln"] as? [String: Any])
    let machines = try XCTUnwrap(kiln["machines"] as? [String: [String: Any]])
    XCTAssertEqual(machines["desktop"]?["skills"] as? [String: String], model.profile?.pin)
  }

  func testOneShotTestsRequireSourceAndNoPersistentVM() throws {
    var model = KitRecipe()
    model.runtime = .node
    model.runTests = true
    XCTAssertThrowsError(try model.source())
    model.shareSource = true
    XCTAssertTrue(try model.source().contains(".:/src:ro"))
    model.base = "dev"
    XCTAssertThrowsError(try model.source())
    model.runtime = .custom
    model.image = "$untrusted"
    XCTAssertThrowsError(try model.source())
  }

  func testNoVerifierWithoutGrantAndFailClosedWithGrant() throws {
    let root = try fixture()
    let vm = "vm:" + String(repeating: "a", count: 64)
    XCTAssertNil(try SkillMount.resolve([vm], resources: nil, root: root))
    let dir = root.appendingPathComponent("skills")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try JSONEncoder().encode(["bindings": [vm: "test"]]).write(
      to: dir.appendingPathComponent("library.json"))
    XCTAssertThrowsError(try SkillMount.resolve([vm], resources: nil, root: root))
    XCTAssertNil(try SkillMount.resolve(["other"], resources: nil, root: root))
  }

  func testGuestLinkDoesNotOverwriteExistingSkills() throws {
    let root = try fixture()
    let mount = root.appendingPathComponent("guest skills")
    for name in ["demo", "existing"] {
      let folder = mount.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data().write(to: folder.appendingPathComponent("SKILL.md"))
    }
    let client = root.appendingPathComponent(".agents/skills")
    try FileManager.default.createDirectory(at: client, withIntermediateDirectories: true)
    let existing = client.appendingPathComponent("existing")
    try Data("keep".utf8).write(to: existing)
    let cmd = SkillProfile.linkCommand(mac: false, claude: false).replacingOccurrences(
      of: "/kiln-skills", with: mount.path)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/sh")
    proc.arguments = ["-c", cmd]
    proc.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin"]
    try proc.run()
    proc.waitUntilExit()
    XCTAssertEqual(proc.terminationStatus, 0)
    XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep")
    XCTAssertEqual(
      try FileManager.default.destinationOfSymbolicLink(
        atPath: client.appendingPathComponent("demo").path),
      mount.appendingPathComponent("demo").path)
  }
}
