import SwiftUI

enum StudioArea: String, CaseIterable, Identifiable {
    case machines = "VMs"
    case containers = "Containers"
    case projects = "Projects"
    case agents = "Agents"
    case develop = "Develop"
    case quality = "Quality"
    case manage = "Manage"
    case stacks = "Stacks"
    var id: Self { self }
    var icon: String {
        switch self {
        case .machines: return "desktopcomputer"
        case .containers: return "cube.transparent"
        case .projects: return "folder"
        case .agents: return "sparkles"
        case .develop: return "hammer"
        case .quality: return "checkmark.seal"
        case .stacks: return "square.3.layers.3d"
        case .manage: return "slider.horizontal.3"
        }
    }
    var tint: Color {
        switch self {
        case .machines, .quality: return LibraryTheme.berry
        case .stacks, .containers, .develop: return LibraryTheme.mint
        case .agents, .manage: return LibraryTheme.violet
        case .projects: return .blue
        }
    }
    var tools: [StudioTool] { StudioTool.all.filter { $0.area == self && !$0.subpage } }
    var first: String { tools[0].id }
    var shortcut: Character { Character(String(Self.allCases.firstIndex(of: self)! + 1)) }
}

extension String {
    func containsSearchTerms(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            localizedCaseInsensitiveContains(String($0))
        }
    }
}

