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
    static func request<T: Decodable>(_ operation: String, _ input: some Encodable, as: T.Type)
        async throws -> T
    {
        let json = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        let data = try await CITool.invoke(["hub", operation], input: json)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
struct ToolTarget: Identifiable {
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
                    items.append(
                        Self(id: "container:" + id.uuidString, title: spec.name, group: "Containers"))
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
    @State private var reconnect: ToolServer?
    @State private var checks = [String: String]()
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
                    ("studio_gateway", "Local application addresses"),
                    ("studio_mock", "Mock route inventory"),
                    ("studio_buildpacks","Buildpacks builders and project results"),
                    ("studio_kubernetes","Kubernetes CI checks and cleanup"),
                    ("studio_checks", "Recent pipeline outcomes"),
                ]
            )
        ]
            + catalog.servers.map { s in
                (s.name, s.tools.map { (s.name + "__" + $0.name, $0.description) })
            }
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
                if page == "Servers" {
                    Button("Add server…") { adding = true }.buttonStyle(CIActionStyle())
                }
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
            .onChange(of: catalog.servers) { _ in checks = [:] }
            .sheet(isPresented: $adding) {
                ServerForm(catalog: $catalog)
            }
            .sheet(item: $reconnect) { server in
                ServerForm(catalog: $catalog, existing: server)
            }
            .alert(
                confirm == "save" ? "Apply tool access?" : "Remove this entry?",
                isPresented: Binding(get: { !confirm.isEmpty }, set: { if !$0 { confirm = "" } }),
                presenting: confirm
            ) { action in
                Group {
                    Button(
                        action == "save" ? "Save profile" : "Remove",
                        role: action == "save" ? nil : .destructive
                    ) {
                        var data = catalog
                        if action.hasPrefix("server:") {
                            let prefix = String(action.dropFirst(7)) + "__"
                            data.servers.removeAll { "server:" + $0.name == action }
                            for index in data.profiles.indices {
                                data.profiles[index].tools.removeAll { $0.hasPrefix(prefix) }
                            }
                            data.profiles.removeAll { $0.tools.isEmpty }
                        } else if let p = draft {
                            data.profiles.removeAll { $0.id == p.id }
                            if action == "save" { data.profiles.append(p) }
                        }
                        save(data)
                    }
                    Button("Cancel", role: .cancel) {}
                }
            } message: { action in
                if action == "save" {
                    Text(
                        "All processes in an assigned guest can call these tools. An image grant covers every manually launched container using that digest. Local servers run as your Mac user. External tools may modify data or send it off this Mac. Existing guests see tool edits on the next request. Restart after changing a guest’s profile, project or transport."
                    )
                } else {
                    Text("Remove this configuration and revoke associated access? Removing a server removes its tools from every profile and deletes empty profiles. Existing calls may finish.")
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
                Label("\(p.wrappedValue.tools.count) tools", systemImage: "wrench.and.screwdriver")
                    .fixedSize()
                Rectangle().frame(height: 1).opacity(0.55)
                Image(systemName: "slider.horizontal.3").font(.title2).foregroundStyle(.mint)
                Rectangle().frame(height: 1).opacity(0.55)
                Label(
                    "\(p.wrappedValue.targets.count) recipients",
                    systemImage: "rectangle.connected.to.line.below"
                )
                .fixedSize()
            }.font(.headline).padding(18).foregroundStyle(.white).background(
                LinearGradient(
                    colors: [
                        Color(red: 0.09, green: 0.13, blue: 0.23), Color(red: 0.22, green: 0.19, blue: 0.46),
                    ],
                    startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 15))
            Picker("Access", selection: $tab) {
                Text("Tools").tag("Tools")
                Text("Assign access").tag("Assign access")
                Text("Connect").tag("Connect")
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if tab == "Connect" {
                        GuestSetup(
                            profile: p, changed: changed,
                            names: Dictionary(targets.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
                        )
                        .id(p.wrappedValue.id)
                    } else if tab == "Tools" {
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
                        ForEach(
                            p.wrappedValue.targets.filter { id in !targets.contains { $0.id == id } }, id: \.self
                        ) {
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
    private func matches(_ text: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            text.localizedCaseInsensitiveContains(String($0))
        }
    }
    private func test(_ server: ToolServer) {
        busy = true
        checks[server.id] = "Checking tools…"
        Task {
            defer { busy = false }
            do {
                let tools = try await HubCommand.request("inspect", server, as: [ToolDefinition].self)
                let missing = server.tools.filter { !tools.contains($0) }
                let added = tools.filter { !server.tools.contains($0) }
                checks[server.id] =
                    missing.isEmpty && added.isEmpty
                    ? "Connected · \(tools.count) tools match the saved definitions."
                    : "\(missing.count) changed or missing · \(added.count) new or updated. Remove and add again to review changes."
            } catch { checks[server.id] = error.localizedDescription }
        }
    }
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
                Label("Kiln · 5 built-in tools", systemImage: "app.connected.to.app.below.fill").font(
                    .headline)
                Text(
                    "Add a trusted local executable or HTTPS endpoint. Assign individual tools in Profiles. Testing starts a session and lists tools without calling them."
                ).foregroundStyle(.secondary)
                ForEach(
                    catalog.servers.filter {
                        matches(
                            [$0.name, $0.path, $0.tools.map(\.name).joined(separator: " ")].joined(separator: " ")
                        )
                    }
                ) { server in
                    Divider()
                    HStack {
                        Label(server.name, systemImage: server.isHTTPS ? "network" : "terminal").font(.headline)
                        Spacer()
                        Button("Test connection") { test(server) }
                        if server.credential != nil { Button("Reconnect…") { reconnect = server } }
                        Button("Remove…", role: .destructive) { confirm = "server:" + server.name }
                    }
                    Text(server.path).textSelection(.enabled)
                    if let result = checks[server.id] {
                        Text(result).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    ForEach(server.tools) { tool in
                        DisclosureGroup(tool.name) {
                            Text(tool.schema).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                Text("Detach a server’s tools from all profiles before removing it.").font(.caption)
                    .foregroundStyle(
                        .secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private var activity: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if audit.isEmpty {
                    Text(
                        "Approved tool calls will appear here. Arguments and results stay out of this history.")
                }
                ForEach(
                    audit.indices.filter {
                        matches(
                            [
                                audit[$0].profile, audit[$0].tool, recipient(audit[$0].target), audit[$0].target,
                                audit[$0].ok ? "success" : "failed",
                            ].joined(separator: " "))
                    }, id: \.self
                ) { i in
                    let row = audit[i]
                    HStack {
                        Image(systemName: row.ok ? "checkmark.circle" : "exclamationmark.triangle")
                            .foregroundStyle(
                                row.ok ? Color.green : .orange)
                        VStack(alignment: .leading) {
                            Text(row.tool).font(.body.monospaced())
                            Text(row.profile + " · " + recipient(row.target)).foregroundStyle(.secondary)
                                .lineLimit(1)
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
    private func recipient(_ id: String) -> String { targets.first { $0.id == id }?.title ?? id }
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
                        title: $0.reference + " · " + $0.architecture.title + " · "
                            + String($0.digest.prefix(17)),
                        group: "Image defaults")
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func load() async {
        busy = true
        defer {
            loaded = true
            busy = false
        }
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
            let response = try await HubCommand.request(
                "read", [:] as [String: String], as: CatalogResponse.self)
            catalog = response.data
            draft = catalog.profiles.first { $0.id == draft?.id } ?? catalog.profiles.first
            checks = [:]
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
                let removed = catalog.servers.filter { $0.credential != nil && !data.servers.contains($0) }
                catalog = try await HubCommand.request("save", data, as: ToolCatalog.self)
                checks = [:]
                draft = catalog.profiles.first { $0.id == draft?.id } ?? catalog.profiles.first
                error = ""
                for server in removed {
                    do {
                        _ = try await HubCommand.request(
                            "forget-credential", ["server": server], as: [String: String].self)
                    } catch {
                        self.error =
                            "Server removed. Check Keychain Access for its remaining Kiln MCP credential."
                    }
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct GuestSetup: View {
    @Binding var profile: ToolProfile
    let changed: Bool
    let names: [String: String]
    @State private var guest = "Container"
    @State private var selected = ""
    @State private var result = ""
    @State private var busy = false
    @State private var copied = ""
    private var directory: String {
        switch guest {
        case "Container": return "/studio-mcp"
        case "macOS VM": return "'/Volumes/My Shared Files/StudioMCP'"
        default: return "\"$PWD\""
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Check access on this Mac", systemImage: "checkmark.shield").font(.headline)
            if profile.targets.isEmpty {
                Text("Choose a recipient in Assign access, then save this profile.")
            } else {
                let target = profile.targets.contains(selected) ? selected : profile.targets[0]
                HStack {
                    Picker(
                        "Recipient",
                        selection: Binding(
                            get: { target },
                            set: {
                                selected = $0
                                result = ""
                            })
                    ) {
                        ForEach(profile.targets, id: \.self) { id in Text(names[id] ?? id).tag(id) }
                    }.labelsHidden().disabled(busy)
                    Button(busy ? "Testing…" : "Test access") { test(target) }.disabled(changed || busy)
                }
                Text(
                    changed
                        ? "Save your changes before testing."
                        : result.isEmpty
                            ? "Checks the saved assignment and lists server tools. Test the guest separately below."
                            : result
                )
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Divider()
            Toggle(
                "Also offer Streamable HTTP",
                isOn: Binding(
                    get: { profile.guestHTTP == true }, set: { profile.guestHTTP = $0 ? true : nil }
                )
            ).toggleStyle(.switch)
            Text(
                "Optional for guests using shared networking. Adds a private URL and per-boot token. Restart after changing this setting."
            )
            .foregroundStyle(.secondary)
            Label("Inside an assigned guest", systemImage: "terminal").font(.headline)
            Picker("Guest", selection: $guest) {
                ForEach(["Container", "macOS VM", "Linux VM"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            Text(
                "Start the guest from Kiln. "
                    + (guest == "Linux VM" ? "Mount the Tart share and cd into StudioMCP. " : "")
                    + "Run once to connect installed Codex and Claude Code CLIs, then start a new chat. Existing entries are preserved."
            )
            command("sh \(directory)/connect.sh")
            Text("List available tools").font(.headline)
            let adapter =
                profile.guestHTTP == true
                ? "sh \(directory)/relay.sh" : "python3 -I -B \(directory)/studio.py"
            command("echo '{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}' | " + adapter)
            Text(
                profile.guestHTTP == true
                    ? "Use curl for the HTTP test. For other clients, use the URL in endpoint and the bearer in token from this folder. Both change at boot. Keep them private."
                    : "Requires Python 3.9+ and a writable share. Other stdio clients can run " + adapter
            )
            .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
        }.fixedSize(horizontal: false, vertical: true)
            .onChange(of: changed) { _ in result = "" }
    }
    private func command(_ line: String) -> some View {
        HStack {
            Text(line).font(.callout.monospaced()).textSelection(.enabled)
            Spacer()
            Button(copied == line ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line, forType: .string)
                copied = line
            }.controlSize(.small)
        }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }
    private func test(_ target: String) {
        busy = true
        result = ""
        Task {
            defer { busy = false }
            do {
                let tools = try await HubCommand.request(
                    "probe", ["profile": profile.id, "target": target], as: [String].self)
                result = "Available · " + tools.joined(separator: ", ")
            } catch { result = error.localizedDescription }
        }
    }
}

private struct ServerForm: View {
    private struct Authorization: Encodable {
        var revision: String
        var server: ToolServer
        var token: String
    }
    @Binding var catalog: ToolCatalog
    var existing: ToolServer?
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var path = ""
    @State private var url = ""
    @State private var args = ""
    @State private var https = false
    @State private var auth = "none"
    @State private var credential = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    @State private var token = ""
    @State private var issuer = ""
    @State private var client = ""
    @State private var error = ""
    @State private var busy = false
    @State private var inspected: ToolServer?
    private var server: ToolServer {
        if let existing { return existing }
        var value = ToolServer(
            name: name, path: https ? url : path,
            args: https ? [] : args.components(separatedBy: "\n").filter { !$0.isEmpty }, tools: [])
        if https && auth != "none" {
            value.auth = auth
            value.credential = credential
            if auth == "oauth" {
                value.clientID = client
                if !issuer.isEmpty { value.issuer = issuer }
            }
        }
        return value
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "Connect an MCP server" : "Reconnect \(server.name)").font(
                .title2.bold())
            if let existing {
                Text(existing.path).textSelection(.enabled)
            } else {
                Picker("Transport", selection: $https) {
                    Text("Local · stdio").tag(false)
                    Text("Remote · HTTPS").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                TextField("Server ID · short lowercase name", text: $name)
                if https {
                    TextField("https://example.com/mcp", text: $url)
                    Picker("Authentication", selection: $auth) {
                        Text("None").tag("none")
                        Text("Bearer token").tag("bearer")
                        Text("OAuth · PKCE").tag("oauth")
                    }
                    if auth == "oauth" {
                        TextField("Registered public client ID", text: $client)
                        TextField("Issuer URL · defaults to server origin", text: $issuer)
                    }
                } else {
                    HStack {
                        TextField("Absolute executable path", text: $path)
                        Button("Browse…") {
                            let panel = NSOpenPanel()
                            if panel.runModal() == .OK { path = panel.url?.path ?? "" }
                        }
                    }
                    Text("Arguments · One per line, no credentials").font(.headline)
                    TextEditor(text: $args).font(.body.monospaced()).frame(height: 70)
                }
            }
            if server.auth == "bearer" { SecureField("Bearer token", text: $token) }
            if server.auth == "oauth" {
                Text(
                    "Sign in through your browser. The provider must allow a loopback callback with a dynamic port."
                )
            }
            Text(
                (existing != nil || https)
                    ? "Only connect trusted public HTTPS servers. Kiln lists tools before saving. Access tokens stay in your Mac’s Keychain. Assign tools separately in Profiles."
                    : "Inspection runs this executable as your Mac user. Only run trusted software. Arguments are saved as plain text."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let inspected { Text(inspected.tools.map(\.name).joined(separator: ", ")).lineLimit(4) }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }
                Button(button) { connect(server) }.keyboardShortcut(.defaultAction)
                    .disabled(
                        server.name.isEmpty || server.path.isEmpty
                            || (existing == nil && (https ? !server.isHTTPS : !server.path.hasPrefix("/")))
                            || (server.auth == "bearer" && token.isEmpty)
                            || (server.auth == "oauth" && server.clientID?.isEmpty != false)
                    )
            }
        }.textFieldStyle(.roundedBorder).frame(width: 480).padding(22).disabled(busy)
            .interactiveDismissDisabled(busy)
            .onChange(of: server) { _ in
                token = ""
                inspected = nil
                error = ""
            }
    }
    private var button: String {
        if busy { return "Connecting…" }
        if existing != nil { return "Reconnect" }
        if let inspected { return "Add \(inspected.tools.count) tools" }
        if server.auth == "oauth" { return "Sign in and add…" }
        if server.auth == "bearer" { return "Test and add" }
        return "Inspect tools"
    }
    private func connect(_ server: ToolServer) {
        busy = true
        error = ""
        Task {
            defer {
                busy = false
                token = ""
            }
            do {
                if server.credential != nil {
                    let input = Authorization(revision: catalog.revision, server: server, token: token)
                    catalog = try await HubCommand.request("authorize", input, as: ToolCatalog.self)
                } else if let inspected {
                    var updated = catalog
                    updated.servers.append(inspected)
                    catalog = try await HubCommand.request("save", updated, as: ToolCatalog.self)
                } else {
                    var result = server
                    result.tools = try await HubCommand.request("inspect", server, as: [ToolDefinition].self)
                    inspected = result
                    return
                }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
