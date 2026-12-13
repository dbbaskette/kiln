import CryptoKit
import SwiftUI

enum ExecutionMode: String, Codable, CaseIterable, Identifiable {
    case local, hybrid, isolated
    var id: Self { self }
    var symbol: String {
        switch self {
        case .local: return "laptopcomputer"
        case .hybrid: return "arrow.triangle.branch"
        case .isolated: return "lock.shield"
        }
    }
    var summary: String {
        switch self {
        case .local: return "Edit and run on this Mac."
        case .hybrid: return "Edit here. Test in guests."
        case .isolated: return "Work in a guest. Review a patch."
        }
    }
    var notice: String {
        switch self {
        case .local: return "The CLI can edit your checkout and run local commands. No automatic CI."
        case .hybrid: return "Edits go directly to your checkout. Saved checks run on a disposable copy."
        case .isolated: return "Uses this step’s environment with Git and a shell. Only a reviewed patch can change your checkout."
        }
    }
}

struct WorkspaceRequest: Codable {
    var client = "codex"
    var mode = ExecutionMode.hybrid
    var prompt = ""
    var check = "full"
    var step = 0
}

enum AssistantSkill {
    static func url(_ client: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(client == "codex" ? ".codex" : ".claude")
            .appendingPathComponent("skills/tart-library/SKILL.md")
    }

    static func install(_ client: String) throws {
        guard let skill = Bundle.main.url(forResource: "SKILL", withExtension: "md", subdirectory: "CI") else {
            throw ContainerIssue("Skill resource missing.")
        }
        let destination = url(client)
        let manager = FileManager.default
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let updated = try Data(contentsOf: skill)
        if manager.fileExists(atPath: destination.path) {
            let previous = try Data(contentsOf: destination)
            if previous == updated { return }
            let digest = SHA256.hash(data: previous).map { String(format: "%02x", $0) }.joined()
            guard digest == "c54a54073754c25da870c14990e31cb23fcc441f1cc9715e0a9070ab2438ee4a" else {
                throw ContainerIssue("Custom skill preserved at " + destination.path)
            }
            try updated.write(to: destination, options: .atomic)
        } else {
            try updated.write(to: destination, options: .withoutOverwriting)
        }
    }
}