struct StudioTool: Identifiable {
    let id, title, icon, hint, terms: String
    let area: StudioArea
    let subpage: Bool
    init(
        _ area: StudioArea, _ id: String, _ title: String, _ icon: String, _ hint: String, _ terms: String = "",
        subpage: Bool = false
    ) {
        self.area = area
        self.id = id
        self.title = title
        self.icon = icon
        self.hint = hint
        self.terms = terms
        self.subpage = subpage
    }
    static let all: [Self] = [
        .init(.stacks, "stacks", "Stacks", "square.3.layers.3d", "Compose projects and machines", "docker compose yaml recipe branch stack"),
        .init(.stacks, "kubernetes", "Kubernetes", "helm", "Manage clusters and deploy local images", "k8s kind k3s kubectl helm pods ingress"),
        .init(.stacks, "kits", "Development Kits", "shippingbox.fill", "Analyze a project and build a kit", "discover compose recipes environment share"),
        .init(.stacks, "templates", "Templates", "rectangle.stack.badge.plus", "Start from a recipe", "examples compose"),
        .init(
            .machines, "vms", "Local VMs", "desktopcomputer", "Virtual machines and clones",
            "guest boot mac linux emulation qemu softnet"),
        .init(.machines, "clones", "Clones", "square.on.square", "Copies of local VMs and images", "lineage base"),
        .init(.machines, "favorites", "Favorites", "star", "Pinned VMs", "starred"),
        .init(.machines, "running", "Running", "play.circle", "Active VMs", "started"),
        .init(.machines, "discover", "Discover VMs", "safari", "Find base images and build a Mac", "tart macOS ubuntu desktop server linux IPSW ISO ARM64 xcode"),
        .init(.machines, "storage", "Storage", "internaldrive", "Review disk usage and reclaim space", "compact shrink free cache growth cleanup"),
        .init(.machines, "images", "Image Library", "shippingbox", "Golden, registry and cached bases", "golden publish pull oci stacked"),
        .init(
            .containers, "containers", "Containers", "cube.transparent", "Start and inspect Linux guests",
            "logs terminal ports"),
        .init(
            .containers, "builds", "Builds", "hammer.fill", "Build images and inspect history", "image builder buildx dockerfile profiles recipe compose buildpacks paketo"),
        .init(
            .containers, "catalog", "Container images", "square.stack.3d.up", "Pull and browse images", "discover docker hub chainguard ghcr oci registry"),
        .init(
            .projects, "Dashboard", "Dashboard", "rectangle.3.group", "Project activity and shortcuts", "overview home"),
        .init(
            .projects, "runs", "Local CI", "clock.arrow.circlepath", "All runs and logs",
            "test history results build quick pipeline continuous integration add project repository"),
        .init(
            .projects, "Checkpoints", "Checkpoints", "clock.arrow.2.circlepath", "Save or restore source",
            "backup snapshot"),
        .init(.projects, "Artifacts", "Artifacts", "archivebox", "Browse files from runs", "outputs report"),
        .init(
            .projects, "github", "GitHub runner", "antenna.radiowaves.left.and.right", "On-demand Actions jobs",
            "service"),
        .init(
            .agents, "skills", "Agent workspaces", "sparkles", "Connect Codex or Claude",
            "hybrid isolated chat assistant"),
        .init(.agents, "skill-library", "Skill Library", "books.vertical", "Discover, review and assign skills", "chainguard codex claude profiles kits"),
        .init(.agents, "mcp", "MCP tools", "switch.2", "Profiles and access", "servers permissions assignments tools guest connect HTTP OAuth"),
        .init(
            .develop, "Environments", "Environments", "square.stack.3d.up", "Launch a local app stack", "start preview"),
        .init(
            .develop, "Data services", "Data services", "cylinder.split.1x2", "Inspect databases and SQL",
            "postgres redis seed"),
        .init(
            .develop, "lab", "Developer lab", "waveform.path.ecg.rectangle", "Observe, debug and mock",
            "tracing diagnostics"),
        .init(
            .develop, "Observe", "Observe", "waveform.path.ecg", "Request traces, logs and RAM",
            "metrics otlp telemetry latency", subpage: true),
        .init(
            .develop, "Detective", "Detective", "magnifyingglass", "Investigate a failing test",
            "bisect git reproduce failure replay debug", subpage: true),
        .init(
            .develop, "Mock", "Mock", "testtube.2", "Simulate an API response", "fixtures delay fake errors",
            subpage: true),
        .init(
            .develop, "Gateway", "Gateway", "network", "Local addresses and ports",
            "https tls routing proxy localhost websocket", subpage: true),
        .init(
            .quality, "verify", "Kiln Verify", "checkmark.seal.fill", "Review changes and evidence",
            "reviewer checks tests"),
        .init(
            .quality, "security", "Security", "shield.lefthalf.filled", "Trivy scans and findings",
            "vulnerabilities cve cache audit"),
        .init(.quality, "Performance", "Performance", "chart.xyaxis.line", "Timings and benchmarks", "speed budget"),
        .init(
            .quality, "Dependencies", "Dependencies", "point.3.connected.trianglepath.dotted",
            "Versions and upgrade trials", "license libraries packages"),
        .init(
            .manage, "live", "What’s Running", "waveform.path.ecg", "Active workloads and cleanup", "activity monitor memory owner ports age"),
        .init(
            .manage, "infrastructure", "Infrastructure", "server.rack", "Manage Linux guest resources", "docker testcontainers engine lifecycle"),
        .init(.manage,"migration","Docker migration","arrow.right.square","Preview Compose compatibility","docker desktop import migrate"),
        .init(
            .manage, "Resources", "Resources", "memorychip", "Memory, cleanup and alerts",
            "ram limits capacity idle storage notifications"),
        .init(
            .manage, "network", "Network & Ports", "network", "Shared services and local ports",
            "LAN IP TCP QR interface forwarded networking environment ports"),
        .init(
            .manage, "secrets", "Kiln Secrets", "key.fill", "Keychain and grants",
            "tokens passwords environment credentials"),
        .init(
            .manage, "packages", "Package Library", "shippingbox.fill", "Shared package caches",
            "downloads storage npm Maven pip Gradle SwiftPM Cargo Go"),
    ]
    static func find(_ id: String?) -> Self? { all.first { $0.id == id } }
    func matches(_ query: String) -> Bool {
        let fields = "\(area.rawValue) \(title) \(hint) \(terms)"
        return fields.containsSearchTerms(query)
    }
}

