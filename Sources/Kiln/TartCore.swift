import Foundation
import CryptoKit

struct VM: Identifiable, Hashable, Decodable {
    let Source: String
    let Name: String
    let Disk: Int?
    let Size: Int
    let Accessed: String
    let Running: Bool
    let State: String

    var pcID: UUID? = nil
    var isEmulated: Bool { pcID != nil }
    var key: String { pcID.map { "qemu:\($0.uuidString)" } ?? Name }
    var id: String { isEmulated ? key : "\(Source):\(Name)" }
    var isTart: Bool { isLocal && !isEmulated }
    var isLocal: Bool { isEmulated || Source.lowercased() == "local" }
    var diskCapacityLabel: String { Disk.map { "\($0) GB" } ?? (Running ? "Unavailable while running" : "Unavailable") }
}

struct VMDetails: Decodable, Equatable {
    let OS: String
    let CPU: Int
    let Memory: Int
    let Disk: Int?
    let DiskFormat: String
    let Size: String
    let Display: String
    let Running: Bool
    let State: String
}

struct SharedDirectory: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var path: String
    var readOnly: Bool

    var tartArgument: String {
        "\(name):\(path)" + (readOnly ? ":ro" : "")
    }
}

struct VMPreferences: Codable {
    var machineIdentity: String?
    var shares: [SharedDirectory] = []
    var artwork: String?
    var artworkID: UUID?
    var artworkFit: Bool?
    var favorite: Bool?
    var cloneSource: String? = nil
    var snapshot: SnapshotOrigin?
    var linkedBase: LinkedBase?
    var stackedGoldenID: UUID?
    var maintenanceFamily: UUID?
    var cloneImageReference: String? = nil
    var goldenPublications: [String: UUID]?
    var explicitPublications: [String: String]? = nil
    var publishedImageFingerprint: String? = nil
    var publishedImageDigest: String? = nil
    var publishedImageReference: String? = nil
    var suppressCloneInference: Bool? = nil
    var displayName: String? = nil
    var note: String? = nil
    var purpose: String? = nil
    var runOptions: VMRunOptions? = nil
    var displayRefit: Bool? = nil
    // The secret lives in the local login Keychain; clones may share this ID.
    var credentialID: String? = nil
    var signInOnConnect: Bool? = nil
    var intelApps: Bool? = nil
}

extension VMPreferences {
    func wantsIntelApps(linux: Bool) -> Bool {
        linux ? !(runOptions?.rosettaTag.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty : intelApps == true
    }

    mutating func setIntelApps(_ enabled: Bool, linux: Bool) {
        intelApps = enabled
        if linux {
            var options = runOptions ?? VMRunOptions()
            options.rosettaTag = enabled ? (wantsIntelApps(linux: true) ? options.rosettaTag : "rosetta") : ""
            runOptions = options
        } else {
            runOptions?.rosettaTag = ""
        }
    }
}

struct VMDiskAttachment: Codable, Identifiable, Equatable {
    var id = UUID()
    var path: String
    var readOnly: Bool = true
    var isInstaller: Bool = false

    var tartArgument: String { path + (readOnly ? ":ro" : "") }
}

struct VMRunOptions: Codable, Equatable {
    enum Network: String, Codable, CaseIterable, Identifiable {
        case shared = "Shared"
        case hostOnly = "Host only"
        case bridged = "Bridged"
        case softnet = "Softnet"
        var id: Self { self }
    }

    var network: Network = .shared
    var bridgedInterface: String = ""
    var exposedPorts: String = ""
    var forwards: [ContainerPort] = []
    var disks: [VMDiskAttachment] = []
    var noClipboard = false
    var noAudio = false
    var noUSB = false
    var vsockPorts = ""
    var vnc = false
    var nested = false
    var rosettaTag: String = ""
    var suspendable = false
    var sharedPackages = false
    var captureSystemKeys = false
    var noTrackpad = false
    var noPointer = false
    var noKeyboard = false
    var experimentalVNC = false
    var serialConsole = false
    var softnetAllow = ""
    var softnetBlock = ""
    var rootDiskOptions = ""

