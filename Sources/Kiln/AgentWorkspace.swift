import SwiftUI

enum ExecutionMode: String, CaseIterable, Identifiable {
    case hybrid, isolated, local
    static let defaultMode = Self.hybrid
    var id: Self { self }
    func shortcut(_ client: String) -> String {
        (client == "claude" ? "/" : "$") + "kiln-" + rawValue
    }
    var symbol: String {
        switch self {
        case .hybrid: return "arrow.triangle.branch"
        case .isolated: return "lock.shield"
        case .local: return "laptopcomputer"
        }
    }
    var summary: String {
        switch self {
        case .hybrid: return "Edit locally, then run checks in disposable guests."
        case .isolated: return "Edit and test in a guest. Review a patch."
        case .local: return "Use local CLI tools. No automatic checks."
        }
    }
    var color: Color {
        switch self {
        case .hybrid: return LibraryTheme.berry
        case .isolated: return LibraryTheme.mint
        case .local: return LibraryTheme.violet
        }
    }
}

enum AgentExample: String, CaseIterable {
    case checks = "Run checks", bug = "Fix a bug", upgrade = "Try an upgrade", verify = "Review & scan"
    func prompt(_ client: String) -> String {
        let prefix = client == "claude" ? "/" : "$"
        switch self {
        case .checks: return prefix + "kiln Run Quick Test on my working files and explain any failures."
        case .bug: return ExecutionMode.hybrid.shortcut(client) + " Investigate the failing test, fix the cause and add a regression test."
        case .upgrade: return ExecutionMode.isolated.shortcut(client) + " Try the next dependency update, run the tests and return a patch for review."
        case .verify: return prefix + "kiln-verify --reviewer same"
        }
    }
}

struct AgentWorkspace: View {
    private struct Connection: Decodable {
        let server: String
        let skills: Bool
        var ready: Bool { server == "connected" && skills }
    }
    @ObservedObject var desk: CIDesk
    let query: String
    @AppStorage("workspaceChatClient") private var client = "claude"
    @State private var connection: Connection?
    @State private var login = ""
    @State private var copied = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var message = ""
    @State private var example = AgentExample.checks
    private var name: String { client == "codex" ? "Codex" : "Claude Code" }
    private var project: CIProject? {
        desk.studioProject
    }
    private var runs: [CIRun] {
        desk.snapshot.runs.filter { $0.execution != nil && $0.project == project?.id && $0.matches(query) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                banner
                HStack {
                    Label("Give a project its own reviewed skills.",systemImage:"books.vertical")
                    Spacer()
                    Button("Skill Library") { desk.select("skill-library") }
                }
                if !query.isEmpty || runs.contains(where: { $0.active || $0.patch != nil }) { activity }
                commands
                if query.isEmpty && !runs.contains(where: { $0.active || $0.patch != nil }) { activity }
                if let error = desk.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }.padding(3)
        }
        .task(id: client) { await refresh(client) }
        .alert("Connect \(name) to Kiln?", isPresented: $confirm) {
            Button("Connect") { Task { await refresh(client, install: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Install seven personal skills and register the tart-workspaces MCP server for this user. Your first task adds the current Git project automatically. Client permissions still apply. No task starts during setup.")
        }
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Agent workspaces", systemImage: "sparkles").font(.system(size: 27, weight: .bold, design: .rounded))
            Text("Start in chat. Follow progress and review changes here.").foregroundStyle(.white.opacity(0.9))
        }.foregroundStyle(.white).padding(.horizontal, 23)
            .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
            .background {
                ZStack(alignment: .trailing) {
                    Color(red: 0.075, green: 0.08, blue: 0.21)
                    GuestLandscape(artwork: .aurora).frame(width: 400)
                        .mask(LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing))
                }.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
    }

    private var commands: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Chat commands").font(.title3.bold())
                Spacer()
                Picker("Assistant", selection: $client) {
                    Text("Claude Code").tag("claude")
                    Text("Codex").tag("codex")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 220).disabled(busy)
            }
            HStack(spacing: 10) {
                if connection?.ready == true {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(LibraryTheme.mint)
                } else if login == "missing" {
                    Text("Install the \(name) CLI first.")
                } else if connection != nil {
                    Button("Connect \(name)…") { confirm = true }.buttonStyle(CIActionStyle()).disabled(busy)
                }
                if login == "login" {
                    Text(client == "codex" ? "Run codex login in Terminal" : "Run claude auth login in Terminal")
                        .textSelection(.enabled)
                } else if login == "ready" {
                    Label("Signed in", systemImage: "lock.fill").foregroundStyle(.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Recheck") { Task { await refresh(client) } }.disabled(busy)
            }.font(.callout)
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
            Text("Copy a command into your chat. For a workspace, add the task you want done.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Try a complete prompt") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Task", selection: $example) {
                        ForEach(AgentExample.allCases, id: \.self) { Text($0.rawValue) }
                    }.labelsHidden().pickerStyle(.segmented)
                    let line = example.prompt(client)
                    HStack {
                        Text(line).font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(copied == line ? "Copied" : "Copy prompt") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(line, forType: .string)
                            copied = line
                        }
                    }
                    Text("Paste in \(name) from the repository you want to work on. Copying never starts a job.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(10)
            }
            ForEach(ExecutionMode.allCases) { mode in
                command(mode.shortcut(client), symbol: mode.symbol, color: mode.color,
                        summary: mode.summary, isDefault: mode == .defaultMode)
            }
            command((client == "claude" ? "/" : "$") + "kiln-review", symbol: "text.magnifyingglass",
                    color: .indigo, summary: "Review a diff in a fresh session. Add --reviewer same to use one subscription.", standalone: true)
            command((client == "claude" ? "/" : "$") + "kiln-verify", symbol: "checkmark.seal",
                    color: .green, summary: "Run Full CI, Trivy and your configured review. Add --no-agent for checks only.", standalone: true)
            HStack {
                Button("Open Kiln Verify") { desk.visit("verify", project:project?.id) }
                Divider().frame(height:14)
                Button("Manage MCP tools") { desk.select("mcp") }
            }.buttonStyle(.link)
            command((client == "claude" ? "/" : "$") + "kiln-scan", symbol: "checkmark.shield",
                    color: .blue, summary: "Scan working files with Trivy. No extra AI worker.", standalone: true)
            Divider()
            DisclosureGroup("What happens when I send a command?") {
                Text("Scan checks for high and critical findings without editing files or registering the project. Workspace commands start a separate worker and add new projects automatically. A run ID confirms the launch. The worker uses your CLI sign-in and may send code to its provider. It reports back in chat. You can ask to check or cancel that run even with this window closed.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            }.font(.callout)
        }.padding(18).modifier(LibraryGlassSurface())
    }

