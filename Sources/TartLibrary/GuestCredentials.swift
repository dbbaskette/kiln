import AppKit
import Foundation
import Security

/// Copies a guest password the way password managers do: it stays on this Mac
/// (no Universal Clipboard), clipboard-history apps are told to skip it, and it
/// is cleared after a short time unless something else was copied since.
enum PasswordPasteboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    static let clearAfter: TimeInterval = 90
    static var copiedMessage: String { "The clipboard clears in \(Int(clearAfter)) seconds." }

    static func copy(_ password: String, to board: NSPasteboard = .general,
                     schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
                         DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                     }) {
        _ = board.prepareForNewContents(with: .currentHostOnly)
        board.setString(password, forType: .string)
        board.setString("", forType: concealedType)
        board.setString("", forType: transientType)
        let copied = board.changeCount
        schedule(clearAfter) { if board.changeCount == copied { board.clearContents() } }
    }

    /// Read a saved login from Keychain only for the copy, never into view
    /// state, and return its username for the confirmation.
    @discardableResult
    static func copySavedLogin(id: String) throws -> String {
        guard let login = try GuestCredentialStore.load(id: id) else {
            throw GuestLogin.LoginError(message: "The saved login is no longer in Keychain. Save it again in Guest login.")
        }
        copy(login.password)
        return login.username
    }
}

struct GuestCredentials: Codable, Equatable {
    let username: String
    let password: String

    var isValid: Bool {
        username.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil
            && !password.isEmpty && !password.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" })
    }
}

enum GuestCredentialStore {
    static let service = "dev.local.tartlibrary.guest-login"

    static func save(_ value: GuestCredentials, id: String) throws {
        let data = try JSONEncoder().encode(value)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: id]
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Tart Library guest login (\(value.username))"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecAttrSynchronizable as String] = false
            try check(SecItemAdd(item as CFDictionary, nil))
        } else { try check(status) }
    }

    static func load(id: String) throws -> GuestCredentials? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: id,
                                   kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw KeychainError(status: errSecDecode) }
        return try JSONDecoder().decode(GuestCredentials.self, from: data)
    }

    static func delete(id: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service, kSecAttrAccount as String: id]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }
    private struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            "Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? "Unable to access saved login.")"
        }
    }
}

/// The guest's own local user accounts, read through the Tart guest agent, so a
/// saved login can be checked against accounts that actually exist.
enum GuestAccounts {
    /// Local people accounts (UID 501 and up, not `_` system accounts), or nil
    /// when the agent can't answer (stopped VM, Linux, no agent).
    static func list(vmName: String, run: VMInventory.Runner = { TartProcess.run($0, timeout: 8) }) -> [String]? {
        let result = run(["exec", vmName, "/usr/bin/dscl", ".", "-list", "/Users", "UniqueID"])
        guard result.succeeded else { return nil }
        return result.output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count == 2, let uid = Int(fields[1]), uid >= 501, !fields[0].hasPrefix("_") else { return nil }
            return String(fields[0])
        }
    }

    /// Explain a login that can't work. Nil when it matches, or when there is
    /// nothing to compare against (unknown, or no accounts yet on first boot).
    static func missingAccountMessage(username: String, accounts: [String]?) -> String? {
        guard !username.isEmpty, let accounts, !accounts.isEmpty, !accounts.contains(username) else { return nil }
        return "This VM has no “\(username)” account. Its accounts: \(accounts.joined(separator: ", ")). Saving a login only stores it in this Mac's Keychain; it doesn't create the account in the guest."
    }
}

enum GuestLogin {
    struct LoginError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func screenLockArguments(vmName: String, unlocked: Bool) -> [String] {
        ["exec", "-i", vmName, "/usr/sbin/sysadminctl", "-screenLock", unlocked ? "off" : "immediate", "-password", "-"]
    }

    static func setScreenLock(vmName: String, credentials: GuestCredentials, unlocked: Bool,
                              run: ([String], String?) -> CommandResult = { TartProcess.run($0, input: $1, timeout: 15) }) throws -> String {
        guard credentials.isValid else { throw LoginError(message: "Enter a valid guest username and password first.") }
        // Screen-lock preferences belong to the guest-agent user. Never silently
        // apply another account's password to that session.
        let identity = run(["exec", vmName, "/usr/bin/id", "-un"], nil)
        guard identity.succeeded, identity.output.trimmingCharacters(in: .whitespacesAndNewlines) == credentials.username else {
            throw LoginError(message: "The saved login must match the Tart guest-agent account. Start the guest agent in that account, then retry.")
        }
        let change = run(screenLockArguments(vmName: vmName, unlocked: unlocked), credentials.password + "\n")
        guard change.succeeded else { throw LoginError(message: "macOS couldn't change the screen lock. Check the guest password and guest-agent connection.") }
        let status = run(["exec", vmName, "/usr/sbin/sysadminctl", "-screenLock", "status"], nil)
        let output = status.output.replacingOccurrences(of: credentials.password, with: "<redacted>")
        guard status.succeeded, output.localizedCaseInsensitiveContains(unlocked ? "off" : "immediate") else {
            throw LoginError(message: "The requested screen-lock setting wasn't confirmed. The guest may require authentication in System Settings.")
        }
        return unlocked ? "This test VM no longer requires a password after sleep or screen saver. Boot login is unchanged." : "This VM requires a password immediately after locking."
    }
}
