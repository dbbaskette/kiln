import XCTest
@testable import Kiln

final class ImageLibraryTests: XCTestCase {
    func testCachedTagAndDigestAndPublishedTagAreOneImage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let digest = "sha256:" + String(repeating: "a", count: 64)
        let repository = root.appendingPathComponent("localhost%3A5001/base")
        let pinned = repository.appendingPathComponent(digest)
        try FileManager.default.createDirectory(at: pinned, withIntermediateDirectories: true)
        try Data("disk".utf8).write(to: pinned.appendingPathComponent("disk.img"))
        try FileManager.default.createSymbolicLink(at: repository.appendingPathComponent("current"), withDestinationURL: pinned)
        let input = Data("""
        [
          {"Source":"OCI","Name":"localhost:5001/base:current","Disk":80,"Size":1,"Accessed":"2026-09-24T00:00:00Z","Running":false,"State":"stopped"},
          {"Source":"OCI","Name":"localhost:5001/base@\(digest)","Disk":80,"Size":1,"Accessed":"2026-09-24T00:00:00Z","Running":false,"State":"stopped"}
        ]
        """.utf8)
        let cached = try JSONDecoder().decode([VM].self, from: input)
        let images = ImageLibrary.group(cachedVMs: cached,
                                        registryImages: [RegistryImage(repository: "base", tag: "current", digest: digest)],
                                        cacheRoot: root)
        XCTAssertEqual(images.count, 1)
        XCTAssertTrue(images[0].searchIndex.containsSearchTerms("current cached published sha256:aaa"))
        XCTAssertFalse(images[0].searchIndex.containsSearchTerms("current sha256:bbb"))
        XCTAssertEqual(images[0].cachedReferences.count, 2)
        XCTAssertEqual(images[0].registryTags, ["current"])
        XCTAssertEqual(images[0].pinnedReference, "localhost:5001/base@\(digest)")
    }
}

extension ImageLibraryTests {
    func testLocalPublicationNamesAndNoImplicitCache() throws {
        let name = "Golden Gate Base Image"
        XCTAssertEqual(LocalPublication.suggested(name, version: 2), "golden-gate-base-image:v2")
        let plan = try LocalPublication(LocalPublication.suggested(name))
        XCTAssertEqual(plan.image.reference, "localhost:5001/golden-gate-base-image:base")
        XCTAssertEqual(plan.arguments(for: name).suffix(2), [name, plan.image.reference])
        XCTAssertFalse(plan.arguments(for: name).contains("--populate-cache"))
        for invalid in ["", "My VM:latest", "bad", "../bad:1", "x:foo:bar", "/repo:tag", "repo:", "server:5001/invalid:base"] {
            XCTAssertThrowsError(try LocalPublication(invalid))
        }
    }

    func testShelfNeverGuessesGoldenOrigins() throws {
        let id = UUID()
        let base = GoldenImage(id: id, family: id, version: 1, name: "demo", pcID: nil, identity: "local",
                               created: Date(), os: "linux", cpu: 2, memory: 4096, capacity: 64, note: "",
                               digest: String(repeating: "a", count: 64), files: [], stamp: [])
        let catalog = GoldenCatalog(images: [base], current: [id:id])
        let item = LibraryImage(id: "one", host: RegistryImage.host, repository: "demo",
                                digest: "sha256:" + String(repeating:"c", count:64), registryTags: ["release"])
        var prefs = LibraryPreferences()
        func shelf(_ search: String = "") -> VMImageShelf {
            VMImageShelf(catalog: catalog, preferences: prefs, images: [item], search: search)
        }
        XCTAssertEqual(shelf().separate, [item])
        let pin = try XCTUnwrap(item.pinnedReference)
        prefs.machines[base.key] = VMPreferences(machineIdentity: "stale", goldenPublications: [pin:id])
        XCTAssertEqual(shelf().separate, [item])
        prefs.machines[base.key]?.machineIdentity = base.identity
        XCTAssertEqual(shelf().copies[id], [item])
        XCTAssertEqual(shelf("release").bases, [base])
        XCTAssertTrue(shelf().separate.isEmpty)
        prefs.machines[base.key]?.goldenPublications = [pin:UUID()]
        XCTAssertEqual(shelf().separate, [item])
        prefs.machines[base.key]?.publishedImageReference = item.preferredReference
        prefs.machines[base.key]?.publishedImageDigest = item.digest
        XCTAssertEqual(shelf().separate, [item])
        prefs.machines[base.key]?.publishedImageFingerprint = base.digest
        XCTAssertEqual(shelf().copies[id], [item])
    }
}
