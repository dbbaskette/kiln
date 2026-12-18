import SwiftUI

struct Verification: Codable {
    struct Metric: Codable {
        let name: String
        let seconds: Double
    }
    struct Visual: Codable {
        let name, path, change: String
        let baseline: String?
    }
    let base: String
    let reviewer: String?
    let author, verdict, summary: String
    let findings, checks, files, omitted, dependencies: [String]
    let attempt: Int
    let proposal, reviewOnly, isolated: Bool
    let metrics: [Metric]
    let visual: [Visual]
}

struct ReviewPolicy: Codable, Equatable {
    var reviewer = "auto", depth = "standard", trigger = "manual"
    static let areas = [
        "correctness", "security", "performance", "quality", "requirements", "ui", "architecture", "dependencies",
    ]
    var focus = Array(Self.areas.prefix(5))
    var fixes = false, cycles = 1, budget = 0
    var visual = false, browser = "", url = "", native = "", benchmark = "", screenshots = false
    static let reviewers = [
        ("auto", "Automatic"), ("codex", "Codex"), ("claude", "Claude Code"),
        ("same", "Same agent · Fresh session"), ("none", "Checks only"),
    ]
    var summary: String { Self.reviewers.first { $0.0 == reviewer }?.1 ?? reviewer }
}

struct ReviewPreferences: Codable {
    var defaults = ReviewPolicy()
    var settings = ReviewPolicy()
    var override = false
}

