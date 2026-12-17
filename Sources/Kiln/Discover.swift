import AppKit
import SwiftUI

struct DiscoverHeader: View {
  let title: String
  let subtitle: String
  let art: GuestArtwork
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.system(size: 26, weight: .bold, design: .rounded))
      Text(subtitle).font(.callout)
    }.foregroundStyle(.white).padding(20).frame(
      maxWidth: .infinity, minHeight: 106, alignment: .leading
    )
    .background(alignment: .trailing) {
      ZStack(alignment: .trailing) {
        Color(red: 0.10, green: 0.08, blue: 0.23)
        GuestLandscape(artwork: art).frame(width: 390)
          .mask(
            LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing))
      }.clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
  }
}

struct DiscoverBadge: View {
  let icon: String
  var color = LibraryTheme.violet
  var body: some View {
    Image(systemName: icon).font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
      .frame(width: 42, height: 42).background(
        color.gradient, in: RoundedRectangle(cornerRadius: 12)
      )
      .accessibilityHidden(true)
  }
}

enum DiscoveryAPI {
  static func call<T: Decodable>(_ action: String, _ input: [String: Any] = [:], as: T.Type)
    async throws -> T
  {
    let data = try JSONSerialization.data(withJSONObject: input)
    let response = try await CITool.invoke(
      ["discover", action], input: String(decoding: data, as: UTF8.self))
    return try JSONDecoder().decode(T.self, from: response)
  }
  struct Message: Decodable { let message: String }
}

enum BaseSource: String, CaseIterable, Identifiable {
  case apple = "macOS from Apple"
  case xcode = "macOS + Xcode"
  case mac = "macOS base"
  case vanilla = "macOS vanilla"
  case ubuntu = "Ubuntu"
  case debian = "Debian"
  case ubuntuDesktop = "Ubuntu Desktop ISO"
  case linux = "Ubuntu Server ISO"
  case oci = "Custom Tart image"
  var id: Self { self }
  var art: GuestArtwork {
    switch self {
    case .apple: return .bridge
    case .xcode: return .harbor
    case .mac: return .alpine
    case .vanilla: return .coast
    case .ubuntu: return .desert
    case .debian: return .balloons
    case .ubuntuDesktop: return .islands
    case .linux: return .meadow
    case .oci: return .orbit
    }
  }
  var installerEdition: UbuntuEdition? {
    switch self {
    case .ubuntuDesktop: return .desktop
    case .linux: return .server
    default: return nil
    }
  }
  var provider: String {
    switch self {
    case .apple: return "Apple · Latest compatible IPSW or local file"
    case .ubuntuDesktop: return "Canonical · ARM64 Linux · Graphical desktop"
    case .linux: return "Canonical · ARM64 Linux · Command line"
    case .oci: return "Registry · Tag or pinned digest"
    default: return "Cirrus Labs · Prepared Tart image"
    }
  }
  var link: URL {
    switch self {
    case .apple: return URL(string: "https://developer.apple.com/download/")!
    case .ubuntuDesktop: return UbuntuEdition.desktop.website
    case .linux: return UbuntuEdition.server.website
    default: return URL(string: "https://tart.run/quick-start/")!
    }
  }
  static let macVersions = ["Golden Gate", "Tahoe", "Sequoia", "Sonoma"]

  static func preferredVersion(host: Int) -> String {
    switch host {
    case 27...: return "Golden Gate"
    case 26: return "Tahoe"
    case 15: return "Sequoia"
    default: return "Sonoma"
    }
  }

  func image(_ os: String) -> String {
    switch self {
    case .ubuntu, .debian: return "ghcr.io/cirruslabs/" + rawValue.lowercased() + ":latest"
    case .xcode, .mac, .vanilla:
      let variant = self == .mac ? "base" : self == .xcode ? "xcode" : "vanilla"
      let slug = os.lowercased().replacingOccurrences(of: " ", with: "-")
      return "ghcr.io/cirruslabs/macos-\(slug)-\(variant):latest"
    default: return ""
    }
  }
}

