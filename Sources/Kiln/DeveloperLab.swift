import SwiftUI

private struct MockRule: Codable, Equatable {
    var method = "GET", path = "/health", status = 200, delay = 0, body = "{\"ok\": true}"
}
private struct LabSettings: Codable, Equatable {
    var alias = "", port = 0, mocks = [MockRule](), telemetry = false
}
private struct LabEvent: Decodable {
    let source, method: String
    let status: Int
    let ms, at: Double
    let trace, span, parent: String
}
private struct LabMetrics: Decodable {
    var events = [LabEvent]()
    var live = false, used = 0, errors = 0, median = 0.0
    var route, endpoint, run, logs, mock: String?
}
private struct Investigation: Decodable {
    var summary = ""
    var changes = [String](), attempts = [String]()
    var step, run, commit, base, investigation: String?
    var exit: Int?
    var replay: Bool?
}
private struct LabReport: Decodable {
    var config = LabSettings(), observe = LabMetrics(), detective = Investigation()
}
private struct LabUpdate: Encodable {
    let project: String
    let config: LabSettings
}
private struct LabMessage: Decodable { let message: String }
struct DeveloperLab: View {
    @ObservedObject var desk: CIDesk
    var body: some View {
        if let project = desk.studioProject {
            LabPage(desk: desk, project: project).id(project.id)
        } else {
            VStack(spacing: 14) {
                Text(desk.labTab).font(.largeTitle.bold())
                Text(GuideTopic.bundled.first { $0.id == desk.labTab }?.purpose ?? "Add a project to open the developer lab.")
                    .multilineTextAlignment(.center).frame(maxWidth: 440)
                Button("Add project…") { desk.add() }.buttonStyle(CIActionStyle())
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
struct LabPage: View {
    @ObservedObject var desk: CIDesk
    let project: CIProject
    var pinnedRun: CIRun? = nil
    private var page: String { pinnedRun != nil ? "Detective" : desk.labTab }
    @State private var report = LabReport()
    @State private var draft = LabSettings()
    @State private var ready = false
    @State private var saving = false
    @State private var notice = ""
    @State private var issue = ""
    @State private var trace = ""
    private var run: String { pinnedRun?.id ?? desk.labFailure }
    @State private var replay = false
    @State private var bisect = false
    @State private var running = false
    @State private var revision = 0
    @Environment(\.controlActiveState) private var active
    private var changed: Bool { draft != report.config }
    private var metric: LabMetrics { report.observe }
    private var diagnosis: Investigation { report.detective }
    private var candidates: [CIRun] {
        desk.snapshot.runs.filter {
            $0.project == project.id && $0.diagnosable
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(pinnedRun == nil ? page : "Investigate failure").font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                if pinnedRun == nil {
                    Picker(
                        "Project",
                        selection: Binding(
                            get: { project.id },
                            set: {
                                desk.labFailure = ""
                                desk.studioID = $0
                            })
                    ) {
                        ForEach(desk.snapshot.projects) { p in Text(desk.projectTitle(p)).tag(p.id) }
                    }.frame(maxWidth: 226).disabled(changed)
                }
                Button {
                    revision += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Refresh")
                if pinnedRun == nil {
                    Button(metric.live ? "Manage environment" : "Environments…") {
                        desk.visit("Environments", project: project.id)
                    }.disabled(changed)
                }
            }
            Label(StudioTool.find(page)?.hint ?? page, systemImage: StudioTool.find(page)?.icon ?? "wrench")
                .foregroundStyle(.secondary)
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
            if ready {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch page {
                        case "Detective": detective
                        case "Mock": mocks
                        case "Gateway": gateway
                        default: observe
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 3)
                }
                if changed {
                    HStack {
                        Text("Unsaved project settings").foregroundStyle(.secondary)
                        Spacer()
                        Button("Discard") { draft = report.config }
                        Button("Save changes") { save() }.buttonStyle(CIActionStyle()).disabled(saving)
                    }
                }
            } else if !issue.isEmpty {
                Button("Retry loading") { issue = ""; revision += 1 }
                Spacer()
            } else {
                ProgressView("Loading project…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: changed) { desk.unsaved = $0 ? "Developer lab" : nil }
        .onDisappear { desk.unsaved = nil }
        .task(id: "\(revision)" + run + page) {
            var following = false
            repeat {
                if following, let id = metric.run {
                    do {
                        let next = try await HubCommand.request(
                            "observe", ["project": project.id, "run": id], as: LabMetrics.self)
                        try Task.checkCancellation()
                        report.observe = next
                    } catch {
                        if !Task.isCancelled { issue = error.localizedDescription }
                        return
                    }
                } else {
                    await refresh()
                }
                following = true
                guard !desk.preview, page == "Observe", metric.live else { return }
                do { try await Task.sleep(nanoseconds: active == .inactive ? 15_000_000_000 : 4_000_000_000) } catch {
                    return
                }
            } while !Task.isCancelled
        }
        .alert("Find the first failing commit?", isPresented: $bisect) {
            Button("Start bisection") { investigate(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Run up to nine disposable Linux tests on trusted commits. Uses the saved commands without services, secrets or a shared package cache. The checkout stays untouched."
            )
        }
        .alert("Rerun the saved checks?", isPresented: $replay) {
            Button("Reproduce") {
                investigate(false)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The saved pipeline can run code and use granted credentials. Review the results in All runs.")
        }
    }
    private func investigate(_ search: Bool) {
        guard !running, let id = diagnosis.run else { return }
        running = true
        notice = search ? "Testing the commit range in disposable guests…" : "Replaying the saved source…"
        issue = ""
        Task {
            defer {
                running = false
                revision += 1
            }
            do {
                let input = String(
                    decoding: try JSONEncoder().encode(["project": project.id, "run": id]), as: UTF8.self)
                let output = try await CITool.invoke(search ? ["hub", "bisect"] : ["studio", "replay"], input: input)
                notice = search ? try JSONDecoder().decode(LabMessage.self, from: output).message : "Replay passed."
            } catch {
                notice = "Replay or search ended. Review the run and cleanup status."
                issue = error.localizedDescription
            }
            await desk.refresh()
        }
    }

    private func stat(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.callout).foregroundStyle(.white.opacity(0.8))
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var observe: some View {
        let hits = metric.events.filter { $0.source == "Gateway" }
        let events = metric.events.filter { trace.isEmpty || trace == $0.trace }
        return Group {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Image(systemName: "waveform.path.ecg").foregroundStyle(.mint)
                    Text(
                        metric.live ? "Live environment" : metric.run == nil ? "No environment yet" : "Last environment"
                    ).font(.headline)
                    Spacer()
                    Text("Latest 100 events").font(.caption)
                }
                HStack {
                    stat("Requests", String(hits.count))
                    stat("Median first byte", String(format: "%.1f ms", metric.median))
                    stat("HTTP errors", String(metric.errors))
                    stat("Guest memory", metric.used == 0 ? "—" : "\(metric.used/1_048_576) MB")
                }
                if !hits.isEmpty {
                    let peak = max(1, hits.map(\.ms).max() ?? 1)
                    HStack(alignment: .bottom, spacing: 3) {
                        ForEach(hits.indices.reversed().map { $0 }, id: \.self) { i in
                            Capsule().fill(hits[i].status >= 400 ? Color.orange : .mint)
                                .frame(maxWidth: 14).frame(height: max(3, 42 * hits[i].ms / peak))
                        }
                    }.frame(height: 42, alignment: .bottom).accessibilityLabel(
                        "Request latency, oldest to newest. Orange marks an HTTP error.")
                }
            }.padding(18).foregroundStyle(.white)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.08, green: 0.13, blue: 0.20), Color(red: 0.13, green: 0.24, blue: 0.3)],
                        startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 17))
            if let url = metric.route { address(url) }
            HStack {
                Text(trace.isEmpty ? "Request timeline" : "Trace · " + String(trace.prefix(12))).font(.title3.bold())
                Spacer()
                if !trace.isEmpty { Button("All events") { trace = "" } }
            }
            if events.isEmpty {
                Text(
                    "Open the environment through Gateway to capture timings. Enable trace ingestion in Gateway for application spans."
                ).foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 8) {
                ForEach(events.indices, id: \.self) { i in
                    let e = events[i]
                    HStack {
                        Text(Date(timeIntervalSince1970: e.at), style: .time).monospacedDigit().foregroundStyle(
                            .secondary)
                        Text(e.source).frame(width: 68, alignment: .leading)
                        Text(e.method).font(.body.monospaced())
                        Spacer()
                        if !e.trace.isEmpty {
                            Button(String(e.trace.prefix(8))) { trace = e.trace }.buttonStyle(.link).help(e.trace)
                        }
                        Text("\(e.status)").foregroundStyle(e.status >= 400 ? Color.orange : LibraryTheme.mint)
                        Text(String(format: "%.1f ms", e.ms)).monospacedDigit().frame(width: 91, alignment: .trailing)
                    }
                    Divider()
                }
            }
            DisclosureGroup("Application log · latest 8 KB") {
                Text(metric.logs ?? "No output yet.").font(.caption.monospaced()).textSelection(.enabled).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func address(_ value: String) -> some View {
        HStack {
            Text(value).font(.body.monospaced()).textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }.help("Copy URL")
            Button("Open") {
                if let url = URL(string: value), let host = url.host,
                    host == "127.0.0.1" || host.hasSuffix(".localhost"), ["http", "https"].contains(url.scheme ?? "")
                {
                    NSWorkspace.shared.open(url)
                }
            }
        }.padding(10).modifier(LibraryGlassSurface())
    }
    @ViewBuilder private var detective: some View {
        if pinnedRun == nil {
            Picker("Failure", selection: $desk.labFailure) {
                Text("Latest failed pipeline").tag("")
                ForEach(candidates) { r in
                    Text(r.title + " · " + Date(timeIntervalSince1970: r.started).formatted()).tag(r.id)
                }
            }.frame(maxWidth: 470)
        } else {
            Text(project.path).foregroundStyle(.secondary).textSelection(.enabled)
        }
        Text(diagnosis.step ?? "Failure analysis").font(.title2.bold())
        Text(diagnosis.summary)
        if let id = diagnosis.run {
            HStack {
                if let exit = diagnosis.exit { Text("Exit \(exit)").foregroundStyle(.orange) }
                if let base = diagnosis.base, !base.isEmpty {
                    Text(String(base.prefix(10)) + " → " + String((diagnosis.commit ?? "").prefix(10))).font(
                        .body.monospaced())
                }
                Spacer()
                if pinnedRun == nil {
                    Button("View run") {
                        desk.select(project.id)
                        desk.selectedRun = id
                    }
                } else if let pinnedRun, pinnedRun.retryable && project.supports(pinnedRun.mode) {
                    Button("Retry current checkout…") { desk.command(["run", project.id, pinnedRun.mode]) }
                }
                Button("Replay failed snapshot…") { replay = true }.disabled(running || diagnosis.replay != true)
                Button("Bisect…") { bisect = true }.disabled(
                    running || diagnosis.replay != true || diagnosis.base == diagnosis.commit
                        || diagnosis.base?.isEmpty != false)
            }
            Text("Compared with the previous passing run").font(.headline)
            if diagnosis.changes.isEmpty { Text("No recorded difference in the compared fields.") }
            ForEach(diagnosis.changes.indices, id: \.self) { i in
                Label(diagnosis.changes[i], systemImage: "arrow.triangle.branch")
            }
            if let evidence = diagnosis.investigation {
                Text(evidence).font(.body.monospaced()).textSelection(.enabled)
            }
            Text("Replay history").font(.headline)
            if diagnosis.attempts.isEmpty {
                Text("No completed replays. A successful retry can indicate an intermittent failure.")
            }
            ForEach(diagnosis.attempts.indices, id: \.self) { i in
                Text("Replay \(diagnosis.attempts.count-i) · " + diagnosis.attempts[i])
            }
            if let error = desk.error { Text(error).foregroundStyle(.red) }
        }
    }
    @ViewBuilder private var mocks: some View {
        HStack {
            Text("API responses").font(.title2.bold())
            Spacer()
            Button("Add route") {
                let n = draft.mocks.count
                draft.mocks.append(MockRule(path: n == 0 ? "/health" : "/fixture-\(n+1)"))
            }.disabled(draft.mocks.count >= 24)
        }
        Text(
            "The application receives STUDIO_MOCK_URL at launch. Save a route before starting the environment. Edit responses live. Use test data only."
        ).foregroundStyle(.secondary)
        if let value = metric.mock { address(value) }
        ForEach(draft.mocks.indices, id: \.self) { i in
            rule(i)
        }
        if draft.mocks.isEmpty {
            Text("Try a payment timeout with a 503 response and a two-second delay. Unmatched requests return 404.")
                .padding(18).modifier(LibraryGlassSurface())
        }
    }
    private func rule(_ i: Int) -> some View {
        let item = Binding<MockRule>(
            get: { draft.mocks.indices.contains(i) ? draft.mocks[i] : MockRule() },
            set: { if draft.mocks.indices.contains(i) { draft.mocks[i] = $0 } })
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Picker("Method", selection: item.method) {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE"], id: \.self) { Text($0) }
                }.labelsHidden().frame(width: 105)
                TextField("/v1/example", text: item.path)
                Text("Status")
                TextField("200", value: item.status, format: .number.grouping(.never)).frame(width: 55)
                Button(role: .destructive) {
                    draft.mocks.remove(at: i)
                } label: {
                    Image(systemName: "trash")
                }.help("Remove route")
            }
            TextEditor(text: item.body).font(.body.monospaced()).frame(height: 70).accessibilityLabel("JSON response")
            HStack {
                Stepper("Delay · \(item.wrappedValue.delay) ms", value: item.delay, in: 0...5000, step: 100)
                Spacer()
                Button("Success") {
                    item.wrappedValue.status = 200
                    item.wrappedValue.body = "{\"ok\":true}"
                }
                Button("Rate limit") {
                    item.wrappedValue.status = 429
                    item.wrappedValue.body = "{\"error\":\"rate limited\"}"
                }
                Button("Unavailable") {
                    item.wrappedValue.status = 503
                    item.wrappedValue.body = "{\"error\":\"unavailable\"}"
                }
            }
        }.textFieldStyle(.roundedBorder).padding(13).modifier(LibraryGlassSurface())
    }
    @ViewBuilder private var gateway: some View {
        Text("Local routing").font(.title2.bold())
        if let route = metric.route { address(route) }
        if let endpoint = metric.endpoint { address(endpoint) }
        Text(
            "Keep a stable address across launches. Use port 0 for an available port or choose a fixed port from 1024 to 65535."
        ).foregroundStyle(.secondary)
        HStack {
            TextField("Project name", text: $draft.alias).frame(maxWidth: 220)
            Text(".localhost")
            Spacer()
            Text("Port")
            TextField("Auto", value: $draft.port, format: .number.grouping(.never)).frame(width: 88)
        }.textFieldStyle(.roundedBorder)
        Toggle("Receive OpenTelemetry traces over HTTP/JSON", isOn: $draft.telemetry)
        Text(
            "Instrumented apps can send spans to OTEL_EXPORTER_OTLP_TRACES_ENDPOINT. Kiln keeps timing, kind, IDs and success or error. Attributes and request bodies are omitted."
        ).foregroundStyle(.secondary)
        Divider()
        Text(
            "Choose network access and HTTP or temporary self-signed HTTPS in Environments at launch. Changes to routing and tracing apply on restart. No local certificate trust settings are changed."
        )
    }
    private func save() {
        saving = true
        let settings = draft
        Task {
            defer { saving = false }
            do {
                let result = try await HubCommand.request(
                    "configure", LabUpdate(project: project.id, config: settings), as: LabMessage.self)
                notice = result.message
                issue = ""
                report.config = settings
                revision += 1
            } catch { issue = error.localizedDescription }
        }
    }
    private func refresh() async {
        if desk.preview {
            ready = true
            report.config.mocks = [
                MockRule(
                    method: "POST", path: "/api/payment", status: 503, delay: 2000, body: "{\"error\":\"unavailable\"}")
            ]
            draft = report.config
            report.detective = Investigation(
                summary: "Compare the failed check with the previous passing run.",
                changes: ["package-lock.json changed", "Revision changed since the passing run."], attempts: ["Failed"],
                step: "Integration tests", run: "2", commit: "f1ab307c", base: "60b1a37e", exit: 1, replay: true)
            report.observe.live = true
            report.observe.route = "http://storefront.localhost:8180"
            report.observe.used = 437 * 1_048_576
            report.observe.errors = 3
            report.observe.median = 36
            report.observe.events = (0..<48).map { (i: Int) -> LabEvent in
                let delay = Double(16 + (i * 37) % 60)
                return LabEvent(
                    source: i % 6 == 0 ? "Mock" : "Gateway", method: i % 4 == 0 ? "POST" : "GET",
                    status: i % 17 == 0 ? 503 : 200, ms: delay,
                    at: Date().timeIntervalSince1970 - Double(i), trace: String(format: "%08x", i * 35469 + 934578),
                    span: "", parent: "")
            }
            return
        }
        var params = ["project": project.id]
        if !run.isEmpty { params["run"] = run }
        do {
            let loaded = try await HubCommand.request("lab", params, as: LabReport.self)
            try Task.checkCancellation()
            if let pinnedRun, loaded.detective.run != pinnedRun.id {
                throw ContainerIssue("This failure is no longer available for comparison.")
            }
            if !ready || !changed { draft = loaded.config }
            issue = ""
            report = loaded
            ready = true
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }
}
