import AppKit
import SwiftUI

struct ImageBuildSettings: Codable, Equatable {
  var tag = "my-app:dev"
  var arch = "arm64"
  var method = "dockerfile"
  var builder = "paketo"
  var buildpacks: [String] = []
  var runImage = ""
  var previous = ""
  var base = "Docker Buildx"
  var file = "Dockerfile"
  var service = ""
  var recipe = ""
  var inputs: [String] = []
  var arguments: [String] = []
  var environment: [String] = []
  var secrets: [SecretBinding] = []
  var cpus = 4
  var memory = 8192
  var disk = 0
  var timeout = 3600
  var cache = "isolated"
  var scan = false

  var json: String {
    get throws { String(decoding: try JSONEncoder().encode(self), as: UTF8.self) }
  }
  mutating func select(_ value: String) {
    method = value
    if arch == "both", !["buildpacks", "dockerfile", "compose"].contains(value) { arch = "arm64" }
    file =
      ["compose": "compose.yaml", "script": "build.sh", "dockerfile": "Dockerfile"][value] ?? ""
    service = ""
    recipe = ""
    if value == "script" || value == "bash" {
      arguments = []
      cache = "isolated"
    }
    if !["dockerfile", "buildpacks"].contains(value), cache == "reuse" { cache = "isolated" }
    if ["buildpacks", "rebase"].contains(value) {
      arguments = []
    } else {
      buildpacks = []
      builder = "paketo"
      runImage = ""
    }
    if value != "rebase" { previous = "" }
    if value == "rebase" {
      environment = []
      buildpacks = []
      builder = "paketo"
    }
  }
}

// Destinations are deliberately session-only. Reopening a profile never authorizes a push.
struct ImageBuildRequest {
  var project = ""
  var settings = ImageBuildSettings()
  var profile = ""
  var archive = ""
  var registry = ""
  var publish = false
  var run = false
  var test = ""
  var cluster = ""
  var namespace = "default"
  var workload = "app"
  var stack = ""
  var port = "8080"

  var arguments: [String] {
    var args = ["image", "build", "--path", project, "--spec-stdin"]
    if !profile.isEmpty { args += ["--profile", profile] }
    if !archive.isEmpty { args += ["--oci", archive] }
    if !test.isEmpty { args += ["--test", test] }
    if !cluster.isEmpty { args += ["--cluster", cluster, "--namespace", namespace] }
    if !stack.isEmpty { args += ["--stack-out", stack] }
    if !cluster.isEmpty || !stack.isEmpty { args += ["--workload", workload, "--port", port] }
    if publish { args += ["--push", registry] }
    return args
  }
  mutating func add(_ file: URL) throws {
    let prefix = URL(fileURLWithPath: project).standardizedFileURL.path + "/"
    guard !project.isEmpty, file.standardizedFileURL.path.hasPrefix(prefix) else {
      throw ContainerIssue("Choose a file inside this project.")
    }
    let path = String(file.standardizedFileURL.path.dropFirst(prefix.count))
    if !settings.inputs.contains(path) { settings.inputs.append(path) }
    if settings.cache == "reuse" { settings.cache = "isolated" }
  }
}

struct BuildProfileCatalog: Decodable {
  let profiles: [String: ImageBuildSettings]
  let suggested: ImageBuildSettings
  let project, path, revision: String
  let `default`: String
  struct Detection: Decodable {
    let language, marker, variable: String
  }
  var detection: Detection? = nil
}

struct ImageBuilderSheet: View {
  @ObservedObject var desk: ContainerDesk
  let previous: ImageBuildRecord?
  // Gallery fixtures render the same controls without querying the host.
  var previewSection: Int? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var request = ImageBuildRequest()
  @State private var catalog: BuildProfileCatalog?
  @State private var builders: [String] = []
  @State private var section = 0
  @State private var working = false
  @State private var error: String?
  @State private var confirm = false
  @State private var saveDialog = false
  @State private var profileName = ""
  @State private var makeDefault = false
  @State private var clusters = [InfraMachine]()
  @State private var destination = "library"
  @State private var remote = ""
  @State private var showRemote = false
  @State private var message: String?
  @State private var expanded = false

