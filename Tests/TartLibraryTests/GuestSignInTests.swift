import XCTest
@testable import TartLibrary

final class GuestSignInTests: XCTestCase {
    private func session(_ username: String = "test-user", locked: Bool = true, loginDone: Bool = true) -> String {
        let root: [String: Any] = ["IOConsoleUsers": [[
            "kCGSSessionOnConsoleKey": true, "kCGSessionLoginDoneKey": loginDone,
            "kCGSSessionUserNameKey": username, "CGSSessionScreenIsLocked": locked
        ]]]
        return String(decoding: try! PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0), as: UTF8.self)
    }

    @MainActor func testLockedMatchingAccountSubmitsOnceAndVerifiesUnlock() async throws {
        let value = GuestCredentials(username: "test-user", password: UUID().uuidString)
        var reads = 0
        var submissions = 0
        let result = try await GuestSignIn.signIn(vmName: "fixture", credentials: value, run: { args in
            XCTAssertFalse(args.joined().contains(value.password))
            reads += 1
            return CommandResult(arguments: args, output: self.session(locked: reads == 1), status: 0)
        }, typePassword: { input in
            submissions += 1
            XCTAssertEqual(input, value.password)
        }, pause: {})
        XCTAssertEqual(submissions, 1)
        XCTAssertEqual(reads, 2)
        XCTAssertTrue(result.hasPrefix("Signed in"))
    }

    @MainActor func testAlreadyUnlockedSessionNeverReceivesPassword() async throws {
        _ = try await GuestSignIn.signIn(vmName: "fixture", credentials: .init(username: "test-user", password: UUID().uuidString), run: {
            CommandResult(arguments: $0, output: self.session(locked: false), status: 0)
        }, typePassword: { _ in XCTFail("Password must not be typed into a desktop") }, pause: {})
    }

    @MainActor func testStartupWaitsForAgentWithoutSubmittingUntilReady() async throws {
        var calls = 0
        var submissions = 0
        _ = try await GuestSignIn.signIn(vmName: "fixture", credentials: .init(username: "test-user", password: UUID().uuidString), waitForAgent: true, run: { args in
            calls += 1
            return CommandResult(arguments: args, output: calls == 1 ? "not ready" : self.session(locked: calls == 2), status: calls == 1 ? 1 : 0)
        }, typePassword: { _ in submissions += 1 }, pause: {})
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(submissions, 1)
    }

    func testClipboardIsEnabledForNewAndLegacyRunSettings() throws {
        for options in [VMRunOptions(), try JSONDecoder().decode(VMRunOptions.self, from: Data("{}".utf8))] {
            XCTAssertFalse(options.noClipboard)
            XCTAssertFalse(try options.arguments(vmName: "fixture", shares: []).contains("--no-clipboard"))
        }
    }

    @MainActor func testUnknownOrDifferentSessionCannotReceivePassword() async {
        for output in [session("another-user"), session(loginDone: false), "unavailable"] {
            do {
                _ = try await GuestSignIn.signIn(vmName: "fixture", credentials: .init(username: "test-user", password: UUID().uuidString), run: {
                    CommandResult(arguments: $0, output: output, status: 0)
                }, typePassword: { _ in XCTFail("Unverified account must not receive input") }, pause: {})
                XCTFail("Expected refusal")
            } catch {}
        }
    }

    @MainActor func testUnsuccessfulSignInDoesNotRetryCredentialOrClaimSuccess() async {
        var submissions = 0
        do {
            _ = try await GuestSignIn.signIn(vmName: "fixture", credentials: .init(username: "test-user", password: UUID().uuidString), run: {
                CommandResult(arguments: $0, output: self.session(), status: 0)
            }, typePassword: { _ in submissions += 1 }, pause: {})
            XCTFail("Expected locked-session error")
        } catch { XCTAssertTrue(error.localizedDescription.contains("still locked")) }
        XCTAssertEqual(submissions, 1)
    }

    func testKeyboardEncodingSupportsPrintableUSCharactersAndRejectsControls() throws {
        XCTAssertEqual(try GuestKeyboard.strokes(for: "aA1!"), [
            .init(code: 0, shift: false), .init(code: 0, shift: true),
            .init(code: 18, shift: false), .init(code: 18, shift: true)
        ])
        let printable = String((32...126).compactMap(UnicodeScalar.init).map(Character.init))
        XCTAssertEqual(try GuestKeyboard.strokes(for: printable).count, 95)
        for text in ["\n", "\t", "\0", "é"] { XCTAssertThrowsError(try GuestKeyboard.strokes(for: text)) }
    }
}
