import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct GuestConsoleSession: Equatable {
    let username: String
    let locked: Bool

    static func decode(_ data: Data) throws -> GuestConsoleSession {
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let root = plist as? [String: Any],
              let users = root["IOConsoleUsers"] as? [[String: Any]] else {
            throw GuestSignIn.error("The guest did not provide a console session. Sign in manually first.")
        }
        let consoleUsers = users.filter { $0["kCGSSessionOnConsoleKey"] as? Bool == true }
        guard consoleUsers.count == 1, let session = consoleUsers.first,
              session["kCGSessionLoginDoneKey"] as? Bool == true,
              let username = session["kCGSSessionUserNameKey"] as? String,
              let locked = session["CGSSessionScreenIsLocked"] as? Bool else {
            throw GuestSignIn.error("Cannot verify the active guest account. Sign in manually first.")
        }
        return GuestConsoleSession(username: username, locked: locked)
    }
}

enum GuestSignIn {
    static func error(_ message: String) -> GuestLogin.LoginError { .init(message: message) }

    static func inspect(vmName: String, run: VMInventory.Runner) throws -> GuestConsoleSession {
        let result = run(["exec", vmName, "/usr/sbin/ioreg", "-n", "Root", "-d", "1", "-a"])
        guard result.succeeded else {
            throw error("Automatic sign-in requires a running macOS guest with the Tart guest agent. No password was sent.")
        }
        return try GuestConsoleSession.decode(Data(result.output.utf8))
    }

    /// One credential submission per explicit connection. Never retry passwords.
    static func signIn(vmName: String, credentials: GuestCredentials, waitForAgent: Bool = false,
                       run: VMInventory.Runner = { TartProcess.run($0, timeout: 4) },
                       typePassword: @MainActor (String) async throws -> Void,
                       pause: () async throws -> Void = { try await Task.sleep(nanoseconds: 500_000_000) }) async throws -> String {
        guard credentials.isValid else { throw error("Save a valid guest login first.") }
        var initial: GuestConsoleSession?
        for attempt in 0..<(waitForAgent ? 10 : 1) {
            do { initial = try inspect(vmName: vmName, run: run); break }
            catch {
                if !waitForAgent || attempt == 9 { throw error }
                try await pause()
            }
        }
        guard let before = initial else { throw error("The guest is not ready for automatic sign-in.") }
        guard before.username == credentials.username else {
            throw error("The active guest account differs from the saved login. No password was sent.")
        }
        guard before.locked else { return "Guest is already signed in and unlocked." }
        try await typePassword(credentials.password)
        for _ in 0..<10 {
            try await pause()
            let after = try inspect(vmName: vmName, run: run)
            guard after.username == credentials.username else {
                throw error("The guest account changed during sign-in. No further input was sent.")
            }
            if !after.locked { return "Signed in to the guest with the saved login." }
        }
        throw error("The guest is still locked. Check the saved password and the guest's U.S. keyboard layout. Automatic sign-in will not retry until you choose Connect again.")
    }
}

/// Physical keys work with Virtualization.framework even when clipboard sharing
/// is disabled. Input is posted only to the exact Tart process, never globally.
enum GuestKeyboard {
    struct Stroke: Equatable { let code: CGKeyCode; let shift: Bool }

    static func strokes(for text: String) throws -> [Stroke] {
        // Explicit U.S. virtual-key mapping; whitespace placeholders are excluded.
        let keys: [Character: CGKeyCode] = [
            "a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,
            "q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,
            "6":22,"5":23,"=":24,"9":25,"7":26,"-":27,"8":28,"0":29,
            "]":30,"o":31,"u":32,"[":33,"i":34,"p":35,"l":37,"j":38,"'":39,
            "k":40,";":41,"\\":42,",":43,"/":44,"n":45,"m":46,".":47,"`":50," ":49
        ]
        let shifted = Dictionary(uniqueKeysWithValues: zip(Array("!@#$%^&*()_+{}|:\"<>?~"), Array("1234567890-=[]\\;',./`")))
        return try text.map { character in
            if let code = keys[character] { return Stroke(code: code, shift: false) }
            if let base = shifted[character], let code = keys[base] { return Stroke(code: code, shift: true) }
            if character.isASCII, character.isUppercase,
               let code = keys[Character(String(character).lowercased())] { return Stroke(code: code, shift: true) }
            throw GuestSignIn.error("Automatic sign-in supports printable characters on a U.S. guest keyboard. Sign in manually with this password.")
        }
    }

    @MainActor static func typePassword(_ password: String, vmName: String, expectedPID: pid_t) async throws {
        let strokes = try strokes(for: password)
        guard try VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(vmName)) == expectedPID,
              let app = NSRunningApplication(processIdentifier: expectedPID),
              app.bundleIdentifier == "com.github.cirruslabs.tart", app.activationPolicy == .regular else {
            throw GuestSignIn.error("The VM display changed or is headless. No password was sent.")
        }
        guard CGPreflightPostEventAccess() else {
            throw GuestSignIn.error("Allow Tart Library in System Settings → Privacy & Security → Accessibility, then choose Connect again. No password was sent.")
        }
        try VMConnection.focusDisplay(name: vmName, pid: expectedPID)
        try await Task.sleep(nanoseconds: 200_000_000)
        guard app.isActive else {
            throw GuestSignIn.error("The Tart display could not receive keyboard focus. No password was sent.")
        }
        let source = CGEventSource(stateID: .privateState)
        func event(_ code: CGKeyCode, down: Bool, flags: CGEventFlags = []) throws {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
                throw GuestSignIn.error("macOS could not create guest keyboard input.")
            }
            event.flags = flags
            event.postToPid(expectedPID)
        }
        func key(_ code: CGKeyCode, flags: CGEventFlags = []) throws {
            try event(code, down: true, flags: flags)
            try event(code, down: false, flags: flags)
        }
        // Clear an existing attempt in the guest password field before submitting.
        try event(55, down: true, flags: .maskCommand)
        try key(0, flags: .maskCommand)
        try event(55, down: false)
        try key(51)
        for stroke in strokes {
            guard app.isActive else { throw GuestSignIn.error("Sign-in stopped because the Tart window lost focus.") }
            if stroke.shift { try event(56, down: true, flags: .maskShift) }
            try key(stroke.code, flags: stroke.shift ? .maskShift : [])
            if stroke.shift { try event(56, down: false) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard app.isActive else { throw GuestSignIn.error("Sign-in stopped because the Tart window lost focus.") }
        try key(36)
    }
}
