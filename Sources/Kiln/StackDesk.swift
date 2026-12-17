import AppKit
import SwiftUI

struct StackPlan: Decodable {
    struct Node: Decodable, Identifiable {
        var skills: SkillProfile?
        struct Mount: Decodable {
            let source, target: String
            let readOnly: Bool
        }
        let name, image, kind: String
        let memory: Int
        let depends, secretNames: [String]
        let ports: [StackPort]
        let mounts: [Mount]
        let checks, buildRequired: Bool
        struct Build: Decodable { let context, dockerfile: String }
        var build: Build?
        var platform, clone: String?
        var packages, mcp, automatic: Bool?
        var expose: [Int]?
        var id: String { name }
    }
    let file, digest: String
    var exitFrom: String?
    let memory, timeout: Int
    let nodes: [Node]
    let legacy: Bool
    let profiles, volumes: [String]
    var snapshots: [String]?
}

struct StackPort: Decodable, Hashable {
    let host, guest: Int
    var lan: Bool?
    var title: String { "\(host == 0 ? "auto" : String(host)) → \(guest)" }
    var loopback: String { "127.0.0.1:\(host)" }
}

enum StackTemplate: String, CaseIterable {
    case web = "Web server", test = "Integration check", mixed = "Mac + web server"
    case spring = "Spring Boot + Postgres + Valkey", next = "Next.js + Postgres"
    case python = "FastAPI + Valkey", kafka = "Kafka + Postgres + API", agent = "Agent check"
    var icon: String {
        switch self {
        case .spring, .next, .python, .kafka: return "server.rack"
        case .agent: return "sparkles"
        case .web: return "globe"
        case .test: return "checkmark.seal"
        case .mixed: return "desktopcomputer"
        }
    }
    var summary: String {
        switch self {
        case .spring: return "Maven and two data services. Set DB_PASSWORD in .env."
        case .python: return "Run main:app with requirements.txt and a cache."
        case .next: return "Start a locked Node project. Set DB_PASSWORD in .env."
        case .kafka: return "Node API and one broker. Set DB_PASSWORD in .env."
        case .agent: return "Run npm tests in a guest for Hybrid or Verify."
        case .web: return "Serve nginx on a free local port."
        case .test: return "Wait for nginx, then check it from Alpine."
        case .mixed: return "Clone a stopped Tart base with a private web link."
        }
    }
    var yaml: String {
        let postgres = """
          db:
            image: postgres:17
            environment:
              POSTGRES_PASSWORD: "$DB_PASSWORD"
            healthcheck:
              test: ["CMD", "pg_isready", "-U", "postgres"]
        """
        let valkey = """
          valkey:
            image: valkey/valkey:9-alpine
            healthcheck:
              test: ["CMD", "valkey-cli", "ping"]
        """
        func app(_ image: String, _ command: String, _ port: Int, _ env: String, _ deps: String) -> String {
            """
            services:
              api:
                image: \(image)
                mem_limit: 2g
                working_dir: /tmp
                volumes: [".:/src:ro"]
                command: ["/bin/sh", "-ec", "cp -R /src/. /tmp/ && \(command)"]
                ports: ["\(port)"]
                environment: \(env)
                depends_on: \(deps)
            """ + "\n"
        }
        let web = """
        services:
          web:
            image: nginx:alpine
            ports: ["80"]
            healthcheck:
              test: ["CMD", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1"]
              interval: 5s
        """
        switch self {
        case .spring:
            return app("maven:3.9-eclipse-temurin-21", "mvn spring-boot:run", 8080,
                #"["SPRING_DATASOURCE_URL=jdbc:postgresql://db/postgres","SPRING_DATASOURCE_USERNAME=postgres","SPRING_DATASOURCE_PASSWORD=$DB_PASSWORD","SPRING_DATA_REDIS_HOST=valkey"]"#,
                "{db: {condition: service_healthy}, valkey: {condition: service_healthy}}") + postgres + "\n" + valkey + "\n"
        case .next:
            return app("node:22-bookworm", "npm ci && npm run dev -- --hostname 0.0.0.0", 3000,
                #"["DATABASE_URL=postgresql://postgres:$DB_PASSWORD@db:5432/postgres"]"#,
                "{db: {condition: service_healthy}}") + postgres + "\n"
        case .python:
            return app("python:3.13-slim", "pip install -r requirements.txt && uvicorn main:app --host 0.0.0.0", 8000,
                #"["REDIS_URL=redis://valkey:6379"]"#, "{valkey: {condition: service_healthy}}") + valkey + "\n"
        case .kafka:
            return app("node:22-bookworm", "npm ci && npm start", 3000,
                #"["KAFKA_BROKERS=broker:9092","DATABASE_URL=postgresql://postgres:$DB_PASSWORD@db:5432/postgres"]"#,
                "{db: {condition: service_healthy}, broker: {condition: service_started}}") + postgres + "\n" + """
              broker:
                image: apache/kafka:3.9.1
                mem_limit: 2g
                environment:
                  KAFKA_NODE_ID: 1
                  KAFKA_PROCESS_ROLES: broker,controller
                  KAFKA_LISTENERS: PLAINTEXT://:9092,CONTROLLER://:9093
                  KAFKA_ADVERTISED_LISTENERS: PLAINTEXT://broker:9092
                  KAFKA_CONTROLLER_LISTENER_NAMES: CONTROLLER
                  KAFKA_CONTROLLER_QUORUM_VOTERS: 1@broker:9093
                  KAFKA_LISTENER_SECURITY_PROTOCOL_MAP: CONTROLLER:PLAINTEXT,PLAINTEXT:PLAINTEXT
                  KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR: 1
            """ + "\n"
        case .agent:
            return """
            services:
              test:
                image: node:22-bookworm
                mem_limit: 2g
                volumes: [".:/src:ro"]
                command: ["/bin/sh", "-ec", "cp -R /src/. /tmp/ && cd /tmp && npm ci && npm test"]
            x-kiln:
              lifecycle:
                exitFrom: test
            """ + "\n"
        case .web: return web + "\n"
        case .test:
            return web + "\n" + """
              check:
                image: alpine:3.22
                command: ["wget", "-T", "5", "-qO-", "http://web/"]
                depends_on:
                  web:
                    condition: service_healthy
            x-kiln:
              lifecycle:
                exitFrom: check
            """ + "\n"
        case .mixed:
            return web + "\n" + """
            x-kiln:
              machines:
                desktop:
                  base: macos-base
                  memory: 4096
                  depends_on: [web]
              lifecycle:
                idleTimeout: 30m
            """ + "\n"
        }
    }
}

struct StackDesk: View {
    @ObservedObject var desk: CIDesk
    @EnvironmentObject private var store: LibraryStore
    @AppStorage("stackProject") private var path = ""
    @State private var file = ""
    @State private var branch = ""
    @State private var profiles = Set<String>()
    @State private var profileInput = ""
    @State private var plan: StackPlan?
    @State private var pendingProjects = Set<String>()
    private var launchKey: String { path + "\n" + branch }
    private var busy: Bool { pendingProjects.contains(launchKey) }
    @State private var build = false
    @State private var scan = false
    @State private var allowSkills = false
    @State private var builder = false
    @State private var focus: String?
    @State private var lan = Set<String>()
    @State private var observe = ""
    @State private var message = ""
    @State private var problem = ""
    @State private var draft = ""
    @State private var original: String?
    @State private var editing = false
    @State private var logs: String?
    @State private var pending = ""
    @State private var confirming = false
    @State private var snapshot = ""
    @State private var previewID = UUID()