    private enum CodingKeys: String, CodingKey {
        case network, bridgedInterface, exposedPorts, forwards, disks, noClipboard, noAudio, noUSB, vsockPorts, vnc, nested,
             rosettaTag, suspendable, sharedPackages, captureSystemKeys, noTrackpad, noPointer, noKeyboard,
             experimentalVNC, serialConsole, softnetAllow, softnetBlock, rootDiskOptions
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        network = try values.decodeIfPresent(Network.self, forKey: .network) ?? .shared
        bridgedInterface = try values.decodeIfPresent(String.self, forKey: .bridgedInterface) ?? ""
        forwards = try values.decodeIfPresent([ContainerPort].self, forKey: .forwards) ?? []
        exposedPorts = try values.decodeIfPresent(String.self, forKey: .exposedPorts) ?? ""
        disks = try values.decodeIfPresent([VMDiskAttachment].self, forKey: .disks) ?? []
        noClipboard = try values.decodeIfPresent(Bool.self, forKey: .noClipboard) ?? false
        noUSB = try values.decodeIfPresent(Bool.self, forKey: .noUSB) ?? false
        vsockPorts = try values.decodeIfPresent(String.self, forKey: .vsockPorts) ?? ""
        noAudio = try values.decodeIfPresent(Bool.self, forKey: .noAudio) ?? false
        vnc = try values.decodeIfPresent(Bool.self, forKey: .vnc) ?? false
        nested = try values.decodeIfPresent(Bool.self, forKey: .nested) ?? false
        rosettaTag = try values.decodeIfPresent(String.self, forKey: .rosettaTag) ?? ""
        sharedPackages = try values.decodeIfPresent(Bool.self, forKey: .sharedPackages) ?? false
        suspendable = try values.decodeIfPresent(Bool.self, forKey: .suspendable) ?? false
        captureSystemKeys = try values.decodeIfPresent(Bool.self, forKey: .captureSystemKeys) ?? false
        noTrackpad = try values.decodeIfPresent(Bool.self, forKey: .noTrackpad) ?? false
        noPointer = try values.decodeIfPresent(Bool.self, forKey: .noPointer) ?? false
        noKeyboard = try values.decodeIfPresent(Bool.self, forKey: .noKeyboard) ?? false
        experimentalVNC = try values.decodeIfPresent(Bool.self, forKey: .experimentalVNC) ?? false
        serialConsole = try values.decodeIfPresent(Bool.self, forKey: .serialConsole) ?? false
        softnetAllow = try values.decodeIfPresent(String.self, forKey: .softnetAllow) ?? ""
        softnetBlock = try values.decodeIfPresent(String.self, forKey: .softnetBlock) ?? ""
        rootDiskOptions = try values.decodeIfPresent(String.self, forKey: .rootDiskOptions) ?? ""
    }