struct BaseChoice: Identifiable {
  let source: BaseSource
  let version: String
  var id: BaseSource { source }
}

struct BaseGallery: View {
  @EnvironmentObject var store: LibraryStore
  @State private var version = BaseSource.preferredVersion(host: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
  @State private var choice: BaseChoice?
  @State private var tab = "Browse"
  @State private var query = ""
  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Picker("VM images", selection: $tab) {
          Text("Browse").tag("Browse")
          Text("Build my Mac").tag("Build")
        }.pickerStyle(.segmented).labelsHidden().frame(width: 260)
        Spacer()
        if tab == "Browse" {
          TextField("Find a base", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
        }
      }
      ScrollView {
        if tab == "Build" {
          MacBuilder()
        } else {
          VStack(alignment: .leading, spacing: 14) {
            DiscoverHeader(
              title: "Choose a starting point",
              subtitle: "Install a system or clone a prepared VM.", art: .fuji)
            HStack {
              Picker("Cirrus Labs macOS", selection: $version) {
                ForEach(BaseSource.macVersions, id: \.self) { name in
                  Text(name == "Golden Gate" ? "Golden Gate (27)" : name).tag(name)
                }
              }.fixedSize()
              Spacer()
              Link("All Tart images ↗", destination: BaseSource.mac.link)
            }
            Text(
              "Prepared images can use public default passwords. Change them before sharing. Apple installers use the latest compatible release by default."
            ).font(.callout).foregroundStyle(.secondary)
            let matches = BaseSource.allCases.filter {
              let image = $0.image(version)
              let aliases = image.contains("macos-golden-gate-") ? " Golden Gate GoldenGate macOS 27" : ""
              return ($0.rawValue + " " + $0.provider + " " + image + aliases).containsSearchTerms(query)
            }
            if matches.isEmpty {
              Text("No matching base. Try macOS, Ubuntu or OCI.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 14)], spacing: 14) {
              ForEach(matches) { item in
                VStack(alignment: .leading, spacing: 9) {
                  GuestLandscape(artwork: item.art).frame(height: 84).clipShape(
                    RoundedRectangle(cornerRadius: 12))
                  Text(item.rawValue).font(.title3.bold())
                  Text(item.provider).font(.callout).foregroundStyle(.secondary)
                  if let edition = item.installerEdition {
                    UbuntuGalleryActions(downloads: store.ubuntuDownloads, edition: edition) {
                      choice = BaseChoice(source: item, version: version)
                    }.disabled(store.isBusy)
                  } else {
                    let image = item.image(version)
                    Text(image.isEmpty ? (item == .apple ? "Use latest or select an IPSW." : "Use your own OCI registry.") : image)
                      .lineLimit(1).truncationMode(.middle).textSelection(.enabled).font(.caption)
                    HStack {
                      Link("Source ↗", destination: item.link)
                      Spacer()
                      Button("Configure…") { choice = BaseChoice(source: item, version: version) }
                        .buttonStyle(CIActionStyle()).disabled(store.isBusy)
                    }
                  }
                }.padding(13).modifier(LibraryGlassSurface())
              }
            }
          }
        }
      }
    }.sheet(item: $choice) { item in CreateVMSheet(preset: item).environmentObject(store) }
  }
}

