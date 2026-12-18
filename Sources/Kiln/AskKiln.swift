import AppKit
import SwiftUI

/// Captured when the action opens. The provider only receives the reviewed prompt.
struct KilnQuestion: Identifiable {
    enum Kind: String {
        case failure, pipeline, finding, pod, live
        var title: String {
            switch self {
            case .failure: return "Explain failure"
            case .pipeline: return "Optimize pipeline"
            case .finding: return "Explain finding"
            case .pod: return "Diagnose container"
            case .live: return "Ask Kiln"
            }
        }
        var suggestion: String {
            switch self {
            case .failure: return "What changed since the last passing run?"
            case .pipeline: return "Which checks could run faster in a container?"
            case .finding: return "How can I verify whether this affects my app?"
            case .pod: return "What should I check first?"
            case .live: return "What’s using the most memory?"
            }
        }
    }
    let id = UUID()
    let kind: Kind
    let subject, facts: String
    var runID: String?
    var logArgs: [String]?

    static func failure(_ id: String, _ title: String) -> Self {
        Self(kind: .failure, subject: title, facts: "", runID: id)
    }

    static func pipeline(_ project: CIProject) -> Self {
        let config = project.settings
        let cache = config["cache"] as? Bool ?? true
        var lines = ["Package cache enabled: \(cache)", "Trivy policy: \(project.scan)"]
        let services = config["services"] as? [String: [String: Any]] ?? [:]
        for name in services.keys.sorted() {
            let image = services[name]?["image"] as? String ?? "unknown"
            lines.append("Service container \(name) · \(image)")
        }
        for (index, step) in project.steps.enumerated() {
            let label = step["name"] as? String ?? "Check"
            let platform = step["platform"] as? String ?? "arm64"
            let image = step["image"] as? String ?? ""
            let when = step["when"] as? String ?? "quick"
            let usesServices = !services.isEmpty && !["stack", "kubernetes"].contains(platform) && (step["services"] as? Bool ?? true)
            lines.append("\(index + 1). \(label) · \(when) · \(platform) \(image) · services enabled: \(usesServices)")
        }
        return Self(kind: .pipeline, subject: project.name, facts: lines.joined(separator: "\n"))
    }

    static func finding(_ row: SecurityReport.Finding) -> Self {
        let lines = ["Trivy rule: \(row.rule)", "Severity: \(row.severity)",
                     "Package: \(row.package)", "Installed: \(row.installed)", "Fixed in: \(row.fixed)"]
        return Self(kind: .finding, subject: row.rule, facts: lines.joined(separator: "\n"))
    }

    static func pod(_ row: PodContainer, events: [PodInventory.Event], logArgs: [String]?) -> Self {
        let subject = "\(row.namespace) / \(row.pod) / \(row.name)"
        var lines = [subject, "Image: \(row.image)", "Status: \(row.status) · ready: \(row.ready) · restarts: \(row.restarts)",
                     "Last exit: \(row.reason ?? "unknown") \(row.exitCode.map(String.init) ?? "")",
                     "CPU: \(row.dimensions(true)) · memory: \(row.dimensions(false))", String(row.message.prefix(500))]
        lines += events.prefix(8).map { "\($0.at) · \($0.reason) · \($0.message.prefix(300))" }
        return Self(kind: .pod, subject: subject, facts: lines.joined(separator: "\n"), logArgs: logArgs)
    }

    func preview(question: String, logs: Bool) async throws -> String {
        var evidence = String(facts.prefix(12000))
        if logs, let logArgs {
            struct Logs: Decodable { let output: String }
            let data = try await CITool.invoke(logArgs, cli: true)
            let text = try JSONDecoder().decode(Logs.self, from: data).output
            let instance = logArgs.contains("--previous") ? "Previous" : "Current"
            evidence += "\n\(instance) instance log tail:\n" + text.suffix(3200)
        }
        var payload: [String: Any] = ["kind": kind.rawValue, "facts": evidence, "question": question, "logs": logs]
        if let runID { payload["runID"] = runID }
        return try await Self.request("preview", payload, field: "prompt")
    }

    static func request(_ action: String, _ payload: [String: Any], field: String) async throws -> String {
        let input = try JSONSerialization.data(withJSONObject: payload)
        let data = try await CITool.invoke(["assist", action], input: String(decoding: input, as: UTF8.self))
        let result = try JSONDecoder().decode([String: String].self, from: data)
        guard let value = result[field], !value.isEmpty else { throw ContainerIssue("Incomplete response.") }
        return value
    }
}

