import XCTest
@testable import Kiln

final class LinkedPerformanceTests: XCTestCase {
    @MainActor
    func testDisposableGolden() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["TART_HOME"], path.range(of: #"\A/private/tmp/kiln-linked\.[a-zA-Z0-9]+/lab\z"#, options: .regularExpression) != nil,
              let resolved = realpath(path,nil),
              env["KILN_LINKED_LAB"] == "1", env["TART_BINARY"] == nil else { throw XCTSkip("Needs the disposable Linked Clone lab") }
        defer { free(resolved) }
        XCTAssertEqual(String(cString: resolved),path)
        guard String(cString: resolved) == path else { return }
        let store = LibraryStore(writePreferences: { _ in })
        store.preferences = LibraryPreferences()
        let image = try XCTUnwrap(store.golden.image("Bench Golden"))
        let vault = store.goldenVault
        let parent = vault.tartCache.appendingPathComponent("OCIs/localhost%3A5001/tart-library")
        let repos = try FileManager.default.contentsOfDirectory(atPath: parent.path)
        let repo = "tart-library/" + (try XCTUnwrap(repos.first))
        let dirs = try FileManager.default.contentsOfDirectory(atPath: vault.tartCache.appendingPathComponent("OCIs/localhost%3A5001/" + repo).path)
        let base = LinkedBase(version: image.id, repository: repo, digest: try XCTUnwrap(dirs.first { $0.hasPrefix("sha256:") }))
        _ = try vault.checkedCache(base)
        store.preferences.machines[image.key] = VMPreferences(machineIdentity: image.identity, publishedImageFingerprint: image.digest,
            publishedImageDigest: base.digest, publishedImageReference: base.tag)
        let start = Date()
        let seed = try await store.prepareSeed(image, foreground: true)
        print("Offline preparation",Date().timeIntervalSince(start))
        XCTAssertEqual(seed.base, base)
        var macs = Set<String>()
        for i in 0..<4 {
            let target = "Kiln Disposable " + UUID().uuidString
            let start = Date()
            let result = await withCheckedContinuation { continuation in
                store.clonePrepared(image, target: target, includeShares: false) { continuation.resume(returning: $0) }
            }
            print("Linked Clone", i, Date().timeIntervalSince(start))
            guard result else { XCTFail(store.errorMessage ?? "Clone failed"); return }
            defer { XCTAssertTrue(TartProcess.run(["delete",target]).succeeded) }
            XCTAssertEqual(store.preferences.machines[target]?.stackedGoldenID, image.id)
            XCTAssertEqual(store.preferences.machines[target]?.cloneImageReference, base.pin)
            XCTAssertEqual(VMDiskLayout.inspect(name: target), .stacked)
            let config = try Data(contentsOf: vault.root.appendingPathComponent(target + "/config.json"))
            let mac = try XCTUnwrap((JSONSerialization.jsonObject(with: config) as? [String:Any])?["macAddress"] as? String)
            XCTAssertTrue(macs.insert(mac).inserted)
            XCTAssertTrue(TartProcess.run(["get", target, "--format", "json"]).succeeded)
            if i == 3 && env["KILN_LINKED_BOOT"] == "1" {
                let guest = Task.detached { TartProcess.run(["run","--no-graphics","--no-audio","--no-clipboard",target],timeout: 200) }
                var booted = false
                for _ in 0..<40 {
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                    let response = TartProcess.run(["exec",target,"sw_vers","-productVersion"],timeout: 4)
                    if response.succeeded { print("Guest booted",response.output); booted = true; break }
                    if (try? VMInventory.state(at: vault.root.appendingPathComponent(target))) == "stopped" { break }
                }
                if booted {
                    XCTAssertThrowsError(try GuestClipboard.session(target))
                    let file = vault.vault.appendingPathComponent("Kiln test " + UUID().uuidString)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try Data("Kiln inbox test".utf8).write(to: file)
                    let sent = GuestTransfer.send(file, to: target)
                    XCTAssertTrue(sent.succeeded)
                    let received = TartProcess.run(["exec",target,"/bin/sh","-c",#"cat "$HOME/Tart Inbox/$1""#,"check",file.lastPathComponent],timeout: 10)
                    XCTAssertEqual(received.output.trimmingCharacters(in: .whitespacesAndNewlines),"Kiln inbox test")
                    XCTAssertFalse(GuestTransfer.send(file,to:target).succeeded)
                }
                _ = TartProcess.run(["stop",target],timeout: 20)
                let run = await guest.value
                XCTAssertTrue(booted, String(run.output.suffix(500)))
            }
        }
        XCTAssertTrue(vault.isIntact(image))
    }
}
