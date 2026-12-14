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
