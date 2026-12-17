import Charts
import SwiftUI
import UserNotifications

struct StudioLimits: Codable {
    var memory = 0, reserve = 2048, idle = 30, retention = 7
    var battery = false, replay = true
}
struct ProjectOverview: Decodable {
    struct Snapshot: Decodable, Identifiable {
        let id, commit: String
        let created: Double
    }
    var options = StudioLimits()
    var total = 0, free: Int64 = 0
    var battery = false
    var infrastructure: Int?
    var checkpoints = [Snapshot](), databases = [Snapshot]()
}
struct LibraryDependency: Decodable, Identifiable {
    let name, version, license, kind: String
    let projects, matches: [String]
    var id: String { kind + "/" + name + "@" + version }
}
struct BuildArtifact: Decodable, Identifiable {
    let name, path, run, project, commit, status: String
    let size: Int64
    var started: Double?
    var relative: String?
    var id: String { path }
    func matches(_ query: String) -> Bool {
        [name, relative ?? "", run, commit, status].joined(separator: " ").containsSearchTerms(query)
    }
}
struct Items<T: Decodable>: Decodable { let items: [T] }

struct ProjectHub: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @State private var data = ProjectOverview()
    @State private var dependencies = [LibraryDependency]()
    @State private var artifactSort = "Newest"
    @State private var artifactRun: String?
    @State private var artifacts = [BuildArtifact]()
    @State private var notice = ""
    @State private var revision = 0
    @State private var launching = false
    @State private var sql =
        "SELECT table_schema, table_name FROM information_schema.tables WHERE table_schema = 'public';"
    @State private var result = ""
    @State private var restoreDB: String?
    @State private var duplicates = false
    @State private var issues = false
    @State private var tls = false
    @State private var access = PortAccess.mac
    @State private var trial: String?
    @AppStorage("studioJobAlerts") private var alerts = false
    private struct Request: Decodable {
        let method: String
        let at: Double
    }
    @State private var requests = [Request]()
    @State private var confirmSQL = false
    @State private var confirmLaunch = false
    private var project: CIProject? { desk.studioProject }
    private var pid: String { project?.id ?? "" }
    private var runs: [CIRun] { desk.snapshot.runs.filter { $0.project == pid } }
    private var live: CIRun? { runs.first { $0.mode == "environment" && $0.active } }
    private var page: String { desk.selection ?? "Dashboard" }
    private var history: [CIRun] { runs.filter { $0.finished != nil && $0.mode != "environment" } }
    private func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(page).font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                if page != "Resources" { StudioProjectPicker(desk: desk) }
                Button {
                    revision += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Refresh")
            }
            if let error = desk.error {
                HStack {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { desk.error = nil }
                }
            }
            if !notice.isEmpty {
                HStack {
                    Text(notice).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    if notice.hasPrefix("/") { Button("Reveal") { reveal(notice) } }
                    Button("Dismiss") { notice = "" }.controlSize(.small)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if page == "Data services" { ServiceCatalog(preview: desk.preview) }
                    if page == "Resources" {
                        MemoryPanel(
                            overview: data,
                            allocated: (data.infrastructure ?? 0) + desk.snapshot.runs.filter(\.active).reduce(0) {
                                $0 + ($1.estimate ?? 0)
                            }, preview: desk.preview)
                        limits
                    } else if page == "Dependencies" {
                        dependencyList
                    } else if let project {
                        switch page {
                        case "Environments": environment
                        case "Checkpoints": checkpoints
                        case "Data services": database
                        case "Performance": performance
                        case "Artifacts": artifactList
                        default: dashboard(project)
                        }
                    } else if page != "Data services" {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Start with a Git folder", systemImage: "folder.badge.plus").font(.title2.bold())
                            Text(GuideTopic.bundled.first { $0.id == page }?.purpose ?? "Choose a trusted project.")
                            Text("Use Add a project above to review its checks. Saving a pipeline keeps the settings on this Mac.")
                                .foregroundStyle(.secondary)
                        }.padding(.vertical, 20)
                    }
                }.padding(2).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: page + pid + String(revision)) {
            artifactRun = page == "Artifacts" ? desk.artifactRunID : nil
            guard !desk.preview else {
                if page == "Artifacts" {
                    artifacts = ["Kiln.zip", "test-report.json", "gallery.png", "findings.json"].enumerated().map { n, name in
                        BuildArtifact(name: name, path: "/demo/" + name, run: "0", project: "Kiln",
                                      commit: "f1ab307c", status: "Passed", size: [83000000, 9102, 510000, 31240][n],
                                      started: 1797000000, relative: "0" + String(n+1) + "/artifacts/" + name)
                    }
                }
                data.total = 32768
                data.free = 128_000_000_000
                return
            }
            result = ""
            guard page == "Resources" || page == "Dependencies" || project != nil else { return }
            dependencies = []
            artifacts = []
            do {
                let body = String(decoding: try JSONEncoder().encode(["project": pid]), as: UTF8.self)
                let action = page == "Dependencies" ? "dependencies" : page == "Artifacts" ? "artifacts" : "overview"
                let raw = try await CITool.invoke(["studio", action], input: body)
                guard !Task.isCancelled else { return }
                let decoder = JSONDecoder()
                if action == "artifacts" {
                    artifacts = try decoder.decode(Items<BuildArtifact>.self, from: raw).items
                } else if action == "dependencies" {
                    dependencies = try decoder.decode(Items<LibraryDependency>.self, from: raw).items
                } else {
                    data = try decoder.decode(ProjectOverview.self, from: raw)
                }
            } catch { if !Task.isCancelled { desk.error = error.localizedDescription } }
        }
        .alert(
            "Run dependency tools in a guest?",
            isPresented: Binding(get: { trial != nil }, set: { if !$0 { trial = nil } }), presenting: trial
        ) { action in
            Button("Run") { perform(action) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                "Run the selected project's root npm or Maven commands in disposable networked guests. Tests and build plugins can run project code. Results go to Artifacts. Your checkout stays unchanged."
            )
        }
        .alert("Launch this trusted environment?", isPresented: $confirmLaunch) {
            Button("Launch") { launch() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Run this project’s services and application in networked guests from a snapshot of this checkout."
                + (access == .mac ? "" : " Other devices can access the app via \(access.label) until the environment stops.")
            )
        }
        .onChange(of: live?.id) { _ in
            confirmSQL = false
            restoreDB = nil
            result = ""
        }
        .alert("Run SQL on \(project?.name ?? "this project")?", isPresented: $confirmSQL) {
            Button("Run") { databaseAction("sql", ["sql": sql]) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can modify data in the current disposable PostgreSQL guest.")
        }
        .alert(
            "Restore into \(project?.name ?? "this project")’s development database?",
            isPresented: Binding(get: { restoreDB != nil }, set: { if !$0 { restoreDB = nil } }), presenting: restoreDB
        ) { id in
            Button("Restore") { databaseAction("restore-db", ["snapshot": id]) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Use a fresh PostgreSQL guest. A conflict will roll back the import.")
        }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func perform(_ name: String, _ fields: [String: Any] = [:]) {
        var request = fields
        request["project"] = pid
        desk.studio(name, request) { value in
            notice = value
            revision += 1
        }
    }

    private func dashboard(_ project: CIProject) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(project.name).font(.system(size: 28, weight: .bold, design: .rounded))
                Text(
                    live?.endpoint
                        ?? "\(project.steps.count) pipeline checks · \(runs.filter(\.active).count) active runs"
                )
                .foregroundStyle(.white.opacity(0.85)).textSelection(.enabled)
                HStack {
                    Button {
                        desk.visit("verify", project: pid)
                    } label: {
                        Label("Verify", systemImage: "checkmark.seal.fill")
                    }.buttonStyle(CIActionStyle())
                    Button("Open pipeline") { desk.select(pid) }
                    Menu("Run CI") {
                        Button("Quick Test") { desk.command(["run", pid, "quick"]) }.disabled(!project.supports("quick"))
                        Button("Full CI") { desk.command(["run", pid, "full"]) }.disabled(!project.supports("full"))
                        Button("Release Test") { desk.command(["run", pid, "release"]) }.disabled(!project.supports("release"))
                    }.fixedSize()
                    Button("Scan") { desk.startScan(pid) }.disabled(desk.scanning)
                    Button("Environment") { desk.select("Environments") }
                }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.white).environment(
                \.colorScheme, .dark
            )
            .background {
                ZStack(alignment: .trailing) {
                    Color(red: 0.095, green: 0.08, blue: 0.19)
                    GuestLandscape(artwork: .harbor).frame(width: 460)
                        .mask(
                            LinearGradient(
                                colors: [.clear, .white.opacity(0.85)], startPoint: .leading, endPoint: .trailing))
                }.clipShape(RoundedRectangle(cornerRadius: 20))
            }
            HStack {
                Label("\(data.total / 1024) GB memory", systemImage: "memorychip")
                Spacer()
                Label(bytes(data.free) + " free", systemImage: "internaldrive")
                Spacer()
                Label(data.battery ? "Battery" : "Plugged in", systemImage: data.battery ? "battery.50" : "powerplug")
            }.foregroundStyle(.secondary)
            let cleanup = runs.filter(\.needsCleanup)
            let proposals = runs.filter { $0.patch != nil && $0.cleaned == true }
            if !cleanup.isEmpty || !proposals.isEmpty {
                HStack {
                    if !cleanup.isEmpty {
                        Button {
                            desk.select(pid)
                            desk.filter = "Cleanup"
                        } label: {
                            Label("\(cleanup.count) awaiting cleanup", systemImage: "exclamationmark.triangle")
                        }.tint(.orange)
                    }
                    if let proposal = proposals.first {
                        Button {
                            desk.reviewing = proposal
                        } label: {
                            Label(proposals.count == 1 ? "Review patch" : "Review latest of \(proposals.count) patches",
                                  systemImage: "doc.text.magnifyingglass")
                        }
                    }
                }.buttonStyle(.link)
            }
            if let step = runs.lazy.flatMap(\.steps).first(where: { $0.findings != nil }) {
                Button {
                    desk.security(project: pid)
                } label: {
                    Label(
                        "\(step.findings ?? 0) high or critical findings in the latest scan",
                        systemImage: "shield.lefthalf.filled")
                }.buttonStyle(.link)
            }
            if let last = runs.first(where: { $0.mode == "verify" }), last.status != "Passed" {
                HStack {
                    RunMark(status: last.status)
                    Text("Verification · " + last.status).font(.headline)
                    Spacer()
                    Button("Open report") { desk.visit("verify", project: pid, run: last.id) }
                }.padding().modifier(LibraryGlassSurface())
            }
            Button("What’s running on this Mac?") { desk.select("live") }.buttonStyle(.link)
            if !history.isEmpty { chart }
            HStack {
                Text("Recent activity").font(.title3.bold())
                Spacer()
                Button("All runs") { desk.select(pid) }.buttonStyle(.link)
            }
            let visible = runs.filter { $0.matches(query) }.prefix(10)
            ForEach(visible) { r in activity(r) }
            if visible.isEmpty {
                Text(runs.isEmpty ? "Run your first check to start a timeline." : "No runs match this search.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func activity(_ run: CIRun) -> some View {
        VStack {
            HStack {
                Image(
                    systemName: run.active
                        ? "clock" : run.status == "Passed" ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                )
                .foregroundStyle(run.status == "Passed" ? LibraryTheme.mint : .orange)
                Button(run.title) {
                    if run.mode == "verify" {
                        desk.visit("verify", project: pid, run: run.id)
                    } else {
                        desk.select(pid)
                        desk.selectedRun = run.id
                    }
                }.buttonStyle(.link)
                Text(run.status).foregroundStyle(.secondary)
                Spacer()
                if run.diagnosable { Button("Investigate") { desk.investigate(run) } }
                Text(run.duration).monospacedDigit()
                Text(Date(timeIntervalSince1970: run.started), style: .relative).foregroundStyle(.secondary)
            }
            Divider()
        }
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Run duration in seconds").font(.headline)
            Chart(history.prefix(30)) { run in
                BarMark(
                    x: .value("Run", String(run.id.prefix(6))),
                    y: .value("Seconds", max(0, (run.finished ?? run.started) - run.started))
                )
                .foregroundStyle(run.status == "Passed" ? LibraryTheme.mint : .orange).cornerRadius(4)
            }.chartXAxis(.hidden).frame(height: 105)
            Text("Most recent first · includes startup and cleanup").font(.caption).foregroundStyle(.secondary)
        }.padding(16).modifier(LibraryGlassSurface())
    }

    @ViewBuilder private var performance: some View {
        chart
        Text("Benchmarks").font(.title3.bold())
        Text("Configure a guest benchmark and a time budget in Kiln Verify settings. Times include guest setup.")
            .foregroundStyle(.secondary)
        ForEach(history.filter { $0.verification != nil }.prefix(20)) { r in
            if let v = r.verification {
                HStack {
                    Text(String((r.commit ?? r.id).prefix(9))).font(.body.monospaced())
                    Text(Date(timeIntervalSince1970: r.started), style: .date)
                    Spacer()
                    if let metric = v.metrics.first(where: { $0.name == "Benchmark" }) {
                        Text(String(format: "%.2fs", metric.seconds)).monospacedDigit()
                    } else {
                        Text("No benchmark").foregroundStyle(.secondary)
                    }
                    Button("Report") { desk.visit("verify", project: pid, run: r.id) }
                }
            }
        }
        ForEach(history.prefix(20)) { r in activity(r) }
    }

    private func launch() {
        launching = true
        Task {
            defer { launching = false }
            do {
                let addresses = try access.addresses(on: MacInterface.current()).dropFirst()
                let payload: [String: Any] = ["project": pid, "tls": tls, "shareAddresses": Array(addresses)]
                let input = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
                access = .mac
                _ = try await CITool.invoke(["studio", "environment"], input: input)
                await desk.refresh()
            } catch { desk.error = error.localizedDescription }
        }
    }

    @ViewBuilder private var environment: some View {
        HStack {
            Label("Developer lab", systemImage: "waveform.path.ecg.rectangle").font(.headline)
            Spacer()
            ForEach(["Observe", "Mock", "Gateway"], id: \.self) { page in
                Button(page) { desk.visit(page, project: pid) }
            }
        }.padding(12).modifier(LibraryGlassSurface())
        if let run = live {
            Text(run.detail ?? "Starting…").font(.title2.bold())
            if let endpoint = run.endpoint, let url = URL(string: endpoint) {
                HStack {
                    Text(endpoint).textSelection(.enabled)
                    Button("Open") {
                        perform("extend", ["run": run.id])
                        NSWorkspace.shared.open(url)
                    }
                    Button("Reset timer") { perform("extend", ["run": run.id]) }
                }
                ForEach(run.sharedEndpoints ?? [], id: \.self) { address in
                    if let endpoint = ServiceEndpoint(web: address), endpoint.binding.shared {
                        EndpointActions(endpoint: endpoint)
                    }
                }
                if let route = run.route { Text(route).font(.callout.monospaced()).textSelection(.enabled) }
                DisclosureGroup("Recent connections · \(requests.count)") {
                    ForEach(requests.indices, id: \.self) { i in
                        HStack {
                            Text(requests[i].method).monospaced()
                            Spacer()
                            Text(Date(timeIntervalSince1970: requests[i].at), style: .time)
                        }
                    }
                }.task(id: run.id) {
                    requests = []
                    guard !desk.preview else { return }
                    do {
                        let body = String(
                            decoding: try JSONEncoder().encode(["project": run.project, "run": run.id]), as: UTF8.self)
                        while !Task.isCancelled {
                            let raw = try await CITool.invoke(["studio", "requests"], input: body)
                            try Task.checkCancellation()
                            requests = try JSONDecoder().decode(Items<Request>.self, from: raw).items
                            try await Task.sleep(nanoseconds: 3_000_000_000)
                        }
                    } catch { if !Task.isCancelled { desk.error = error.localizedDescription } }
                }
                if let id = run.application.flatMap(UUID.init(uuidString:)) {
                    Button("Application terminal") { shell(id) }
                }
            }
            ForEach((run.services ?? [:]).keys.sorted(), id: \.self) { key in
                HStack {
                    Label(key, systemImage: "cylinder.split.1x2")
                    if let id = run.services?[key].flatMap(UUID.init(uuidString:)) {
                        Button("Terminal") { shell(id) }
                    }
                }
            }
            Button("Stop and clean up", role: .destructive) { desk.command(["cancel", run.id]) }
        } else {
            Text("Launch a disposable development stack").font(.title3.bold())
            Text(
                "Kiln starts services and runs your application in disposable guests. Only the app gateway can be shared. Databases and mocks stay private."
            ).foregroundStyle(.secondary)
            AccessPicker(access: $access)
            Toggle("HTTPS · Temporary self-signed certificate", isOn: $tls)
            if tls {
                Text("Your browser may warn about this certificate. Kiln leaves your trust settings alone.")
                    .foregroundStyle(.secondary)
            }
            Button("Launch environment…") { confirmLaunch = true }.buttonStyle(CIActionStyle()).disabled(launching)
        }
        Text(
            "Save this template as .kiln.yml at the project root. Bind the server to 0.0.0.0 inside the guest. App traffic and database actions reset the timer."
        )
        HStack {
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(environmentTemplate, forType: .string)
                notice = "Copied the environment template."
            } label: {
                Label("Copy template", systemImage: "doc.on.doc")
            }
            Button("Show project folder") {
                if let project { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) }
            }
        }
        Text(environmentTemplate).font(.body.monospaced()).textSelection(.enabled).padding(18).modifier(
            LibraryGlassSurface())
        ForEach(runs.filter { $0.mode == "environment" }.prefix(4)) { r in activity(r) }
    }

    private var environmentTemplate: String {
        """
        environment:
          services: ['postgres:17', 'valkey/valkey:9-alpine']
          application:
            runtime: node:22-bookworm
            command: npm ci && npm run dev -- --host 0.0.0.0
            port: 3000
          lifecycle:
            idleTimeout: 30m
        """
    }

    private func shell(_ id: UUID) {
        do { try ContainerRuntime.openShell(id) } catch { desk.error = error.localizedDescription }
    }

    @ViewBuilder private var checkpoints: some View {
        Text(
            "Capture the working tree, lockfiles, and pipeline. Restore to a new folder or test a saved copy without touching your checkout."
        ).foregroundStyle(.secondary)
        Button("Save checkpoint") { perform("checkpoint") }.buttonStyle(CIActionStyle())
        ForEach(data.checkpoints) { snapshot in
            HStack {
                Text(String(snapshot.commit.prefix(10))).font(.body.monospaced())
                Text(Date(timeIntervalSince1970: snapshot.created).formatted())
                Spacer()
                Button("Run CI") { perform("test-checkpoint", ["snapshot": snapshot.id]) }
                Button("Export copy") { perform("restore", ["snapshot": snapshot.id]) }
            }
        }
        Text("Reproduce a failed run").font(.headline)
        Text(
            "Failed CI snapshots are retained for \(data.options.retention) days. Guest disks are removed after each run."
        ).foregroundStyle(.secondary)
        ForEach(history.filter { $0.replay == true }) { r in activity(r) }
    }

    private func databaseAction(_ action: String, _ extra: [String: Any]) {
        guard let run = live else { return }
        var fields = extra
        fields["run"] = run.id
        fields["project"] = pid
        desk.studio(action, fields) { value in
            guard self.live?.id == run.id else { return }
            if action == "dump" {
                revision += 1
                notice = "Database snapshot saved."
            } else {
                result = value
            }
        }
    }

    @ViewBuilder private var database: some View {
        ForEach(["valkey","redis"],id:\.self) { cache in
            if let id = live?.services?[cache],let uid = UUID(uuidString:id) {
                HStack {
                    Label(cache.capitalized,systemImage:"bolt.horizontal.circle").font(.headline)
                    Text("Private · "+cache.uppercased()+"_URL").font(.body.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button("Open Shell"){ shell(uid) }
                }.padding().modifier(LibraryGlassSurface())
            }
        }
        if live?.services?["postgres"] != nil {
            Text("PostgreSQL").font(.title2.bold())
            if let project, let live {
                Text("\(project.name) · Environment \(live.id.prefix(8))").foregroundStyle(.secondary)
            }
            HStack {
                Button("List tables") {
                    databaseAction(
                        "sql",
                        ["sql": "SELECT table_schema,table_name FROM information_schema.tables ORDER BY 1,2 LIMIT 250"])
                }
                Button("Insert sample SQL") {
                    sql =
                        "CREATE TABLE studio_demo AS SELECT i AS id, 'Item ' || i AS name FROM generate_series(1,100) i;"
                }
                Button("Snapshot") { databaseAction("dump", [:]) }
            }
            TextEditor(text: $sql).font(.body.monospaced()).frame(height: 100)
            Button("Execute SQL…") { confirmSQL = true }.buttonStyle(CIActionStyle())
                .disabled(sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text(result).font(.callout.monospaced()).textSelection(.enabled)
        } else {
            Text(
                "Launch an environment with a postgres service to browse tables, run SQL and restore snapshots. The Mac needs libpq."
            ).foregroundStyle(.secondary)
            Button("Environments") { desk.select("Environments") }
        }
        ForEach(data.databases) { item in
            HStack {
                Text(Date(timeIntervalSince1970: item.created).formatted())
                Spacer()
                Button("Restore…") { restoreDB = item.id }.disabled(live?.services?["postgres"] == nil)
            }
        }
    }

    @ViewBuilder private var dependencyList: some View {
        HStack {
            Toggle("Multiple versions", isOn: $duplicates)
            Toggle("Scan matches", isOn: $issues)
            Spacer()
            Button("Export CycloneDX") { perform("sbom") }
        }
        Text("Root npm lockfiles and Maven declarations across registered projects. Scan matches use exact versions.")
            .foregroundStyle(.secondary)
        if let project {
            HStack {
                Text(project.name).lineLimit(1).fontWeight(.medium)
                Spacer()
                Button("Warm cache…") { trial = "warm" }
                Button("Dependency Doctor…") { trial = "trial" }
            }
            Text(
                "Run npm update and tests or Maven release upgrades and verify in a disposable guest. Review the proposed patch after tests pass. Your checkout stays untouched until you apply it."
            ).font(.callout).foregroundStyle(.secondary)
        }
        let names = Dictionary(grouping: dependencies, by: \.name)
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(
                dependencies.filter { row in
                    (!duplicates || (names[row.name]?.count ?? 0) > 1) && (!issues || !row.matches.isEmpty)
                        && (query.isEmpty
                            || ([row.name, row.version, row.license] + row.projects + row.matches).joined(
                                separator: " "
                            ).localizedCaseInsensitiveContains(query))
                }
            ) { row in
                HStack {
                    Text(row.name).fontWeight(.medium).textSelection(.enabled)
                    Text(row.version).font(.body.monospaced())
                    Spacer()
                    Text(row.license).foregroundStyle(.secondary)
                }
                Text(row.projects.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
                if !row.matches.isEmpty {
                    Text(row.matches.joined(separator: ", ")).foregroundStyle(.orange).textSelection(.enabled)
                }
                Divider()
            }
        }
        if dependencies.isEmpty { Text("No indexed dependencies.").foregroundStyle(.secondary) }
    }

    @ViewBuilder private var artifactList: some View {
        let hits = artifacts.filter { (artifactRun == nil || $0.run == artifactRun) && $0.matches(query) }
            .sorted { a, b in
                if artifactSort == "Largest", a.size != b.size { return a.size > b.size }
                if artifactSort == "Newest", a.started != b.started { return (a.started ?? 0) > (b.started ?? 0) }
                return (a.name, a.path) < (b.name, b.path)
            }
        HStack {
            Label(String(hits.count) + " files · " + bytes(hits.reduce(0) { $0 + $1.size }), systemImage: "archivebox.fill")
                .font(.headline)
            Spacer()
            if let artifactRun {
                Button("Run " + artifactRun.prefix(8) + " ×") { self.artifactRun = nil; desk.artifactRunID = nil }
                    .help("Show all runs")
            }
            Picker("Sort", selection: $artifactSort) {
                ForEach(["Newest", "Largest", "Name"], id: \.self) { Text($0) }
            }.fixedSize()
        }
        Text("Search by file, path, commit or run. Export run saves an evidence bundle on this Mac.").foregroundStyle(.secondary)
        if hits.isEmpty {
            Text(artifacts.isEmpty ? "No outputs yet. Add paths to artifacts in the pipeline editor." : "No files match this search or run.")
        }
        LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(hits) { item in
                HStack(spacing: 12) {
                    Image(systemName: "doc.fill").foregroundStyle(LibraryTheme.berry).font(.title2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        Text(item.relative ?? item.name).lineLimit(1).truncationMode(.middle).help(item.path)
                        Text(String(item.commit.prefix(9)) + " · " + item.status + " · " + bytes(item.size))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Run") { desk.select(pid); desk.selectedRun = item.run }
                    Button("Reveal") { reveal(item.path) }
                    Menu {
                        Button("Only this run") { artifactRun = item.run }
                        Button("Export run") { perform("evidence", ["run": item.run]) }
                        Button("Copy path") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(item.path, forType: .string)
                        }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }
                Divider()
            }
        }
    }

    private var limits: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Guest budget").font(.title3.bold())
            Text(
                "Your Mac has \(data.total / 1024) GB. CI is serialized. New jobs that exceed the configured limit will fail before starting guests."
            ).foregroundStyle(.secondary)
            Stepper(
                data.options.memory == 0 ? "Limit · Automatic" : "Limit · \(data.options.memory) MiB",
                value: $data.options.memory, in: 0...524288, step: 512)
            Stepper(
                "Reserve for macOS · \(data.options.reserve) MiB", value: $data.options.reserve, in: 0...524288,
                step: 512)
            Toggle("Halve the budget on battery power", isOn: $data.options.battery)
            Stepper("Environment timer · \(data.options.idle) min", value: $data.options.idle, in: 1...1440, step: 5)
            Toggle("Keep source snapshots for failed CI jobs", isOn: $data.options.replay)
            Stepper(
                "Retain failed snapshots · \(data.options.retention) days", value: $data.options.retention, in: 1...90)
            Button("Save limits") {
                if let raw = try? JSONEncoder().encode(data.options),
                    let object = try? JSONSerialization.jsonObject(with: raw)
                {
                    perform("resources", ["options": object])
                }
            }.buttonStyle(CIActionStyle()).disabled(data.total == 0 || data.options.reserve >= data.total)
            if data.total > 0, data.options.reserve >= data.total {
                Text("Reserve less than this Mac’s total memory to leave room for guests.").foregroundStyle(.orange)
            }
            Toggle("Notify me when jobs finish", isOn: $alerts)
                .onChange(of: alerts) { enabled in
                    guard enabled, !desk.preview else { return }
                    Task {
                        do {
                            alerts = try await UNUserNotificationCenter.current().requestAuthorization(options: [
                                .alert, .sound,
                            ])
                            if !alerts { desk.error = "Allow notifications for Kiln in System Settings." }
                        } catch {
                            desk.error = error.localizedDescription
                            alerts = false
                        }
                    }
                }
            Divider()
            let interrupted = desk.snapshot.runs.filter(\.needsCleanup)
            if interrupted.isEmpty {
                Label("No local jobs need cleanup", systemImage: "checkmark.circle").foregroundStyle(LibraryTheme.mint)
            } else {
                Text("Interrupted jobs").font(.headline)
            }
            ForEach(interrupted) { r in
                HStack {
                    Button(r.name + " · " + r.status) { desk.openRun(r.id) }.buttonStyle(.link)
                    Spacer()
                    Button("Retry cleanup") { desk.command(["recover", r.id]) }
                }
            }
        }.padding(18).modifier(LibraryGlassSurface())
    }
}