struct AgentWorkspace: View {
    @ObservedObject var desk: CIDesk
    @State private var task = WorkspaceRequest()
    @State private var available = [String: String]()
    @State private var confirm = false
    @State private var message = ""
    @State private var skill = ""
    @State private var showSkill = false
    private var project: CIProject? {
        desk.snapshot.projects.first { $0.id == desk.agentProject } ?? desk.snapshot.projects.first
    }
    private var client: String { task.client == "codex" ? "Codex" : "Claude Code" }
    private var ready: Bool {
        guard let project, available[task.client] == "ready", !desk.launching,
              !task.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              task.prompt.count <= 12000 else { return false }
        switch task.mode {
        case .local: return true
        case .hybrid: return project.supports(task.check)
        case .isolated: return project.steps.indices.contains(task.step)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                banner
                if let project {
                    composer(project)
                    if let last = desk.snapshot.runs.first(where: { $0.project == project.id && $0.execution != nil }) {
                        Button {
                            desk.select(project.id)
                            desk.selectedRun = last.id
                        } label: {
                            HStack {
                                Label(last.title, systemImage: "clock.arrow.circlepath").fontWeight(.medium)
                                Text(last.detail ?? "").lineLimit(1).foregroundStyle(.secondary)
                                Spacer()
                                Text(last.patch != nil ? "Review changes" : last.status).foregroundStyle(LibraryTheme.berry)
                                Image(systemName: "chevron.right")
                            }.padding(14).contentShape(Rectangle()).modifier(LibraryGlassSurface())
                        }.buttonStyle(.plain)
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "folder.badge.plus").font(.largeTitle).foregroundStyle(LibraryTheme.berry)
                        Text("Choose a trusted project").font(.title2.bold())
                        Text("Review the checks for your Git folder. You can reuse them with either assistant.")
                            .foregroundStyle(.secondary)
                        Button("Add project…") { desk.add() }.buttonStyle(LibraryPrimaryButtonStyle())
                    }.padding(28).frame(maxWidth: .infinity).modifier(LibraryGlassSurface())
                }
                skills
                if let error = desk.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            }.padding(3)
        }
        .task { await refreshClients() }
        .onChange(of: project?.id) { _ in task.step = 0; task.check = "full" }
        .alert("Run \(client) in \(task.mode.rawValue.capitalized) mode?", isPresented: $confirm) {
            Button("Run task") { if let project, ready { desk.launch(task, project: project) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(project?.path ?? "")\n\n\(task.mode.notice)\n\nThe official CLI uses your sign-in and may send code to its provider. Plan limits and any enabled extra usage apply.")
        }
        .alert("Install the tart-library skill?", isPresented: $showSkill) {
            Button("Install") {
                do {
                    try AssistantSkill.install(skill)
                    message = "Installed for " + (skill == "codex" ? "Codex" : "Claude Code") + ". Start a new chat to use it."
                } catch { message = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(AssistantSkill.url(skill).path + "\nCustom instructions are preserved.") }
    }

    private func refreshClients() async {
        if desk.preview {
            available = ["codex": "ready", "claude": "ready"]
            task.prompt = "Add a regression test for empty projects and verify the fix on a clean Mac."
            return
        }
        do { available = try JSONDecoder().decode([String: String].self, from: await CITool.invoke(["clients"])) }
        catch { desk.error = error.localizedDescription }
    }

    private var banner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Agent workspaces", systemImage: "sparkles").font(.system(size: 27, weight: .bold, design: .rounded))
            Text("Sign in on your Mac. Choose where the work happens.").foregroundStyle(.white.opacity(0.9))
        }.foregroundStyle(.white).padding(.horizontal, 23)
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .leading)
            .background {
                ZStack(alignment: .trailing) {
                    Color(red: 0.075, green: 0.08, blue: 0.21)
                    GuestLandscape(artwork: .aurora).frame(width: 440)
                        .mask(LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing))
                }.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
    }

    private func composer(_ project: CIProject) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Picker("Project", selection: Binding(get: { project.id }, set: { desk.agentProject = $0 })) {
                    ForEach(desk.snapshot.projects) { Text($0.name).tag($0.id) }
                }.help(project.path)
                Spacer(minLength: 18)
                Picker("Assistant", selection: $task.client) {
                    Text("Codex").tag("codex")
                    Text("Claude Code").tag("claude")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 225)
            }
            HStack(alignment: .top, spacing: 10) {
                ForEach(ExecutionMode.allCases) { mode in
                    modeButton(mode)
                }
            }
            HStack(spacing: 13) {
                Image(systemName: "info.circle").foregroundStyle(LibraryTheme.berry)
                Text(task.mode.notice).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if task.mode == .hybrid {
                    Picker("After edits", selection: $task.check) {
                        if project.supports("quick") { Text("Quick Test").tag("quick") }
                        Text("Full CI").tag("full")
                        if project.supports("release") { Text("Release Test").tag("release") }
                        Text("Trivy scan").tag("scan")
                    }.frame(maxWidth: 215)
                } else if task.mode == .isolated {
                    Picker("Guest", selection: $task.step) {
                        ForEach(Array(project.steps.enumerated()), id: \.offset) { index, step in
                            Text((step["image"] as? String ?? "macOS") + " · " + (step["name"] as? String ?? "")).tag(index)
                        }
                    }.frame(maxWidth: 275)
                }
            }
            HStack(spacing: 9) {
                Text("Task").font(.headline)
                Spacer()
                if task.prompt.isEmpty {
                    Button("Review changes") { task.prompt = "Review the project for likely regressions. Report findings without editing files." }
                    Button("Add tests") { task.prompt = "Add regression coverage for the following behavior: " }
                    Button("Fix a bug") { task.prompt = "Reproduce this issue, fix it and add a regression test: " }
                } else {
                    Button("Clear") { task.prompt = "" }
                }
            }.buttonStyle(.bordered).controlSize(.small)
            TextField("Describe a task, such as adding a regression test for an empty project…",
                      text: $task.prompt, axis: .vertical)
                .lineLimit(3...7).textFieldStyle(.plain).padding(13)
                .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
                .accessibilityLabel("Task")
            HStack {
                if available[task.client] == "missing" {
                    Label("Install the \(client) CLI to continue.", systemImage: "exclamationmark.triangle")
                } else {
                    if available[task.client] == "login" {
                        Text(task.client == "codex" ? "In Terminal, run codex login" : "In Terminal, run claude auth login")
                            .textSelection(.enabled)
                        Button("Recheck") { Task { await refreshClients() } }
                    } else {
                        Label(desk.launching ? "A task is in progress" : available.isEmpty ? "Checking sign-in…" : "Signed in on this Mac", systemImage: "lock.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button { confirm = true } label: {
                    Label("Run with \(client)", systemImage: "play.fill")
                }.buttonStyle(CIActionStyle()).disabled(!ready)
            }
        }.padding(18).modifier(LibraryGlassSurface())
    }

    private func modeButton(_ mode: ExecutionMode) -> some View {
        let selected = mode == task.mode
        let tint = selected ? LibraryTheme.berry : Color.secondary
        return Button {
            task.mode = mode
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: mode.symbol).foregroundStyle(tint).font(.title2)
                    Text(mode.rawValue.capitalized).font(.headline)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(tint)
                }
                Text(mode.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(13).frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
                .background(tint.opacity(selected ? 0.09 : 0.045), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(tint.opacity(selected ? 0.7 : 0.16), lineWidth: 1.5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var skills: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Assistant skills", systemImage: "puzzlepiece.extension").font(.headline)
                Spacer()
                ForEach(["codex", "claude"], id: \.self) { id in
                    Button(id == "codex" ? "Install for Codex…" : "Install for Claude Code…") { skill = id; showSkill = true }
                        .help("Install or update the Tart Library skill")
                }
            }
            Text("Install the skill to run local checks from an existing chat. Start a new task above to restrict tools.")
                .font(.callout).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).textSelection(.enabled) }
        }.padding(15).modifier(LibraryGlassSurface())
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