    func arguments(vmName: String, shares: [SharedDirectory], headless: Bool = false, recovery: Bool = false) throws -> [String] {
        if let problem = ContainerPort.problem(forwards) { throw ContainerIssue(problem) }
        var args = ["run"]
        if headless { args.append("--no-graphics") }
        if recovery { args.append("--recovery") }
        if noClipboard { args.append("--no-clipboard") }
        if noUSB { args.append("--no-usb-accessories") }
        if !vsockPorts.isEmpty {
            var ports = Set<UInt32>()
            for token in vsockPorts.split(separator: ",", omittingEmptySubsequences: false) {
                guard let port = UInt32(token.trimmingCharacters(in: .whitespaces)), port > 0,
                      port < UInt32.max, ports.insert(port).inserted else { throw RunInputError.invalidSockets }
                args += ["--vsock-socket", String(port)]
            }
        }
        if noAudio { args.append("--no-audio") }
        if vnc { args.append("--vnc") }
        if experimentalVNC { args.append("--vnc-experimental") }
        if nested { args.append("--nested") }
        if suspendable { args.append("--suspendable") }
        if captureSystemKeys { args.append("--capture-system-keys") }
        if noTrackpad { args.append("--no-trackpad") }
        if noPointer { args.append("--no-pointer") }
        if noKeyboard { args.append("--no-keyboard") }
        if serialConsole { args.append("--serial") }
        if !rootDiskOptions.isEmpty { args += ["--root-disk-opts", rootDiskOptions] }
        switch network {
        case .shared: break
        case .hostOnly: args.append("--net-host")
        case .bridged:
            let value = bridgedInterface.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { throw RunInputError.missingBridge }
            args += ["--net-bridged", value]
        case .softnet:
            args.append("--net-softnet")
            if !softnetAllow.isEmpty { args += ["--net-softnet-allow", softnetAllow] }
            if !softnetBlock.isEmpty { args += ["--net-softnet-block", softnetBlock] }
            let value = exposedPorts.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                var hosts = Set(forwards.map { UInt16($0.host) })
                for pair in value.split(separator: ",", omittingEmptySubsequences: false) {
                    let parts = pair.split(separator: ":", omittingEmptySubsequences: false)
                    guard parts.count == 2, let host = UInt16(parts[0]), host > 0,
                          let guest = UInt16(parts[1]), guest > 0, hosts.insert(host).inserted else {
                        throw RunInputError.invalidPorts
                    }
                }
                args += ["--net-softnet-expose", value]
            }
        }
        let rosetta = rosettaTag.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rosetta.isEmpty { args += ["--rosetta", rosetta] }
        for share in shares { args += ["--dir", share.tartArgument] }
        for disk in disks where !disk.path.isEmpty { args += ["--disk", disk.tartArgument] }
        args.append(vmName)
        return args
    }
}

struct GuestProvisioning {
    var fullName: String
    var username: String
    var password: String
    var automaticLogin: Bool
    var remoteLogin: Bool

    var tartValue: String {
        ["fullName=\(fullName)", "username=\(username)", "password=\(password)",
         "logsInAutomatically=\(automaticLogin)", "enablesRemoteLogin=\(remoteLogin)"].joined(separator: ",")
    }

    /// macOS makes the first account it creates during setup an administrator.
    /// This is the login Kiln saves for the new VM.
    var credentials: GuestCredentials { GuestCredentials(username: username, password: password) }

    var problem: String? {
        if fullName.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the administrator's full name." }
        if username.range(of: #"^[a-z][a-z0-9_-]*$"#, options: .regularExpression) == nil {
            return "Use a lowercase username that starts with a letter, such as admin."
        }
        if password.isEmpty { return "Enter a password for the administrator." }
        if [fullName, password].contains(where: { $0.contains(",") }) {
            return "Remove commas from the name and password. Tart's first-boot options can't contain them."
        }
        if !credentials.isValid { return "The password can't contain line breaks." }
        return nil
    }

    var isValid: Bool { problem == nil }
}

enum RunInputError: LocalizedError {
    case missingBridge, invalidPorts, invalidSockets
    var errorDescription: String? {
        switch self {
        case .missingBridge: return "Choose a network interface for bridged networking."
        case .invalidSockets: return "Use unique vsock ports from 1 to 4294967294, separated by commas."
        case .invalidPorts: return "Use host:guest pairs from 1 to 65535, with each host port listed once."
        }
    }
}

struct LocalStackedClonePlan {
    let sourceName: String

    var repository: String {
        let slug = String(sourceName.lowercased().map { character -> Character in
            character.isASCII && (character.isLetter || character.isNumber || "._-".contains(character)) ? character : "-"
        }.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
        let nameHash = SHA256.hash(data: Data(sourceName.utf8)).prefix(6)
            .map { String(format: "%02x", $0) }.joined()
        return "tart-library/\(slug.isEmpty ? "vm" : slug)-\(nameHash)"
    }

    var imageReference: String { "localhost:5001/\(repository):base" }

    var pushArguments: [String] {
        ["push", "--insecure", "--concurrency", "1", "--chunk-size", "4", "--populate-cache", sourceName, imageReference]
    }
}

enum LocalVMRevision {
    enum Error: LocalizedError {
        case changedDuringRead
        var errorDescription: String? { "The VM changed while its disk was being read. Stop it and try again." }
    }

