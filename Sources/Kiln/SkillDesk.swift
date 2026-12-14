import AppKit
import SwiftUI

struct SkillProfile: Decodable, Identifiable {
  let name, stamp: String
  let members: [String: String]
  var id: String { name }
  static func linkCommand(mac: Bool, claude: Bool) -> String {
    let source = mac ? "/Volumes/My Shared Files/KilnSkills" : "/kiln-skills"
    let client = claude ? ".claude" : ".agents"
    return """
      (set -eu
      src="\(source)"
      [ -d "$src" ] || { echo 'Skill mount missing'; exit 1; }
      dir="$HOME/\(client)"
      [ ! -L "$dir" ] && [ ! -L "$dir/skills" ] || exit 1
      mkdir -p "$dir/skills"
      for folder in "$src"/*; do
        [ -f "$folder/SKILL.md" ] || continue
        dest="$dir/skills/$(basename "$folder")"
        if [ ! -e "$dest" ] && [ ! -L "$dest" ]; then ln -s "$folder" "$dest"; fi
      done)
      """
  }
  var pin: [String: String] { ["profile": name, "stamp": stamp] }
}

struct LibrarySkill: Decodable, Identifiable {
  let id, name, description, source, license: String
  let verified: Bool
  let size: Int
  let scripts, files, flags: [String]
  var summary: String { name + " · " + String(id.prefix(10)) }
}

struct SkillLibrary: Decodable {
  var revision = ""
  var profiles = [SkillProfile]()
  var bindings = [String: String]()
  var skills = [LibrarySkill]()
}

struct SkillDesk: View {
  struct Listing: Decodable, Identifiable {
    let name, source, provider: String
    var id: String { source }
  }
  struct Inspection: Decodable, Identifiable {
    let skill: LibrarySkill
    let text, diff, file: String
    var id: String { skill.id }
  }
  @ObservedObject var desk: CIDesk
  let query: String
  @State private var db = SkillLibrary()
  @State private var listings = [Listing]()
  @State private var provider = "Anthropic"
  @State private var repo = ""
  @State private var reference = ""
  @State private var section = "Discover"
  @State private var busy = false
  @State private var error = ""
  @State private var message = ""
  @State private var inspection: Inspection?
  @State private var file = "SKILL.md"
  @State private var name = ""
  @State private var selected = Set<String>()
  @State private var recipients = [ToolTarget]()
  @State private var target = ""
  @State private var script = ""
  @State private var prompt = ""
  @State private var pending: [String: Any] = [:]
  @State private var operation = ""
  @State private var confirm = false

  private var targets: [ToolTarget] {
    desk.snapshot.projects.flatMap { p in
      [
        ToolTarget(id: "agent:codex:" + p.id, title: p.name + " · Codex", group: "Project"),
        ToolTarget(id: "agent:claude:" + p.id, title: p.name + " · Claude Code", group: "Project"),
      ]
    } + recipients
  }
  private var profile: SkillProfile? { db.profiles.first { $0.name == name } }
  private var sourceURL: URL {
    switch provider {
    case "OpenAI": return URL(string: "https://github.com/openai/plugins")!
    case "Chainguard":
      return URL(string: "https://www.chainguard.dev/docs/chainguard/agent-skills/public-registry")!
    case "Anthropic": return URL(string: "https://github.com/anthropics/skills")!
    case "GitHub": return URL(string: "https://github.com")!
    default: return URL(string: "https://agentskills.io/specification")!
    }
  }

  var body: some View {
    VStack(spacing: 12) {
      DiscoverHeader(
        title: "Skill Library", subtitle: "Inspect the files. Choose who can read them.",
        art: .aurora)
      HStack {
        Picker("Library", selection: $section) {
          Text("Discover").tag("Discover")
          Text("Saved · \(db.skills.count)").tag("Saved")
          Text("Profiles · \(db.profiles.count)").tag("Profiles")
        }.labelsHidden().pickerStyle(.segmented)
        if busy { ProgressView().controlSize(.small) }
        Button {
          reload()
        } label: {
          Image(systemName: "arrow.clockwise")
        }.help("Refresh skill library")
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 13) {
          if !error.isEmpty {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
              .textSelection(.enabled)
          }
          if !message.isEmpty { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
          if section == "Discover" {
            discover
          } else if section == "Saved" {
            saved
          } else {
            profiles
          }
        }.padding(3)
      }
    }.disabled(busy)
      .task { if !desk.preview { reload() } }
      .sheet(isPresented: Binding(get: { inspection != nil }, set: { if !$0 { inspection = nil } }))
    {
      if let inspection { inspector(inspection) }
    }
      .alert(prompt, isPresented: $confirm) {
        Button("Continue") { submit(operation, pending) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          operation == "bind"
            ? "This recipient can read the selected skills and their complete files. Skills may affect agent behavior. No additional tools or credentials are granted."
            : "Profile edits revoke assignments. Restart active recipients to remove existing mounts. Permanent copies are unaffected."
        )
      }
  }

