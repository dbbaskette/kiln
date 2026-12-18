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
    @State private var changes = ""
    @State private var macSharing: Bool?
    @State private var reviewing = false
    @State private var showPackageInfo = false

    static func stageSummary(_ mode: String, steps: [[String: Any]], security: String) -> String {
        let stages = ["quick", "full", "release"]
        guard let level = stages.firstIndex(of: mode) else { return "Unavailable" }
        let slots = steps.map { $0["when"] as? String ?? "quick" }
        let count = slots.filter { stages[...level].contains($0) }.count
        guard count > 0, mode != "release" || slots.contains(mode) else { return "Unavailable" }
        return String(count) + (security != "off" && mode != "quick" ? " + Trivy" : "")
    }

    private var cacheSummary: String {
        guard cache else { return "Off for this project" }
        guard let macSharing else { return "Mac sharing unknown" }
        return macSharing ? "Mac first · Kiln fallback" : "Kiln caches · Mac sharing off"
    }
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

    private func affectedPaths(_ index: Int) -> Binding<String> {
        Binding(get: {
            guard steps.indices.contains(index) else { return "" }
            return (steps[index]["paths"] as? [String] ?? []).joined(separator: ",")
        }, set: { text in
            update { settings in
                var array = steps
                guard array.indices.contains(index) else { return }
                let paths = text.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                array[index]["paths"] = text.isEmpty ? nil : paths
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
                        if !stack && !kubernetes && steps[i]["when"] as? String != "release" {
                            HStack {
                                Text("Affected paths").font(.callout)
                                TextField("Always run · or enter api,shared", text: affectedPaths(i))
                                    .help("Comma-separated project files or directories. Only Affected checks uses this filter. Include shared dependencies.")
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
                    let count = Self.stageSummary(mode, steps: steps, security: security)
                    Label(mode.capitalized + " · " + count, systemImage: mode == "quick" ? "bolt" : mode == "full" ? "checkmark.circle" : "shippingbox")
                        .font(.callout.weight(.medium))
                }
                Spacer()
            }
            Picker("Trivy security scan", selection: $security) {
                Text("Off").tag("off")
                Text("Report").tag("report")
                Text("Block new").tag("block-new")
                Text("Block all").tag("block")
            }.pickerStyle(.segmented)
            Text("When enabled, Trivy scans before Full and Release. Report keeps the build running.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Toggle("Cache dependencies", isOn: $cache)
                Text(cacheSummary).foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Package Library") { showPackageInfo.toggle() }
                    .popover(isPresented: $showPackageInfo) {
                        Text("Manage → Package Library controls Mac sharing and storage limits. Kiln reads verified Mac files first and stores missing downloads. With Mac sharing off, project caches and the Maven and Hybrid npm stores can still be used. Secret grants bypass caching.")
                            .frame(width: 280).padding()
                    }
                    .buttonStyle(.link).disabled(desk.saving || reviewing)
            }
                .help("View shared downloads in Manage → Package Library. Storage & limits shows usage by project.")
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
                    ForEach(project.servicePresets ?? [], id: \.preset) { preset in
                        Button(preset.preset + " · " + preset.image) {
                            service(preset.name, preset.image, preset.port, memory: preset.memory ?? 512,
                                    environment: preset.env)
                        }.disabled((config?["services"] as? [String: Any])?[preset.name] != nil)
                    }
                }.fixedSize().disabled(advanced || ((config?["services"] as? [String: Any])?.count ?? 0) >= 4)
            }
            Label("Temporary for this CI run · up to four private service containers. Use Advanced for custom images.", systemImage: "shippingbox")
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
                    if project.needsWriteConfirmation { reviewChanges() } else { save() }
                }.buttonStyle(CIActionStyle()).disabled(desk.saving || steps.isEmpty ||
                    steps.contains { ($0["platform"] as? String != "stack" && $0["guest"] == nil && ($0["run"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
                        ($0["platform"] as? String == "macos" && base.isEmpty) ||
                        ($0["platform"] as? String == "linux-vm" && linuxBase.isEmpty) })
            }
        }.padding(22).frame(width: 700, height: 670)
        .interactiveDismissDisabled(desk.saving)
        .disabled(reviewing)
        .sheet(isPresented: $confirmReplace) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Review pipeline changes").font(.title2.bold())
                Text("Review removed checks, services, secret references and comments. VM choices stay on this Mac.")
                ScrollView([.horizontal, .vertical]) {
                    Text(changes).font(.callout.monospaced()).textSelection(.enabled)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                HStack {
                    Button("Back to editor") { confirmReplace = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Save changes") { confirmReplace = false; save() }.buttonStyle(CIActionStyle())
                }
            }.frame(width: 610, height: 460).padding(20)
        }
        .task {
            if desk.preview { macSharing = desk.previewPackages?.enabled }
            else if let data = try? await CITool.invoke(["packages"]) {
                macSharing = (try? JSONDecoder().decode(PackageInventory.self, from: data))?.enabled
            }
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

    private func reviewChanges() {
        guard let revision = project.revision, let settings else { return }
        reviewing = true
        Task {
            defer { reviewing = false }
            do {
                let input = Self.format(["revision": revision, "config": settings])
                let data = try await CITool.invoke(["diff-pipeline", project.path], input: input)
                struct Review: Decodable { let diff: String }
                changes = try JSONDecoder().decode(Review.self, from: data).diff
                confirmReplace = true
            } catch { desk.editingError = error.localizedDescription }
        }
    }

    private var settings: [String: Any]? {
        guard var settings = config else { return nil }
        if security != "off" || project.settings["security"] != nil { settings["security"] = security }
        if !cache || project.settings["cache"] != nil { settings["cache"] = cache }
        settings["base"] = base.isEmpty ? nil : base
        settings["linuxBase"] = linuxBase.isEmpty ? nil : linuxBase
        return settings
    }

    private func save() {
        if let settings { desk.save(project, config: settings) }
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

    private func service(_ name: String, _ image: String, _ port: Int, memory: Int = 512, environment: [String: String]? = nil) {
        update { config in
            var services = config["services"] as? [String: Any] ?? [:]
            guard services[name] == nil else { desk.editingError = "Remove the existing \(name) service first."; return }
            var entry: [String: Any] = ["image": image, "port": port, "memory": memory]
            if let environment { entry["env"] = environment }
            services[name] = entry
            config["services"] = services
        }
    }
}
