import SwiftUI
import ApplicationServices

enum GuestClipboard {
    enum Health: String {
        case unknown = "Unknown"
        case agent = "Clipboard agent running"
        case rpc = "RPC only"
        case missing = "Agent not detected"
        case desktop = "Desktop login needed"
    }

    // Emit only a status token. Process arguments, environment and clipboard
    // data never leave the guest.
    static let probe = #"""
    case "$(uname -s)" in
    Darwin)
      /bin/ps -axww -o uid=,args= | /usr/bin/awk -v user="$(stat -f %u /dev/console)" '
        $2 ~ /(^|\/)tart-guest-agent$/ {
          for (i=3;i<=NF;i++) {
            if ($i=="--run-rpc" || $i=="--run-agent") rpc=1
            if ($1==user && user!=0 && ($i=="--run-agent" || $i=="--run-vdagent")) vd=1
          }
        }
        END {print (user==0 ? "desktop" : vd ? "agent" : rpc ? "rpc" : "missing")}'
      ;;
    Linux)
      if ! command -v pgrep >/dev/null; then exit 1
      elif pgrep -x spice-vdagent >/dev/null && pgrep -x spice-vdagentd >/dev/null; then echo agent
      elif ! pgrep -x gnome-shell >/dev/null; then echo desktop
      else echo missing; fi
      ;;
    *) exit 1 ;;
    esac
    """#

    static func health(_ result: CommandResult) -> Health {
        guard result.succeeded else { return .unknown }
        switch result.output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "agent": return .agent
        case "rpc": return .rpc
        case "desktop": return .desktop
        case "missing": return .missing
        default: return .unknown
        }
    }

    // Keep an RPC-only login service intact. A separate user LaunchAgent
    // needs no admin rights and must not compete with an existing agent.
    static let macRepair = #"""
    set -eu
    test "$(uname -s)" = Darwin
    uid=$(id -u)
    test "$uid" != 0 && test "$(stat -f %u /dev/console)" = "$uid" || exit 2
    bin=
    for candidate in "$HOME/.local/bin/tart-guest-agent" /opt/homebrew/bin/tart-guest-agent /usr/local/bin/tart-guest-agent; do
      if [ -x "$candidate" ]; then bin="$candidate"; break; fi
    done
    test -n "$bin" || exit 3
    case "$bin" in *[!a-zA-Z0-9./_-]*) exit 4 ;; esac
    if /bin/ps -axww -o uid=,args= | /usr/bin/awk -v uid="$uid" '$1==uid && $2 ~ /(^|\/)tart-guest-agent$/ {
      for(i=3;i<=NF;i++) if ($i=="--run-agent" || $i=="--run-vdagent") active=1
    } END {exit !active}'; then exit 0; fi
    umask 077
    label=dev.kiln.clipboard
    dir="$HOME/Library/LaunchAgents"
    mkdir -p "$dir"
    file="$dir/$label.plist"
    tmp=$(mktemp "$dir/.kiln-clipboard.XXXXXXXX")
    trap 'rm -f "$tmp"' EXIT
    cat > "$tmp" <<PLIST
    <plist version="1.0"><dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key><array><string>$bin</string><string>--run-vdagent</string></array>
    <key>RunAtLoad</key><true/>
    </dict></plist>
    PLIST
    /usr/bin/plutil -lint "$tmp" >/dev/null
    if [ -e "$file" ] || [ -L "$file" ]; then
      test -f "$file" && test ! -L "$file" && cmp -s "$file" "$tmp" || exit 4
    else
      ln "$tmp" "$file"
    fi
    if ! launchctl print "gui/$uid/$label" >/dev/null 2>&1; then
      launchctl bootstrap "gui/$uid" "$file"
    else
      launchctl kickstart "gui/$uid/$label"
    fi
    """#

    static let ubuntuRepair = #"""
    set -eu
    grep -qx 'ID=ubuntu' /etc/os-release
    test -x /usr/bin/gnome-shell
    if test -x /usr/bin/spice-vdagent && pgrep -x spice-vdagentd >/dev/null; then
      if pgrep -u "$(id -u)" -x spice-vdagent >/dev/null; then exit 0; fi
      test -d "/run/user/$(id -u)"
      export XDG_RUNTIME_DIR="/run/user/$(id -u)"
      export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
      systemd-run --user --collect --unit=kiln-clipboard /usr/bin/spice-vdagent -x
      exit $?
    fi
    if ! test -x /usr/bin/spice-vdagent; then
      sudo -n /usr/bin/apt-get install -y --no-remove spice-vdagent
    fi
    sudo -n /usr/bin/systemctl restart spice-vdagentd.service
    """#

    static func session(_ name: String) throws -> pid_t {
        guard !name.hasPrefix("-"), let pid = try VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(name)),
              let args = VMRuntimeOptions.processArguments(pid), args.contains("run"), args.contains(name),
              !args.contains("--no-clipboard") else {
            throw PCError("Clipboard access is off or this launch could not be verified. Check the launch settings and restart manually. CI sessions stay isolated.")
        }
        return pid
    }

    static func pasteStrokes(_ text: String) throws -> [GuestKeyboard.Stroke] {
        guard !text.isEmpty, text.utf8.count <= 1024, let strokes = try? GuestKeyboard.strokes(for: text) else {
            throw PCError("Copy a single line of 1–1024 printable US keyboard characters. Tabs, line breaks and non-ASCII characters aren’t sent.")
        }
        return strokes
    }

    @MainActor static func type(_ strokes: [GuestKeyboard.Stroke], name: String, pid: pid_t) async throws {
        guard try session(name) == pid, let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == "com.github.cirruslabs.tart", app.activationPolicy == .regular,
              CGPreflightPostEventAccess(), AXIsProcessTrusted() else {
            throw PCError("Use a visible Tart window and allow Kiln in System Settings → Privacy & Security → Accessibility.")
        }
        let window = try VMConnection.focusDisplay(name: name, pid: pid)
        try await Task.sleep(nanoseconds: 300_000_000)
        let source = CGEventSource(stateID: .privateState)
        let ax = AXUIElementCreateApplication(pid)
        func focused() -> Bool {
            var current: CFTypeRef?, title: CFTypeRef?
            return app.isActive && !app.isTerminated && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
                AXUIElementCopyAttributeValue(ax, kAXFocusedWindowAttribute as CFString, &current) == .success &&
                current.map { CFEqual($0,window) } == true &&
                AXUIElementCopyAttributeValue(window,kAXTitleAttribute as CFString,&title) == .success &&
                title as? String == name && (try? VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(name))) == pid
        }
        try await dispatch(strokes, focused: focused) { stroke in
            func post(_ key: CGKeyCode, _ down: Bool) {
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                event?.flags = stroke.shift && (key != 56 || down) ? .maskShift : []
                event?.postToPid(pid)
            }
            if stroke.shift { post(56,true) }
            post(stroke.code,true)
            post(stroke.code,false)
            if stroke.shift { post(56,false) }
        }
    }

    @MainActor static func dispatch(_ strokes: [GuestKeyboard.Stroke], focused: () -> Bool,
                                    send: (GuestKeyboard.Stroke) -> Void) async throws {
        for stroke in strokes {
            try Task.checkCancellation()
            guard focused() else { throw PCError("Typing stopped because the VM window lost focus.") }
            send(stroke)
            try await Task.sleep(nanoseconds: 12_000_000)
        }
    }
}

struct ClipboardControl: View {
    @EnvironmentObject var store: LibraryStore
    let vm: VM
    let settings: () -> Void
    @State private var showing = false
    @State private var health = GuestClipboard.Health.unknown
    @State private var checkedPID: pid_t?
    @State private var checkedAt: Date?
    @State private var working = false
    @State private var message: String?
    @State private var consent: Action?
    @State private var pasteChange = 0
    @State private var pendingPID: pid_t?
    @State private var files = [URL]()
    fileprivate enum Action: String, Identifiable {
        case type = "Paste as Keystrokes", files = "Paste Files", repair = "Repair Clipboard"
        var id: String { rawValue }
    }
    private var enabled: Bool? {
        if store.clipboardDisabledVMs.contains(vm.key) { return false }
        return store.clipboardEnabledVMs.contains(vm.key) ? true : nil
    }
    private var mac: Bool { store.operatingSystems[vm.key] == "darwin" }
    private var current: GuestClipboard.Health {
        guard let checkedPID, let checkedAt, Date().timeIntervalSince(checkedAt) < 90, enabled == true,
              (try? VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(vm.key))) == checkedPID else { return .unknown }
        return health
    }
    private var status: String {
        if enabled == false { return "Off at launch" }
        if enabled == nil { return "Launch unknown" }
        return current == .unknown ? "Guest unknown" : current.rawValue
    }

    var body: some View {
        HStack {
            Button { showing = true } label: {
                Label("Clipboard · " + status, systemImage: "clipboard").lineLimit(1)
            }.buttonStyle(.link).foregroundStyle(current == .agent ? LibraryTheme.mint : LibraryTheme.berry)
            Spacer()
            Button("Paste Files…") { ask(.files) }.disabled(locked)
            Button("Send File…") { store.sendFile(to: vm) }.disabled(store.isBusy)
        }.font(.caption)
        .sheet(isPresented: $showing) { panel.confirmClipboard($consent,prompt:prompt,perform:perform) }
        .confirmClipboard(Binding(get: { showing ? nil : consent },set: { if !showing { consent = $0 } }),prompt:prompt,perform:perform)
    }

    private var locked: Bool {
        working || store.isBusy || enabled != true || store.signingIn.contains(vm.key) || store.golden.image(vm.key) != nil ||
        store.goldenProblem != nil || store.temporaryGuests[vm.key] != nil
    }

    private var panel: some View {
        VStack(alignment:.leading, spacing:14) {
            Label("Clipboard · " + vm.Name, systemImage:"clipboard").font(.title2.bold())
            LabeledContent("Saved for next start",value:store.preferences.machines[vm.key]?.runOptions?.noClipboard == true ? "Off" : "On")
            LabeledContent("Current launch",value:enabled.map { $0 ? "On" : "Off" } ?? "Unknown")
            LabeledContent("Guest integration",value:current.rawValue)
            Text("An agent process is a useful signal. To verify text sharing, paste a harmless word into a guest editor. Login screens can reject normal paste.").foregroundStyle(.secondary)
            HStack {
                Button("Check Guest") { check() }.disabled(locked)
                Button("Repair Clipboard…") { ask(.repair) }.disabled(locked || current == .agent || store.operatingSystems[vm.key] == nil)
                Button("Settings") { showing = false; settings() }
            }
            if enabled != true {
                Text("Enable sharing in Boot & Devices, save and restart the VM manually. CI launch flags take precedence.")
            } else if current != .agent {
                Text(mac ? "Sign in to the desktop. For a missing agent, install Tart Guest Agent with --run-agent in the guest login session." :
                     "Ubuntu Desktop needs spice-vdagent. If prompted for admin access, run sudo apt install spice-vdagent in the guest, then sudo systemctl restart spice-vdagentd.service. Sign out and back in.")
                Link("Tart Guest Agent setup",destination:URL(string:"https://github.com/cirruslabs/tart-guest-agent#installation")!)
            }
            Divider()
            HStack {
                Button("Paste as Keystrokes…") { ask(.type) }
                Button("Paste Files…") { ask(.files) }
            }.disabled(locked)
            Text("Files go to ~/Tart Inbox for the guest agent user. Requires a working Tart RPC agent.").foregroundStyle(.secondary)
            if working { ProgressView().controlSize(.small) }
            if let message { Text(message).foregroundStyle(.secondary) }
            HStack { Spacer(); Button("Done") { showing = false }.keyboardShortcut(.cancelAction) }
        }.padding(22).frame(width:490).fixedSize(horizontal:false,vertical:true)
        .onAppear { if !locked { check() } }
    }

    private func check() {
        guard let pid = try? GuestClipboard.session(vm.Name) else { health = .unknown; return }
        working = true
        Task {
            let result = await Task.detached {
                TartProcess.run(["exec",vm.Name,"/bin/sh","-c",GuestClipboard.probe],timeout:8)
            }.value
            checkedPID = pid
            checkedAt = Date()
            health = GuestClipboard.health(result)
            working = false
        }
    }

    private func prompt(_ action: Action) -> String {
        switch action {
        case .type: return "Type the copied line into the focused guest field on \(vm.Name)? Check the selected field first. Text can be visible. Use a US keyboard layout. Kiln stops on window focus loss and never presses Return."
        case .files: return "Send \(files.count) file(s) to \(vm.Name) in ~/Tart Inbox?\n" + files.prefix(5).map(\.lastPathComponent).joined(separator:"\n")
        case .repair: return mac
            ? "Add or restart a user login service for clipboard sharing on \(vm.Name) using the installed Tart Guest Agent. No admin password or reboot. Requires a signed-in desktop with RPC."
            : "Install spice-vdagent if needed and restart its service on Ubuntu Desktop in \(vm.Name). Requires noninteractive sudo and may download packages. Sign out and back in afterward. Kiln won’t restart the VM."
        }
    }

    private func ask(_ action: Action) {
        do {
            pendingPID = try GuestClipboard.session(vm.Name)
            let board = NSPasteboard.general
            pasteChange = board.changeCount
            if action == .files {
                files = board.readObjects(forClasses:[NSURL.self], options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
                guard !files.isEmpty, files.allSatisfy({ GuestTransfer.regular($0) }) else {
                    throw PCError("Copy regular files in Finder first. Folders and links aren’t supported.")
                }
            }
            if action == .type && board.canReadObject(forClasses:[NSURL.self], options:[.urlReadingFileURLsOnly:true]) {
                throw PCError("Use Paste Files to send copied files.")
            }
            message = nil
            consent = action
        } catch { report(error) }
    }

    private func report(_ error: Error) {
        if showing { message = error.localizedDescription } else { store.errorMessage = error.localizedDescription }
    }

    private func perform(_ action: Action) {
        do {
            guard !locked, let pid = pendingPID, try GuestClipboard.session(vm.Name) == pid,
                  action == .repair || NSPasteboard.general.changeCount == pasteChange else {
                throw PCError("VM or clipboard changed. Try again.")
            }
            switch action {
            case .type:
                let strokes = try GuestClipboard.pasteStrokes(NSPasteboard.general.string(forType:.string) ?? "")
                showing = false
                working = true
                Task {
                    defer { working = false }
                    do {
                        try await Task.sleep(nanoseconds:350_000_000)
                        try await GuestClipboard.type(strokes,name:vm.Name,pid:pid)
                    } catch { report(error) }
                }
            case .files:
                store.sendFiles(files,to:vm,clipboardPID:pid)
                showing = false
            case .repair:
                working = true
                let script = mac ? GuestClipboard.macRepair : GuestClipboard.ubuntuRepair
                Task {
                    let result = await Task.detached {
                        TartProcess.run(["exec",vm.Name,"/bin/sh","-c",script],timeout:120)
                    }.value
                    message = result.succeeded ? (mac ? "Repair requested. Check the guest after signing in." : "Sign out and back in, then check the guest.") : "Automatic repair could not finish. Follow the guest setup instructions above. Ubuntu may need admin approval inside the guest."
                    working = false
                    check()
                }
            }
        } catch { report(error) }
    }
}


private extension View {
    func confirmClipboard(_ consent: Binding<ClipboardControl.Action?>,
                          prompt: @escaping (ClipboardControl.Action) -> String,
                          perform: @escaping (ClipboardControl.Action) -> Void) -> some View {
        alert(consent.wrappedValue?.rawValue ?? "Clipboard", isPresented: Binding(
            get: { consent.wrappedValue != nil }, set: { if !$0 { consent.wrappedValue = nil } }
        ), presenting: consent.wrappedValue) { action in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button(action.rawValue) { perform(action) }
        } message: { action in Text(prompt(action)) }
    }
}
