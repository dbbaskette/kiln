import AppKit
import SwiftUI

struct KitRecipe {
  enum Runtime: String, CaseIterable {
    case web = "Web server"
    case node = "Node.js"
    case python = "Python"
    case java = "Java / Maven"
    case go = "Go"
    case rust = "Rust"
    case custom = "Custom image"
    var image: String {
      switch self {
      case .web: return "nginx:alpine"
      case .node: return "node:22-bookworm"
      case .python: return "python:3.13-bookworm"
      case .java: return "maven:3.9-eclipse-temurin-21"
      case .go: return "golang:bookworm"
      case .rust: return "rust:bookworm"
      case .custom: return ""
      }
    }
    var check: String {
      switch self {
      case .web, .custom: return ""
      case .node: return "npm ci && npm test"
      case .python:
        return
          "if [ -f requirements.txt ]; then pip install -r requirements.txt; fi && python -m unittest discover"
      case .java: return "mvn test"
      case .go: return "go test ./..."
      case .rust: return "cargo test"
      }
    }
  }
  var runtime = Runtime.web
  var image = ""
  var postgres = false
  var redis = false
  var valkey = false
  var packages = false
  var mcp = false
  var base = ""
  var profile: SkillProfile?
  var shareSource = false
  var runTests = false
  var minutes = 30
  static func detect(_ root: URL) -> Self {
    let files = Set((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
    var recipe = Self()
    if files.contains("package.json") {
      recipe.runtime = .node
    } else if files.contains("pom.xml") {
      recipe.runtime = .java
    } else if files.contains("go.mod") {
      recipe.runtime = .go
    } else if files.contains("Cargo.toml") {
      recipe.runtime = .rust
    } else if !files.isDisjoint(with: ["pyproject.toml", "requirements.txt", "setup.py"]) {
      recipe.runtime = .python
    }
    return recipe
  }
  func source() throws -> String {
    let ref = runtime == .custom ? image : runtime.image
    guard !ref.isEmpty, ref.count < 256, !ref.contains("$"), !ref.contains(where: \.isWhitespace)
    else { throw ContainerIssue("Enter an OCI image reference.") }
    var app: [String: Any] = ["image": ref, "mem_limit": runtime == .web ? "512m" : "2g"]
    var services = [String: Any]()
    var extra = [String: Any]()
    var life: [String: Any] = ["idleTimeout": "\(minutes)m"]
    if runtime == .web { app["ports"] = ["80"] }
    if !runtime.check.isEmpty {
      if runTests {
        guard shareSource else { throw ContainerIssue("Tests require a read-only project mount.") }
        life["exitFrom"] = "work"
        app["command"] = [
          "/bin/sh", "-ec",
          "mkdir -p /tmp/repo && cp -R /src/. /tmp/repo/ && cd /tmp/repo && " + runtime.check,
        ]
      } else {
        app["command"] = ["sleep", "infinity"]
      }
    }
    if shareSource { app["volumes"] = [".:/src:ro"] }
    if postgres {
      services["db"] =
        [
          "image": "postgres:17", "environment": ["POSTGRES_PASSWORD": "$DB_PASSWORD"],
          "healthcheck": ["test": ["CMD", "pg_isready", "-U", "postgres"], "interval": "5s"],
        ] as [String: Any]
      app["environment"] = ["PGHOST": "db", "PGUSER": "postgres", "PGPASSWORD": "$DB_PASSWORD"]
    }
    if valkey {
      services["valkey"] = [
        "image": "valkey/valkey:9-alpine",
        "healthcheck": ["test": ["CMD", "valkey-cli", "ping"], "interval": "5s"]
      ] as [String: Any]
      var env = app["environment"] as? [String: String] ?? [:]
      env["VALKEY_URL"] = "redis://valkey:6379"
      if !redis { env["REDIS_URL"] = env["VALKEY_URL"] }
      app["environment"] = env
    }
    if redis { services["redis"] = ["image": "redis:8-alpine"] }
    if !services.isEmpty {
      app["depends_on"] = Dictionary(
        uniqueKeysWithValues: services.keys.map {
          ($0, ["condition": $0 != "redis" ? "service_healthy" : "service_started"])
        })
    }
    var access = [String: Any]()
    if packages { access["packages"] = true }
    if mcp { access["mcp"] = true }
    if let profile { access["skills"] = profile.pin }
    if !access.isEmpty { app["x-kiln"] = access }
    services["work"] = app
    if !base.isEmpty {
      var vm: [String: Any] = ["base": base, "memory": 4096, "clone": "disposable"]
      if life["exitFrom"] == nil {
        vm["depends_on"] = ["work"]
      } else {
        throw ContainerIssue(
          "Use a persistent work service for a VM kit. Run one-shot checks without a VM.")
      }
      if let profile { vm["skills"] = profile.pin }
      extra["machines"] = ["desktop": vm]
    }
    extra["lifecycle"] = life
    let data = try JSONSerialization.data(
      withJSONObject: ["services": services, "x-kiln": extra],
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self) + "\n"
  }
}

struct KitDesk: View {
  @ObservedObject var desk: CIDesk
  @EnvironmentObject var store: LibraryStore
  @State private var path = ""
  @State private var chosenImage: String?
  @State private var model = KitRecipe()
  @State private var profiles = [SkillProfile]()
  @State private var selection = ""
  @State private var draft = ""
  @State private var error = ""
  @State private var review = false
  @State private var message = ""
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 15) {
        DiscoverHeader(
          title: "Development Kits", subtitle: "Turn a project into a reusable Compose recipe.",
          art: .balloons)
        HStack {
          Text(path.isEmpty ? "Choose a folder to detect the project type." : path).lineLimit(2)
            .truncationMode(.middle).textSelection(.enabled)
          Spacer()
          Button("Analyze project…") { choose() }.buttonStyle(CIActionStyle())
        }
        if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        if !error.isEmpty { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
        workload
        access
        HStack {
          Button("Open existing kit…") { choose(existing: true) }
          Spacer()
          Button("Review recipe…") {
            do {
              model.profile = profiles.first { $0.name == selection }
              draft = try model.source()
              error = ""
              review = true
            } catch { self.error = error.localizedDescription }
          }.disabled(path.isEmpty).buttonStyle(CIActionStyle())
        }
      }.padding(3)
    }
    .task {
      if let image = desk.pendingImage {
        model.runtime = .custom
        model.image = image
        chosenImage = image
        desk.pendingImage = nil
      }
      if desk.preview { return }
      do { profiles = try await DiscoveryAPI.call("list", as: SkillLibrary.self).profiles } catch {
        self.error = error.localizedDescription
      }
    }
    .sheet(isPresented: $review) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Review kiln-kit.yaml").font(.title2.bold())
        Text(
          "This Compose recipe uses JSON syntax, which is also valid YAML. Only profile names and pins travel with it. Review local access again before starting."
        )
        TextEditor(text: $draft).font(.system(.body, design: .monospaced))
        if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        HStack {
          Button("Cancel") { review = false }
          Spacer()
          Button("Save new kit & preview") { save() }.buttonStyle(CIActionStyle())
        }
      }.padding(22).frame(width: 620, height: 510)
    }
  }
  private var workload: some View {
    VStack(alignment: .leading, spacing: 11) {
      Label("Workload", systemImage: "shippingbox").font(.headline)
      Picker("Runtime", selection: $model.runtime) {
        ForEach(KitRecipe.Runtime.allCases, id: \.self) { Text($0.rawValue) }
      }
      if model.runtime == .custom {
        TextField("Repository and tag", text: $model.image).textFieldStyle(.roundedBorder)
      } else {
        Text(model.runtime.image).font(.callout.monospaced())
      }
      HStack {
        Toggle("PostgreSQL", isOn: $model.postgres)
        Toggle("Valkey · Recommended", isOn: $model.valkey)
        Toggle("Redis", isOn: $model.redis)
      }
      if model.postgres {
        Text("Set DB_PASSWORD in the project .env before preview. Use a disposable test password.")
          .foregroundStyle(.orange)
      }
      Picker("Tart VM", selection: $model.base) {
        Text("None").tag("")
        ForEach(store.machines.filter { $0.isTart && $0.State.lowercased() == "stopped" }) { vm in
          Text(vm.Name + " · disposable clone").tag(vm.Name)
        }
      }
      Stepper(
        "Stop after \(model.minutes) idle minutes", value: $model.minutes, in: 5...120, step: 5)
      if !model.runtime.check.isEmpty {
        Toggle("Run tests and tear down when finished", isOn: $model.runTests)
        Text(
          model.runTests
            ? model.runtime.check : "Opens an idle development container. Use Shell in Stacks."
        ).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(16).modifier(LibraryGlassSurface())
  }
  private var access: some View {
    VStack(alignment: .leading, spacing: 11) {
      Label("Access", systemImage: "person.badge.key").font(.headline)
      Picker("Skill profile for work and VM", selection: $selection) {
        Text("None").tag("")
        ForEach(profiles) { Text($0.name).tag($0.name) }
      }
      Toggle(
        "Mount the project read-only in work, including ignored files", isOn: $model.shareSource)
      Toggle("Share enabled Mac package caches with work", isOn: $model.packages)
      Toggle("Use existing MCP grants for the work image", isOn: $model.mcp)
      Text(
        "Assign Claude or Codex separately in Skill Library. Kits never grant agent access or sign in automatically."
      ).font(.callout).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(16).modifier(LibraryGlassSurface())
  }
  private func choose(existing: Bool = false) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
    error = ""
    message = ""
    if existing {
      guard FileManager.default.fileExists(atPath: url.appendingPathComponent("kiln-kit.yaml").path)
      else {
        error = "This folder has no kiln-kit.yaml."
        return
      }
      open(url.path)
    } else {
      path = url.path
      model = KitRecipe.detect(url)
      if let chosenImage {
        model.runtime = .custom
        model.image = chosenImage
        self.chosenImage = nil
      }
      selection = ""
      message =
        model.runtime == .custom
        ? "Using the selected container image."
        : model.runtime == .web
          ? "No recognized runtime. Start with a web server or choose another runtime."
          : "Suggested from the project’s filenames · " + model.runtime.rawValue
    }
  }
  private func save() {
    let source = draft
    let folder = path
    Task {
      do {
        let request = try JSONSerialization.data(withJSONObject: [
          "path": folder, "file": "kiln-kit.yaml", "source": source,
        ])
        _ = try await CITool.invoke(
          ["stack", "plan"], input: String(decoding: request, as: UTF8.self))
        guard review, source == draft else { return }
        let url = URL(fileURLWithPath: folder).appendingPathComponent("kiln-kit.yaml")
        try Data(source.utf8).write(to: url, options: .withoutOverwriting)
        review = false
        open(folder)
      } catch { self.error = error.localizedDescription }
    }
  }
  private func open(_ folder: String) {
    desk.pendingKit = folder
    desk.select("stacks")
  }
}