  private var discover: some View {
    Group {
      HStack {
        Picker("Source", selection: $provider) {
          ForEach(["Anthropic", "OpenAI", "Chainguard", "GitHub", "Local", "Kiln"], id: \.self) {
            Text($0)
          }
        }.frame(maxWidth: 240).onChange(of: provider) { _ in
          listings = []
          error = ""
          message = ""
          reference = ""
        }
        Link("Open source ↗", destination: sourceURL)
        Spacer()
        Button("Browse") { browse() }.buttonStyle(CIActionStyle())
      }
      if provider == "GitHub" {
        TextField("Public owner/repository", text: $repo).textFieldStyle(.roundedBorder)
      }
      if provider == "Chainguard" {
        Text(
          "Requires chainctl and a Chainguard login. Kiln checks the signature during every pull."
        ).foregroundStyle(.secondary)
        TextField("skills.cgr.dev/public/…:tag", text: $reference).textFieldStyle(.roundedBorder)
        HStack {
          Button("Inspect reference") { inspect(["source": reference]) }.disabled(
            !reference.hasPrefix("skills.cgr.dev/public/"))
          Link(
            "Skills MCP setup ↗",
            destination: URL(
              string: "https://www.chainguard.dev/docs/chainguard/agent-skills/public-skills-mcp")!)
        }
      }
      Text(
        "Only individual skill folders are imported. Inspect scripts, licensing and dependencies before use. Plugin hooks, logins and MCP servers stay separate."
      ).font(.callout).foregroundStyle(.secondary)
      Button("Inspect a local folder…") {
        let dialog = NSOpenPanel()
        dialog.canChooseDirectories = true
        dialog.canChooseFiles = false
        if dialog.runModal() == .OK, let url = dialog.url {
          inspect(["source": url.resolvingSymlinksInPath().path])
        }
      }
      if listings.isEmpty {
        ForEach(["Anthropic", "OpenAI", "Chainguard", "Local", "Kiln"], id: \.self) { source in
          HStack(spacing: 12) {
            DiscoverBadge(
              icon: source == "Chainguard"
                ? "shield.lefthalf.filled"
                : source == "Local"
                  ? "desktopcomputer" : source == "Kiln" ? "flame" : "books.vertical",
              color: source == "OpenAI"
                ? .teal : source == "Anthropic" ? .orange : LibraryTheme.violet)
            VStack(alignment: .leading, spacing: 3) {
              Text(source).bold()
              Text(
                [
                  "Anthropic": "Claude skills and examples",
                  "OpenAI": "Skills from the Codex plugins catalog",
                  "Chainguard": "Hardened public skills",
                  "Local": "Skills installed for your Mac user",
                  "Kiln": "Workspace and scanning shortcuts",
                ][source] ?? ""
              ).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Browse") {
              provider = source
              browse(source)
            }
          }.padding(12).modifier(LibraryGlassSurface())
        }
      } else {
        let matches = listings.filter { ($0.name + " " + $0.source).containsSearchTerms(query) }
        Text("\(matches.count) skills").font(.headline)
        ForEach(matches) { row in
          HStack {
            VStack(alignment: .leading) {
              Text(row.name).fontWeight(.medium)
              Text(row.source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                .truncationMode(.middle)
            }
            Spacer()
            Button("Inspect") { inspect(["source": row.source]) }
          }.padding(.vertical, 5)
          Divider()
        }
      }
    }
  }

  private var saved: some View {
    Group {
      if db.skills.isEmpty { Text("Select Discover to review and save your first skill.") }
      ForEach(db.skills.filter { ($0.name + " " + $0.description).containsSearchTerms(query) }) {
        skill in
        VStack(alignment: .leading, spacing: 9) {
          Label(skill.summary, systemImage: skill.verified ? "checkmark.seal.fill" : "doc.text")
            .font(.headline)
          Text(skill.description).lineLimit(3).foregroundStyle(.secondary)
          Text(skill.source).textSelection(.enabled).font(.caption)
          HStack {
            Button("Inspect & test") { inspect(["id": skill.id]) }
            Button("Check update") { inspect(["source": skill.source]) }
            Spacer()
            Button("Remove", role: .destructive) {
              ask("forget", ["id": skill.id], "Remove \(skill.name) from the library?")
            }
          }
        }.padding(14).modifier(LibraryGlassSurface())
      }
    }
  }

  private func inspector(_ info: Inspection) -> some View {
    let s = info.skill
    let installed = db.skills.contains { $0.id == s.id }
    return VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(s.name).font(.title2.bold())
        Spacer()
        Button("Done") {
          inspection = nil
          message = ""
          error = ""
        }.keyboardShortcut(.cancelAction)
      }
      Text(s.source).textSelection(.enabled).foregroundStyle(.secondary)
      HStack {
        Label(
          s.verified ? "Chainguard verified on pull" : "No verified signature",
          systemImage: s.verified ? "checkmark.seal.fill" : "questionmark.diamond")
        Text("· \(s.files.count) files · \(s.size) bytes · \(s.license)").lineLimit(2)
      }.font(.callout)
      Text(s.id).font(.caption.monospaced()).textSelection(.enabled)
      Text(
        s.flags.isEmpty
          ? "No matching review flags. This does not establish safety."
          : s.flags.joined(separator: "   ·   ")
      ).foregroundStyle(.orange)
      Picker("Inspect", selection: $file) {
        ForEach(s.files, id: \.self) { Text($0) }
        if !info.diff.isEmpty { Text("Changes since saved version").tag("*diff") }
      }.onChange(of: file) { value in
        if value != "*diff" {
          var args = installed ? ["id": s.id] : ["source": s.source]
          args["file"] = value
          args["reviewed"] = s.id
          inspect(args, expected: s.id)
        }
      }
      ScrollView {
        Text(
          verbatim: file == "*diff"
            ? info.diff : (info.file == file ? info.text : busy ? "Loading…" : "File unavailable.")
        )
        .font(.system(.callout, design: .monospaced)).textSelection(.enabled).frame(
          maxWidth: .infinity, alignment: .leading
        ).padding(12)
      }.background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
      if !error.isEmpty {
        Text(error).foregroundStyle(.orange).lineLimit(4).textSelection(.enabled)
      }
      if !message.isEmpty {
        ScrollView { Text(message).textSelection(.enabled) }.frame(maxHeight: 80)
      }
      if busy { ProgressView().controlSize(.small) }
      if installed {
        Text(
          "Test in a disposable Linux container without guest networking or credentials. A selected script runs against a sample folder. Image pulls may use the Mac’s network."
        ).font(.caption).foregroundStyle(.secondary)
        HStack {
          Picker("Test", selection: $script) {
            Text("Check mount only").tag("")
            ForEach(s.scripts.filter { $0.hasSuffix(".sh") || $0.hasSuffix(".py") }, id: \.self) {
              Text($0)
            }
          }
          Button(script.isEmpty ? "Test mount" : "Run selected script") {
            submit("drive", ["id": s.id, "script": script])
          }
        }
      } else {
        Button("Save reviewed revision") { submit("import", ["source": s.source, "id": s.id]) }
          .buttonStyle(CIActionStyle())
      }
    }.disabled(busy).padding(22).frame(width: 660, height: 570)
  }

  private var profiles: some View {
    Group {
      HStack {
        Text("Skill profiles").font(.title3.bold())
        Spacer()
        Button("New profile") {
          name = ""
          selected = []
        }
      }
      ForEach(db.profiles) { p in
        Button {
          name = p.name
          selected = Set(p.members.values)
        } label: {
          HStack {
            DiscoverBadge(
              icon: "books.vertical",
              color: name == p.name ? LibraryTheme.berry : LibraryTheme.violet)
            VStack(alignment: .leading) {
              Text(p.name).bold()
              Text(p.members.keys.sorted().joined(separator: ", ")).foregroundStyle(.secondary)
                .lineLimit(2)
            }
            Spacer()
            Text("\(db.bindings.values.filter { $0 == p.name }.count) assigned").foregroundStyle(
              .secondary)
          }.contentShape(Rectangle()).padding(10).modifier(LibraryGlassSurface())
        }.buttonStyle(.plain)
      }
      if db.skills.isEmpty {
        Text("Save a skill first, then choose the revisions to include.")
      } else {
        TextField("Profile name · lowercase, no spaces", text: $name).textFieldStyle(.roundedBorder)
        ForEach(db.skills) { s in
          Toggle(
            s.summary,
            isOn: Binding(
              get: { selected.contains(s.id) },
              set: { if $0 { selected.insert(s.id) } else { selected.remove(s.id) } }))
        }
        HStack {
          Button("Save profile") {
            let fields: [String: Any] = ["name": name, "skills": selected.sorted()]
            if profile != nil {
              ask("profile", fields, "Replace this profile and revoke previous assignments?")
            } else {
              submit("profile", fields)
            }
          }.buttonStyle(CIActionStyle()).disabled(selected.isEmpty || name.isEmpty)
          if let p = profile {
            Button("Export folder…") { export(p) }
            Button("Remove", role: .destructive) {
              ask("remove", ["name": p.name], "Remove \(p.name) and revoke assignments?")
            }
          }
        }
        if let p = profile, selected == Set(p.members.values) { assignment(p) }
      }
    }
  }

  private func assignment(_ p: SkillProfile) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Divider()
      Text("Assignments").font(.headline)
      Text(
        "Hybrid and Isolated workers read skills on request. Start a new task after changes. Restart a VM or container to refresh its read-only KilnSkills or /kiln-skills folder. For guest clients, copy the setup command and run it inside the guest to link the mounted skills. Existing skills are left untouched."
      ).font(.callout).foregroundStyle(.secondary)
      Menu("Copy guest setup command") {
        ForEach(["Container", "macOS VM"], id: \.self) { guest in
          ForEach(["Claude Code", "Codex"], id: \.self) { client in
            Button(guest + " · " + client) {
              let command = SkillProfile.linkCommand(
                mac: guest == "macOS VM", claude: client == "Claude Code")
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(command, forType: .string)
              message = "Copied for " + client + ". Run in the guest shell."
            }
          }
        }
      }.fixedSize()
      Picker("Recipient", selection: $target) {
        Text("Select a project worker, VM or container").tag("")
        ForEach(targets) { t in Text(t.group + " · " + t.title).tag(t.id) }
      }
      HStack {
        Button("Assign…") {
          let label = targets.first { $0.id == target }?.title ?? ""
          ask("bind", ["target": target, "name": name], "Assign \(name) to \(label)?")
        }.disabled(!targets.contains { $0.id == target })
        Button("Load cached images") { loadTargets() }
      }
      if let existing = db.bindings[target], existing != p.name {
        Text("Replaces \(existing) for this recipient.").foregroundStyle(.orange)
      }
      ForEach(db.bindings.keys.sorted().filter { db.bindings[$0] == p.name }, id: \.self) { key in
        HStack {
          Text(targets.first { $0.id == key }?.title ?? key).lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("Revoke") { submit("bind", ["target": key, "name": ""]) }
        }
      }
    }
  }

  private func export(_ p: SkillProfile) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = p.name
    if panel.runModal() == .OK, let url = panel.url {
      submit("export", ["name": p.name, "path": url.path])
    }
  }
  private func ask(_ op: String, _ args: [String: Any], _ title: String) {
    operation = op
    pending = args
    prompt = title
    confirm = true
  }
  private func perform(_ work: @escaping @MainActor () async throws -> Void) {
    guard !busy else { return }
    busy = true
    error = ""
    message = ""
    Task { @MainActor in
      defer { busy = false }
      do { try await work() } catch { self.error = error.localizedDescription }
    }
  }
  private func submit(_ op: String, _ fields: [String: Any]) {
    var args = fields
    args["revision"] = db.revision
    perform {
      if ["drive", "export"].contains(op) {
        message = try await DiscoveryAPI.call(op, args, as: DiscoveryAPI.Message.self).message
        return
      }
      db = try await DiscoveryAPI.call(op, args, as: SkillLibrary.self)
      if op == "import" {
        inspection = nil
        section = "Saved"
      }
      if op == "remove" {
        name = ""
        selected = []
      }
      message =
        op == "bind"
        ? "Assignment saved. Restart the recipient to change mounted files." : "Library saved."
    }
  }
  private func reload() {
    perform {
      db = try await DiscoveryAPI.call("list", as: SkillLibrary.self)
      selected = []
      name = ""
      target = ""
      recipients = await Task.detached { ToolTarget.guestTargets() }.value
    }
  }
  private func loadTargets() {
    perform {
      let items = try await Task.detached { try ContainerRuntime.images(["list"]) }.value
      var seen = Set<String>()
      recipients.removeAll { $0.group == "Image" }
      recipients += items.filter { seen.insert($0.digest).inserted }.map {
        ToolTarget(
          id: "image:" + $0.digest, title: $0.reference + " · " + String($0.digest.prefix(17)),
          group: "Image")
      }
    }
  }
  private func browse(_ selectedSource: String? = nil) {
    let source = selectedSource ?? provider
    perform {
      listings = try await DiscoveryAPI.call(
        "browse", ["provider": source, "repo": repo], as: [Listing].self)
      if listings.isEmpty { message = "No skill folders found." }
    }
  }
  private func inspect(_ args: [String: String], expected: String? = nil) {
    perform {
      let value = try await DiscoveryAPI.call("inspect", args, as: Inspection.self)
      if let expected, expected != value.id {
        throw ContainerIssue("Source changed. Reopen the skill.")
      }
      if expected == nil {
        file = "SKILL.md"
        script = ""
      }
      inspection = value
    }
  }
}