struct StudioRail: View {
    static let width: CGFloat = 90
    let selected: StudioArea
    let choose: (StudioArea) -> Void
    let find: () -> Void
    var body: some View {
        VStack(spacing: 5) {
            ForEach(StudioArea.allCases) { area in
                let current = area == selected
                Button {
                    choose(area)
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: area.icon).font(.system(size: 18, weight: .medium)).frame(height: 22)
                        Text(area.rawValue).font(.system(size: 10, weight: current ? .bold : .medium)).lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }.frame(width: 72, height: 55).contentShape(Rectangle())
                        .foregroundStyle(current ? Color.white : Color.primary.opacity(0.78))
                        .background {
                            if current { RoundedRectangle(cornerRadius: 14).fill(LibraryTheme.action.gradient) }
                        }
                }.buttonStyle(.plain).help(area.tools.map(\.title).joined(separator: " · ") + "  ⌃⌘\(area.shortcut)")
                    .accessibilityAddTraits(current ? .isSelected : [])
            }
            Spacer(minLength: 4)
            Button(action: find) {
                VStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").font(.title3)
                    Text("⌘K").font(.caption.weight(.medium))
                }.frame(width: 58, height: 46).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Search all of Kiln (⌘K)").accessibilityLabel("Search all of Kiln")
        }.padding(.vertical, 9).frame(width: Self.width).frame(maxHeight: .infinity, alignment: .top)
            .background(Color.primary.opacity(0.035))
    }
}

struct StudioSidebar: View {
    @ObservedObject var desk: CIDesk
    let area: StudioArea
    let open: (String) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(area.tools) { tool in
                    row(tool)
                    if tool.id == "runs" { projects }
                    if tool.id == "lab" {
                        ForEach(StudioTool.all.filter(\.subpage)) { sub in
                            Button {
                                open(sub.id)
                            } label: {
                                Label(sub.title, systemImage: sub.icon)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6).padding(.leading, 13)
                                    .background(
                                        desk.selection == "lab" && desk.labTab == sub.id
                                            ? LibraryTheme.berry.opacity(0.11) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 9)
                                    )
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).padding(.leading, 17).help(sub.hint)
                                .accessibilityAddTraits(
                                    desk.selection == "lab" && desk.labTab == sub.id ? .isSelected : [])
                        }
                    }
                }
            }.padding(.horizontal, 9).padding(.bottom, 10)
        }
    }
    private func row(_ tool: StudioTool) -> some View {
        let current = tool.id != "lab" && (desk.selection ?? "runs") == tool.id
        return Button {
            open(tool.id)
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: tool.icon).frame(width: 18, height: 18).foregroundStyle(
                    current ? LibraryTheme.berry : area.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tool.title).font(.body.weight(.semibold))
                    Text(tool.id == "github" ? desk.snapshot.agent.status : tool.hint).font(.caption).foregroundStyle(
                        .secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(10).contentShape(Rectangle())
                .background(
                    current ? LibraryTheme.berry.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
    }
    private var projects: some View {
        VStack(spacing: 3) {
            HStack {
                Text("Repositories").foregroundStyle(.secondary).font(.callout.weight(.semibold))
                Spacer()
                Button {
                    desk.add()
                } label: {
                    Image(systemName: "plus")
                }.buttonStyle(.borderless).help("Add project").accessibilityLabel("Add project")
            }.padding(.horizontal, 10).padding(.vertical, 6)
            if desk.snapshot.projects.isEmpty {
                Button("Add a Git folder…") { desk.add() }.buttonStyle(.link).padding(.bottom, 6)
            } else {
                ForEach(desk.snapshot.projects) { project in
                    let current = desk.selection == project.id
                    Button {
                        open(project.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            Text(project.name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if let run = desk.snapshot.runs.first(where: { $0.project == project.id }) {
                                RunMark(status: run.status)
                            }
                        }.padding(.vertical, 7).padding(.horizontal, 10).contentShape(Rectangle())
                            .background(
                                current ? LibraryTheme.berry.opacity(0.12) : .clear,
                                in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain).help(project.path).accessibilityAddTraits(current ? .isSelected : [])
                }
            }
            Divider().padding(.vertical, 7)
        }
    }
}