    static func fingerprint(name: String, root: URL = CloneInference.vmRoot, files: [String] = ["config.json", "nvram.bin", "disk.img"]) throws -> String {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        var hash = SHA256()
        for filename in files {
            let url = directory.appendingPathComponent(filename)
            hash.update(data: Data(filename.utf8) + Data([0]))
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard let size = (attributes[.size] as? NSNumber)?.uint64Value else { throw Error.changedDuringRead }
            let modifiedAt = attributes[.modificationDate] as? Date
            var encodedSize = size.bigEndian
            hash.update(data: withUnsafeBytes(of: &encodedSize) { Data($0) })
            let handle = try FileHandle(forReadingFrom: url)
            do {
                var bytesRead: UInt64 = 0
                while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 4 * 1024 * 1024) }), !chunk.isEmpty {
                    hash.update(data: chunk)
                    bytesRead += UInt64(chunk.count)
                }
                try handle.close()
                let finalAttributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard bytesRead == size,
                      (finalAttributes[.size] as? NSNumber)?.uint64Value == size,
                      (finalAttributes[.modificationDate] as? Date) == modifiedAt else {
                    throw Error.changedDuringRead
                }
            } catch {
                try? handle.close()
                throw error
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum CloneDiskMode: String, CaseIterable, Identifiable {
    case standalone = "Standalone"
    case stacked = "Stacked"

    var id: Self { self }

    var explanation: String {
        switch self {
        case .standalone:
            return "Copies the source into this VM's own disk.img. APFS can share unchanged storage blocks."
        case .stacked:
            return "Uses a macOS registry image as an immutable base and keeps this VM's writes in an overlay. Requires macOS 27 or later."
        }
    }
}

struct CloneRequest {
    let source: String
    let name: String
    let mode: CloneDiskMode
    var allowHTTP = false

    func arguments() throws -> [String] {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !source.hasPrefix("-") else { throw CloneInputError.emptySource }
        guard LibraryDrop.importNameValidation(name, existing: []) == nil else { throw CloneInputError.emptyName }
        if mode == .stacked {
            guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else {
                throw CloneInputError.unsupportedHost
            }
            guard source.contains("/"), !source.hasPrefix("/") else {
                throw CloneInputError.stackedRequiresRemote
            }
        }
        return ["clone"]
            + (mode == .stacked ? ["--stacked"] : [])
            + (allowHTTP ? ["--insecure"] : [])
            + [source, name]
    }
}

enum CloneInputError: LocalizedError {
    case emptySource
    case emptyName
    case stackedRequiresRemote
    case unsupportedHost

    var errorDescription: String? {
        switch self {
        case .emptySource: return "Enter a source VM or image."
        case .emptyName: return "Enter a name for the clone."
        case .stackedRequiresRemote: return "Linked clones require a macOS registry image such as localhost:5000/base:tag or ghcr.io/org/image:tag. A local VM name cannot be the stacked base."
        case .unsupportedHost: return "Linked clones require macOS 27 or later."
        }
    }
}

struct LibraryPreferences: Codable {
    var machines: [String: VMPreferences] = [:]
    var keepRegistryRunning: Bool? = nil
    var pendingAccess: [String: VMPreferences]?
}

enum TartInputError: LocalizedError {
    case emptyCommand
    case unterminatedQuote

    var errorDescription: String? {
        switch self {
        case .emptyCommand: return "Enter a Tart command."
        case .unterminatedQuote: return "Close the quoted argument."
        }
    }
}

/// Splits arguments without invoking a shell. Quotes and backslashes group text only.
enum ArgumentTokenizer {
    static func parse(_ input: String, stripTart: Bool = true) throws -> [String] {
        var output: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false
        var started = false
        for character in input {
            if escaping {
                current.append(character)
                escaping = false
                started = true
            } else if character == "\\" && quote != "'" {
                escaping = true
                started = true
            } else if let active = quote {
                if character == active { quote = nil }
                else { current.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { output.append(current); current = ""; started = false }
            } else {
                current.append(character)
                started = true
            }
        }
        if escaping { current.append("\\") }
        if quote != nil { throw TartInputError.unterminatedQuote }
        if started { output.append(current) }
        guard !output.isEmpty else { throw TartInputError.emptyCommand }
        if stripTart, output.first == "tart" { output.removeFirst() }
        guard !output.isEmpty else { throw TartInputError.emptyCommand }
        return output
    }
}

struct CommandResult {
    let arguments: [String]
    let output: String
    let status: Int32
    var succeeded: Bool { status == 0 }

    var redactedForActivity: CommandResult {
        var args = arguments
        var text = output
        for index in args.indices {
            let key = "--provisioning-opts"
            let inline = args[index].hasPrefix(key + "=")
            guard inline || args[index] == key else { continue }
            let target = inline ? index : index + 1
            guard args.indices.contains(target) else { continue }
            let options = inline ? String(args[index].dropFirst(key.count + 1)) : args[target]
            for field in options.split(separator: ",") where field.hasPrefix("password=") {
                let password = String(field.dropFirst("password=".count))
                if !password.isEmpty { text = text.replacingOccurrences(of: password, with: "<redacted>") }
            }
            args[target] = inline ? key + "=<redacted>" : "<redacted>"
        }
        return CommandResult(arguments: args, output: text, status: status)
    }

    var vmLaunchError: String {
        let detail = redactedForActivity.output
        guard detail.contains("VZErrorDomain Code=1 "), detail.contains("failed to start") else {
            return detail.isEmpty ? "Tart exited with status \(status)." : detail
        }
        let provisioning = arguments.contains { $0 == "--provisioning-opts" || $0.hasPrefix("--provisioning-opts=") }
        let retry = provisioning
            ? "If setup hasn’t begun, choose More → First boot provisioning to retry with the saved login."
            : "Wait for any disk activity to finish, then try starting again."
        return "macOS couldn’t start the VM. Its disk may still be in use. \(retry) See Activity for details."
    }

    // Disk inspection can remain unavailable for the entire VM run. Callers
    // must fall back to metadata rather than leave the library stale.
    var isTransientDiskImageBusy: Bool {
        !succeeded && output.contains("image info --plist ") &&
            output.localizedCaseInsensitiveContains("Resource temporarily unavailable")
    }
}

enum TartProcess {
    static var executable: String {
        if let override = ProcessInfo.processInfo.environment["TART_BINARY"], !override.isEmpty { return override }
        for path in ["/opt/homebrew/bin/tart", "/usr/local/bin/tart"] {
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return "tart"
    }

    static func run(_ arguments: [String], input: String? = nil, inputFile: FileHandle? = nil, timeout: TimeInterval? = nil, onOutput: ((String) -> Void)? = nil) -> CommandResult {
        let process = Process()
        process.environment = ProcessInfo.processInfo.environment.merging(["TART_NO_AUTO_PRUNE": "1"]) { _, new in new }
        if executable == "tart" {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["tart"] + arguments
        } else {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let inputPipe = Pipe()
        if let inputFile { process.standardInput = inputFile }
        else { process.standardInput = inputPipe }
        do {
            try process.run()
            let deadline = timeout.map { seconds in
                let work = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: work)
                return work
            }
            defer { deadline?.cancel() }
            if let input, let data = input.data(using: .utf8) {
                inputPipe.fileHandleForWriting.write(data)
            }
            try? inputPipe.fileHandleForWriting.close()
            // Read while the process runs so verbose commands cannot fill the pipe.
            var data = Data()
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
                if let onOutput {
                    if data.count > 262_144 { data.removeFirst(data.count - 262_144) }
                    onOutput(String(decoding: chunk, as: UTF8.self))
                }
            }
            process.waitUntilExit()
            return CommandResult(arguments: arguments, output: String(decoding: data, as: UTF8.self), status: process.terminationStatus)
        } catch {
            return CommandResult(arguments: arguments, output: error.localizedDescription, status: -1)
        }
    }

    static func launchVM(_ arguments: [String], onStart: ((pid_t) -> Void)? = nil, onExit: @escaping (CommandResult) -> Void) -> CommandResult? {
        let process = Process()
        process.environment = ProcessInfo.processInfo.environment.merging(["TART_NO_AUTO_PRUNE": "1"]) { _, new in new }
        process.executableURL = URL(fileURLWithPath: executable == "tart" ? "/usr/bin/env" : executable)
        process.arguments = executable == "tart" ? ["tart"] + arguments : arguments
        // A pipe's reader disappears when Kiln quits. A later log write can
        // then kill the guest with SIGPIPE. Use a private, unlinked descriptor.
        guard let temp = tmpfile() else {
            return CommandResult(arguments: arguments, output: "Cannot allocate a VM diagnostics file.", status: -1)
        }
        let fd = dup(fileno(temp))
        fclose(temp)
        guard fd >= 0 else {
            return CommandResult(arguments: arguments, output: "Cannot open VM diagnostics.", status: -1)
        }
        let log = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        _ = fcntl(fd, F_SETFL, O_APPEND)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        do {
            try process.run()
            onStart?(process.processIdentifier)
            DispatchQueue.global(qos: .utility).async {
                let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
                timer.schedule(deadline: .now() + 30, repeating: 30)
                timer.setEventHandler {
                    var status = stat()
                    if fstat(log.fileDescriptor, &status) == 0, status.st_size > 1_048_576 {
                        _ = ftruncate(log.fileDescriptor, 0)
                    }
                }
                timer.resume()
                process.waitUntilExit()
                timer.cancel()
                let length = (try? log.seekToEnd()) ?? 0
                try? log.seek(toOffset: length > 65536 ? length - 65536 : 0)
                let data = (try? log.read(upToCount: 65536)) ?? Data()
                let result = CommandResult(arguments: arguments, output: String(decoding: data, as: UTF8.self), status: process.terminationStatus)
                DispatchQueue.main.async { onExit(result) }
            }
            return nil
        } catch {
            return CommandResult(arguments: arguments, output: error.localizedDescription, status: -1)
        }
    }
}

enum PreferenceFile {
    // Defense in depth for command-line XCTest, GUI snapshots and Swift previews.
    static let isTestHost: Bool = {
        let info = ProcessInfo.processInfo
        return info.processName.lowercased().contains("xctest")
            || Bundle.allBundles.contains { $0.bundleURL.pathExtension == "xctest" }
            || info.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
            || info.environment["TART_GALLERY_RENDER"] != nil
            || info.environment["KILN_QUICK_RENDER"] != nil
    }()


    static var url: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return home.appendingPathComponent("Library/Application Support/Tart Library/library.json")
    }

    static func read(_ url: URL) throws -> LibraryPreferences {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(LibraryPreferences.self, from: data)
    }

    static func load() -> LibraryPreferences {
        guard !isTestHost, FileManager.default.fileExists(atPath: url.path) else { return LibraryPreferences() }
        if let value = try? read(url) { return value }
        // Preserve unaffected machines in memory. Never overwrite an unrecognized schema.
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = raw["machines"] as? [String: Any] else { return LibraryPreferences() }
        return LibraryPreferences(machines: rows.compactMapValues { row in
            guard JSONSerialization.isValidJSONObject(row),
                  let data = try? JSONSerialization.data(withJSONObject: row) else { return nil }
            return try? JSONDecoder().decode(VMPreferences.self, from: data)
        })
    }

    static var needsRepair: Bool {
        !isTestHost && FileManager.default.fileExists(atPath: url.path) && (try? read(url)) == nil
    }

    static func save(_ value: LibraryPreferences) throws {
        guard !isTestHost else { throw ContainerIssue("Tests and previews cannot write the live library.") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !needsRepair else { throw ContainerIssue("Library is read-only. Repair library.json or restore library.json.backup.") }
        let data = try JSONEncoder().encode(value)
        if FileManager.default.fileExists(atPath: url.path) {
            try Data(contentsOf: url).write(to: url.appendingPathExtension("backup"), options: .atomic)
        }
        try data.write(to: url, options: .atomic)
    }
}