struct AskKilnButton: View {
    let kind: KilnQuestion.Kind
    let snapshot: () -> KilnQuestion
    @State private var selection: KilnQuestion?

    var body: some View {
        Button { selection = snapshot() } label: {
            Label(kind.title + "…", systemImage: "sparkles")
        }
        .help("Review a local snapshot before asking Codex or Claude Code")
        .sheet(item: $selection) { AskKilnSheet(context: $0) }
    }
}

struct AskKilnSheet: View {
    let context: KilnQuestion
    @Environment(\.dismiss) private var dismiss
    private let defaults: UserDefaults
    @AppStorage private var allowSending: Bool
    @State private var options: AIRequestOptions
    @State private var question = ""
    @State private var prompt = ""
    @State private var answer = ""
    @State private var error = ""
    @State private var busy = false

    init(context: KilnQuestion, defaults: UserDefaults = .standard) {
        self.context = context
        self.defaults = defaults
        _allowSending = AppStorage(wrappedValue: true, AISettingsKeys.send, store: defaults)
        _options = State(initialValue: AIRequestOptions(kind: context.kind, defaults: defaults))
    }

    private var provider: String { options.provider.title }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(context.kind.title, systemImage: "sparkles").font(.title2.bold())
                Spacer()
                AIProviderPicker(selection: $options.provider)
                    .frame(width: 260).disabled(busy || !answer.isEmpty)
            }
            Text(context.subject).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            Divider()
            if prompt.isEmpty {
                Text("Question (optional)").font(.headline)
                TextField(context.kind.suggestion, text: $question, axis: .vertical)
                    .lineLimit(2...4).textFieldStyle(.roundedBorder).disabled(busy)
                if context.runID != nil || context.logArgs != nil {
                    let previous = context.logArgs?.contains("--previous") == true
                    Toggle(previous ? "Include previous instance log tail" : "Include log tail", isOn: $options.includeLogs)
                        .disabled(busy)
                }
                Text("Review the snapshot locally first. Kiln filters common credentials, but logs and names may still contain private data.")
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                if question.count > 1000 { Text("Shorten your question to 1,000 characters.").foregroundStyle(.orange) }
                Spacer()
            } else {
                Text(answer.isEmpty ? "Exact request to \(provider)" : "\(provider) · Suggested next steps").font(.headline)
                ScrollView {
                    Text(verbatim: answer.isEmpty ? prompt : answer)
                        .font(answer.isEmpty ? .callout.monospaced() : .body)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(12).modifier(LibraryGlassSurface())
                Text(answer.isEmpty && !allowSending
                     ? "Local preview only. Enable sending in Kiln → Settings → AI."
                     : answer.isEmpty
                     ? "Check for sensitive details. Sending uses your signed-in \(provider) subscription and counts toward its limits."
                     : "Review suggestions before acting. Kiln hasn’t applied changes.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !error.isEmpty {
                Text(error).foregroundStyle(.orange).lineLimit(4).textSelection(.enabled)
            }
            HStack {
                Button(answer.isEmpty ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if !prompt.isEmpty {
                    Button(answer.isEmpty ? "Back" : "New question") {
                        if !answer.isEmpty { question = "" }
                        prompt = ""; answer = ""; error = ""
                    }
                }
                Spacer()
                if busy {
                    ProgressView().controlSize(.small)
                    Text(prompt.isEmpty ? "Preparing locally…" : "Waiting for \(provider)…")
                } else if !answer.isEmpty {
                    Button("Copy answer") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(answer, forType: .string)
                    }
                } else if prompt.isEmpty {
                    Button("Review request…") { perform(send: false) }
                        .buttonStyle(CIActionStyle()).disabled(question.count > 1000)
                } else {
                    Button("Send to \(provider)") { perform(send: true) }
                        .buttonStyle(CIActionStyle()).disabled(!allowSending)
                }
            }.disabled(busy)
        }
        .padding(22).frame(width: 610, height: 485)
        .background(LibraryBackdrop()).interactiveDismissDisabled(busy)
    }

    private func perform(send: Bool) {
        guard !busy else { return }
        busy = true
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                if send {
                    guard allowSending else { return }
                    let payload = try options.approvedPayload(prompt: prompt, defaults: defaults)
                    answer = try await KilnQuestion.request("send", payload, field: "answer")
                } else {
                    prompt = try await context.preview(question: question, logs: options.includeLogs)
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
