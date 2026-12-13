import SwiftUI

enum IntelCompatibility {
    struct Launch: Equatable {
        let pid: pid_t
        let tag: String
        var state: State
    }

    enum State: Equatable {
        case checking, verified, registered, setup, restart, unavailable, manual, invalidTag
        var message: String {
            switch self {
            case .checking: return "Checking the guest…"
            case .verified: return "Verified · Ran an Intel executable in this guest."
            case .registered: return "Registered · Linux has a Rosetta handler. Some apps also need x86-64 libraries."
            case .setup: return "Setup needed inside the guest."
            case .restart: return "Shut down and start from this library to attach the translation share."
            case .unavailable: return "Guest agent unavailable. Wait for startup or paste the setup command in the guest’s Terminal."
            case .manual: return "Automatic setup failed. Run the setup command in the guest’s Terminal with administrator access."
            case .invalidTag: return "Choose a simple Rosetta tag in Boot & devices using letters, digits, dots, underscores or hyphens."
            }
        }
    }

    static let installMac = "/usr/sbin/softwareupdate --install-rosetta"
    static let macProbe = ["/usr/bin/arch", "-x86_64", "/usr/bin/uname", "-m"]

    static func attached(_ tag: String, arguments: [String]) -> Bool {
        if arguments.contains("--rosetta=" + tag) { return true }
        guard let i = arguments.firstIndex(of: "--rosetta"), arguments.indices.contains(i + 1) else { return false }
        return arguments[i + 1] == tag
    }

