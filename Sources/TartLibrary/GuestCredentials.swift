import Foundation
import Security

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
