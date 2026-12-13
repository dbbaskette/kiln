import SwiftUI

private struct ToolAudit: Decodable {
    let at: Double
    let target, profile, tool: String
    let ok: Bool
    let ms: Int
}
private struct CatalogResponse: Decodable {
    let data: ToolCatalog
    let audit: [ToolAudit]
}
struct HubCommand {
    static func request<T: Decodable>(_ operation: String, _ input: some Encodable, as: T.Type) async throws -> T {
        let json = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        let data = try await CITool.invoke(["hub", operation], input: json)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
private struct ToolTarget: Identifiable {
    let id, title, group: String
    static func guestTargets() -> [Self] {
        var items = [Self]()
        let fm = FileManager.default
        if let dirs = try? fm.contentsOfDirectory(
            at: CloneInference.vmRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        {
            for f in dirs where fm.fileExists(atPath: f.appendingPathComponent("config.json").path) {
                if let id = ToolCatalog.vm(f) {
                    items.append(Self(id: id, title: f.lastPathComponent, group: "Tart VMs"))
                }
            }
        }
        let paths = ContainerPaths.standard
        if let dirs = try? fm.contentsOfDirectory(at: paths.machines, includingPropertiesForKeys: nil) {
            for f in dirs where !fm.fileExists(atPath: f.appendingPathComponent("ci-owner").path) {
                if let id = UUID(uuidString: f.lastPathComponent), id != ContainerSpec.registryID,
                    let spec = try? paths.read(id)
                {
                    items.append(Self(id: "container:" + id.uuidString, title: spec.name, group: "Containers"))
                }
            }
        }
        return items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

struct ToolProfiles: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @State private var catalog = ToolCatalog()
    @State private var audit = [ToolAudit]()
    @State private var draft: ToolProfile?
    @State private var guests = [ToolTarget]()
    @State private var images = [ToolTarget]()
    @State private var page = "Profiles"
    @State private var adding = false
    @State private var busy = false
    @State private var loaded = false
    @State private var error = ""
    @State private var confirm = ""
    @State private var tab = "Tools"
    @State private var imagesBusy = false
    private var targets: [ToolTarget] {
        [
            .init(id: "agent:codex", title: "Codex", group: "Agents"),
            .init(id: "agent:claude", title: "Claude Code", group: "Agents"),
        ] + guests + images
    }
    private var changed: Bool {
        guard let draft else { return false }
        return !catalog.profiles.contains(draft)
    }
    private var groups: [(String, [(String, String)])] {
        [
            (
                "Kiln",
                [
                    ("studio_observe", "Request timings and guest memory"),
                    ("studio_detective", "Failed checks and replay evidence"),
                    ("studio_gateway", "Local application addresses"), ("studio_mock", "Mock route inventory"),
                    ("studio_checks", "Recent pipeline outcomes"),
                ]
            )
        ] + catalog.servers.map { s in (s.name, s.tools.map { (s.name + "__" + $0.name, $0.description) }) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("MCP tools").font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                Picker("View", selection: $page) {
                    ForEach(["Profiles", "Servers", "Activity"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 248).disabled(changed)
                Button {
                    Task { await load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Refresh").disabled(changed)
                if page == "Servers" { Button("Add server…") { adding = true }.buttonStyle(CIActionStyle()) }
                if page == "Profiles" {
                    Button("New profile") { newProfile() }.buttonStyle(CIActionStyle()).disabled(
                        changed || desk.snapshot.projects.isEmpty)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if page == "Activity" {
                activity
            } else if page == "Servers" {
                servers
            } else if let current = draft {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Access profiles").font(.headline)
                        ScrollView {
                            ForEach(catalog.profiles) { p in
                                Button {
                                    draft = p
                                    tab = "Tools"
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Label(p.name, systemImage: "switch.2").font(.headline)
                                        Text(
                                            "\(p.tools.count) tools · \(p.targets.count) \(p.targets.count == 1 ? "recipient" : "recipients")"
                                        ).font(.caption)
                                            .foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                        .background(
                                            current.id == p.id ? LibraryTheme.berry.opacity(0.15) : .clear,
                                            in: RoundedRectangle(cornerRadius: 12))
                                }.buttonStyle(.plain).disabled(changed)
                            }
                        }
                        Button("Guest setup…") { confirm = "help" }.buttonStyle(.link)
                    }.frame(width: 162)
                    Divider()
                    editor(Binding(get: { draft ?? current }, set: { draft = $0 }))
                }
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "switch.2").font(.system(size: 52)).foregroundStyle(LibraryTheme.berry)
                    Text("Choose who can use each tool").font(.title2.bold())
                    Text(
                        "Start with a project. Pick the tools its agents and guests can call, then review the recipients."
                    ).frame(maxWidth: 376).multilineTextAlignment(.center)
                    if desk.snapshot.projects.isEmpty {
                        Button("Add project…") { desk.add() }
                    } else {
                        Button("Create a profile") { newProfile() }.buttonStyle(CIActionStyle())
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(LibraryGlassSurface())
            }
        }.disabled(busy).onChange(of: changed) { desk.unsaved = $0 ? "MCP profile" : nil }
            .onDisappear { desk.unsaved = nil }
            .task { await load() }
            .sheet(isPresented: $adding) {
                ServerForm { server in
                    var data = catalog
                    data.servers.append(server)
                    save(data)
                }
            }
            .alert(
                confirm == "help" ? "Connect a guest" : confirm == "save" ? "Apply tool access?" : "Remove this entry?",
                isPresented: Binding(get: { !confirm.isEmpty }, set: { if !$0 { confirm = "" } }), presenting: confirm
            ) { action in
                if action == "help" {
                    Button("OK", role: .cancel) {}
                } else {
                    Button(action == "save" ? "Save profile" : "Remove", role: action == "save" ? nil : .destructive) {
                        var data = catalog
                        if action.hasPrefix("server:") {
                            data.servers.removeAll { "server:" + $0.name == action }
                        } else if let p = draft {
                            data.profiles.removeAll { $0.id == p.id }
                            if action == "save" { data.profiles.append(p) }
                        }
                        save(data)
                    }
                    Button("Cancel", role: .cancel) {}
                }
            } message: { action in
                if action == "help" {
                    Text(
                        "Start the assigned guest from Kiln. Use python3 with /studio-mcp/studio.py in Linux containers or /Volumes/My Shared Files/StudioMCP/studio.py on a Mac guest. Linux VMs use the StudioMCP folder on the Tart share. The guest needs Python 3.9 or newer and write access to the folder."
                    )
                } else if action == "save" {
                    Text(
                        "All processes in an assigned guest can call these tools. An image grant covers every manually launched container using that digest. External tools run as your Mac user and may change files or services. Only approve trusted tools. Saving changes disconnects existing guest sessions. Restart assigned guests to reconnect."
                    )
                } else {
                    Text("Remove this configuration and revoke associated access? Existing calls may finish.")
                }
            }
    }
    private func newProfile() {
        draft = ToolProfile(
            name: "New profile", project: desk.studioProject?.id ?? "", targets: [],
            tools: ["studio_checks"])
        tab = "Tools"
    }
    @ViewBuilder private func editor(_ p: Binding<ToolProfile>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Profile name", text: p.name).font(.title2.bold()).textFieldStyle(.plain)
                Picker("Project", selection: p.project) {
                    ForEach(desk.snapshot.projects) { proj in Text(proj.name).tag(proj.id) }
                }.frame(maxWidth: 230)
            }
            HStack(spacing: 10) {
                Label("\(p.wrappedValue.tools.count) tools", systemImage: "wrench.and.screwdriver").fixedSize()
                Rectangle().frame(height: 1).opacity(0.55)
                Image(systemName: "slider.horizontal.3").font(.title2).foregroundStyle(.mint)
                Rectangle().frame(height: 1).opacity(0.55)
                Label("\(p.wrappedValue.targets.count) recipients", systemImage: "rectangle.connected.to.line.below")
                    .fixedSize()
            }.font(.headline).padding(18).foregroundStyle(.white).background(
                LinearGradient(
                    colors: [Color(red: 0.09, green: 0.13, blue: 0.23), Color(red: 0.22, green: 0.19, blue: 0.46)],
                    startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 15))
            Picker("Access", selection: $tab) {
                Text("Tools").tag("Tools")
                Text("Assign access").tag("Assign access")
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if tab == "Tools" {
                        ForEach(groups.indices, id: \.self) { i in
                            let group = groups[i]
                            Text(group.0).font(.headline)
                            ForEach(group.1.filter { matches($0.0 + " " + $0.1) }, id: \.0) { pair in
                                Toggle(isOn: member(p.tools, pair.0)) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(pair.0).font(.body.monospaced()).textSelection(.enabled)
                                        Text(pair.1).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.toggleStyle(.switch).controlSize(.small)
                                Divider()
                            }
                        }
                    } else {
                        Text(
                            "Connected chats can use all profiles assigned to that client. Managed workers receive the profile for this project. Container assignments take precedence over image defaults."
                        ).foregroundStyle(.secondary)
                        ForEach(["Agents", "Tart VMs", "Containers", "Image defaults"], id: \.self) { group in
                            let rows = targets.filter { $0.group == group && matches($0.title) }
                            if !rows.isEmpty || group == "Image defaults" {
                                Text(group).font(.headline)
                                ForEach(rows) { target in
                                    Toggle(target.title, isOn: member(p.targets, target.id)).help(target.id)
                                }
                                if group == "Image defaults" {
                                    Button(imagesBusy ? "Reading images…" : "Load local images") { loadImages() }
                                        .disabled(imagesBusy)
                                }
                            }
                        }
                        ForEach(p.wrappedValue.targets.filter { id in !targets.contains { $0.id == id } }, id: \.self) {
                            key in
                            Toggle("Saved · " + key, isOn: member(p.targets, key)).lineLimit(2)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
            }
            HStack {
                if catalog.profiles.contains(where: { $0.id == p.wrappedValue.id }) {
                    Button("Delete…", role: .destructive) { confirm = "delete" }
                }
                Spacer()
                if changed {
                    Button("Discard") {
                        draft = catalog.profiles.first { $0.id == p.wrappedValue.id } ?? catalog.profiles.first
                        error = ""
                    }
                }
                Button("Save profile…") { confirm = "save" }.buttonStyle(CIActionStyle()).disabled(
                    !changed || p.wrappedValue.tools.isEmpty)
            }
        }
    }
    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedCaseInsensitiveContains(query) }
    private func member(_ list: Binding<[String]>, _ key: String) -> Binding<Bool> {
        Binding(
            get: { list.wrappedValue.contains(key) },
            set: { on in
                list.wrappedValue = list.wrappedValue.filter { $0 != key } + (on ? [key] : [])
            })
    }
    private var servers: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label("Kiln · 5 built-in tools", systemImage: "app.connected.to.app.below.fill").font(.headline)
                Text(
                    "Add a trusted stdio executable to make its tools available for selection. Each call starts a fresh process. Server arguments are stored locally in plain text. Keep credentials out of them."
                ).foregroundStyle(.secondary)
                ForEach(catalog.servers) { server in
                    Divider()
                    HStack {
                        Text(server.name).font(.headline)
                        Spacer()
                        Button("Remove…", role: .destructive) { confirm = "server:" + server.name }
                            .disabled(
                                catalog.profiles.contains { p in p.tools.contains { $0.hasPrefix(server.name + "__") } }
                            )
                    }
                    Text(server.path).textSelection(.enabled)
                    ForEach(server.tools) { tool in
                        DisclosureGroup(tool.name) {
                            Text(tool.schema).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                Text("Detach a server’s tools from all profiles before removing it.").font(.caption).foregroundStyle(
                    .secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var activity: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if audit.isEmpty {
                    Text("Approved tool calls will appear here. Arguments and results stay out of this history.")
                }
                ForEach(audit.indices, id: \.self) { i in
                    let row = audit[i]
                    HStack {
                        Image(systemName: row.ok ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(
                            row.ok ? Color.green : .orange)
                        VStack(alignment: .leading) {
                            Text(row.tool).font(.body.monospaced())
                            Text(row.profile + " · " + row.target).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text("\(row.ms) ms")
                        Text(Date(timeIntervalSince1970: row.at), style: .time)
                    }
                    Divider()
                }
            }
        }
    }
    private func loadImages() {
        imagesBusy = true
        Task {
            defer { imagesBusy = false }
            do {
                let list = try await Task.detached { try ContainerRuntime.images(["list"]) }.value
                var seen = Set<String>()
                images = list.filter { seen.insert($0.digest).inserted }.map {
                    .init(
                        id: "image:" + $0.digest,
                        title: $0.reference + " · " + $0.architecture.title + " · " + String($0.digest.prefix(17)),
                        group: "Image defaults")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func load() async {
        defer { loaded = true }
        if desk.preview {
            let p = ToolProfile(
                name: "API diagnostics", project: desk.snapshot.projects.first?.id ?? "",
                targets: ["agent:codex", "agent:claude", "vm:demo"],
                tools: ["studio_observe", "studio_detective", "studio_gateway", "studio_checks"])
            draft = p
            catalog.profiles = [
                p,
                .init(
                    name: "Checkout fixtures", project: p.project, targets: ["container:demo"],
                    tools: ["studio_mock", "studio_checks"]),
            ]
            return
        }
        do {
            let response = try await HubCommand.request("read", [:] as [String: String], as: CatalogResponse.self)
            catalog = response.data
            draft = catalog.profiles.first
            audit = response.audit
            guests = await Task.detached { ToolTarget.guestTargets() }.value
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    private func save(_ data: ToolCatalog) {
        guard !desk.preview else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                catalog = try await HubCommand.request("save", data, as: ToolCatalog.self)
                draft = catalog.profiles.first { $0.id == draft?.id } ?? catalog.profiles.first
                error = ""
            } catch { self.error = error.localizedDescription }
        }
    }
}
private struct ServerForm: View {
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var path = ""
    @State private var args = ""
    @State private var error = ""
    @State private var busy = false
    @State private var inspected: ToolServer?
    let add: (ToolServer) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect a local MCP server").font(.title2.bold())
            Text(
                "Inspect starts this executable as your Mac user. Only run trusted software. Use a short lowercase ID and one argument per line."
            ).fixedSize(horizontal: false, vertical: true)
            TextField("Server ID", text: $name)
            HStack {
                TextField("Absolute executable path", text: $path)
                Button("Browse…") {
                    let panel = NSOpenPanel()
                    if panel.runModal() == .OK { path = panel.url?.path ?? "" }
                }
            }
            Text("Arguments · No credentials").font(.headline)
            TextEditor(text: $args).font(.body.monospaced()).frame(height: 70)
            if let inspected { Text(inspected.tools.map(\.name).joined(separator: ", ")).lineLimit(4) }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                let server = ToolServer(
                    name: name, path: path, args: args.components(separatedBy: "\n").filter { !$0.isEmpty }, tools: [])
                if let previous = inspected,
                    previous.name == server.name && previous.path == server.path && previous.args == server.args
                {
                    Button("Add \(previous.tools.count) tools") {
                        add(previous)
                        dismiss()
                    }.keyboardShortcut(.defaultAction)
                } else {
                    Button(busy ? "Inspecting…" : "Run and inspect…") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                var result = server
                                result.tools = try await HubCommand.request(
                                    "inspect", server, as: [ToolDefinition].self)
                                inspected = result
                                error = ""
                            } catch { self.error = error.localizedDescription }
                        }
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }.textFieldStyle(.roundedBorder).frame(width: 480).padding(22).disabled(busy)
    }
}
