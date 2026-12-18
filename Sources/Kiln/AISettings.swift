import AppKit
import SwiftUI

enum AIProvider: String, CaseIterable {
    case codex, claude

    var title: String { self == .codex ? "Codex" : "Claude Code" }
    var loginCommand: String { self == .codex ? "codex login" : "claude auth login" }
}

enum AISettingsKeys {
    static let provider = "askKiln.client"
    static let send = "askKiln.allowSending"
    static let ciLogs = "askKiln.ciLogs"
    static let podLogs = "askKiln.podLogs"

    static func migrate(in defaults: UserDefaults) {
        guard defaults.string(forKey: provider).flatMap(AIProvider.init(rawValue:)) == nil else { return }
        let existing = defaults.string(forKey: "workspaceChatClient").flatMap(AIProvider.init(rawValue:))
        defaults.set((existing ?? .codex).rawValue, forKey: provider)
    }
}

/// Snapshot per-question defaults when opening the sheet. Never redirect an open request.
struct AIRequestOptions {
    var provider: AIProvider
    var includeLogs: Bool

    init(kind: KilnQuestion.Kind, defaults: UserDefaults) {
        provider = defaults.string(forKey: AISettingsKeys.provider).flatMap(AIProvider.init(rawValue:)) ?? .codex
        switch kind {
        case .failure: includeLogs = defaults.bool(forKey: AISettingsKeys.ciLogs)
        case .pod: includeLogs = defaults.bool(forKey: AISettingsKeys.podLogs)
        default: includeLogs = false
        }
    }

    func approvedPayload(prompt: String, defaults: UserDefaults) throws -> [String: Any] {
        // Recheck at dispatch, including when Settings changed after review.
        if defaults.object(forKey: AISettingsKeys.send) != nil && !defaults.bool(forKey: AISettingsKeys.send) {
            throw ContainerIssue("Sending is disabled in AI Settings.")
        }
        return ["client": provider.rawValue, "prompt": prompt, "approved": true]
    }
}

struct AISettingsLink: View {
    var body: some View {
        if #available(macOS 14, *) {
            SettingsLink { Label("AI Settings", systemImage: "gearshape") }
        } else {
            Button {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { Label("AI Settings", systemImage: "gearshape") }
        }
    }
}

struct AIProviderPicker: View {
    @Binding var selection: AIProvider

    var body: some View {
        Picker("Provider", selection: $selection) {
            ForEach(AIProvider.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented)
    }
}

struct AIClientStatus: View {
    struct Connection: Decodable {
        let server: String
        let skills: Bool

        var ready: Bool { server == "connected" && skills }
        var canConnect: Bool { !ready && !["conflict", "unknown", "unavailable"].contains(server) }
        var summary: String {
            switch server {
            case "connected": return skills ? "Chat connected" : "Skills need updating"
            case "missing": return "Chat not connected"
            case "conflict": return "Custom MCP configuration"
            case "unknown", "unavailable": return "Chat status unavailable"
            default: return "Chat setup needs updating"
            }
        }
    }

