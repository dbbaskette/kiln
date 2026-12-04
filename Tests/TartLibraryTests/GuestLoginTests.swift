import XCTest
@testable import TartLibrary

final class GuestLoginTests: XCTestCase {
    func testLocalKeychainRoundTripWithDisposableCredential() throws {
        guard ProcessInfo.processInfo.environment["TART_TEST_KEYCHAIN"] == "1" else {
            throw XCTSkip("Set TART_TEST_KEYCHAIN=1 for the local Keychain integration check.")
        }
        let id = "test-\(UUID().uuidString)"
        defer { try? GuestCredentialStore.delete(id: id) }
        XCTAssertNil(try GuestCredentialStore.load(id: id))
        let fixture = GuestCredentials(username: "fixture", password: "disposable-test-only")
        try GuestCredentialStore.save(fixture, id: id)
        XCTAssertEqual(try GuestCredentialStore.load(id: id), fixture)
        let updated = GuestCredentials(username: "fixture", password: "updated-disposable-test-only")
        try GuestCredentialStore.save(updated, id: id)
        XCTAssertEqual(try GuestCredentialStore.load(id: id), updated)
        try GuestCredentialStore.delete(id: id)
        XCTAssertNil(try GuestCredentialStore.load(id: id))
    }

    func testGuestPasswordIsOnlySentThroughStdinAndChangeIsVerified() throws {
        let credentials = GuestCredentials(username: "test-admin", password: "fixture-secret")
        var calls = 0
        let summary = try GuestLogin.setScreenLock(vmName: "test vm", credentials: credentials, unlocked: true) { args, input in
            calls += 1
            XCTAssertFalse(args.joined(separator: " ").contains(credentials.password))
            switch calls {
            case 1:
                XCTAssertNil(input)
                return CommandResult(arguments: args, output: "test-admin\n", status: 0)
            case 2:
                XCTAssertEqual(args, ["exec", "-i", "test vm", "/usr/sbin/sysadminctl", "-screenLock", "off", "-password", "-"])
                XCTAssertEqual(input, credentials.password + "\n")
                return CommandResult(arguments: args, output: "", status: 0)
            default:
                XCTAssertNil(input)
                return CommandResult(arguments: args, output: "screenLock is off", status: 0)
            }
        }
        XCTAssertEqual(calls, 3)
        XCTAssertTrue(summary.contains("Boot login is unchanged"))
    }

    func testDifferentGuestAccountCannotReceivePassword() {
        var calls = 0
        XCTAssertThrowsError(try GuestLogin.setScreenLock(vmName: "ci", credentials: GuestCredentials(username: "admin", password: "fixture"), unlocked: true) { args, input in
            calls += 1
            XCTAssertNil(input)
            return CommandResult(arguments: args, output: "different-account", status: 0)
        })
        XCTAssertEqual(calls, 1)
    }

    func testAuthenticationFailureIsNotReportedAsSuccessfulOrEchoed() {
        var calls = 0
        XCTAssertThrowsError(try GuestLogin.setScreenLock(vmName: "ci", credentials: GuestCredentials(username: "admin", password: "fixture-secret"), unlocked: true) { args, _ in
            calls += 1
            return CommandResult(arguments: args, output: calls == 1 ? "admin" : "fixture-secret: authentication failed", status: 0)
        }) { error in
            XCTAssertFalse(error.localizedDescription.contains("fixture-secret"))
        }
    }

    func testPasswordsCannotInjectAdditionalPromptLines() {
        for password in ["", "one\ntwo", "one\rtwo", "one\0two"] {
            XCTAssertFalse(GuestCredentials(username: "admin", password: password).isValid)
        }
    }

    func testPreferencesOnlyStoreKeychainReferenceAndOldPreferencesStillDecode() throws {
        var preferences = VMPreferences()
        preferences.credentialID = "test-keychain-reference"
        let json = String(decoding: try JSONEncoder().encode(preferences), as: UTF8.self)
        XCTAssertFalse(json.contains("password"))
        XCTAssertTrue(json.contains("test-keychain-reference"))
        XCTAssertNil(try JSONDecoder().decode(VMPreferences.self, from: Data(#"{"shares":[]}"#.utf8)).credentialID)
    }

    func testProvisioningPasswordsAreRedactedFromArgumentsAndEchoedErrors() {
        let result = CommandResult(arguments: ["run", "--provisioning-opts", "username=admin,password=fixture-secret", "test"],
                                   output: "Invalid password fixture-secret", status: 1).redactedForActivity
        XCTAssertFalse(result.arguments.joined().contains("fixture-secret"))
        XCTAssertEqual(result.output, "Invalid password <redacted>")
    }

    func testGuestOperationTimeoutTerminatesOnlyTheCLIClient() {
        let previous = ProcessInfo.processInfo.environment["TART_BINARY"]
        setenv("TART_BINARY", "/bin/sleep", 1)
        defer {
            if let previous { setenv("TART_BINARY", previous, 1) } else { unsetenv("TART_BINARY") }
        }
        let start = Date()
        let result = TartProcess.run(["10"], timeout: 0.1)
        XCTAssertFalse(result.succeeded)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testGuestAccountsAreTheGuestsLocalUsersReadThroughTheAgent() {
        let dscl = "_amavisd                 83\ndaemon                   1\nharness                  501\nnobody                   -2\nroot                     0\nvm-admin                 502\n"
        XCTAssertEqual(GuestAccounts.list(vmName: "ci with spaces") { args in
            XCTAssertEqual(args, ["exec", "ci with spaces", "/usr/bin/dscl", ".", "-list", "/Users", "UniqueID"])
            return CommandResult(arguments: args, output: dscl, status: 0)
        }, ["harness", "vm-admin"])
        XCTAssertNil(GuestAccounts.list(vmName: "linux") { CommandResult(arguments: $0, output: "no agent", status: 1) })
    }

    func testSavedLoginForAnAccountTheGuestLacksIsExplained() {
        XCTAssertEqual(GuestAccounts.missingAccountMessage(username: "vmadmin", accounts: ["harness"]),
                       "This VM has no “vmadmin” account. Its accounts: harness. Saving a login only stores it in this Mac's Keychain; it doesn't create the account in the guest.")
        XCTAssertNil(GuestAccounts.missingAccountMessage(username: "harness", accounts: ["harness"]))
        // Unknown (agent unavailable) or not yet set up: nothing to compare against.
        XCTAssertNil(GuestAccounts.missingAccountMessage(username: "vmadmin", accounts: nil))
        XCTAssertNil(GuestAccounts.missingAccountMessage(username: "vmadmin", accounts: []))
        XCTAssertNil(GuestAccounts.missingAccountMessage(username: "", accounts: ["harness"]))
    }
}