struct RegistryChoice: Identifiable {
  let name, reference, icon, summary: String
  var id: String { reference }
  static let samples = [
    Self(
      name: "PostgreSQL", reference: "postgres:17", icon: "cylinder.split.1x2",
      summary: "SQL database · Set POSTGRES_PASSWORD before launch"),
    Self(
      name: "Valkey", reference: "valkey/valkey:9-alpine", icon: "bolt.horizontal.circle",
      summary: "Recommended cache · Redis protocol"),
    Self(
      name: "Redis", reference: "redis:8-alpine", icon: "square.stack.3d.up",
      summary: "In-memory data store"),
    Self(
      name: "nginx", reference: "nginx:alpine", icon: "globe",
      summary: "Static sites and reverse proxy"),
    Self(
      name: "Alpine", reference: "alpine:3.22", icon: "mountain.2", summary: "Minimal Linux shell"),
    Self(
      name: "Python", reference: "python:3.13-bookworm",
      icon: "chevron.left.forwardslash.chevron.right", summary: "Python development environment"),
    Self(
      name: "Node.js", reference: "node:22-bookworm", icon: "hexagon", summary: "JavaScript runtime"
    ),
  ]
  static func hardened(_ reference: String) -> URL? {
    let repo =
      ContainerSpec.reference(reference).split(separator: "/").last?.split(separator: ":").first
      .map(String.init) ?? ""
    guard
      let name = [
        "node": "node", "python": "python", "postgres": "postgres", "nginx": "nginx",
        "redis": "redis", "alpine": "wolfi-base",
      ][repo]
    else { return nil }
    return URL(string: "https://images.chainguard.dev/directory/image/" + name + "/overview")
  }
  static func hub(_ query: String) -> URL {
    var url = URLComponents(string: "https://hub.docker.com/search")!
    url.queryItems = [.init(name: "q", value: query)]
    return url.url!
  }
}

struct RegistryShelf: View {
  @Binding var reference: String
  @State private var query = ""
  @State private var browse = false
  let useInKit: (String) -> Void
  let use: (String) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        TextField("Search Docker Hub", text: $query).textFieldStyle(.roundedBorder)
          .onSubmit { NSWorkspace.shared.open(RegistryChoice.hub(query)) }
        Button("Browse…") { browse = true }
        Link("Docker Hub ↗", destination: RegistryChoice.hub(query))
        Link("Chainguard ↗", destination: URL(string: "https://images.chainguard.dev/")!)
        Link("GHCR ↗", destination: URL(string: "https://github.com/features/packages")!)
      }
      .sheet(isPresented: $browse) { DockerBrowse(reference: $reference, query: query) }
      let choices = RegistryChoice.samples.filter {
        ($0.name + " " + $0.reference + " " + $0.summary).containsSearchTerms(query)
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 175))], spacing: 8) {
        ForEach(choices) { item in
          Button {
            reference = item.reference
          } label: {
            HStack {
              DiscoverBadge(
                icon: item.icon,
                color: reference == item.reference ? LibraryTheme.berry : LibraryTheme.mint)
              VStack(alignment: .leading) {
                Text(item.name).bold()
                Text(item.reference).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer()
            }.padding(9).contentShape(Rectangle())
              .background(
                reference == item.reference
                  ? LibraryTheme.berry.opacity(0.12) : Color.primary.opacity(0.04),
                in: RoundedRectangle(cornerRadius: 12))
          }.buttonStyle(.plain).help(item.summary)
        }
      }
      if !reference.isEmpty {
        HStack {
          Button("Add to development kit…") {
            useInKit(reference)
          }
          if let url = RegistryChoice.hardened(reference) {
            Link("Compare on Chainguard ↗", destination: url)
          }
        }
      }
      if let item = RegistryChoice.samples.first(where: { $0.reference == reference }) {
        HStack {
          Text(item.summary).font(.callout).foregroundStyle(.secondary)
          Spacer()
          Button("Configure container…") { use(reference) }
        }
      } else if choices.isEmpty {
        Text("Search Docker Hub, then paste a repository above to browse its tags.")
          .foregroundStyle(.secondary)
      }
    }
  }
}

