import Foundation
import Security

// Only the host MCP transport invokes this helper. Credentials never travel in argv.
struct Input: Decodable {
    let action, account: String
    let value: String?
}

func run() throws {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard data.count <= 65536 else { exit(2) }
    let req = try JSONDecoder().decode(Input.self, from: data)
    guard req.account.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil else {
        exit(2)
    }
    var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.kiln.remote-mcp",
        kSecAttrAccount as String: req.account,
        kSecAttrSynchronizable as String: false,
    ]
    switch req.action {
    case "put":
        guard let value = req.value, !value.isEmpty else { exit(2) }
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecAttrLabel as String] = "Kiln MCP · " + String(req.account.prefix(12))
        query[kSecValueData as String] = Data(value.utf8)
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { exit(1) }
    case "update":
        guard let value = req.value, !value.isEmpty else { exit(2) }
        let attributes = [kSecValueData as String: Data(value.utf8)]
        guard SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess else {
            exit(1)
        }
    case "get":
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let result = result as? Data
        else { exit(1) }
        FileHandle.standardOutput.write(result)
    case "delete":
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { exit(1) }
    default: exit(2)
    }
}
do { try run() } catch { exit(1) }
