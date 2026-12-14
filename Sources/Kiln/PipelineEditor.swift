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
    @State private var base: String

    init(desk: CIDesk, project: CIProject) {
        self.desk = desk
        self.project = project
        var config = project.settings
        _security = State(initialValue: config.removeValue(forKey: "security") as? String ?? "off")
        _cache = State(initialValue: config.removeValue(forKey: "cache") as? Bool ?? true)
        _base = State(initialValue: config.removeValue(forKey: "base") as? String ?? "")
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
                    if value == "macos" {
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
                    HStack {
                        ForEach(services.keys.sorted(), id: \.self) { name in
                            Button {
                                update { settings in settings["services"] = services.filter { $0.key != name } }
                            } label: { Label(name, systemImage: "xmark.circle") }.help("Remove \(name)")
                        }
                    }
                }
                ForEach(steps.indices, id: \.self) { i in
                    let guest = steps[i]["guest"] != nil
                    let stack = steps[i]["platform"] as? String == "stack"
                    VStack(spacing: 6) {
                        HStack {
                            TextField("Step name", text: field(i, "name")).fontWeight(.semibold)
                            Picker("Platform", selection: field(i, "platform", "arm64")) {
                                Text("Linux ARM64").tag("arm64")
                                Text("Linux AMD64").tag("amd64")
                                Text("macOS").tag("macos")
                                if stack { Text("Stack").tag("stack") }
                            }.labelsHidden().frame(width: 128).disabled(guest || stack)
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
                        if stack {
                            TextField("Compose file", text: field(i, "file"))
                            Text("Use a prebuilt stack with x-kiln.lifecycle.exitFrom. Add approved test bases in Advanced.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if steps[i]["platform"] as? String != "macos" {
                            TextField("Linux image", text: field(i, "image"))
                            DisclosureGroup("Secrets · "+String(secrets(i).wrappedValue.count)) {
                                SecretBindingsEditor(bindings:secrets(i),grant:.init(scope:"ci",target:project.id,label:project.name))
                                Text("Grant Agent CI separately in Kiln Secrets for managed tasks.").font(.caption)
                            }
                        }
                        if !stack { TextField(guest ? "Relative guest script" : "Command in guest",
                                  text: field(i, guest ? "guest" : "run"), axis: .vertical)
                            .lineLimit(1...5).font(.system(.callout, design: .monospaced)) }
                    }.textFieldStyle(.roundedBorder).padding(.horizontal, 2)
                    Divider()
                }
            }.padding(.trailing, 8)
        }
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Pipeline for \(project.name)").font(.title2.bold())
            Text(project.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            Picker("Trivy security scan", selection: $security) {
                Text("Off").tag("off")
                Text("Report").tag("report")
                Text("Block new").tag("block-new")
                Text("Block all").tag("block")
            }.pickerStyle(.segmented)
            Text("Full CI and Release Test check high and critical findings. Block new sets a baseline on the first scan and stops regressions until resolved or accepted. Block all stops on every unaccepted finding.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Cache dependencies and allow Package Library access", isOn: $cache)
                .help("View shared downloads in Manage → Package Library. Other dependency caches are scoped to this project.")
            if steps.contains(where: { $0["platform"] as? String == "macos" }) {
                HStack {
                    TextField("Stopped macOS base", text: $base)
                    Menu("Choose base") {
                        ForEach(store.cloneSources.filter { !$0.Running && store.operatingSystems[$0.Name] == "darwin" }) { vm in
                            Button(store.sourceLabel(vm)) { base = vm.Name }
                        }
                    }.fixedSize()
                }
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
                    Button("macOS") { step("macos", "full") }
                    Button("Compose integration check") { step("stack", "full") }
                    Button("Release check") { step("macos", "release") }
                }.fixedSize()
                Menu("Add service") {
                    Button("PostgreSQL") { service("postgres", "postgres:17", 5432) }
                    Button("Redis") { service("redis", "redis:8", 6379) }
                    Button("Nginx") { service("web", "nginx:alpine", 80) }
                }.fixedSize()
            }
            if advanced || config == nil {
                TextEditor(text: $text).font(.system(size: 12, design: .monospaced)).disableAutocorrection(true)
                .padding(8).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            } else { checks }
            Text("Save a local copy for this trusted repository. Jobs run in guests with network access and a snapshot of tracked and non-ignored files. Use a clean base without personal accounts.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = desk.editingError { Text(error).foregroundStyle(.red).lineLimit(3) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save pipeline") {
                    update { config in
                        config["security"] = security
                        config["cache"] = cache
                        if !base.isEmpty { config["base"] = base }
                        desk.save(project.path, text: Self.format(config))
                    }
                }.buttonStyle(CIActionStyle()).disabled(desk.saving || steps.isEmpty ||
                    steps.contains { ($0["platform"] as? String != "stack" && $0["guest"] == nil && ($0["run"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ||
                        ($0["platform"] as? String == "macos" && base.isEmpty) })
            }
        }.padding(22).frame(width: 630, height: 628)
    }

    private func step(_ platform: String, _ when: String) {
        update { config in
            var steps = config["steps"] as? [[String: Any]] ?? []
            var added = ["name": "New check", "run": "", "platform": platform, "when": when]
            if platform == "stack" {
                added = ["name": "Integration", "platform": platform, "file": "compose.yaml", "when": when]
            } else if platform != "macos" { added["image"] = "alpine:3.22" }
            steps.append(added)
            config["steps"] = steps
        }
    }

    private func service(_ name: String, _ image: String, _ port: Int) {
        update { config in
            var services = config["services"] as? [String: Any] ?? [:]
            if services[name] == nil { services[name] = ["image": image, "port": port] }
            config["services"] = services
        }
    }
}
