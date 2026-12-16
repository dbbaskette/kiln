import XCTest
@testable import Kiln

final class PreparationTests: XCTestCase {
    func testClipboardHealthAndPasteValidation() throws {
        for (value, expected) in [("rpc",GuestClipboard.Health.rpc),("agent",.agent),("desktop",.desktop),("missing",.missing),("extra",.unknown)] {
            XCTAssertEqual(GuestClipboard.health(CommandResult(arguments:[], output:value+"\n", status:0)), expected)
            XCTAssertEqual(GuestClipboard.health(CommandResult(arguments:[], output:value, status:1)), .unknown)
        }
        XCTAssertEqual(try GuestClipboard.pasteStrokes("abc !").count,5)
        for invalid in ["","a\n","a\t","ä",String(repeating:"x",count:1025)] {
            XCTAssertThrowsError(try GuestClipboard.pasteStrokes(invalid))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let link = file.appendingPathExtension("link")
        try Data().write(to:file)
        defer { try? FileManager.default.removeItem(at:file); try? FileManager.default.removeItem(at:link) }
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:file)
        XCTAssertTrue(GuestTransfer.regular(file))
        XCTAssertFalse(GuestTransfer.regular(link))
        XCTAssertFalse(GuestTransfer.regular(file.deletingLastPathComponent()))
    }

    @MainActor
    func testFocusLossStopsBeforeNextKey() async throws {
        var count = 0
        do {
            try await GuestClipboard.dispatch(GuestClipboard.pasteStrokes("Abc"), focused: { count == 0 }) { _ in count += 1 }
            XCTFail("Should stop")
        } catch { XCTAssertEqual(count,1) }
    }

    func testIndependentClonePreservesGrantsAndRequiresExactVersionForReset() throws {
        let image = GoldenImage(id:UUID(),family:UUID(),version:2,name:"Demo Base",pcID:nil,identity:"abc",created:Date(),
                                os:"darwin",cpu:2,memory:4096,capacity:80,note:"",digest:String(repeating:"b",count:64),files:[],stamp:[])
        let golden = GoldenCatalog(images:[image])
        let shares = [SharedDirectory(name:"Code",path:"/test",readOnly:true)]
        var child = VMPreferences(machineIdentity:"child", shares:shares, artworkID:UUID(), cloneSource:image.key,
                                  stackedGoldenID:image.id, cloneImageReference:"host/demo:base", credentialID:"guest")
        let art = child.artworkID
        XCTAssertThrowsError(try child.detachBacking(identity:"replacement",golden:golden))
        XCTAssertEqual(child.stackedGoldenID,image.id)
        var unknown = child
        unknown.stackedGoldenID = nil
        try unknown.detachBacking(identity:"child",golden:golden)
        XCTAssertNil(unknown.snapshot)
        try child.detachBacking(identity:"child",golden:golden)
        XCTAssertNil(child.stackedGoldenID)
        XCTAssertNil(child.cloneImageReference)
        XCTAssertEqual(child.shares,shares)
        XCTAssertEqual(child.artworkID,art)
        XCTAssertEqual(child.credentialID,"guest")
        XCTAssertEqual(child.snapshot?.baseID,image.id)
        XCTAssertEqual(child.cloneSource,image.key)
    }

    func testVersionAndPublicationOwnership() throws {
        let image = GoldenImage(id:UUID(),family:UUID(),version:1,name:"Demo Base",pcID:nil,identity:"abc",created:Date(),
                                os:"darwin",cpu:2,memory:4096,capacity:80,note:"",digest:String(repeating:"b",count:64),files:[],stamp:[])
        let digest = "sha256:"+String(repeating:"a",count:64)
        let plan = LocalStackedClonePlan(sourceName:image.name)
        var saved = VMPreferences(machineIdentity:image.identity, publishedImageFingerprint:image.digest, publishedImageDigest:digest,
                                  publishedImageReference:plan.imageReference)
        let base = try XCTUnwrap(LinkedBase.known(image,saved))
        XCTAssertTrue(base.automatic(image,settings:saved))
        saved.explicitPublications = [plan.imageReference:digest]
        XCTAssertFalse(base.automatic(image,settings:saved))
        saved.machineIdentity = "different"
        XCTAssertNil(LinkedBase.known(image,saved))
        saved.machineIdentity = image.identity
        saved.publishedImageReference = RegistryImage.host + "/unsafe/../vm:base"
        XCTAssertNil(LinkedBase.known(image,saved))
        saved.linkedBase = base
        XCTAssertNil(saved.cloneSettings(source:image.name,pinnedImage:base.pin,includeShares:false).linkedBase)
        XCTAssertEqual(GoldenSpace.size(0),"0 B")
        XCTAssertEqual(GoldenSpace.size(nil),"Unknown")
    }
}

extension GoldenVault {
    @discardableResult
    func prepareFixture(_ image: GoldenImage) throws -> LinkedSeed {
        let vault = self, tmp = seedFolder(image)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:true)
        for name in LinkedSeed.files {
            try Data("{}".utf8).write(to:tmp.appendingPathComponent(name))
        }
        let hash = String(repeating:"a",count:64)
        let folder = vault.tartCache.appendingPathComponent("content/sha256")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data("content".utf8).write(to:folder.appendingPathComponent(hash))
        let seed = LinkedSeed(base:LinkedBase(version:image.id,repository:image.preparedRepository,digest:"sha256:"+hash),
                              content:hash, stamps:try vault.stamps(tmp,LinkedSeed.files), backing:try vault.stamps(folder,[hash]))
        try JSONEncoder().encode(seed).write(to:tmp.appendingPathComponent("seed.json"))
        return seed
    }


}