    private func command(_ text: String, symbol: String, color: Color, summary: String,
                         isDefault: Bool = false, standalone: Bool = false) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(color)
                .frame(width: 34, height: 34).background(color.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(text).font(.system(.body, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                    if isDefault {
                        Text("Default").font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 2)
                            .foregroundStyle(color).background(color.opacity(0.10), in: Capsule())
                    }
                }
                Text(summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(standalone ? text : text + " ", forType: .string)
                copied = text
            } label: {
                Label(copied == text ? "Copied" : "Copy", systemImage: copied == text ? "checkmark" : "doc.on.doc")
            }.controlSize(.small).accessibilityLabel("Copy " + text)
        }.padding(.horizontal, 13).padding(.vertical, 9)
            .background(color.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Workspace activity").font(.title3.bold())
                Spacer()
                if let project {
                    Picker("Project", selection: Binding(get: { project.id }, set: { desk.studioID = $0 })) {
                        ForEach(desk.snapshot.projects) { Text($0.name).tag($0.id) }
                    }.labelsHidden().frame(maxWidth:220).help(project.path)
                }
                Button("Add project…") { desk.add() }
            }
            if project == nil {
                Text("Send a command in a trusted Git checkout. Your first task adds the project and saves its checks automatically.").foregroundStyle(.secondary)
            } else if runs.isEmpty {
                Text(query.isEmpty ? "Your first chat task will appear here." : "No matching tasks.").foregroundStyle(.secondary)
            }
            ForEach(runs.filter { $0.active || $0.patch != nil } + Array(runs.filter { !$0.active && $0.patch == nil }.prefix(8))) { run in
                Button {
                    if run.patch != nil && run.cleaned == true { desk.reviewing = run }
                    else { desk.select(run.project); desk.selectedRun = run.id }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: run.active ? "clock" : run.patch != nil ? "doc.text.magnifyingglass" : "terminal")
                        Text(run.title).fontWeight(.medium)
                        Text(run.detail ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        Spacer()
                        Text(run.patch != nil ? "Review changes" : run.status).foregroundStyle(LibraryTheme.berry)
                        Image(systemName: "chevron.right")
                    }.contentShape(Rectangle()).padding(.vertical, 4)
                }.buttonStyle(.plain)
            }
        }.padding(18).modifier(LibraryGlassSurface())
    }

    private func refresh(_ selected: String, install: Bool = false) async {
        guard !busy || !install else { return }
        message = ""
        busy = true
        copied = ""
        login = ""
        connection = nil
        defer { if client == selected { busy = false } }
        if desk.preview {
            login = "ready"
            connection = Connection(server: "connected", skills: true)
            return
        }
        do {
            let clients = try await CITool.invoke(["clients"])
            guard selected == client else { return }
            login = try JSONDecoder().decode([String: String].self, from: clients)[selected] ?? "missing"
            guard login != "missing" else { return }
            let result = try await CITool.invoke([install ? "connect" : "connection", selected])
            guard selected == client else { return }
            connection = try JSONDecoder().decode(Connection.self, from: result)
            if install { message = "Open a new chat to load the commands." }
        } catch { message = error.localizedDescription }
    }
}

struct PatchReview: View {
    @ObservedObject var desk: CIDesk
    let run: CIRun
    @Environment(\.dismiss) private var dismiss
    @State private var patch = ""
    @State private var error = ""
    @State private var busy = false
    @State private var decision = ""
    @State private var confirm = false
    private struct Response: Decodable { let text, digest: String }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Review changes · " + run.name, systemImage: "arrow.triangle.branch").font(.title2.bold())
            Text("Apply updates to the working tree without staging or committing. The original checkout must still match.")
                .foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Text(patch).font(.system(.callout, design: .monospaced)).textSelection(.enabled).padding()
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                Spacer()
                Group {
                    Button("Discard…", role: .destructive) { decision = "discard"; confirm = true }
                    Button("Apply changes…") { decision = "apply"; confirm = true }.buttonStyle(LibraryPrimaryButtonStyle())
                }.disabled(busy || patch.isEmpty)
            }
        }.padding(22).frame(width: 730, height: 540)
        .task {
            do {
                let output = try await CITool.invoke(["patch", run.id])
                let response = try JSONDecoder().decode(Response.self, from: output)
                guard response.digest == run.patch else { throw ContainerIssue("Patch changed. Refresh the history.") }
                patch = response.text
            } catch { self.error = error.localizedDescription }
        }
        .alert(decision == "apply" ? "Apply this patch to \(run.name)?" : "Discard this proposal?", isPresented: $confirm) {
            Button(decision.capitalized) { decide() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Run logs and guest results are kept.") }
    }

    private func decide() {
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await CITool.invoke([decision, run.id], input: run.patch)
                await desk.refresh()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