    private var templatePage: Bool { desk.selection == "templates" }
    private var active: [CIRun] {
        desk.snapshot.runs.filter { $0.active && ($0.mode == "stack" || ($0.mode == "environment" && $0.path == path)) }
    }
    private var current: CIRun? {
        active.first { $0.path == path && ($0.branch ?? "") == branch }
    }
    private var inputs: [String: Any] {
        ["path": path, "file": file, "branch": branch, "profiles": profiles.sorted(),
         "digest": plan?.digest ?? "", "snapshot": snapshot, "build": build, "scan": scan, "allowSkills": allowSkills, "lan": lan.sorted(), "observe": observe]
    }

    var body: some View {
        VStack(spacing: 14) {
            header
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !problem.isEmpty {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).textSelection(.enabled)
                    } else if !message.isEmpty {
                        Text(message).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if templatePage { templates }
                    else {
                        ForEach(active) { run in session(run) }
                        if !path.isEmpty {
                            settings
                            if let plan { preview(plan) }
                        } else if active.isEmpty {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Start a stack").font(.title2.bold())
                                Text("Use Open project for an existing Compose file. Preview services, ports and shared folders before starting.")
                                Divider()
                                Text("No Compose file yet?").font(.headline)
                                Text("Try Integration check to run a web server and a test client. The stack stops when the check finishes.")
                                    .foregroundStyle(.secondary)
                                HStack {
                                    Button("Browse templates") { desk.select("templates") }.buttonStyle(CIActionStyle())
                                    Button("Build visually…") { choose(.web, visual: true) }
                                    Button("Analyze project…") { desk.select("kits") }
                                }
                            }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        let previous = desk.snapshot.runs.filter { !$0.active && $0.mode == "stack" }
                        if !previous.isEmpty {
                            Text("Recent stacks").font(.headline)
                            ForEach(previous.prefix(6)) { run in
                                HStack {
                                    RunMark(status: run.status)
                                    Text(run.name).bold()
                                    Text(run.detail ?? run.status).foregroundStyle(.secondary)
                                    Spacer()
                                    if run.needsCleanup { Button("Retry cleanup") { desk.command(["recover", run.id]) } }
                                    Button("Files") { NSWorkspace.shared.open(URL(fileURLWithPath: run.directory)) }
                                    Button("Logs") { operate("logs", run: run) }
                                }
                            }
                        }
                    }
                }.padding(2)
            }
        }
        .task {
            if let folder = desk.pendingKit {
                path = folder
                desk.pendingKit = nil
                file = "kiln-kit.yaml"
                branch = ""
                invalidate()
            }
            if !path.isEmpty && !templatePage && !desk.preview { refresh() }
        }
        .onChange(of: templatePage) { showingTemplates in
            if !showingTemplates && !editing && !path.isEmpty && plan == nil && !busy && !desk.preview { refresh() }
        }
        .onChange(of: active.flatMap { $0.steps.compactMap(\.vm) }) { _ in store.refreshLocalState() }
        .sheet(isPresented: $editing) { editor }
        .sheet(isPresented: Binding(get: { logs != nil }, set: { if !$0 { logs = nil } })) {
            VStack(alignment: .leading) {
                HStack {
                    Text("Stack output").font(.title2.bold())
                    Spacer()
                    Button("Done") { logs = nil }.keyboardShortcut(.defaultAction)
                }
                ScrollView([.horizontal, .vertical]) {
                    Text(logs ?? "").font(.system(.body, design: .monospaced)).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(20).frame(minWidth: 650, minHeight: 420)
        }
        .alert(pending == "restore" ? "Restore named volumes?" : "Start this trusted project?",
               isPresented: $confirming) {
            Button(pending == "restore" ? "Restore" : "Start") { operate(pending) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(pending == "restore" ? "Kiln keeps the previous data in the stack folder." :
                 (lan.isEmpty ? "" : "LAN access for \(lan.sorted().joined(separator: ", ")). Anyone on the local network may connect. ") + "Review the YAML, image sources, build contexts, shared folders and access grants first. Guests can change writable folders. Stopping deletes guest disks and keeps named volumes.")
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text(templatePage ? "Stack templates" : "Stacks").font(.system(size: 27, weight: .bold, design: .rounded))
                Text("Linux services and Tart guests, in one Compose file.").lineLimit(2)
            }
            Spacer()
            Button("Open project…") { choose(nil) }.buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white).padding(20).frame(height: 96)
        .background(alignment: .trailing) {
            ZStack(alignment: .trailing) {
                Color(red: 0.09, green: 0.09, blue: 0.22)
                GuestLandscape(artwork: .harbor).frame(width: 375)
                    .mask(LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing))
            }
        }.clipShape(RoundedRectangle(cornerRadius: 19))
    }

