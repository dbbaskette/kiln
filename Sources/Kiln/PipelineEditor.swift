import SwiftUI

struct PipelineEditor: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var desk: CIDesk
    let project: CIProject
    @State private var text: String
    @State private var security: String
    @State private var cache: Bool
    @State private var advanced = false
    @State private var confirmReplace = false
    @State private var base: String
    @State private var linuxBase: String
    @State private var ready = Set<String>()

    init(desk: CIDesk, project: CIProject) {
        self.desk = desk
        self.project = project
        var config = project.settings
        _security = State(initialValue: config.removeValue(forKey: "security") as? String ?? "off")
        _cache = State(initialValue: config.removeValue(forKey: "cache") as? Bool ?? true)
        _base = State(initialValue: config.removeValue(forKey: "base") as? String ?? "")
        _linuxBase = State(initialValue: config.removeValue(forKey: "linuxBase") as? String ?? "")
        _text = State(initialValue: Self.format(config))
    }

    static func format(_ config: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func update(_ body: (inout [String: Any]) -> Void) {
        guard var config = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            desk.editingError = "Fix the JSON before continuing."
            return
        }
        desk.editingError = nil
        body(&config)
        text = Self.format(config)
    }

    private var config: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private var steps: [[String: Any]] { config?["steps"] as? [[String: Any]] ?? [] }

    private func field(_ index: Int, _ key: String, _ fallback: String = "") -> Binding<String> {
        Binding(get: {
            guard steps.indices.contains(index) else { return fallback }
            return steps[index][key] as? String ?? fallback
        }, set: { value in
            update { settings in
                var array = steps
                guard array.indices.contains(index) else { return }
                if key == "platform" {
                    if Self.isVM(value) {
                        for field in ["image", "cpus", "memory", "secrets"] { array[index].removeValue(forKey: field) }
                    } else if array[index]["image"] == nil { array[index]["image"] = "alpine:3.22" }
                }
                array[index][key] = value
                settings["steps"] = array
            }
        })
    }

    private func secrets(_ index:Int) -> Binding<[SecretBinding]> {
        Binding(get:{
            guard steps.indices.contains(index),let fields=steps[index]["secrets"] as? [String:Any] else {return []}
            return fields.keys.sorted().compactMap{key in
                if let ref=fields[key] as? String {return SecretBinding(key:key,reference:ref,file:false)}
                guard let item=fields[key] as? [String:String], let ref=item["ref"] else {return nil}
                return SecretBinding(key:key,reference:ref,file:item["delivery"] != "env")
            }
        },set:{ values in
            update { settings in
                var array=steps
                guard array.indices.contains(index) else{return}
                var fields=[String:[String:String]]()
                for b in values {
                    guard fields[b.key]==nil else {desk.editingError="Choose a unique variable name.";return}
                    fields[b.key]=["ref":b.reference,"delivery":b.file ? "file":"env"]
                }
                if fields.isEmpty {array[index].removeValue(forKey:"secrets")}
                else {array[index]["secrets"]=fields}
                settings["steps"]=array
            }
        })
    }

    private var checks: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let services = config?["services"] as? [String: Any], !services.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Disposable service containers").font(.headline)
                        ForEach(services.keys.sorted(), id: \.self) { name in
                            let image = (services[name] as? [String: Any])?["image"] as? String
                            Button {
                                update { settings in settings["services"] = services.filter { $0.key != name } }
                            } label: { Label(image.map { name + " · " + $0 } ?? name, systemImage: "xmark.circle") }
                                .help("Remove \(name)")
                        }
                        if services["postgres"] != nil {
                            Text("Connect with PGHOST, PGPORT, PGDATABASE, PGUSER and PGPASSWORD. Kiln removes the database after the run.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                ForEach(steps.indices, id: \.self) { i in
                    let guest = steps[i]["guest"] != nil
                    let kubernetes = steps[i]["platform"] as? String == "kubernetes"
                    let stack = steps[i]["platform"] as? String == "stack"
                    VStack(spacing: 6) {
                        HStack {
                            TextField("Step name", text: field(i, "name")).fontWeight(.semibold)
                            Picker("Platform", selection: field(i, "platform", "arm64")) {
                                Text("Linux ARM64").tag("arm64")
                                Text("Linux AMD64").tag("amd64")
                                Text("Linux VM").tag("linux-vm")
                                Text("macOS VM").tag("macos")
                                if kubernetes { Text("Kubernetes").tag("kubernetes") }
                                if stack { Text("Stack").tag("stack") }
                            }.labelsHidden().frame(width: 128).disabled(guest || stack || kubernetes)
                            Picker("Run starting with", selection: field(i, "when", "quick")) {
                                Text("Quick +").tag("quick")
                                Text("Full +").tag("full")
                                Text("Release").tag("release")
                            }.labelsHidden().frame(width: 100)
                            Button {
                                update { settings in
                                    var array = steps
                                    array.remove(at: i)
                                    settings["steps"] = array
                                }
                            } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).help("Remove check")
                        }
                        if kubernetes {
                            HStack {
                                TextField("Manifest or chart",text:field(i,steps[i]["chart"] == nil ? "manifest":"chart"))
                                TextField("Job name",text:field(i,"job"))
                            }
                            Text("Uses \(steps[i]["driver"] as? String ?? "kind"). Configure versions, Helm or a trusted namespace in Advanced.").font(.caption).foregroundStyle(.secondary)
                        } else if stack {
                            TextField("Compose file", text: field(i, "file"))
                            Text("Use a prebuilt stack with x-kiln.lifecycle.exitFrom. Add approved test bases in Advanced.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if !Self.isVM(steps[i]["platform"] as? String) {
                            TextField("Linux image", text: field(i, "image"))
                            DisclosureGroup("Secrets · "+String(secrets(i).wrappedValue.count)) {
                                SecretBindingsEditor(bindings:secrets(i),grant:.init(scope:"ci",target:project.id,label:project.name))
                                Text("Grant Agent CI separately in Kiln Secrets for managed tasks.").font(.caption)
                            }
                        }
                        if !stack && !kubernetes, let services = config?["services"] as? [String: Any], !services.isEmpty {
                            Toggle("Connect disposable services", isOn: Binding(get: {
                                steps.indices.contains(i) && (steps[i]["services"] as? Bool ?? true)
                            }, set: { enabled in
                                update { settings in
                                    var array = steps
                                    guard array.indices.contains(i) else { return }
                                    array[i]["services"] = enabled
                                    settings["steps"] = array
                                }
                            })).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !stack && !kubernetes { TextField(guest ? "Relative guest script" : "Command in guest",
                                  text: field(i, guest ? "guest" : "run"), axis: .vertical)
                            .lineLimit(1...5).font(.system(.callout, design: .monospaced)) }
                    }.textFieldStyle(.roundedBorder).padding(.horizontal, 2)
                    Divider()
                }
            }.padding(.trailing, 8)
        }
    }


    private static func isVM(_ value: String?) -> Bool {
        value == "macos" || value == "linux-vm"
    }

    private func baseRow(_ title: String, os: String, selection: Binding<String>) -> some View {
        let candidates = store.cloneSources.filter { $0.State.lowercased() == "stopped" && store.operatingSystems[$0.Name] == os }
        return HStack {
            Label(title, systemImage: "desktopcomputer").frame(width: 84, alignment: .leading)
            TextField("Stopped base", text: selection).textFieldStyle(.roundedBorder)
            if ready.contains(selection.wrappedValue) {
                Label("CI Ready", systemImage: "checkmark.seal.fill").foregroundStyle(LibraryTheme.mint)
            }
            Menu("Choose base") {
                ForEach(candidates) { vm in
                    Button((ready.contains(vm.Name) ? "✓ " : "") + store.sourceLabel(vm)) { selection.wrappedValue = vm.Name }
                }
            }.fixedSize()
        }.help("A temporary APFS clone shares unchanged blocks and is removed after the check.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label(project.generated == true ? "Review generated pipeline" : "Edit pipeline",
                      systemImage: project.generated == true ? "wand.and.stars" : "slider.horizontal.3").font(.title2.bold())
                Spacer()
                Text(project.name).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(project.path + "/.kiln-ci.yml").lineLimit(1).truncationMode(.middle)
                .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            if let notes = project.notes, !notes.isEmpty {
                Text(notes.joined(separator: " ")).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                ForEach(["quick", "full", "release"], id: \.self) { mode in
                    let count = steps.filter { ($0["when"] as? String ?? "quick") == mode }.count
                    Label(mode.capitalized + " · " + String(count), systemImage: mode == "quick" ? "bolt" : mode == "full" ? "checkmark.circle" : "shippingbox")
                        .font(.callout.weight(.medium))
                }
                Spacer()
                Text("Each stage includes earlier checks").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Trivy security scan", selection: $security) {
                Text("Off").tag("off")
                Text("Report").tag("report")
                Text("Block new").tag("block-new")
                Text("Block all").tag("block")
            }.pickerStyle(.segmented)
            Text("When enabled, Trivy scans before Full and Release. Report keeps the build running.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Cache dependencies and allow Package Library access", isOn: $cache)
                .help("View shared downloads in Manage → Package Library. Other dependency caches are scoped to this project.")
            if steps.contains(where: { $0["platform"] as? String == "macos" }) {
                baseRow("macOS", os: "darwin", selection: $base)
            }
            if steps.contains(where: { $0["platform"] as? String == "linux-vm" }) {
                baseRow("Linux", os: "linux", selection: $linuxBase)
            }
            Divider()
            HStack {
                Picker("Editor", selection: $advanced) {
                    Text("Checks").tag(false)
                    Text("Advanced").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 175)
                Spacer()
                Menu("Add step") {
                    Button("Linux ARM64") { step("arm64", "quick") }
                    Button("Linux AMD64") { step("amd64", "quick") }
                    Button("Linux VM") { step("linux-vm", "quick") }
                    Button("macOS VM") { step("macos", "full") }
                    Button("Compose integration check") { step("stack", "full") }
                    Button("Kubernetes Job") { step("kubernetes","full") }
                    Button("Release check") { step("macos", "release") }
                }.fixedSize()
                Menu("Add service") {
                    Menu("PostgreSQL") {
                        Button("PostgreSQL 17") { service("postgres", "postgres:17", 5432) }
                        Button("PostgreSQL 16") { service("postgres", "postgres:16", 5432) }
                        Button("PostgreSQL 17 with pgvector") { service("postgres", "pgvector/pgvector:pg17", 5432) }
                        Button("PostgreSQL 16 with pgvector") { service("postgres", "pgvector/pgvector:pg16", 5432) }
                    }.disabled((config?["services"] as? [String: Any])?["postgres"] != nil)
                    Button("Valkey") { service("valkey", "valkey/valkey:9-alpine", 6379) }
                    Button("Redis") { service("redis", "redis:8-alpine", 6379) }
                    Button("MySQL") { service("mysql", "mysql:8.4", 3306, memory: 1024) }
                    Button("MariaDB") { service("mariadb", "mariadb:11", 3306, memory: 1024) }
                    Button("MongoDB") { service("mongodb", "mongo:8", 27017, memory: 1024, userKey: "MONGO_INITDB_ROOT_USERNAME") }
                    Button("RabbitMQ") { service("rabbitmq", "rabbitmq:4-management", 5672, memory: 1024, userKey: "RABBITMQ_DEFAULT_USER") }
                    if let environment = project.kafkaEnvironment {
                        Button("Kafka · Linux containers") {
                            service("kafka", "apache/kafka:3.9.1", 9092, memory: 2048, environment: environment)
                        }
                    }
                    Button("NATS") { service("nats", "nats:2-alpine", 4222) }
                    Button("Memcached") { service("memcached", "memcached:1.6-alpine", 11211) }
                    Button("Nginx") { service("web", "nginx:alpine", 80) }
                }.fixedSize().disabled(advanced || ((config?["services"] as? [String: Any])?.count ?? 0) >= 4)
            }
            Label("External services run in disposable containers. Add up to four or define custom images in Advanced.", systemImage: "shippingbox")
                .font(.callout).foregroundStyle(.secondary)
            if advanced || config == nil {
                TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).disableAutocorrection(true)
                .padding(8).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else { checks }
            Text(project.pipelineFile == ".tart-ci.yml"
                 ? "Save creates .kiln-ci.yml and keeps the old file. Only .kiln-ci.yml will run."
                 : "Checks and services go into the working tree. Keep credentials out. VM choices stay on this Mac.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = desk.editingError { Text(error).foregroundStyle(.red).lineLimit(3) }
            HStack {
                Button("Cancel") { dismiss() }.disabled(desk.saving).keyboardShortcut(.cancelAction)
                Spacer()
                Button(project.pipelineFile == ".kiln-ci.yml" ? "Save Changes…" : "Create .kiln-ci.yml") {
                    if project.needsWriteConfirmation { confirmReplace = true } else { save() }
                }.buttonStyle(CIActionStyle()).disabled(desk.saving || steps.isEmpty ||
                    steps.contains { ($0["platform"] as? String != "stack" && $0["guest"] == nil && ($0["run"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
                        ($0["platform"] as? String == "macos" && base.isEmpty) ||
                        ($0["platform"] as? String == "linux-vm" && linuxBase.isEmpty) })
            }
        }.padding(22).frame(width: 700, height: 670)
        .interactiveDismissDisabled(desk.saving)
        .alert(project.pipelineFile == ".kiln-ci.yml" ? "Update .kiln-ci.yml?" : "Replace local checks?", isPresented: $confirmReplace) {
            Button("Cancel", role: .cancel) {}
            Button("Save Changes") { save() }
        } message: {
            Text(project.generated == true
                 ? "This replaces the current plan with the generated checks. Custom steps and comments may be lost. Cancel and use Edit to keep existing checks."
                 : "Changed settings rewrite the YAML and can remove comments. Review commands, services and secret references before sharing.")
        }
        .task {
            let vault = store.goldenVault, images = store.golden.images
            ready = await Task.detached(priority: .utility) {
                Set(images.filter { CIReadiness.read($0)?.ready == true && vault.isIntact($0) }.map(\.name))
            }.value
            if base.isEmpty, ready.contains("Golden Gate") { base = "Golden Gate" }
            if linuxBase.isEmpty, ready.contains("Ubuntu Server") { linuxBase = "Ubuntu Server" }
        }
    }

    private func save() {
        guard var settings = config else { return }
        if security != "off" || project.settings["security"] != nil { settings["security"] = security }
        if !cache || project.settings["cache"] != nil { settings["cache"] = cache }
        settings["base"] = base.isEmpty ? nil : base
        settings["linuxBase"] = linuxBase.isEmpty ? nil : linuxBase
        desk.save(project, config: settings)
    }

    private func step(_ platform: String, _ when: String) {
        update { config in
            var steps = config["steps"] as? [[String: Any]] ?? []
            var added = ["name": "New check", "run": "", "platform": platform, "when": when]
            if platform == "kubernetes" {
                added = ["name":"Kubernetes","platform":platform,"driver":"kind","manifest":"k8s/check.yaml","job":"verify","when":when]
            } else if platform == "stack" {
                added = ["name": "Integration", "platform": platform, "file": "compose.yaml", "when": when]
            } else if !Self.isVM(platform) { added["image"] = "alpine:3.22" }
            steps.append(added)
            config["steps"] = steps
        }
    }

    private func service(_ name: String, _ image: String, _ port: Int, memory: Int = 512, userKey: String? = nil, environment: [String: String]? = nil) {
        update { config in
            var services = config["services"] as? [String: Any] ?? [:]
            guard services[name] == nil else { desk.editingError = "Remove the existing \(name) service first."; return }
            var entry: [String: Any] = ["image": image, "port": port, "memory": memory]
            if let environment { entry["env"] = environment }
            if let userKey { entry["env"] = [userKey: "kiln"] }
            services[name] = entry
            config["services"] = services
        }
    }
}