  private var settings: ImageBuildSettings { request.settings }
  private var hasProject: Bool { catalog != nil }
  private var ready: Bool { builders.contains(settings.base) }
  private var dirty: Bool {
    guard let catalog else { return false }
    return settings != (catalog.profiles[request.profile] ?? catalog.suggested)
  }
  private var method: Binding<String> {
    Binding(get: { settings.method }, set: { request.settings.select($0) })
  }
  private var projectTitle: String { URL(fileURLWithPath: request.project).lastPathComponent }
  private var summary: String {
    let cpu = "\(settings.cpus) CPU · \(settings.memory / 1024) GB RAM"
    return "\(settings.base)  /  \(settings.arch.uppercased())  /  \(cpu)"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack(spacing: 14) {
        Image(systemName: "shippingbox.fill").font(.title).foregroundStyle(.white)
          .frame(width: 50, height: 50).background(
            LibraryTheme.berry.gradient, in: RoundedRectangle(cornerRadius: 15))
        VStack(alignment: .leading, spacing: 3) {
          Text("Build an image").font(.title2.bold())
          Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        if working { ProgressView().controlSize(.small) }
        if hasProject {
          Button {
            profileName = request.profile.isEmpty ? "default" : request.profile
            makeDefault = catalog?.default == request.profile || catalog?.profiles.isEmpty == true
            saveDialog = true
          } label: {
            Label("Save Profile…", systemImage: "bookmark")
          }
        }
      }
      Picker("Settings", selection: $section) {
        Text("Source").tag(0)
        Text("Builder").tag(1)
        Text("Inputs · \(settings.inputs.count + settings.secrets.count)").tag(2)
        Text("Output").tag(3)
      }.labelsHidden().pickerStyle(.segmented)
      Form {
        if section == 0 { source }
        if section == 1 { resources }
        if section == 2 { inputs }
        if section == 3 { output }
      }.formStyle(.grouped).frame(height: 400)
      if let error {
        Text(error).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
      } else if let message {
        Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(3)
      }
      HStack {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        if !ready {
          Button("Set Up Builder…") { section = 1 }
        } else {
          Button("Review Build") { review() }.buttonStyle(CIActionStyle())
            .disabled(
              !hasProject || settings.tag.isEmpty || (request.publish && request.registry.isEmpty))
        }
      }
    }.padding(22).frame(width: 640).disabled(working)
      .task {
        if let previewSection {
          builders = ["Docker Buildx"]
          let sample = ImageBuildSettings(tag: "web-preview:dev", arguments: ["MODE=development"])
          let demo = BuildProfileCatalog(
            profiles: ["dev": sample], suggested: sample, project: "demo",
            path: "/Users/demo/Projects/web-preview", revision: "demo", default: "dev")
          catalog = demo
          apply("dev", demo)
          section = previewSection
          return
        }
        do {
          struct Base: Decodable { let name, os: String }
          let data = try await CITool.invoke(["vm", "golden"], cli: true)
          builders = try JSONDecoder().decode([Base].self, from: data).filter { $0.os == "linux" }
            .map(\.name)
          struct Machines: Decodable { let machines: [InfraMachine] }
          if let inventory = try? await CITool.invoke(["infra", "list"], cli: true) {
            clusters =
              (try? JSONDecoder().decode(Machines.self, from: inventory))?.machines.filter {
                $0.ready && $0.run == nil && $0.driver != "docker"
              } ?? []
          }
          if let previous, let path = previous.path { await inspect(path, previous: previous) }
          if !ready { section = 1 }
        } catch { self.error = error.localizedDescription }
      }
      .sheet(isPresented: $saveDialog) { saveSheet }
      .sheet(isPresented: $confirm) { reviewSheet }
      .onChange(of: settings.secrets) { values in
        if !values.isEmpty && settings.cache == "reuse" { request.settings.cache = "isolated" }
      }
  }

