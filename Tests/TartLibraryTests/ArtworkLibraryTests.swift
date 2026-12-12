import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import TartLibrary

final class ArtworkLibraryTests: XCTestCase {
    private var root: URL!
    private var library: ArtworkLibrary!
    private var image: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = ArtworkLibrary(directory: root.appendingPathComponent("Artwork"))
        image = root.appendingPathComponent("My original.png")
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 2400, height: 1200, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.14, green: 0.5, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 2400, height: 1200))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(image as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func save(_ preferences: LibraryPreferences) throws {
        try JSONEncoder().encode(preferences).write(to: root.appendingPathComponent("library.json"), options: .atomic)
    }

    func testOriginalCanMoveAndSettingsSurviveReload() throws {
        let prepared = try ArtworkLibrary.prepare(image)
        XCTAssertEqual(prepared.image.width, 1440)
        XCTAssertEqual(prepared.image.height, 720)
        let prefs = LibraryPreferences(machines: ["base": VMPreferences(artwork: "Red Rocks", favorite: true)])
        _ = try library.replacing(name: "base", in: prefs, choice: .custom, image: prepared, fit: true, save: save)
        try FileManager.default.moveItem(at: image, to: root.appendingPathComponent("Moved.png"))
        let data = try Data(contentsOf: root.appendingPathComponent("library.json"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(image.path))
        let reloaded = try JSONDecoder().decode(LibraryPreferences.self, from: data)
        let settings = try XCTUnwrap(reloaded.machines["base"])
        let id = try XCTUnwrap(settings.artworkID)
        XCTAssertEqual(ArtworkChoice(settings), .custom)
        XCTAssertNil(settings.artwork)
        XCTAssertEqual(settings.artworkFit, true)
        XCTAssertEqual(settings.favorite, true)
        XCTAssertEqual(ArtworkLibrary.thumbnail(library.file(id))?.width, 1440)
        let resized = try library.replacing(name: "base", in: reloaded, choice: .custom, image: nil, fit: false, save: save)
        XCTAssertEqual(resized.machines["base"]?.artworkID, id)
        XCTAssertEqual(resized.machines["base"]?.artworkFit, false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.file(id).path))
        XCTAssertNil(settings.cloneSettings(source: "base", pinnedImage: nil, includeShares: true).artworkID)
    }

    func testReplacementRollbackAndCleanup() throws {
        let original = try Data(contentsOf: image)
        let prepared = try ArtworkLibrary.prepare(image)
        let first = try library.replacing(name: "vm", in: LibraryPreferences(), choice: .custom,
                                          image: prepared, fit: false, save: save)
        let firstFile = library.file(try XCTUnwrap(first.machines["vm"]?.artworkID))
        XCTAssertThrowsError(try library.replacing(name: "vm", in: first, choice: .custom, image: prepared, fit: false) { _ in
            throw CocoaError(.fileWriteNoPermission)
        })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.directory.path), [firstFile.lastPathComponent])
        let second = try library.replacing(name: "vm", in: first, choice: .custom, image: prepared, fit: true, save: save)
        let secondFile = library.file(try XCTUnwrap(second.machines["vm"]?.artworkID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: firstFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondFile.path))
        let reset = try library.replacing(name: "vm", in: second, choice: .automatic, image: nil, fit: false, save: save)
        XCTAssertEqual(ArtworkChoice(reset.machines["vm"]), .automatic)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondFile.path))
        XCTAssertEqual(try Data(contentsOf: image), original)
    }

    func testInvalidInputAndSharedCopy() throws {
        let broken = root.appendingPathComponent("Broken.jpg")
        try Data("invalid".utf8).write(to: broken)
        XCTAssertThrowsError(try ArtworkLibrary.prepare(broken))
        XCTAssertThrowsError(try ArtworkLibrary.prepare(root))
        XCTAssertThrowsError(try ArtworkLibrary.prepare(URL(string: "https://example.org/image.jpg")!))
        let prepared = try ArtworkLibrary.prepare(image)
        var first = try library.replacing(name: "vm", in: LibraryPreferences(), choice: .custom, image: prepared, fit: false, save: save)
        first.machines["other"] = first.machines["vm"]
        let id = try XCTUnwrap(first.machines["vm"]?.artworkID)
        let changed = try library.replacing(name: "vm", in: first, choice: .scene(.fuji), image: nil, fit: false, save: save)
        XCTAssertEqual(ArtworkChoice(changed.machines["vm"]), .scene(.fuji))
        XCTAssertNil(changed.machines["vm"]?.artworkFit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.file(id).path))
        library.removeIfUnused(id, in: LibraryPreferences())
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.file(id).path))
    }
}
