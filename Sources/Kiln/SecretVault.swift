import CryptoKit
import Foundation
import Security

struct SecretBinding: Codable, Equatable, Sendable {
    var key: String
    var reference: String
    var file = true
    var destination: String { file ? key + "_FILE" : key }
    static func validKey(_ name: String) -> Bool {
        name.range(of: #"\A[A-Za-z_][A-Za-z0-9_]{0,95}\z"#, options: .regularExpression) != nil
    }
    static func validReference(_ ref: String) -> Bool {
        ref.utf8.count <= 128
            && ref.range(
                of: #"\A[A-Za-z0-9_][A-Za-z0-9_.-]*(/[A-Za-z0-9_][A-Za-z0-9_.-]*)*\z"#, options: .regularExpression)
                != nil
    }
    static func sensitive(_ name: String) -> Bool {
        name.range(
            of: #"(?i)(password|passwd|secret|token|api_?key|private_?key|credential|access_?key|database_url)"#,
            options: .regularExpression) != nil && !name.hasSuffix("_FILE")
    }
    static func problem(_ bindings: [Self], existing: Set<String>) -> String? {
        guard bindings.count <= 16 else { return "Use at most 16 secrets per workload." }
        var names = existing
        for b in bindings {
            guard validKey(b.key), validReference(b.reference), names.insert(b.key).inserted,
                !b.file || names.insert(b.destination).inserted
            else {
                return
                    "Choose a unique variable and a valid secret reference. File bindings reserve NAME and NAME_FILE."
            }
        }
        return nil
    }
}

struct SecretContext: Codable, Equatable {
    let project: String
    let run: String
    let purpose: String
}

struct SecretGrant: Codable, Hashable, Identifiable {
    let scope: String
    let target: String
    let label: String
    var id: String { scope + ":" + target }
    var title: String {
        ["build": "Image builds", "container": "Container", "environment": "Development", "ci": "Local CI", "agent": "Agent CI"][scope] ?? scope
    }
}

struct SecretInfo: Codable, Identifiable, Equatable {
    var id = UUID()
    let reference: String
    var updated = Date()
    var expires: Date?
    var grants: [SecretGrant] = []
    var expired: Bool { expires.map { $0 <= Date() } ?? false }
    var due: Bool { expires.map { $0.timeIntervalSinceNow <= 7 * 86400 } ?? false }
    var revision = UUID()
    func authorize(_ identity: String) throws {
        guard !expired else { throw ContainerIssue("\(reference) expired. Rotate it in Kiln Secrets.") }
        guard grants.contains(where: { $0.id == identity }) else {
            throw ContainerIssue("Access denied for \(reference). Grant this workload access in Kiln Secrets.")
        }
    }
}

struct SecretUse: Codable {
    var grant: String
    var date: Date
    var count: Int
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/Tart Library/Secret usage")
    }
    static func read(_ id: UUID) -> [Self] {
        let url = directory.appendingPathComponent(id.uuidString)
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }
    static func record(_ id: UUID, grant: String) throws {
        try ContainerPaths.makeFolder(directory)
        let lock = try ContainerLock(directory.appendingPathComponent(".usage.lock"), wait: true)
        defer { lock.unlock() }
        var records = read(id)
        let count = records.first(where: { $0.grant == grant })?.count ?? 0
        records.removeAll { $0.grant == grant }
        records.insert(.init(grant: grant, date: Date(), count: count + 1), at: 0)
        try JSONEncoder().encode(Array(records.prefix(100))).write(
            to: directory.appendingPathComponent(id.uuidString), options: .atomic)
    }
}

// New builds use Kiln names. Permit existing workers only with the same
// run-specific prefix and strict Tart runner suffix.
enum BuildWorker {
    static func matches(_ vm: String, run: String) -> Bool {
        guard run.range(of: #"\A[a-f0-9]{32}\z"#, options: .regularExpression) != nil else { return false }
        let pattern = #"\A(?:kiln|tart)-ci-\#(run.prefix(10))-test-[0-9]+-[0-9]+-[a-f0-9]{8}\z"#
        return vm.range(of: pattern, options: .regularExpression) != nil
    }
}

// ACLs are stored with the Keychain item. A project may request a reference, never grant one.
struct SecretVault {
    var service = "dev.local.tartstudio.workload-secret"
    private var base: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
        ]
    }
    private func check(_ result: OSStatus) throws {
        if result == errSecInteractionNotAllowed {
            throw ContainerIssue("Keychain access needs approval. Open Kiln Secrets and authorize the runtime.")
        }
        if result == errSecDuplicateItem {
            throw ContainerIssue("That reference already exists. Use Rotate to replace its value.")
        }
        if result == errSecItemNotFound {
            throw ContainerIssue("Secret unavailable or changed. Refresh Kiln Secrets.")
        }
        guard result == errSecSuccess else {
            throw ContainerIssue((SecCopyErrorMessageString(result, nil) as String?) ?? "Keychain unavailable.")
        }
    }
    private func metadata(_ info: SecretInfo) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(info), as: UTF8.self)
    }
    private func decode(_ dict: [String: Any]) throws -> SecretInfo {
        guard let text = dict[kSecAttrComment as String] as? String,
            let info = try? JSONDecoder().decode(SecretInfo.self, from: Data(text.utf8)),
            info.reference == dict[kSecAttrAccount as String] as? String
        else { throw ContainerIssue("Invalid Keychain entry.") }
        return info
    }
    func list() throws -> [SecretInfo] {
        var q = base
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let code = SecItemCopyMatching(q as CFDictionary, &result)
        if code == errSecItemNotFound { return [] }
        try check(code)
        guard let rows = result as? [[String: Any]] else { throw ContainerIssue("Cannot read the secret index.") }
        return try rows.map(decode).sorted { $0.reference.localizedStandardCompare($1.reference) == .orderedAscending }
    }
    static func valid(_ value: String) -> Bool {
        (1...16384).contains(value.utf8.count) && !value.utf8.contains(0)
    }
    static func generate() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ContainerIssue("Could not generate a password.")
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
    func add(_ info: SecretInfo, value: String) throws {
        guard SecretBinding.validReference(info.reference), Self.valid(value) else {
            throw ContainerIssue("Use a valid name and 1–16,384 bytes of text.")
        }
        var item = base
        item[kSecAttrAccount as String] = info.reference
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrLabel as String] = "Kiln · " + info.reference
        item[kSecAttrComment as String] = try metadata(info)
        item[kSecValueData as String] = Data(value.utf8)
        try check(SecItemAdd(item as CFDictionary, nil))
    }
    private func match(_ info: SecretInfo) throws -> [String: Any] {
        var q = base
        q[kSecAttrAccount as String] = info.reference
        q[kSecAttrComment as String] = try metadata(info)
        return q
    }
    func update(_ original: SecretInfo, grants: [SecretGrant]? = nil, value: String? = nil, expires: Date? = nil) throws
    {
        var updated = original
        updated.revision = UUID()
        var attrs = [String: Any]()
        if let value {
            guard Self.valid(value) else { throw ContainerIssue("Enter a new secret value.") }
            updated.updated = Date()
            updated.expires = expires
            attrs[kSecValueData as String] = Data(value.utf8)
        }
        if let grants { updated.grants = grants }
        attrs[kSecAttrComment as String] = try metadata(updated)
        try check(SecItemUpdate(try match(original) as CFDictionary, attrs as CFDictionary))
    }
    func delete(_ info: SecretInfo) throws {
        try check(SecItemDelete(try match(info) as CFDictionary))
        try? FileManager.default.removeItem(at: SecretUse.directory.appendingPathComponent(info.id.uuidString))
    }
    // An interactive check by the bundled runtime. Never return the value to its caller.
    func checkRuntimeAccess(_ id: UUID) throws {
        guard let info = try list().first(where: { $0.id == id }), !info.expired, !info.grants.isEmpty else {
            throw ContainerIssue("Choose a current secret with workload access.")
        }
        var q = try match(info)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        try check(SecItemCopyMatching(q as CFDictionary, &result))
        guard result is Data else { throw ContainerIssue("Keychain access unavailable.") }
    }
    func resolve(_ reference: String, for identity: String) throws -> String {
        var q = base
        q[kSecAttrAccount as String] = reference
        q[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        try check(SecItemCopyMatching(q as CFDictionary, &result))
        let info = try decode(result as? [String: Any] ?? [:])
        try info.authorize(identity)
        q = try match(info)
        q[kSecReturnData as String] = true
        try check(SecItemCopyMatching(q as CFDictionary, &result))
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8), Self.valid(value) else {
            throw ContainerIssue("Invalid Keychain value.")
        }
        try SecretUse.record(info.id, grant: identity)
        return value
    }
}