extension CIDesk {
    var studioProject: CIProject? {
        snapshot.projects.first { $0.id == studioID }
    }
    func visit(_ page: String, project: String?, run: String? = nil) {
        studioID = project
        select(page)
        if page == "Artifacts" { artifactRunID = run }
        else { reportID = run }
    }
    func studio(_ action: String, _ fields: [String: Any], done: @escaping (String) -> Void = { _ in }) {
        guard !preview, let data = try? JSONSerialization.data(withJSONObject: fields) else { return }
        error = nil
        Task {
            do {
                let value = try await CITool.invoke(["studio", action], input: String(decoding: data, as: UTF8.self))
                let object = try JSONSerialization.jsonObject(with: value) as? [String: Any]
                done(object?["message"] as? String ?? "")
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct StudioProjectPicker: View {
    @ObservedObject var desk: CIDesk
    var body: some View {
        if desk.snapshot.projects.isEmpty {
            Button("Add a project…") { desk.add() }
        } else {
            Picker(
                "Project",
                selection: Binding(
                    get: { desk.studioProject?.id ?? "" },
                    set: {
                        desk.studioID = $0
                        desk.artifactRunID = nil
                        desk.reportID = nil
                        desk.error = nil
                    })
            ) {
                if desk.studioProject == nil { Text("Choose project…").tag("") }
                ForEach(desk.snapshot.projects) { p in Text(desk.projectTitle(p)).tag(p.id).help(p.path) }
            }.labelsHidden().frame(maxWidth: 205)
        }
    }
}

struct StudioVerify: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @State private var policy = ReviewPreferences()
    @State private var edit = false
    @State private var loaded = ""
    @State private var author = "human"
    @State private var base = "HEAD"
    @State private var requirements = ""
    @State private var submitting = false
    @State private var noAgent = false
    @State private var reportTab = "Review"
    @State private var login = [String: String]()
    @State private var notice = ""
    @State private var confirm = false
    private var project: CIProject? { desk.studioProject }
    private var runs: [CIRun] { desk.snapshot.runs.filter { $0.project == project?.id && $0.mode == "verify" } }
    private var current: CIRun? { desk.reportID == nil ? runs.first : runs.first { $0.id == desk.reportID } }
    private var busy: Bool { submitting || runs.contains(where: \.active) }
    private var checksOnly: Bool { noAgent || policy.settings.reviewer == "none" }
    private var ready: Bool { desk.preview || (loaded == project?.id && !busy) }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Text("Kiln Verify").font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                StudioProjectPicker(desk: desk)
                Button {
                    edit = true
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .disabled(!ready)
            }
            if let project {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        launcher
                        if let error = desk.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                        if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
                        if let run = current {
                            report(run)
                        } else if desk.reportID != nil {
                            Button("Requested verification unavailable · Show latest") { desk.reportID = nil }
                        } else {
                            VStack(alignment: .leading, spacing: 9) {
                                Text("Start in your editor or here").font(.headline)
                                Text(
                                    "Compare your working files with HEAD or choose a local base commit. Verification runs Full CI and Trivy in disposable guests. Review only sends the filtered diff for a fresh opinion."
                                )
                                Text("$kiln-review --reviewer same\n/kiln-verify --no-agent").font(.body.monospaced())
                                    .textSelection(.enabled)
                            }.padding(18).frame(maxWidth: .infinity, alignment: .leading).modifier(
                                LibraryGlassSurface())
                        }
                    }.padding(2)
                }
                .task(id: project.id) {
                    if desk.preview {
                        loaded = project.id
                        return
                    }
                    desk.error = nil
                    loaded = ""
                    requirements = ""
                    base = "HEAD"
                    do {
                        let data = try await CITool.invoke(["verify-policy", project.id])
                        guard !Task.isCancelled else { return }
                        policy = try JSONDecoder().decode(ReviewPreferences.self, from: data)
                        loaded = project.id
                        let clients = try await CITool.invoke(["clients"])
                        if !Task.isCancelled { login = try JSONDecoder().decode([String: String].self, from: clients) }
                    } catch { desk.error = error.localizedDescription }
                }
                .onReceive(NotificationCenter.default.publisher(for: .kilnReviewPolicyChanged)) { _ in
                    guard !desk.preview else { return }
                    Task {
                        do {
                            let data = try await CITool.invoke(["verify-policy", project.id])
                            guard desk.studioID == project.id else { return }
                            policy = try JSONDecoder().decode(ReviewPreferences.self, from: data)
                        } catch { desk.error = error.localizedDescription }
                    }
                }
                .sheet(isPresented: $edit) {
                    ReviewSettings(project: project, preferences: policy, clients: login) { updated in
                        policy = updated
                        NotificationCenter.default.post(name: .kilnReviewPolicyChanged, object: nil)
                    }
                }
            } else {
                Text("Add a trusted Git project to review changes and collect verification reports.").foregroundStyle(
                    .secondary)
            }
        }
        .alert("Replace the visual baseline?", isPresented: $confirm) {
            Button("Use these images") {
                if let run = current {
                    desk.studio("accept-baseline", ["project": run.project, "run": run.id]) { notice = $0 }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Future scans of this project will compare against these screenshots.")
        }
    }

    private var launcher: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(checksOnly ? "Checks only" : policy.settings.summary, systemImage: "checkmark.seal.fill")
                    .font(.system(.title3, design: .rounded).bold())
                Text(policy.settings.depth.capitalized).foregroundStyle(.secondary)
                Spacer()
                Text(policy.override ? "Project settings" : "Global settings").font(.callout)
            }
            HStack {
                Picker("Author", selection: $author) {
                    Text("Human").tag("human")
                    Text("Codex").tag("codex")
                    Text("Claude Code").tag("claude")
                }.frame(maxWidth: 215)
                Text("Base")
                TextField("HEAD", text: $base).frame(maxWidth: 165)
                Spacer()
                Toggle("No agent", isOn: $noAgent).toggleStyle(.switch).controlSize(.small)
                    .disabled(policy.settings.reviewer == "none")
            }
            TextField("What should this change accomplish?", text: $requirements, axis: .vertical)
                .lineLimit(1...5).textFieldStyle(.roundedBorder)
            HStack {
                Text(
                    checksOnly
                        ? "No subscription use"
                        : "Shares the filtered diff with a signed-in reviewer. Uses subscription allowance."
                )
                .font(.callout).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Review only") { start(true) }.disabled(!ready || checksOnly)
                Button {
                    start(false)
                } label: {
                    Label("Verify", systemImage: "play.fill")
                }
                .buttonStyle(CIActionStyle()).disabled(!ready)
            }
        }.padding(18).foregroundStyle(.white).environment(\.colorScheme, .dark)
            .background {
                ZStack(alignment: .trailing) {
                    Color(red: 0.10, green: 0.09, blue: 0.22)
                    GuestLandscape(artwork: .orbit).frame(width: 420)
                        .mask(
                            LinearGradient(
                                colors: [.clear, .white.opacity(0.45)], startPoint: .leading, endPoint: .trailing))
                }.clipShape(RoundedRectangle(cornerRadius: 18))
            }
    }

    private func start(_ review: Bool) {
        guard let project, ready, !desk.preview else { return }
        var request: [String: Any] = [
            "author": author, "reviewOnly": review, "base": base, "requirements": requirements,
        ]
        if noAgent { request["options"] = ["reviewer": "none"] }
        guard let data = try? JSONSerialization.data(withJSONObject: request) else { return }
        submitting = true
        desk.error = nil
        notice = ""
        desk.reportID = nil
        Task {
            defer { submitting = false }
            do {
                let output = try await CITool.invoke(
                    ["verify", project.id], input: String(decoding: data, as: UTF8.self))
                let run = try JSONDecoder().decode(CIRun.self, from: output)
                if desk.studioProject?.id == project.id { desk.reportID = run.id }
                await desk.refresh()
            } catch { desk.error = error.localizedDescription }
        }
    }

    private func report(_ run: CIRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Report", selection: Binding(get: { run.id }, set: { desk.reportID = $0 })) {
                    ForEach(runs) { r in
                        Text(Date(timeIntervalSince1970: r.started).formatted() + " · " + String(r.id.prefix(6))).tag(
                            r.id)
                    }
                }.labelsHidden().frame(maxWidth: 255)
                Spacer()
                if run.active { Button("Cancel") { desk.command(["cancel", run.id]) } }
                Button("Log") {
                    desk.select(nil)
                    desk.selectedRun = run.id
                }
                if run.cleaned == true {
                    Button("Export") {
                        desk.studio("evidence", ["project": run.project, "run": run.id]) { path in
                            if !path.isEmpty {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                            }
                        }
                    }
                }
                Button("Results") { NSWorkspace.shared.open(URL(fileURLWithPath: run.directory)) }
            }
            HStack {
                Image(
                    systemName: run.active
                        ? "clock" : run.status == "Passed" ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(run.status == "Passed" ? LibraryTheme.mint : .orange).font(.title2)
                Text(run.status).font(.title3.weight(.semibold))
                Text(run.duration).foregroundStyle(.secondary)
                Spacer()
                if let fingerprint = run.fingerprint {
                    Text(String(fingerprint.prefix(10))).font(.caption.monospaced())
                }
                if run.cleaned == true {
                    Label("Cleaned", systemImage: "checkmark.circle").foregroundStyle(LibraryTheme.mint)
                }
            }
            if let v = run.verification {
                HStack {
                    Picker("", selection: $reportTab) {
                        ForEach(["Review", "Checks", "Files", "Visual"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 370)
                    Spacer()
                    if run.hasScan {
                        Button("Security") { desk.security(project: run.project, run: run.id) }
                    }
                }
                switch reportTab {
                case "Checks":
                    lines(v.checks)
                    ForEach(Array(v.metrics.enumerated()), id: \.offset) { _, m in
                        HStack {
                            Text(m.name).lineLimit(1)
                            Spacer()
                            ProgressView(value: m.seconds, total: max(1, v.metrics.map(\.seconds).max() ?? 1)).frame(
                                width: 125)
                            Text(String(format: "%.2fs", m.seconds)).monospacedDigit()
                        }
                    }
                case "Files":
                    Text(
                        "\(v.files.count) changed files · \(v.dependencies.count) dependency files · \(v.omitted.count) omissions"
                    ).font(.headline)
                    lines(v.files.map { v.omitted.contains($0) ? "Omitted · " + $0 : $0 })
                case "Visual":
                    if v.visual.isEmpty {
                        Text("Enable browser or native screenshots in project settings.").foregroundStyle(.secondary)
                    }
                    ForEach(v.visual, id: \.path) { item in
                        Text(item.name + " · " + item.change.capitalized).font(.headline)
                        HStack {
                            if let old = item.baseline { screenshot(old, "Baseline") }
                            screenshot(item.path, "Candidate")
                        }
                    }
                    if !v.visual.isEmpty && run.cleaned == true { Button("Accept visual baseline…") { confirm = true } }
                default:
                    Text(
                        (v.reviewer?.capitalized ?? "No reviewer") + " · " + v.verdict.capitalized
                            + " · Round \(v.attempt)"
                    ).font(.headline)
                    if !v.summary.isEmpty { Text(v.summary).textSelection(.enabled) }
                    if v.reviewer == nil { lines(v.checks) }
                    lines(v.findings)
                    if !v.omitted.isEmpty {
                        Text("\(v.omitted.count) files omitted or truncated. See Files.").foregroundStyle(.orange)
                    }
                    if v.proposal {
                        Button("Inspect proposed corrections") {
                            NSWorkspace.shared.activateFileViewerSelecting([
                                URL(fileURLWithPath: run.directory).appendingPathComponent("proposal.patch")
                            ])
                        }
                    }
                }
            } else {
                Text(run.detail ?? "Preparing verification…").foregroundStyle(.secondary)
            }
        }.padding(16).modifier(LibraryGlassSurface())
    }

    private func lines(_ values: [String]) -> some View {
        ForEach(Array(values.enumerated()), id: \.offset) { _, line in
            if query.isEmpty || line.localizedCaseInsensitiveContains(query) {
                Divider()
                Text(line).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func screenshot(_ path: String, _ caption: String) -> some View {
        if let image = NSImage(contentsOfFile: path) {
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
            } label: {
                VStack {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 190)
                    Text(caption)
                }
            }.buttonStyle(.plain)
        }
    }
}

private struct ReviewSettings: View {
    let project: CIProject
    let preferences: ReviewPreferences
    let clients: [String: String]
    let onSave: (ReviewPreferences) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var scope = "global"
    @State private var options = ReviewPolicy()
    @State private var error = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Verification settings").font(.title2.bold())
            Picker("Scope", selection: $scope) {
                Text("Global defaults").tag("global")
                Text(project.name).tag("project")
                if preferences.override { Text("Use global defaults").tag("inherit") }
            }.pickerStyle(.segmented).labelsHidden()
            Form {
                Section("Independent review") {
                    Picker("Reviewer", selection: $options.reviewer) {
                        ForEach(ReviewPolicy.reviewers, id: \.0) { pair in Text(pair.1).tag(pair.0) }
                    }
                    Text("Codex · \(clients["codex"] ?? "unknown")     Claude Code · \(clients["claude"] ?? "unknown")")
                        .font(.callout).foregroundStyle(.secondary)
                    Picker("Depth", selection: $options.depth) {
                        ForEach(["quick", "standard", "comprehensive"], id: \.self) { Text($0.capitalized) }
                    }.pickerStyle(.segmented)
                    Picker("Trigger", selection: $options.trigger) {
                        Text("Manual").tag("manual")
                        Text("After managed task").tag("after-task")
                        Text("Before merge · Kiln skills").tag("before-merge")
                    }
                    Text(
                        "Automatic prefers a different signed-in provider, then a fresh session with the same provider. Automated reviews consume subscription allowance."
                    )
                    .font(.callout).foregroundStyle(.secondary)
                    LazyVGrid(columns: [
                        GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading),
                    ]) {
                        ForEach(ReviewPolicy.areas, id: \.self) { area in
                            Toggle(
                                area == "ui" ? "UI and accessibility" : area.capitalized,
                                isOn: Binding(
                                    get: { options.focus.contains(area) },
                                    set: { value in
                                        if value {
                                            options.focus.append(area)
                                        } else {
                                            options.focus.removeAll { $0 == area }
                                        }
                                    }))
                        }
                    }
                    Toggle("Propose automatic fixes in a disposable copy", isOn: $options.fixes)
                    if options.fixes {
                        Stepper("Maximum rounds · \(options.cycles)", value: $options.cycles, in: 1...3)
                    }
                }
                Section("Performance") {
                    TextField("Time budget in seconds · 0 disables", value: $options.budget, format: .number)
                    if scope == "project" { TextField("Guest benchmark command", text: $options.benchmark) }
                }
                if scope == "project" {
                    Section("Visual verification") {
                        Toggle("Capture screenshots", isOn: $options.visual)
                        if options.visual {
                            TextField("Browser guest start command", text: $options.browser)
                            TextField("Guest URL", text: $options.url, prompt: Text("http://127.0.0.1:3000"))
                            TextField("macOS guest capture command", text: $options.native)
                            Text(
                                "Browser checks run in a Playwright guest. Write native PNGs to $CI_RESULTS. Configure either or both."
                            ).font(.callout)
                            Toggle("Share up to six screenshots with the reviewer", isOn: $options.screenshots)
                        }
                    }
                }
            }.formStyle(.grouped).disabled(scope == "inherit" || busy)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(busy || options.focus.isEmpty)
            }
        }.padding(20).frame(width: 570, height: 590)
            .onAppear {
                scope = preferences.override ? "project" : "global"
                options = preferences.settings
            }
            .onChange(of: scope) { options = $0 == "project" ? preferences.settings : preferences.defaults }
    }

    private func save() {
        struct Request: Encodable {
            let scope: String
            let settings: ReviewPolicy
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let data = try JSONEncoder().encode(Request(scope: scope, settings: options))
                let result = try await CITool.invoke(
                    ["verify-settings", project.id], input: String(decoding: data, as: UTF8.self))
                onSave(try JSONDecoder().decode(ReviewPreferences.self, from: result))
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