    // Keep the mount and registration scoped to the current guest boot.
    static func linuxSetup(tag: String) -> String? {
        guard tag.range(of: "^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,35}$", options: .regularExpression) != nil,
              !tag.contains(where: \.isNewline) else { return nil }
        let flags = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 14 ? "PF" : "F"
        return #"""
        set -eu
        test "$(uname -m)" = aarch64
        dir=/run/tart-rosetta
        handlers=/proc/sys/fs/binfmt_misc
        mkdir -p "$dir"
        if ! mountpoint -q "$dir"; then mount -t virtiofs -o ro \#(tag) "$dir"; fi
        awk '$1 == "\#(tag)" && $2 == "/run/tart-rosetta" && $3 == "virtiofs" { found=1 } END { exit !found }' /proc/mounts
        test -x "$dir/rosetta"
        if ! test -e "$handlers/register"; then mount -t binfmt_misc binfmt_misc "$handlers"; fi
        grep -qx enabled "$handlers/status"
        if ! test -e "$handlers/tart-rosetta"; then
          printf '%s\n' ':tart-rosetta:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x3e\x00:\xff\xff\xff\xff\xff\xfe\xfe\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/run/tart-rosetta/rosetta:\#(flags)' > "$handlers/register"
        fi
        grep -qx enabled "$handlers/tart-rosetta"
        echo "Rosetta registered for this boot."
        """#
    }

    static let linuxProbe = #"""
    dir=/proc/sys/fs/binfmt_misc
    if grep -qsx enabled "$dir/status"; then
      for entry in "$dir"/*; do
        case "$entry" in */register|*/status) continue ;; esac
        runtime=$(sed -n 's/^interpreter //p' "$entry")
        case "$runtime" in
          */rosetta) if test -x "$runtime" && grep -qsx enabled "$entry"; then echo registered; exit 0; fi ;;
        esac
      done
    fi
    echo setup
    """#

    static func checkGuest(name: String, pid: pid_t, linux: Bool, tag: String, setup: Bool) -> State {
        let folder = CloneInference.vmRoot.appendingPathComponent(name)
        let args = VMRuntimeOptions.processArguments(pid) ?? []
        let state = check(name: name, linux: linux, tag: tag, setup: setup, arguments: args) { command in
            guard (try? VMInventory.runningPID(at: folder)) == pid else {
                return CommandResult(arguments: [], output: "", status: 1)
            }
            return TartProcess.run(command, timeout: 5)
        }
        return (try? VMInventory.runningPID(at: folder)) == pid ? state : .unavailable
    }

    static func check(name: String, linux: Bool, tag: String, setup: Bool,
                      arguments: [String], run: VMInventory.Runner = { TartProcess.run($0, timeout: 8) }) -> State {
        let prefix = ["exec", name]
        if !linux {
            let result = run(prefix + macProbe)
            if result.succeeded && result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "x86_64" { return .verified }
            return run(prefix + ["/usr/bin/true"]).succeeded ? .setup : .unavailable
        }
        guard let script = linuxSetup(tag: tag) else { return .invalidTag }
        guard attached(tag, arguments: arguments) else { return .restart }
        func probe() -> State {
            let result = run(prefix + ["/bin/sh", "-c", linuxProbe])
            guard result.succeeded else { return .unavailable }
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "registered" ? .registered : .setup
        }
        let before = probe()
        guard setup && before == .setup else { return before }
        let command = #"if [ "$(id -u)" = 0 ]; then exec /bin/sh -c "$1"; else exec sudo -n /bin/sh -c "$1"; fi"#
        let result = run(prefix + ["/bin/sh", "-c", command, "tart-setup", script])
        return result.succeeded && probe() == .registered ? .registered : .manual
    }
}

extension LibraryStore {
    // Only an explicit opt-in and the PID returned by our own launch can trigger setup.
    // Guests already running when the library opens only receive a read-only check.
    func prepareIntelApps(name: String, pid: pid_t, linux: Bool, tag: String) {
        intelLaunches[name] = .init(pid: pid, tag: tag, state: .checking)
        Task {
            let folder = CloneInference.vmRoot.appendingPathComponent(name)
            for attempt in 0..<10 {
                try? await Task.sleep(nanoseconds: attempt == 0 ? 1_000_000_000 : 3_000_000_000)
                guard intelLaunches[name]?.pid == pid, let settings = preferences.machines[name],
                      settings.intelApps == true, settings.wantsIntelApps(linux: linux) else { break }
                guard let current = try? VMInventory.runningPID(at: folder) else { continue }
                guard current == pid else { break }
                let result = await Task.detached(priority: .utility) {
                    IntelCompatibility.checkGuest(name: name, pid: pid, linux: linux, tag: tag, setup: linux)
                }.value
                guard intelLaunches[name]?.pid == pid, (try? VMInventory.runningPID(at: folder)) == pid else { break }
                if result == .unavailable && attempt < 9 { continue }
                intelLaunches[name]?.state = result
                return
            }
            if intelLaunches[name]?.pid == pid { intelLaunches[name] = nil }
        }
    }
}

struct IntelCompatibilityView: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM
    let linux: Bool
    @State private var state: IntelCompatibility.State?
    struct CheckID: Equatable {
        let name: String
        let running: Bool
        let enabled: Bool
        let tag: String
        let launch: IntelCompatibility.Launch?
    }

    @State private var request = UUID()
    @State private var copied = false

    private var settings: VMPreferences { store.preferences.machines[vm.key] ?? VMPreferences() }
    private var enabled: Bool { settings.wantsIntelApps(linux: linux) }
    private var tag: String { settings.runOptions?.rosettaTag.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    private var launch: IntelCompatibility.Launch? { store.intelLaunches[vm.key] }
    private var command: String? {
        linux ? IntelCompatibility.linuxSetup(tag: tag).map { "sudo /bin/sh <<'TART_SETUP'\n\($0)\nTART_SETUP" } : IntelCompatibility.installMac
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("ARM64 · Virtualized", systemImage: "cpu").font(.headline)
                Spacer()
                Toggle(linux ? "Enable Intel apps" : "Check Intel apps", isOn: Binding(
                    get: { enabled }, set: { store.setIntelApps($0, vm: vm, linux: linux) }
                )).toggleStyle(.switch).controlSize(.small)
            }
            if enabled {
                Text(state?.message ?? (linux ? "At launch, the guest agent uses administrator access to register Rosetta for this boot." : "Start the VM to test Rosetta. Install it inside macOS if prompted."))
                    .foregroundStyle(state == .verified || state == .registered ? LibraryTheme.mint : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if vm.Running {
                    HStack {
                        if linux && (state == .setup || state == .manual) {
                            Button("Set Up for This Boot") { Task { await check(setup: true) } }
                                .help("Use the guest agent and administrator access to mount Rosetta and register the Intel executable handler until restart.")
                        }
                        Button("Check Again") { Task { await check() } }
                        if state != .verified && state != .registered && state != .restart, let command {
                            Button(copied ? "Copied" : "Copy Setup Command") {
                                NSPasteboard.general.clearContents()
                                copied = NSPasteboard.general.setString(command, forType: .string)
                            }.help("Paste in Terminal inside this VM.")
                        }
                    }.disabled(state == .checking)
                    if state == .setup || state == .manual {
                        Text(linux ? "Setup uses guest administrator access. You can also paste the command in the guest’s terminal." : "Paste the command in Terminal inside the VM and review Apple’s terms there.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(linux ? "Enable to share Rosetta and register it with guest administrator access on each start." : "Check for Rosetta inside macOS. Turning this off leaves installed apps intact.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: CheckID(name: vm.id, running: vm.Running, enabled: enabled, tag: tag, launch: launch)) {
            state = nil
            copied = false
            request = UUID()
            guard enabled && vm.Running else { return }
            if let launch, launch.tag == tag,
               (try? VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(vm.Name))) == launch.pid {
                state = launch.state
            } else { await check() }
        }
    }

    @MainActor private func check(setup: Bool = false) async {
        let token = UUID()
        request = token
        state = .checking
        copied = false
        let name = vm.Name, tag = tag, linux = linux
        let checked = await Task.detached(priority: .utility) { () -> IntelCompatibility.State in
            let folder = CloneInference.vmRoot.appendingPathComponent(name)
            guard let pid = try? VMInventory.runningPID(at: folder) else { return .unavailable }
            return IntelCompatibility.checkGuest(name: name, pid: pid, linux: linux, tag: tag, setup: setup)
        }.value
        if request == token && !Task.isCancelled {
            state = checked
            if launch?.tag == tag { store.intelLaunches[name]?.state = checked }
        }
    }
}
