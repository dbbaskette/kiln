import Foundation

enum UbuntuProfile: String, CaseIterable, Codable {
    case clean, developer, ai, ci, custom
    var title: String {
        switch self {
        case .clean: return "Clean"
        case .developer: return "Developer"
        case .ai: return "AI Workspace"
        case .ci: return "CI Runner"
        case .custom: return "Custom"
        }
    }
    var icon: String {
        switch self {
        case .clean: return "leaf"
        case .developer: return "chevron.left.forwardslash.chevron.right"
        case .ai: return "sparkles"
        case .ci: return "gearshape.2"
        case .custom: return "slider.horizontal.3"
        }
    }
    var description: String {
        switch self {
        case .clean: return "Ubuntu essentials. Desktop includes clipboard integration."
        case .developer: return "Git, build tools, Node.js, npm, Python, pip, venv and Java."
        case .ai: return "Developer tools plus Codex and Claude Code. Sign in inside the VM and assign MCP tools in Agents."
        case .ci: return "Headless Developer with Maven and jq. Runner registration stays separate."
        case .custom: return "Choose apt packages and an optional first-boot script."
        }
    }
}

struct UbuntuPlan: Encodable {
    var name = ""
    var user = "kiln"
    var password = ""
    var desktop = true
    var profile = UbuntuProfile.clean
    var cpu = 4, memory = 8, disk = 100
    var autologin = false, ssh = false, updates = true
    var packages = "", script = ""
    var timezone = TimeZone.current.identifier
    var tart = TartProcess.executable
    var iso = "", checksum = ""
    var edition: UbuntuEdition { desktop ? .desktop : .server }

    mutating func choose(_ edition: UbuntuEdition) {
        desktop = edition == .desktop
        if desktop && profile == .ci { profile = .clean }
        memory = desktop ? 8 : 4
        disk = desktop ? 100 : 64
        autologin = false
    }

    var problem: String? {
        if name.isEmpty { return "Name your VM to continue." }
        guard name.range(of: #"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,62}\z"#, options: .regularExpression) != nil,
              !name.hasSuffix("."), !name.hasSuffix(" ") else { return "Use a short VM name starting with a letter or number." }
        guard user.range(of: #"^[a-z][a-z0-9_-]{0,30}\z"#, options: .regularExpression) != nil,
              !["root","daemon","ubuntu","admin","sudo"].contains(user) else { return "Choose a Linux username such as kiln." }
        guard (8...128).contains(password.utf8.count), !password.contains(where: { $0.isNewline || $0 == "\0" }) else {
            return "Enter a password of 8–128 bytes."
        }
        if desktop && profile == .ci { return "CI Runner requires Server." }
        if profile == .custom {
            guard packages.split(whereSeparator: \.isWhitespace).allSatisfy({
                $0.range(of: #"^[a-z0-9][a-z0-9.+-]+$"#, options: .regularExpression) != nil
            }) else { return "Use space-separated apt package names." }
            if script.utf8.count > 32768 { return "Keep your setup script under 32 KB." }
        }
        return nil
    }
}

// Only these fields may be persisted, never the account or a setup script.
struct UbuntuPreset: Codable, Equatable {
    var packages: String
    var cpu, memory, disk: Int
    var ssh, updates: Bool
    init(_ plan: UbuntuPlan) {
        packages = plan.packages
        cpu = plan.cpu
        memory = plan.memory
        disk = plan.disk
        ssh = plan.ssh
        updates = plan.updates
    }
    func apply(to plan: inout UbuntuPlan) {
        plan.packages = packages
        plan.cpu = cpu
        plan.memory = max(plan.desktop ? 8 : 4, memory)
        plan.disk = disk
        plan.ssh = ssh
        plan.updates = updates
    }
}

enum UbuntuWorker {
    static func run(_ plan: UbuntuPlan, script: URL, progress: @escaping @MainActor (String) -> Void) async throws {
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", script.path]
        process.standardInput = input
        process.standardOutput = output
        var request = plan
        if request.profile != .custom {
            request.packages = ""
            request.script = ""
        }
        let payload = try JSONEncoder().encode(request)
        try Task.checkCancellation()
        try process.run()
        try await withTaskCancellationHandler {
            defer {
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
            }
            try input.fileHandleForWriting.write(contentsOf: payload)
            try input.fileHandleForWriting.close()
            var last = ""
            for try await line in output.fileHandleForReading.bytes.lines {
                last = line
                await progress(line)
            }
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                try Task.checkCancellation()
                throw ContainerIssue(last.isEmpty ? "Quick Install stopped unexpectedly." : last)
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

extension LibraryStore {
    func quickInstall(_ plan: UbuntuPlan, release: UbuntuRelease, saveLogin: Bool, share: Bool, protect: Bool) {
        guard !isBusy, canModify(plan.name) else { return }
        if let issue = plan.problem ?? nameProblem(plan.name) { errorMessage = issue; return }
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/openssl") else {
            errorMessage = "Install OpenSSL with brew install openssl before using Quick Install."
            return
        }
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("CI/ubuntu_quick.py"),
              FileManager.default.fileExists(atPath: script.path) else {
            errorMessage = "Quick Install requires the bundled Kiln helper."
            return
        }
        let image = UbuntuInstaller(release: release, edition: plan.edition)
        beginCreation(plan.name)
        operation?.stage = UbuntuInstaller.Stage.checking.label
        let start = operation?.startedAt
        quickTask = Task { [self] in
            defer { quickTask = nil; refresh() }
            var published = false
            do {
                let media = try await image.verified(to: ubuntuDownloads.folder) { [weak self] stage in
                    Task { @MainActor in
                        guard self?.operation?.startedAt == start, self?.creating == plan.name else { return }
                        self?.operation?.stage = stage.label
                    }
                }
                var request = plan
                request.iso = media.file.path
                request.checksum = media.checksum
                try await UbuntuWorker.run(request, script: script) { [weak self] line in
                    self?.operation?.stage = line
                    self?.operation?.detail += line + "\n"
                }
                published = true
                quickTask = nil
                let vault = goldenVault
                guard let identity = Self.identity(plan.name), checkIdentity(plan.name) else {
                    throw ContainerIssue("Check the new VM’s identity before changing settings.")
                }
                let vm = VM(Source: "local", Name: plan.name, Disk: plan.disk, Size: 0,
                            Accessed: "", Running: false, State: "stopped")
                if saveLogin {
                    try saveGuestLogin(GuestCredentials(username: plan.user, password: plan.password), for: vm)
                }
                if share {
                    var options = VMRunOptions()
                    options.sharedPackages = true
                    guard saveRunOptions(options, for: vm) else { throw ContainerIssue("Couldn’t enable package sharing.") }
                }
                if protect {
                    operation?.stage = "Verifying Golden Image recovery copy…"
                    promoting = vm.key
                    defer { promoting = nil }
                    golden = try await Task.detached {
                        let details = try VMInventory.details(name: vm.Name)
                        return try vault.promote(vm, identity: identity, details: details, parent: nil, note: image.title + " · " + plan.profile.title)
                    }.value
                }
                endCreation(true)
                revealName = vm.key
            } catch {
                endCreation(published)
                if Task.isCancelled && !published {
                    operation?.stage = "Quick Install cancelled"
                    operation?.detail = "Temporary VM discarded. Any verified download is still in Downloads."
                }
                else { errorMessage = (published ? "Ubuntu is installed. Finish setup in the library. " : "") + error.localizedDescription }
            }
        }
    }
}
