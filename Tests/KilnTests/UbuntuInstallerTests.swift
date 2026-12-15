import XCTest
@testable import Kiln

final class UbuntuInstallerTests: XCTestCase {
    private let latest = UbuntuRelease(version: "26.10", lts: false)
    private let lts = UbuntuRelease(version: "26.04.1", lts: true)
    private let expectedHash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    private var installer: UbuntuInstaller { UbuntuInstaller(release: lts, edition: .desktop) }

    private func fixture() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testSupportedStableAndLTS() throws {
        let entries = """
        Version: 26.10
        Supported: 1

        Version: 26.04.1 LTS
        Supported: 1

        Version: 27.04 Beta
        Supported: 1

        Version: 27.10
        Supported: 0

        Version: 26.04.0 LTS
        Supported: 1

        Version: 28.04/../../oops
        Supported: 1
        """
        XCTAssertEqual(try UbuntuRelease.choices(entries), [latest, lts])
        XCTAssertEqual(try UbuntuRelease.choices("Version: 26.04.1 LTS\r\nSupported: 1"), [lts])
        XCTAssertThrowsError(try UbuntuRelease.choices("Version: 26.10\nSupported: 0"))
        XCTAssertEqual(BaseSource.ubuntuDesktop.installerEdition, .desktop)
        XCTAssertEqual(BaseSource.linux.installerEdition, .server)
        XCTAssertNil(BaseSource.ubuntu.installerEdition)
        XCTAssertTrue(BaseSource.ubuntuDesktop.image("Tahoe").isEmpty)
    }

    func testExactReleaseAndArchitecture() throws {
        XCTAssertEqual(installer.url.absoluteString, "https://cdimage.ubuntu.com/ubuntu/releases/26.04/release/ubuntu-26.04.1-desktop-arm64.iso")
        let name = "ubuntu-26.10-live-server-arm64.iso"
        XCTAssertEqual(latest.image(.server).lastPathComponent, name)
        let other = "\(expectedHash) *ubuntu-26.10-live-server-arm64+largemem.iso\n\(expectedHash) *ubuntu-26.10-desktop-amd64.iso\n"
        XCTAssertThrowsError(try latest.checksum(.server, manifest: other))
        XCTAssertThrowsError(try latest.checksum(.server, manifest: "123 *\(name)"))
        XCTAssertEqual(try latest.checksum(.server, manifest: other + "\(expectedHash) *\(name)\n"), expectedHash)
        XCTAssertEqual(try latest.checksum(.server, manifest: "\(expectedHash)  \(name)\r\n"), expectedHash)
        for status in [200, 206, 404] {
            let response = try XCTUnwrap(HTTPURLResponse(url: installer.url, statusCode: status, httpVersion: nil, headerFields: nil))
            XCTAssertEqual(UbuntuInstaller.accepts(response, for: installer.url), status == 200)
            XCTAssertFalse(UbuntuInstaller.accepts(response, for: latest.image(.server)))
        }
    }

    func testPublishAndReuseOnlyVerifiedDownloads() async throws {
        let dir = try fixture()
        let file = dir.appendingPathComponent("temporary")
        try Data("abc".utf8).write(to: file)
        let output = try await installer.obtain(in: dir, checksum: expectedHash, progress: { _ in }, download: { file })
        XCTAssertEqual(output, dir.appendingPathComponent(installer.url.lastPathComponent))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let reused = try await installer.obtain(in: dir, checksum: expectedHash, progress: { _ in }) {
            XCTFail("Redownloaded an existing installer")
            return file
        }
        XCTAssertEqual(reused, output)
        try Data("existing data".utf8).write(to: output)
        do {
            _ = try await installer.obtain(in: dir, checksum: expectedHash, progress: { _ in }) {
                XCTFail("Replaced an existing file")
                return file
            }
            XCTFail("Accepted bad checksum")
        } catch { XCTAssertEqual(try Data(contentsOf: output), Data("existing data".utf8)) }
    }

    func testInvalidAndCancelledTransfersLeaveNoPartialISO() async throws {
        let dir = try fixture()
        let file = dir.appendingPathComponent("temporary")
        let target = dir.appendingPathComponent(installer.url.lastPathComponent)
        try Data("partial".utf8).write(to: file)
        do {
            _ = try await installer.obtain(in: dir, checksum: expectedHash, progress: { _ in }) { file }
            XCTFail("Accepted corrupt download")
        } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        try Data("abc".utf8).write(to: file)
        let task = Task {
            try await installer.obtain(in: dir, checksum: expectedHash, progress: { _ in }) {
                withUnsafeCurrentTask { $0?.cancel() }
                return file
            }
        }
        do { _ = try await task.value; XCTFail("Cancelled transfer published an ISO") }
        catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testConflictWhileDownloadingNeverOverwritesUserFile() async throws {
        let dir = try fixture()
        let file = dir.appendingPathComponent("temporary")
        let target = dir.appendingPathComponent(installer.url.lastPathComponent)
        do {
            _ = try await installer.obtain(in: dir, checksum: expectedHash, progress: { _ in }) {
                try Data("abc".utf8).write(to: file)
                try Data("user".utf8).write(to: target)
                return file
            }
            XCTFail("Overwrote a file")
        } catch {
            XCTAssertEqual(try Data(contentsOf: target), Data("user".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }
}