    private var templates: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Start with a template").font(.title3.bold())
                Spacer()
                Button("Build visually…") { choose(.web, visual: true) }.buttonStyle(CIActionStyle())
            }
            Text("Choose a project folder, edit the recipe, then save a new compose.yaml.").foregroundStyle(.secondary)
            ForEach(StackTemplate.allCases, id: \.self) { item in
                HStack(spacing: 15) {
                    badge(item.icon, tint: item == .mixed ? LibraryTheme.berry : LibraryTheme.mint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.rawValue).font(.headline)
                        Text(item.summary).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use…") { choose(item) }
                }.padding(16).modifier(LibraryGlassSurface())
            }
        }
    }

    private func badge(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol).font(.title2.bold()).foregroundStyle(tint)
            .frame(width: 41, height: 41).background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(path).font(.headline).truncationMode(.middle).lineLimit(1).textSelection(.enabled)
            HStack {
                TextField("Auto-detect YAML", text: Binding(get: { file }, set: { file = $0; invalidate() }))
                TextField("Current checkout", text: Binding(get: { branch }, set: { branch = $0; invalidate() }))
                    .help("Enter a local branch to use its committed files and separate volumes.")
                Button("Preview") { refresh() }
                Button("Edit YAML") { edit() }.disabled(!branch.isEmpty)
            }.textFieldStyle(.roundedBorder)
            if plan == nil && !problem.isEmpty {
                TextField("Optional profiles, separated by commas", text: $profileInput)
                    .textFieldStyle(.roundedBorder).onSubmit { refresh() }
            }
            if let plan, !plan.profiles.isEmpty {
                HStack {
                    Text("Profiles").foregroundStyle(.secondary)
                    ForEach(plan.profiles, id: \.self) { profile in
                        Toggle(profile, isOn: Binding(get: { profiles.contains(profile) }, set: { on in
                            if on { profiles.insert(profile) } else { profiles.remove(profile) }
                            profileInput = profiles.sorted().joined(separator: ",")
                            refresh()
                        })).toggleStyle(.button)
                    }
                }
            }
        }.padding(14).modifier(LibraryGlassSurface())
    }

    private func preview(_ plan: StackPlan) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(plan.file).font(.title3.bold())
                    Text("\(plan.nodes.count) workloads  ·  \(max(plan.memory, scan ? 2176 : 0)) MiB reserved  ·  \(plan.timeout)s idle limit")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(plan.legacy ? "Start environment" : "Start stack") { pending = "up"; confirming = true }
                    .buttonStyle(CIActionStyle())
                    .disabled(busy || current != nil || (plan.nodes.contains(where: \.buildRequired) && !build)
                              || (plan.nodes.contains { $0.skills != nil } && !allowSkills))
            }
            if !lan.isEmpty {
                Label("Public on your LAN · " + lan.sorted().joined(separator: ", "), systemImage: "network").foregroundStyle(.orange)
            }
            if let job = plan.exitFrom { Label("Stop all guests when \(job) finishes", systemImage: "flag.checkered") }
            if plan.nodes.contains(where: \.buildRequired) {
                Toggle("Build tracked files in a disposable Docker Buildx VM", isOn: $build)
            }
            if !plan.legacy && plan.nodes.contains(where: { $0.kind == "container" }) {
                Toggle("Scan container images with Trivy before launch", isOn: $scan)
            }
            if plan.nodes.contains(where: { $0.skills != nil }) {
                ForEach(plan.nodes) { node in
                    if let p = node.skills {
                        Label("\(node.name) · \(p.name) · " + p.members.keys.sorted().joined(separator: ", "), systemImage: "books.vertical")
                    }
                }
                Toggle("Allow these read-only skill folders for this launch", isOn: $allowSkills)
            }
            StackMap(nodes: plan.nodes, live: current, focus: $focus)
            if focus != nil { Button("Show all workloads") { focus = nil }.buttonStyle(.link) }
            ForEach(plan.nodes.filter { focus == nil || focus == $0.name }) { node in
                HStack(alignment: .top, spacing: 14) {
                    badge(node.kind == "vm" ? "desktopcomputer" : "shippingbox.fill",
                          tint: node.kind == "vm" ? LibraryTheme.berry : LibraryTheme.mint)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(node.name).font(.headline)
                            Text(node.automatic == true ? "Auto · ARM preferred" : (node.clone ?? node.platform ?? "Linux")).foregroundStyle(.secondary)
                            Spacer()
                            Text("\(node.memory) MiB").monospacedDigit()
                        }
                        Text(node.image).textSelection(.enabled)
                        if node.kind=="container", !node.buildRequired { ImagePlatformCheck(reference:node.image) }
                        if !node.depends.isEmpty {
                            Label("After " + node.depends.joined(separator: ", "), systemImage: "arrow.turn.down.right")
                        }
                        if !plan.legacy {
                            ForEach(node.ports, id: \.self) { port in
                                access(node.name + ":" + String(port.guest))
                            }
                        }
                        let facts = features(node)
                        if !facts.isEmpty { Text(facts).foregroundStyle(.secondary) }
                        ForEach(node.mounts.indices, id: \.self) { i in
                            let mount = node.mounts[i]
                            Text("\(mount.source) → \(mount.target)  ·  \(mount.readOnly ? "Read only" : "Writable")")
                                .foregroundStyle(mount.readOnly ? Color.secondary : Color.orange)
                        }
                    }
                }.padding(14).modifier(LibraryGlassSurface())
            }
            if !plan.volumes.isEmpty {
                HStack {
                    Button("Snapshot volumes") { operate("snapshot") }
                    if let saved = plan.snapshots, !saved.isEmpty {
                        Menu("Restore volumes…") {
                            ForEach(saved, id: \.self) { key in
                                Button(String(key.prefix(12))) { snapshot = key; pending = "restore"; confirming = true }
                            }
                        }
                    }
                    Spacer()
                    Text(plan.volumes.joined(separator: ", ")).foregroundStyle(.secondary)
                }.disabled(busy || current != nil)
            }
        }
    }

    private func access(_ key: String) -> some View {
        HStack {
            Toggle("Share \(key) on LAN", isOn: Binding(get: { lan.contains(key) }, set: { enabled in
                if enabled { lan.insert(key) } else { lan.remove(key) }
            }))
            Toggle("Observe HTTP", isOn: Binding(get: { observe == key }, set: { enabled in
                observe = enabled ? key : ""
            }))
        }.font(.callout).disabled(current != nil)
    }

    private func features(_ node: StackPlan.Node) -> String {
        var items = node.ports.map { "Mac " + $0.title }
        items += (node.expose ?? []).map { "Internal \($0)" }
        if node.checks { items.append("Health check") }
        if let build = node.build { items.append("Build \(build.context)/\(build.dockerfile)") }
        if node.packages == true { items.append("Package Library") }
        if let p = node.skills { items.append("Skills · " + p.name) }
        if node.mcp == true { items.append("MCP grants") }
        items += node.secretNames.map { "Keychain " + $0 }
        return items.joined(separator: "  ·  ")
    }

    private func session(_ run: CIRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                RunMark(status: run.status)
                Text(run.name).font(.title3.bold())
                if let branch = run.branch, !branch.isEmpty { Text(branch) }
                Spacer()
                Button("Stop", role: .destructive) { operate("down", run: run) }
            }
            Text(run.detail ?? run.status).foregroundStyle(.secondary)
            if let url = run.endpoint.flatMap(URL.init(string:)) {
                HStack {
                    Link("Open HTTP gateway", destination: url)
                    if desk.snapshot.projects.contains(where: { $0.id == run.project }) {
                        Button("Observe") { desk.studioID = run.project; desk.select("Observe") }
                    }
                }
            }
            ForEach(run.steps, id: \.name) { step in
                Divider()
                HStack {
                    RunMark(status: step.status)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(step.name).font(.headline)
                        Text(metrics(step)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let vm = store.machines.first(where: { $0.Name == step.vm }) {
                        Button("Connect") { store.connect(vm) }
                    }
                    if let id = step.container.flatMap(UUID.init(uuidString:)), step.status == "Running" {
                        Button("Shell") {
                            do { try ContainerRuntime.openShell(id) } catch { problem = error.localizedDescription }
                        }
                        Button("Restart") { operate("restart", run: run, service: step.name) }
                            .disabled(step.paused == true || run.detail != "Stack ready")
                    }
                    Button("Logs") { operate("logs", run: run, service: step.name) }
                }
                if let mock = step.mock { Text(verbatim: "Mock from \(step.name) · \(mock)").textSelection(.enabled) }
                ForEach(step.ports ?? [], id: \.self) { port in
                    if port.host > 0, let url = URL(string: "http://" + port.loopback) {
                        if port.lan == true {
                            ForEach(MacInterface.current().filter(\.lan)) { interface in
                                Text(verbatim: "LAN · \(interface.address):\(port.host)").textSelection(.enabled)
                            }
                        }
                        Link(destination: url) { Text(verbatim: "\(port.loopback) → \(port.guest)") }
                    }
                }
            }
            HStack {
                Button("Run files") { NSWorkspace.shared.open(URL(fileURLWithPath: run.directory)) }
                Button("All logs") { operate("logs", run: run) }
                Button("Reset idle timer") { operate("extend", run: run) }
                if run.mode == "stack" && !run.steps.contains(where: { $0.platform == "Tart" }) && run.detail == "Stack ready" {
                    let paused = run.steps.contains { $0.paused == true }
                    Button(paused ? "Resume" : "Pause") { operate(paused ? "resume" : "pause", run: run) }
                }
            }
        }.padding(16).modifier(LibraryGlassSurface())
    }

    private func metrics(_ step: CIStep) -> String {
        var items = [step.paused == true ? "Paused" : step.status]
        if let count = step.imageFindings { items.append("\(count) high or critical") }
        if let healthy = step.healthy { items.append(healthy ? "Healthy" : "Unhealthy") }
        if let used = step.used { items.append("\(used / 1_048_576) MiB") }
        if let cpu = step.cpuMicros { items.append("\(cpu / 1_000_000)s CPU") }
        if let bytes = step.networkBytes { items.append("\(bytes / 1024) KiB network") }
        return items.joined(separator: "  ·  ")
    }

    private func choose(_ template: StackTemplate?, visual: Bool = false) {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        dialog.allowsMultipleSelection = false
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        path = url.resolvingSymlinksInPath().path
        desk.select("stacks")
        file = template == nil ? "" : "compose.yaml"
        branch = ""
        invalidate()
        builder = visual
        if let template {
            draft = visual ? "" : template.yaml
            original = nil
            editing = true
        } else { refresh() }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(path + "/" + file).font(.headline).lineLimit(1).truncationMode(.middle)
            if builder {
                RecipeBuilder(source: $draft, bases: store.machines.filter { $0.isTart && $0.State.lowercased() == "stopped" }.map(\.Name))
                    .onChange(of: draft) { _ in builder = false }
            } else {
                TextEditor(text: $draft).font(.system(.body, design: .monospaced))
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { editing = false }
                Spacer()
                if !builder { Button("Save and preview") { save() }.keyboardShortcut(.defaultAction) }
            }
        }.padding(20).frame(minWidth: 610, minHeight: 460)
    }

    private func document() throws -> URL {
        guard file.range(of: #"\A[.a-zA-Z0-9_-]+\.ya?ml\z"#, options: .regularExpression) != nil else {
            throw ContainerIssue("Choose a YAML filename in this project.")
        }
        let url = URL(fileURLWithPath: path).appendingPathComponent(file)
        guard url.resolvingSymlinksInPath().path == url.path else { throw ContainerIssue("Choose a file without symbolic links.") }
        if FileManager.default.fileExists(atPath: url.path) {
            let metadata = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard metadata.isRegularFile == true, (metadata.fileSize ?? Int.max) <= 65536 else {
                throw ContainerIssue("Choose a regular YAML file under 64 KiB.")
            }
        }
        return url
    }

    private func edit() {
        builder = false
        if file.isEmpty { file = plan?.file ?? "compose.yaml" }
        do {
            let url = try document()
            original = FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : nil
            draft = original ?? StackTemplate.web.yaml
            problem = ""
            editing = true
        } catch { problem = error.localizedDescription }
    }

    private func save() {
        do {
            let url = try document()
            guard draft.utf8.count <= 65536 else { throw ContainerIssue("Keep this file under 64 KiB.") }
            if let original {
                guard try String(contentsOf: url, encoding: .utf8) == original else {
                    throw ContainerIssue("The file changed on disk. Reopen it to review those changes.")
                }
                try draft.write(to: url, atomically: true, encoding: .utf8)
            } else {
                try Data(draft.utf8).write(to: url, options: .withoutOverwriting)
            }
            editing = false
            refresh()
        } catch { problem = error.localizedDescription }
    }

    private func invalidate(keepProfiles: Bool = false) {
        previewID = UUID()
        plan = nil
        if !keepProfiles { profiles = []; profileInput = ""; message = "" }
        build = false
        scan = false
        allowSkills = false
        lan.removeAll()
        observe = ""
        focus = nil
        problem = ""
    }

    private func refresh() {
        profiles = Set(profileInput.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let args = inputs
        invalidate(keepProfiles: true)
        let token = previewID
        Task {
            do {
                let data = try await invoke("plan", args)
                guard token == previewID else { return }
                plan = try JSONDecoder().decode(StackPlan.self, from: data)
            } catch {
                if token == previewID { problem = error.localizedDescription; profiles = [] }
            }
        }
    }

    private func invoke(_ action: String, _ args: [String: Any]) async throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: args)
        return try await CITool.invoke(["stack", action], input: String(decoding: data, as: UTF8.self))
    }

    private func operate(_ action: String, run: CIRun? = nil, service: String = "") {
        var args = inputs
        args["run"] = run?.id
        args["service"] = service
        let long = run == nil
        let key = launchKey
        if action == "up" { allowSkills = false; lan.removeAll(); observe = ""; build = false }
        if long { pendingProjects.insert(key) }
        message = ""
        problem = ""
        Task {
            defer { if long { pendingProjects.remove(key) } }
            do {
                let data = try await invoke(action, args)
                let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                if action == "logs" { logs = result?["log"] as? String }
                else if long && key == launchKey {
                    message = result?["message"] as? String ?? result?["detail"] as? String ?? "Finished"
                    if action == "snapshot" { refresh() }
                }
            } catch { problem = error.localizedDescription }
            await desk.refresh()
        }
    }
}