  @ViewBuilder private var source: some View {
    Section("Project") {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(hasProject ? projectTitle : "Select a Git checkout").font(.headline)
          Text(
            hasProject
              ? request.project : "Kiln looks for kiln.build.yaml, Dockerfile and Compose files."
          )
          .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        Button("Choose…") { chooseProject() }
        Button {
          showRemote.toggle()
        } label: {
          Label("Clone…", systemImage: "arrow.down.circle")
        }
      }
      if showRemote {
        HStack {
          TextField("Public HTTPS Git URL", text: $remote)
          Button("Clone to…") { checkout() }.disabled(remote.isEmpty)
        }
      }
      if let catalog, !catalog.profiles.isEmpty {
        Picker("Profile", selection: Binding(get: { request.profile }, set: { apply($0, catalog) }))
        {
          Text("Project defaults").tag("")
          ForEach(catalog.profiles.keys.sorted(), id: \.self) { name in
            Text(name + (name == catalog.default ? " · Default" : "")).tag(name)
          }
        }
        if dirty {
          Label("Unsaved changes · switching profiles reloads settings", systemImage: "pencil")
            .font(.caption)
        }
      }
    }
    Section {
      TextField("Output tag", text: $request.settings.tag)
      Picker("Build with", selection: method) {
        Text("Buildpacks").tag("buildpacks")
        Text("Rebase").tag("rebase")
        Text("Dockerfile").tag("dockerfile")
        Text("Compose").tag("compose")
        Text("Build script").tag("script")
        Text("Bash recipe").tag("bash")
      }.pickerStyle(.menu)
      if settings.method == "buildpacks" {
        buildpackOptions
      } else if settings.method == "rebase" {
        TextField("Local image from Build History", text: $request.settings.previous)
        TextField("Run image (optional)", text: $request.settings.runImage)
        Text("Replace the runtime layers in a new copy. The current application stays available.")
          .font(.caption).foregroundStyle(.secondary)
      } else if settings.method == "bash" {
        TextEditor(text: $request.settings.recipe).font(.body.monospaced()).frame(height: 88)
      } else {
        TextField("Tracked file", text: $request.settings.file)
        if settings.method == "compose" { TextField("Service", text: $request.settings.service) }
      }
    } footer: {
      Text(
        ["bash", "script"].contains(settings.method)
          ? "Use Bash to leave the output tag in the guest Docker store. Refer to it as $KILN_IMAGE."
          : "The build runs inside a fresh Linux clone. Project files stay on this Mac unless the build sends them elsewhere."
      )
    }
  }

  @ViewBuilder private var buildpackOptions: some View {
    if let hint = catalog?.detection {
      HStack {
        Image(systemName: "wand.and.stars").foregroundStyle(LibraryTheme.berry)
        Text(hint.language).font(.headline)
        Spacer()
        Text(hint.marker).font(.caption.monospaced()).foregroundStyle(.secondary)
      }
      if !hint.variable.isEmpty {
        let prefix = hint.variable + "="
        TextField(
          "Runtime version · automatic",
          text: Binding(
            get: {
              String(
                (settings.environment.first { $0.hasPrefix(prefix) } ?? "").dropFirst(prefix.count))
            },
            set: { version in
              request.settings.environment.removeAll { $0.hasPrefix(prefix) }
              if !version.isEmpty { request.settings.environment.append(prefix + version) }
            })
        ).help(hint.variable)
      }
    }
    let builtins = ["paketo", "paketo-go", "paketo-node"]
    Picker(
      "Builder",
      selection: Binding(
        get: {
          builtins.contains(settings.builder) ? settings.builder : "custom"
        }, set: { value in request.settings.builder = value == "custom" ? "" : value })
    ) {
      Text("Paketo · Ubuntu Noble").tag("paketo")
      Text("Paketo · Go").tag("paketo-go")
      Text("Paketo · Node.js").tag("paketo-node")
      Text("Custom OCI builder").tag("custom")
    }
    if !builtins.contains(settings.builder) {
      TextField("Builder image or digest", text: $request.settings.builder)
    }
    DisclosureGroup("Buildpack order and run image") {
      TextField(
        "Buildpack images, comma separated",
        text: Binding(
          get: {
            settings.buildpacks.joined(separator: ",")
          },
          set: { value in
            request.settings.buildpacks =
              value.isEmpty
              ? []
              : value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
          }))
      TextField("Run image (optional)", text: $request.settings.runImage)
      Text("An explicit list replaces the builder’s default detection order.").font(.caption)
    }
    Label(
      "Available software inventories appear in Build History.",
      systemImage: "list.bullet.rectangle"
    )
    .font(.caption).foregroundStyle(.secondary)
  }

  @ViewBuilder private var resources: some View {
    Section {
      Picker("Golden Image", selection: $request.settings.base) {
        ForEach(Array(Set(builders + [settings.base, "Docker Buildx"])).sorted(), id: \.self) {
          Text($0).tag($0)
        }
      }
      if !ready && settings.base == "Docker Buildx" {
        Button("Create Docker Buildx Golden Image") { launch(setup: true) }
        Text(
          "Downloads Ubuntu and installs Docker, Buildx, Compose and Skopeo. Requires Tart, Node and qemu-img."
        ).font(.caption)
      }
      Picker("Platform", selection: $request.settings.arch) {
        Text("ARM64 · Native").tag("arm64")
        Text("AMD64 · Rosetta").tag("amd64")
        if ["buildpacks", "dockerfile", "compose"].contains(settings.method) {
          Text("Both").tag("both")
        }
      }.pickerStyle(.segmented)
    } footer: {
      Text("Use a dedicated Linux builder with an empty Docker store. Never attach personal data.")
    }
    Section("Disposable clone") {
      Stepper("Processors  ·  \(settings.cpus)", value: $request.settings.cpus, in: 1...16)
      Stepper(
        "Memory  ·  \(settings.memory) MiB", value: $request.settings.memory, in: 4096...32768,
        step: 1024)
      HStack {
        Toggle(
          "Grow disk",
          isOn: Binding(get: { settings.disk > 0 }, set: { request.settings.disk = $0 ? 80 : 0 }))
        if settings.disk > 0 {
          Stepper("\(settings.disk) GB", value: $request.settings.disk, in: 1...512, step: 10)
        } else {
          Text("Inherit from base").foregroundStyle(.secondary)
        }
      }
      Stepper(
        "Time limit  ·  \(settings.timeout) seconds", value: $request.settings.timeout,
        in: 10...7200, step: 300)
      if ["dockerfile", "compose", "buildpacks"].contains(settings.method) {
        Picker("Layer cache", selection: $request.settings.cache) {
          Text("Isolated").tag("isolated")
          Text("Pull & rebuild").tag("fresh")
          if ["dockerfile", "buildpacks"].contains(settings.method) && settings.inputs.isEmpty
            && settings.secrets.isEmpty
          {
            Text("Reuse project layers").tag("reuse")
          }
        }
        if settings.cache == "reuse" {
          Text("Keeps intermediate layers on this Mac. Only use with public build inputs.").font(
            .caption)
        }
      }
    }
  }

  @ViewBuilder private var inputs: some View {
    if ["buildpacks", "rebase"].contains(settings.method) {
      Label(
        "Only tracked files are available to Buildpacks. Clear private inputs before continuing.",
        systemImage: "lock.shield"
      ).font(.callout)
      if !settings.inputs.isEmpty || !settings.secrets.isEmpty {
        Button("Clear private files and Keychain bindings") {
          request.settings.inputs = []
          request.settings.secrets = []
        }
      }
    } else {
      Section {
        ForEach(settings.inputs, id: \.self) { path in
          HStack {
            Text(path).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button {
              request.settings.inputs.removeAll { $0 == path }
            } label: {
              Image(systemName: "minus.circle")
            }.accessibilityLabel("Remove " + path)
          }
        }
        Button("Add private files…", action: chooseInputs).disabled(!hasProject)
      } header: {
        Label("Private inputs", systemImage: "lock.fill")
      } footer: {
        Text(
          "Only explicitly selected Git-ignored files join tracked sources. Build code can read and send them. Use trusted projects."
        )
      }
      if let catalog {
        Section {
          DisclosureGroup("Keychain references · \(settings.secrets.count)", isExpanded: $expanded)
          {
            SecretBindingsEditor(
              bindings: $request.settings.secrets,
              grant: .init(scope: "build", target: catalog.project, label: projectTitle))
          }
        }
      }
    }
    if settings.method != "rebase" {
      Section {
        if ["dockerfile", "compose"].contains(settings.method) {
          BuildPairs(title: "Build arguments", values: $request.settings.arguments)
        }
        BuildPairs(title: "Environment", values: $request.settings.environment)
      } footer: {
        Text(
          "Use NAME=value for public settings only. Saved profiles contain these values in plain text."
        )
      }
    }

  }

  @ViewBuilder private var output: some View {
    Section {
      Label("Keep a new version in Kiln", systemImage: "shippingbox.fill")
      Toggle("Scan with Trivy", isOn: $request.settings.scan)
      Picker("Tests before build", selection: $request.test) {
        Text("None").tag("")
        Text("Quick CI").tag("quick")
        Text("Full CI").tag("full")
      }.pickerStyle(.segmented)
      Picker("After build", selection: $destination) {
        Text("Keep image").tag("library")
        Text("Container").tag("container")
        Text("Stack file").tag("stack")
        Text("Kubernetes").tag("cluster")
      }.pickerStyle(.segmented).onChange(of: destination) { value in
        request.run = value == "container"
        request.stack = value == "stack" ? "kiln-preview.yaml" : ""
        request.cluster = value == "cluster" ? clusters.first?.name ?? "" : ""
        if ["stack", "cluster"].contains(value) { request.publish = false }
      }
      if destination == "cluster" {
        if clusters.isEmpty {
          Text("Start a cluster under Stacks → Kubernetes first.")
        } else {
          Picker("Cluster", selection: $request.cluster) {
            ForEach(clusters) { Text($0.name).tag($0.name) }
          }
          TextField("Namespace", text: $request.namespace)
        }
      }
      if destination == "stack" { TextField("New Stack file", text: $request.stack) }
      if ["cluster", "stack"].contains(destination) {
        TextField("Workload", text: $request.workload)
        TextField("Application port", text: $request.port)
      }
      if request.run {
        Text(
          "Uses the image defaults and a fresh disk with no ports, shared folders or credentials. Stop it under Workloads."
        ).font(.caption)
      }
    } footer: {
      Text(
        "Trivy scans the image for high and critical vulnerabilities. Findings block automatic start and publishing."
      )
    }
    Section("This build only") {
      HStack {
        Text(request.archive.isEmpty ? "Optional OCI archive" : request.archive).lineLimit(1)
          .truncationMode(.middle)
        Spacer()
        if !request.archive.isEmpty { Button("Clear") { request.archive = "" } }
        Button("Export to…") {
          let panel = NSSavePanel()
          panel.nameFieldStringValue = "image.oci.tar"
          if panel.runModal() == .OK, let url = panel.url { request.archive = url.path }
        }
      }
      if settings.arch == "both" {
        Text("Build two images in sequence. Export one multi-platform OCI archive. Run uses ARM64.")
          .font(.caption)
      }
      Toggle("Publish to a registry", isOn: $request.publish).disabled(
        settings.arch == "both" && !request.publish)
      if request.publish {
        TextField(
          "Destination", text: $request.registry, prompt: Text("localhost:5001/team/app:dev"))
        Text(
          "Requires an anonymous writable registry. A push can replace an existing tag. Keep licensed images local."
        ).foregroundStyle(.orange)
      }
    }
  }

  private var saveSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label("Save build profile", systemImage: "bookmark.fill").font(.title2.bold())
      TextField("Profile name", text: $profileName)
      Toggle("Make this the default for kiln image build", isOn: $makeDefault)
      Text(
        "Writes kiln.build.yaml in this checkout as JSON-compatible YAML. Existing comments and formatting are replaced. Review recipes, arguments, environment, file names and secret references before committing. Keychain values and one-time actions are excluded."
      ).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel") { saveDialog = false }.keyboardShortcut(.cancelAction)
        Button(catalog?.profiles[profileName] == nil ? "Save Profile" : "Replace Profile") {
          saveDialog = false
          save()
        }.disabled(profileName.isEmpty)
      }
    }.padding(24).frame(width: 460)
  }

  private var reviewSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Label("Review build", systemImage: "checkmark.seal.fill").font(.title2.bold())
        .foregroundStyle(LibraryTheme.berry)
      Text(settings.tag).font(.headline).textSelection(.enabled)
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          Text(request.project).font(.callout).textSelection(.enabled)
          if !request.profile.isEmpty { Text("Profile · " + request.profile).bold() }
          Text(summary)
          let disk = settings.disk == 0 ? "Inherited disk" : "\(settings.disk) GB disk"
          Text("\(disk) · Cache: \(settings.cache) · Timeout: \(settings.timeout)s")
            .foregroundStyle(.secondary)
          if settings.method == "buildpacks" {
            Text("Buildpacks · \(settings.builder)")
            ForEach(settings.buildpacks.indices, id: \.self) { i in Text(settings.buildpacks[i]) }
          } else if settings.method == "rebase" {
            Text("Rebase · \(settings.previous)")
          }
          if !settings.runImage.isEmpty { Text("Runtime · \(settings.runImage)") }
          Text(settings.method == "bash" ? settings.recipe : settings.file + " " + settings.service)
            .font(.body.monospaced()).textSelection(.enabled)
          Divider()
          Text(
            "Inputs · \(settings.inputs.count) private files · \(settings.secrets.count) Keychain grants"
          ).bold()
          ForEach(settings.arguments, id: \.self) { Text("Argument · " + $0) }
          ForEach(settings.environment, id: \.self) { Text("Environment · " + $0) }
          ForEach(settings.inputs, id: \.self) { Text($0) }
          ForEach(settings.secrets, id: \.key) { Text("\($0.key) ← \($0.reference)") }
          Text(
            "Run only trusted code. The clone has network access and can send inputs elsewhere or include them in the image."
          ).font(.callout).foregroundStyle(.secondary)
          Divider()
          Label("Keep a new local image", systemImage: "internaldrive")
          if settings.scan { Label("Scan with Trivy", systemImage: "shield") }
          if !request.test.isEmpty { Text("Require " + request.test + " CI before building") }
          if !request.cluster.isEmpty {
            Text(
              "Deploy to " + request.cluster + " / " + request.namespace + " · " + request.workload
                + " on " + request.port)
          }
          if !request.stack.isEmpty { Text("Create " + request.stack + " in this checkout") }
          if request.run { Label("Start a new container", systemImage: "play.fill") }
          if !request.archive.isEmpty { Text("Export OCI · " + request.archive) }
          if request.publish {
            Label("Publish to " + request.registry, systemImage: "arrow.up.circle.fill")
              .foregroundStyle(.orange).bold()
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.frame(maxHeight: 340)
      HStack {
        Spacer()
        Button("Back") { confirm = false }.keyboardShortcut(.cancelAction)
        Button(
          request.publish
            ? "Build & Publish" : !request.cluster.isEmpty ? "Build & Deploy" : "Build Image"
        ) {
          confirm = false
          launch(setup: false)
        }
        .buttonStyle(CIActionStyle())
      }
    }.padding(24).frame(width: 520)
  }

  private func apply(_ name: String, _ data: BuildProfileCatalog) {
    destination = "library"
    request = ImageBuildRequest(
      project: data.path, settings: data.profiles[name] ?? data.suggested, profile: name)
    error = nil
    message = nil
  }
  private func inspect(_ path: String, previous: ImageBuildRecord? = nil) async {
    working = true
    defer { working = false }
    do {
      let data = try await CITool.invoke(["image", "profiles", "--path", path], cli: true)
      let info = try JSONDecoder().decode(BuildProfileCatalog.self, from: data)
      catalog = info
      apply(previous == nil ? info.default : (previous?.profile ?? ""), info)
      if let previous {
        if let name = previous.profile, info.profiles[name] != nil {
          message = "Loaded the current profile. Review changes before rebuilding."
        } else {
          request.profile = ""
          request.settings.tag = previous.tag ?? info.suggested.tag
          request.settings.arch = previous.architecture ?? info.suggested.arch
          request.settings.base = previous.base ?? "Docker Buildx"
          request.settings.select(previous.method ?? "dockerfile")
          if previous.method == "buildpacks" {
            request.settings.builder = previous.builder ?? "paketo"
            request.settings.buildpacks = previous.buildpacks ?? []
          }
          if previous.method == "rebase" { request.settings.previous = previous.previous ?? "" }
          request.settings.file = previous.file ?? info.suggested.file
          request.settings.service = previous.service ?? ""
          request.settings.memory = previous.memory ?? 8192
          request.settings.cpus = previous.cpus ?? 4
          request.settings.disk = previous.disk ?? 0
          request.settings.scan = previous.scan ?? false
          message =
            "Restored non-sensitive settings. Re-enter any recipe, variables, private inputs and grants."
        }
      } else if !info.default.isEmpty {
        message = "Loaded \(info.default) from kiln.build.yaml"
      }
      section = 0
      showRemote = false
    } catch { self.error = error.localizedDescription }
  }
  private func chooseProject() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    if panel.runModal() == .OK, let url = panel.url {
      Task { await inspect(url.resolvingSymlinksInPath().path) }
    }
  }
  private func checkout() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "checkout"
    panel.title = "Choose a new Git folder"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    working = true
    Task {
      defer { working = false }
      do {
        _ = try await CITool.invoke(["image", "checkout", remote, url.path, "--yes"], cli: true)
        await inspect(url.path)
        remote = ""
      } catch { self.error = error.localizedDescription }
    }
  }
  private func chooseInputs() {
    let panel = NSOpenPanel()
    panel.directoryURL = URL(fileURLWithPath: request.project)
    panel.allowsMultipleSelection = true
    panel.showsHiddenFiles = true
    panel.resolvesAliases = false
    if panel.runModal() == .OK {
      do { for file in panel.urls { try request.add(file) } } catch {
        self.error = error.localizedDescription
      }
    }
  }
  private func save() {
    guard let catalog else { return }
    working = true
    Task {
      defer { working = false }
      do {
        let args =
          [
            "image", "save-profile", profileName, "--path", request.project, "--revision",
            catalog.revision, "--yes",
          ] + (makeDefault ? ["--default"] : [])
        let data = try await CITool.invoke(args, input: settings.json, cli: true)
        self.catalog = try JSONDecoder().decode(BuildProfileCatalog.self, from: data)
        request.profile = profileName
        error = nil
        message = "Saved \(profileName) to kiln.build.yaml"
      } catch { self.error = error.localizedDescription }
    }
  }
  private func review() {
    working = true
    error = nil
    if (destination == "cluster" && request.cluster.isEmpty)
      || (destination == "stack" && request.stack.isEmpty)
    {
      working = false
      error = "Select a running cluster or enter a new Stack filename."
      return
    }
    Task {
      defer { working = false }
      do {
        _ = try await CITool.invoke(
          request.arguments + ["--dry-run"], input: settings.json, cli: true)
        confirm = true
      } catch { self.error = error.localizedDescription }
    }
  }
  private func launch(setup: Bool) {
    let build = request
    let args =
      setup
      ? ["image", "setup-builder", "--yes"]
      : build.arguments + (build.publish || !build.cluster.isEmpty ? ["--yes"] : [])
    desk.buildMessage = setup ? "Preparing Docker Buildx…" : "Building \(settings.tag)"
    desk.building = true
    desk.page = .builds
    dismiss()
    Task {
      defer { desk.building = false }
      do {
        let data = try await CITool.invoke(
          args, input: setup ? nil : build.settings.json, cli: true)
        if setup {
          desk.buildMessage = "Docker Buildx is ready. Choose Build Image to get started."
        } else {
          let result = try JSONDecoder().decode(ImageBuildRecord.self, from: data)
          desk.library()
          desk.buildMessage = "Built \(build.settings.tag)"
          if !build.cluster.isEmpty || !build.stack.isEmpty {
            desk.buildMessage =
              (result.imageFindings ?? 0) > 0
              ? "Review Trivy findings before deployment."
              : (!build.cluster.isEmpty
                ? "Ready · " + build.cluster + " / " + build.workload
                : "Created " + build.stack + " · Preview it in Stacks")
          }
          if build.run, let image = result.image {
            if (result.imageFindings ?? 0) > 0 {
              desk.buildMessage = "Review Trivy findings before starting the image."
            } else {
              try desk.useBuild(
                image, arch: result.architecture ?? build.settings.arch, start: true)
            }
          }
        }
      } catch {
        desk.buildMessage = nil
        desk.library()
        desk.error = error.localizedDescription
      }
    }
  }
}

private struct BuildPairs: View {
  let title: String
  @Binding var values: [String]
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(title).bold()
        Spacer()
        Button("Add") { values.append("") }
      }
      ForEach(values.indices, id: \.self) { i in
        HStack {
          TextField(
            "NAME=value",
            text: Binding(
              get: { values.indices.contains(i) ? values[i] : "" },
              set: { if values.indices.contains(i) { values[i] = $0 } })
          ).font(.body.monospaced())
          Button {
            if values.indices.contains(i) { values.remove(at: i) }
          } label: {
            Image(systemName: "minus.circle")
          }.accessibilityLabel("Remove line")
        }
      }
    }
  }
}