extension ContainerSpec {
    func secretIdentity(paths: ContainerPaths) throws -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/Tart Library")
        #if STUDIO_SECRET_SMOKE
            if paths.root.path.hasPrefix("/private/tmp/tart-") {
                return try validatedIdentity(paths: paths, home: paths.root.deletingLastPathComponent())
            }
        #endif
        return try validatedIdentity(paths: paths, home: home)
    }

    func validatedIdentity(paths: ContainerPaths, home: URL) throws -> String {
        guard paths.root.path == home.appendingPathComponent("Containers").path else {
            throw ContainerIssue("Secrets require the standard Kiln container store.")
        }
        let owner = paths.folder(id).appendingPathComponent("ci-owner")
        if !FileManager.default.fileExists(atPath: owner.path) {
            guard secretContext == nil, !registry else { throw ContainerIssue("Invalid container identity.") }
            return "container:" + id.uuidString
        }
        // Only the standard local controller may request project grants.
        guard let context = secretContext,
            context.run.range(of: #"\A[a-f0-9]{32}\z"#, options: .regularExpression) != nil,
            try String(contentsOf: owner, encoding: .utf8) == context.run
        else { throw ContainerIssue("Unrecognized secret request.") }
        let run = home.appendingPathComponent("CI/runs/" + context.run)
        let record =
            try JSONSerialization.jsonObject(with: Data(contentsOf: run.appendingPathComponent("run.json")))
            as? [String: Any]
        guard let record, record["id"] as? String == context.run, record["project"] as? String == context.project,
            let path = record["path"] as? String,
            // kiln_ci.project_id uses the first 32 hexadecimal characters.
            SHA256.hash(data: Data(path.utf8)).prefix(16).map({ String(format: "%02x", $0) }).joined()
                == context.project,
            (record["owned"] as? [String])?.contains(id.uuidString) == true,
            Self.hasActiveLease(run.appendingPathComponent("lease")),
            let mode = record["mode"] as? String,
            ["quick", "full", "release", "verify", "workspace", "environment", "stack"].contains(mode)
        else { throw ContainerIssue("The project no longer owns this request.") }
        let scope =
            (mode == "environment" || mode == "stack")
            ? "environment" : mode == "workspace" || record["agentReview"] as? Bool == true ? "agent" : "ci"
        guard scope == context.purpose else { throw ContainerIssue("Unexpected secret scope.") }
        return scope + ":" + context.project
    }

    static func hasActiveLease(_ file: URL) -> Bool {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG else { return false }
        return flock(fd, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK
    }
}

// Keep possible partial matches in memory, including across stdout/stderr writes and log rotation.
struct SecretFilter {
    private let patterns: [[UInt8]]
    private var pending = [UInt8]()
    init(_ values: [String]) {
        patterns = values.filter { !$0.isEmpty }.map { Array($0.utf8) }.sorted { $0.count > $1.count }
    }
    mutating func push(_ data: Data, final: Bool = false) -> Data {
        if patterns.isEmpty { return data }
        pending.append(contentsOf: data)
        var i = 0
        var out = Data()
        outer: while i < pending.count {
            for pattern in patterns where pattern.first == pending[i] {
                let n = min(pending.count - i, pattern.count)
                guard pending[i..<(i + n)].elementsEqual(pattern.prefix(n)) else { continue }
                if n < pattern.count {
                    if !final { break outer }
                    continue
                }
                out.append(contentsOf: "[hidden]".utf8)
                i += n
                continue outer
            }
            out.append(pending[i])
            i += 1
        }
        pending.removeFirst(i)
        return out
    }
}