struct MacBuilder: View {
  struct Preparation: Decodable {
    let identity: String
    let script: String
  }
  @EnvironmentObject var store: LibraryStore
  @State private var base = ""
  @State private var name = "developer-mac"
  @State private var tools: Set<String> = ["gh", "git", "node", "python"]
  @State private var memory = 4096
  @State private var cpu = 4
  @State private var profiles = [SkillProfile]()
  @State private var profile = ""
  @State private var busy = false
  @State private var message = ""
  @State private var preview: Preparation?
  @State private var confirming = false
  private var selected: SkillProfile? { profiles.first { $0.name == profile } }
  private var inputs: [String: Any] {
    [
      "base": base, "name": name, "tools": tools.sorted(), "memory": memory, "cpus": cpu,
      "profile": profile, "stamp": selected?.stamp ?? "",
    ]
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      DiscoverHeader(
        title: "Build my Mac", subtitle: "Customize a fresh clone and save it as a stopped base.",
        art: .bridge)
      Text(
        "Start with a clean, stopped macOS base with a logged-in Tart Guest Agent. Choose a base with Xcode if needed. Package installation requires Homebrew in the VM. No host credentials or project folders are shared."
      )
      .foregroundStyle(.secondary)
      Picker("Source", selection: $base) {
        Text("Choose a stopped base").tag("")
        ForEach(
          store.cloneSources.filter {
            $0.State.lowercased() == "stopped"
              && store.operatingSystems[$0.Name] != "linux"
          }
        ) { vm in Text(store.sourceLabel(vm)).tag(vm.Name) }
      }
      TextField("New VM name", text: $name).textFieldStyle(.roundedBorder)
      HStack {
        Stepper("\(cpu) CPUs", value: $cpu, in: 1...16)
        Stepper("\(memory / 1024) GB memory", value: $memory, in: 2048...32768, step: 1024)
      }
      Text("Developer tools").font(.headline)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], spacing: 12) {
        ForEach(
          ["git", "gh", "node", "python", "go", "rust", "maven", "gradle", "claude-code", "codex"],
          id: \.self
        ) { tool in
          Toggle(
            tool,
            isOn: Binding(
              get: { tools.contains(tool) },
              set: { if $0 { tools.insert(tool) } else { tools.remove(tool) } }))
        }
      }
      Picker("Bake in skills", selection: $profile) {
        Text("None").tag("")
        ForEach(profiles) { p in Text(p.name).tag(p.name) }
      }
      if let selected {
        Text(
          "Permanent copies for both clients · "
            + selected.members.keys.sorted().joined(separator: ", ")
        ).foregroundStyle(.orange)
      }
      if let preview {
        Text(preview.script).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        Button("Build base…") { confirming = true }.buttonStyle(CIActionStyle())
      } else {
        Button("Review provisioning script") { run(false) }.buttonStyle(CIActionStyle())
          .disabled(base.isEmpty || name.isEmpty || (!profile.isEmpty && selected == nil))
      }
      if busy { ProgressView().controlSize(.small) }
      if !message.isEmpty { Text(message).textSelection(.enabled) }
    }.padding(3).disabled(busy)
      .task {
        do { profiles = try await DiscoveryAPI.call("list", as: SkillLibrary.self).profiles } catch
        { message = error.localizedDescription }
      }
      .onChange(of: [base, name, profile, String(cpu), String(memory)] + tools.sorted()) { _ in
        preview = nil
        message = ""
      }
      .alert("Build a new local base?", isPresented: $confirming) {
        Button("Build") { run(true) }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text(
          "This boots a private clone. Selected tools can download packages and run installers inside the clone. Permanent skills survive revocation. The source VM stays stopped."
        )
      }
  }
  private func run(_ build: Bool) {
    var args = inputs
    if build {
      guard !store.isBusy else { message = "Wait for the current operation to finish."; return }
      args["identity"] = preview?.identity
      let library = store
      let target = name, options = args
      library.submitMac(target, action: "Build Mac") { store in
        // BaseBuilder acquires the same cross-process admission lock for its clone.
        store.macGate = nil
        store.beginCreation(target)
        store.operation?.stage = "Provisioning a private clone…"
        Task {
          defer { store.refresh() }
          do {
            let result = try await DiscoveryAPI.call("build", options, as: DiscoveryAPI.Message.self)
            store.endCreation(true)
            store.operation?.detail = result.message
          } catch {
            store.endCreation(false)
            store.errorMessage = error.localizedDescription
          }
        }
      }
      return
    }
    busy = true
    message = ""
    Task {
      defer { busy = false }
      do {
        preview = try await DiscoveryAPI.call("prepare", args, as: Preparation.self)
      } catch { message = error.localizedDescription }
    }
  }
}