    let provider: AIProvider
    let preview: Bool
    @State private var login = ""
    @State private var connection: Connection?
    @State private var message = ""
    @State private var busy = false
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(provider.title).fontWeight(.semibold).frame(width: 94, alignment: .leading)
                switch login {
                case "ready":
                    Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(LibraryTheme.mint)
                case "missing": Text("CLI not installed")
                case "timeout": Text("CLI timed out").foregroundStyle(.orange)
                case "login": Text("Subscription sign-in required")
                case "": Text("Checking…")
                default: Text("Sign-in status unavailable")
                }
                if let connection {
                    Text(connection.summary).foregroundStyle(.secondary)
                }
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    if connection?.canConnect == true {
                        Button(connection?.server == "missing" ? "Connect…" : "Update…") { confirm = true }
                    }
                    Button("Recheck") { Task { await refresh() } }
                }
            }.controlSize(.small)
            if login == "login" {
                Text("Sign in from Terminal with \(provider.loginCommand).").textSelection(.enabled)
            } else if login == "timeout" {
                Text("Check that \(provider.rawValue) --version responds in Terminal, then recheck.").textSelection(.enabled)
            }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
        }.font(.callout)
        .task { await refresh() }
        .alert("Connect \(provider.title) to Kiln?", isPresented: $confirm) {
            Button("Connect") { Task { await refresh(install: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Install seven personal skills and register the tart-workspaces MCP server for this user. Open a new chat to load the commands. No task starts during setup.")
        }
    }

    @MainActor private func refresh(install: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = ""
        connection = nil
        if preview {
            login = "ready"
            connection = Connection(server: "connected", skills: true)
            return
        }
        do {
            login = ""
            let data = try await CITool.invoke(["clients", provider.rawValue])
            login = try JSONDecoder().decode([String: String].self, from: data)[provider.rawValue] ?? "unavailable"
            guard login != "missing", login != "timeout", login != "unavailable", !Task.isCancelled else { return }
            let state = try await CITool.invoke([install ? "connect" : "connection", provider.rawValue])
            connection = try JSONDecoder().decode(Connection.self, from: state)
            if install { message = "Open a new chat to load the commands." }
        } catch {
            if login.isEmpty { login = "unavailable" }
            message = error.localizedDescription
        }
    }
}

extension Notification.Name {
    static let kilnReviewPolicyChanged = Notification.Name("kilnReviewPolicyChanged")
}

struct AISettingsView: View {
    var preview = false
    @AppStorage(AISettingsKeys.provider) private var provider = AIProvider.codex
    @AppStorage(AISettingsKeys.send) private var allowSending = true
    @AppStorage(AISettingsKeys.ciLogs) private var ciLogs = false
    @AppStorage(AISettingsKeys.podLogs) private var podLogs = false
    @State private var reviewer: String?
    @State private var saving = false
    @State private var issue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("AI", systemImage: "sparkles").font(.title.bold()).padding(.horizontal, 22).padding(.top, 18)
            Form {
                Section("Subscriptions") {
                    ForEach(AIProvider.allCases, id: \.self) {
                        AIClientStatus(provider: $0, preview: preview)
                    }
                    Text("Ask Kiln uses your CLI sign-in. Connecting chat adds Kiln commands and tools.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Defaults") {
                    LabeledContent("Ask Kiln and chat commands") {
                        AIProviderPicker(selection: $provider).labelsHidden().frame(width: 224)
                    }
                    if let reviewer {
                        Picker("Kiln Verify reviewer", selection: Binding(get: { reviewer }, set: { choice in
                            Task { await updateReviewer(choice) }
                        })) {
                            ForEach(ReviewPolicy.reviewers, id: \.0) { Text($0.1).tag($0.0) }
                        }.disabled(saving)
                    }
                    if !issue.isEmpty {
                        HStack {
                            Text(issue).foregroundStyle(.orange)
                            Button("Retry") { Task { await updateReviewer() } }
                        }
                    }
                    Text("You can switch providers for one question. Project review settings take precedence over the global reviewer.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section("Ask Kiln privacy") {
                    Toggle("Allow sending reviewed requests", isOn: $allowSending)
                    Toggle("Include CI log tails by default", isOn: $ciLogs)
                    Toggle("Include Kubernetes log tails by default", isOn: $podLogs)
                    Text(allowSending
                         ? "Review the exact text before every send. Requests count toward your subscription limits."
                         : "Only local previews are available in Ask Kiln. Kiln Verify and agent workspaces keep their own settings.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
        }
        .frame(width: 610, height: 600)
        .task { await updateReviewer() }
        .onReceive(NotificationCenter.default.publisher(for: .kilnReviewPolicyChanged)) { _ in
            if !saving { Task { await updateReviewer() } }
        }
    }

    @MainActor private func updateReviewer(_ choice: String? = nil) async {
        guard !saving else { return }
        if preview { reviewer = choice ?? "auto"; return }
        saving = true
        defer { saving = false }
        issue = ""
        do {
            let input = try choice.map { String(decoding: try JSONEncoder().encode(["reviewer": $0]), as: UTF8.self) }
            let data = try await CITool.invoke([choice == nil ? "verify-policy" : "verify-settings", "global"], input: input)
            reviewer = try JSONDecoder().decode(ReviewPreferences.self, from: data).defaults.reviewer
            if choice != nil { NotificationCenter.default.post(name: .kilnReviewPolicyChanged, object: nil) }
        } catch { issue = "Couldn’t load or save the reviewer. \(error.localizedDescription)" }
    }
}
