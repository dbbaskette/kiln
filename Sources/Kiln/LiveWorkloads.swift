import SwiftUI

struct RunPreview: Decodable, Identifiable {
    struct Check: Decodable {
        let name, platform, image: String
        let services, secrets: [String]
        var serviceImages: [String: String]?
        var servicePorts: [String: Int]?
        var trivy: Bool?
        var command, reason: String?
    }
    let digest: String
    let memory: Int
    let checks: [Check]
    var args = [String]()
    var mode = ""
    var branch, security: String?
    var impact: CIImpact?
    var modeName: String {
        ["affected": "Affected checks", "quick": "Quick Test", "full": "Full CI", "release": "Release Test"][mode] ?? "CI"
    }
    var scanSummary: String {
        guard checks.contains(where: { $0.trivy == true }) else { return "No Kiln scan in this run" }
        return ["block": "Trivy · block all findings", "block-new": "Trivy · block new findings",
                "report": "Trivy · report only"][security ?? ""] ?? "Trivy scan included"
    }
    var id: String { args.joined(separator: "/") }
    enum CodingKeys: CodingKey { case memory, checks, digest, branch, security, impact }
}

struct RunPreviewSheet: View {
    let plan: RunPreview
    @ObservedObject var desk: CIDesk
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Review " + plan.modeName, systemImage: "play.circle.fill")
                .font(.system(.title, design: .rounded).bold())
            if let project = desk.snapshot.projects.first(where: { $0.id == plan.args.dropFirst().first }) {
                Label([project.name, plan.branch].compactMap { $0 }.joined(separator: " · "), systemImage: "folder").font(.headline)
                Text(project.path).lineLimit(1).truncationMode(.middle).help(project.path).font(.caption)
            }
            Label(plan.scanSummary,
                  systemImage:"shield.lefthalf.filled").font(.headline)
            Text("\(plan.memory) MiB guest budget · Mac steps use their base settings.").foregroundStyle(.secondary)
            ScrollView {
                if let impact = plan.impact { ImpactSummary(impact: impact) }
                ForEach(plan.checks.indices, id: \.self) { i in
                    let check = plan.checks[i]
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(i + 1). \(check.name)").font(.headline)
                        Text(CIStep(name: check.name, platform: check.platform, status: "Waiting").destination + " · " + check.image).foregroundStyle(.secondary)
                        if let reason = check.reason, plan.impact?.reason.isEmpty == true {
                            Label(reason, systemImage: "point.3.connected.trianglepath.dotted").font(.callout)
                        }
                        if let command = check.command {
                            DisclosureGroup("Command") {
                                Text(command).font(.callout.monospaced()).textSelection(.enabled)
                            }
                        }
                        if !check.services.isEmpty {
                            Label("Disposable service containers", systemImage: "shippingbox").fontWeight(.medium)
                            ForEach(check.services, id: \.self) { name in
                                Text([name, check.serviceImages?[name], check.servicePorts?[name].map { "TCP " + String($0) }]
                                    .compactMap { $0 }.joined(separator: " · ")).font(.callout)
                            }
                        }
                        if !check.secrets.isEmpty { Label(check.secrets.joined(separator: ", "), systemImage: "key") }
                    }.padding().frame(maxWidth: .infinity, alignment: .leading).modifier(LibraryGlassSurface())
                }
            }
            Text("Networked guests receive a disposable copy including uncommitted files. Only run trusted code.").font(.callout)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if plan.impact != nil, plan.args.count >= 2 {
                    Button("Review Full CI") {
                        dismiss()
                        desk.command(["run", plan.args[1], "full"])
                    }
                }
                Button("Start " + plan.modeName) { dismiss(); desk.command(plan.args, confirmed: true) }.buttonStyle(CIActionStyle())
            }
        }.padding(22).frame(width: 590, height: 580).background(LibraryBackdrop())
    }
}

struct LiveWorkloads: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var containers: ContainerDesk
    @ObservedObject var desk: CIDesk
    let query: String
    let refreshRequest: Int
    @Binding var selectedCluster: String
    let open: (String) -> Void
    @State private var infrastructure: [InfraMachine] = []
    @State private var inventoryError = ""
    @State private var loaded = false
    @Environment(\.scenePhase) private var phase
    private var machines: [VM] { store.machines.filter { $0.isLocal && $0.Running } }
    private var guests: [ContainerItem] { containers.items.filter { $0.status.phase.active } }
    private var jobs: [CIRun] { desk.snapshot.runs.filter { $0.inProgress || $0.needsCleanup } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    Label("What’s Running", systemImage: "waveform.path.ecg").font(.system(.largeTitle, design: .rounded).bold())
                    let active = jobs.filter(\.inProgress).count
                    Text("\(machines.count) \(machines.count == 1 ? "VM" : "VMs")  ·  \(guests.count) \(guests.count == 1 ? "container" : "containers")  ·  \(active) \(active == 1 ? "job" : "jobs")")
                        .font(.title3.monospacedDigit())
                    if loaded && inventoryError.isEmpty {
                        let count = infrastructure.filter(\.isLive).count
                        Text("\(count) active infrastructure \(count == 1 ? "machine" : "machines")").font(.callout)
                    }
                    let footprint = StudioMemory.footprintMiB.map { "\($0) MiB" } ?? "usage unavailable"
                    Text("Kiln app \(footprint)")
                    HStack {
                        AskKilnButton(kind: .live) {
                            let scope = query.isEmpty ? "All workloads" : "Filtered workloads"
                            var facts = [scope, "Kiln app footprint: " + footprint]
                            if !loaded || !inventoryError.isEmpty { facts.append("Infrastructure inventory incomplete") }
                            facts += workloads.prefix(60).map { entry in
                                let type = entry.id.prefix(while: { $0 != ":" })
                                let budget = entry.memory.map { " · budget \($0) MiB" } ?? ""
                                return "\(type) · \(entry.name) · \(entry.subtitle)\(budget)"
                            }
                            if workloads.count > 60 { facts.append("Additional entries omitted") }
                            return KilnQuestion(kind: .live, subject: "What’s Running · " + scope,
                                                facts: facts.joined(separator: "\n"))
                        }
                        Button("Infrastructure") { open("infrastructure") }
                        Button("Resource limits") { open("Resources") }
                        Button("Network & Ports") { open("network") }
                    }.buttonStyle(.bordered)
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.colorScheme, .dark).foregroundStyle(.white)
                    .background(LinearGradient(colors: [.indigo, LibraryTheme.berry], startPoint: .leading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
                if query.isEmpty {
                    HStack {
                        Button("Add project…") { open("Dashboard"); desk.add() }
                        Button("Run a container") { open("containers") }
                        Button("Start a stack") { open("stacks") }
                        Button("Create VM…") { open("new-vm") }
                        Button("Create cluster…") { open("new-cluster") }
                    }.controlSize(.small)
                }
                if let error = desk.error { Text(error).foregroundStyle(.orange) }
                if !inventoryError.isEmpty {
                    Label(inventoryError, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                }
                if !loaded && !desk.preview { ProgressView("Checking infrastructure…").controlSize(.small) }
                let entries = workloads
                if entries.isEmpty && (loaded || desk.preview) && inventoryError.isEmpty && desk.error == nil {
                    if query.isEmpty {
                        Label("No workloads or pending cleanup found", systemImage: "checkmark.circle").padding()
                    } else {
                        Label("No matching workloads. Clear the search or try a name, port or job ID.", systemImage: "magnifyingglass")
                            .foregroundStyle(.secondary).padding()
                    }
                }
                ForEach(entries) { entry in
                    row(entry.name, entry.subtitle, entry.memory, entry.symbol, entry.destination)
                }
                if query.isEmpty && !desk.snapshot.projects.isEmpty {
                    Divider()
                    Text("Recent projects").font(.title3.bold())
                    ForEach(desk.recentProjects.prefix(5)) { project in
                        let latest = desk.snapshot.runs.filter { $0.scopeID == project.id }.max { $0.started < $1.started }
                        HStack {
                            Button(project.name) { open(project.id) }.buttonStyle(.link)
                            Text(project.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Spacer()
                            if let latest {
                                Button { open("job:" + latest.id) } label: {
                                    Label(latest.status, systemImage: latest.hasIssue ? "exclamationmark.circle" : "clock")
                                }.help("Open latest run")
                            }
                        }
                    }
                }
                Text("Open a workload to manage it. Jobs may also appear as guests. Memory shows configured limits or reservations.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }.background(LibraryBackdrop())
        .task(id: RefreshKey(phase: phase, revision: refreshRequest)) {
            guard !desk.preview else { return }
            while !Task.isCancelled {
                await containers.refresh()
                await desk.refresh()
                try? await Task.sleep(nanoseconds: phase == .active ? 4_000_000_000 : 25_000_000_000)
            }
        }
        .task(id: RefreshKey(phase: phase, revision: refreshRequest)) {
            if desk.preview {
                if let machine = desk.previewCluster?.0 { infrastructure = [machine] }
                loaded = true
                return
            }
            guard phase == .active else { return }
            while !Task.isCancelled {
                do {
                    let list = try await InfraMachine.inventory()
                    guard !Task.isCancelled else { return }
                    infrastructure = list.filter { $0.isLive || $0.token == nil }
                    inventoryError = ""
                } catch {
                    guard !Task.isCancelled else { return }
                    infrastructure = []
                    inventoryError = "Couldn’t verify infrastructure. Open Infrastructure to retry."
                }
                loaded = true
                try? await Task.sleep(nanoseconds: 12_000_000_000)
            }
        }
    }

    private struct RefreshKey: Equatable {
        let phase: ScenePhase
        let revision: Int
    }

    private struct Entry: Identifiable {
        let id, name, subtitle: String
        let memory: Int?
        let symbol, destination: String
    }

    private var workloads: [Entry] {
        var rows = jobs.map { job in
            Entry(id: "job:" + job.id, name: job.displayName, subtitle: job.title + " · " + job.status + " · " + job.duration,
                  memory: job.estimate, symbol: job.needsCleanup ? "exclamationmark.triangle" : "hammer",
                  destination: job.mode == "stack" && !job.needsCleanup ? "stacks" : "job:" + job.id)
        }
        for machine in infrastructure {
            let target = machine.isCluster ? "cluster:" + machine.name : "infrastructure"
            let name = machine.isCluster ? "Kubernetes · " + machine.title : machine.title
            rows.append(Entry(id: "infra:" + machine.id, name: machine.name,
                              subtitle: machine.token == nil ? "Check infrastructure" : name + " · " + machine.state,
                              memory: machine.memory, symbol: machine.icon, destination: target))
        }
        for vm in machines {
            let type = vm.isEmulated ? "QEMU" : store.preferences.machines[vm.key]?.cloneSource.map { "Clone of " + $0 } ?? "Tart"
            rows.append(Entry(id: "machine:" + vm.id, name: vm.Name, subtitle: type + " · " + vm.State,
                              memory: store.detailsByName[vm.key]?.Memory, symbol: "desktopcomputer", destination: "machine:" + vm.id))
        }
        for guest in guests {
            let ports = guest.spec.ports.map { String($0.host) }.joined(separator: ", ")
            let id = "workload:" + guest.id.uuidString
            rows.append(Entry(id: id, name: guest.spec.name, subtitle: guest.spec.image + (ports.isEmpty ? "" : " · Ports " + ports),
                              memory: guest.spec.memory, symbol: "cube", destination: id))
        }
        return rows.filter { [$0.name, $0.subtitle, $0.id].joined(separator: " ").containsSearchTerms(query) }
    }

    private func row(_ name: String, _ subtitle: String, _ memory: Int?, _ symbol: String, _ destination: String) -> some View {
        Button {
            if destination.hasPrefix("cluster:") {
                selectedCluster = String(destination.dropFirst("cluster:".count))
                open("k8s-containers")
            } else { open(destination) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol).foregroundStyle(LibraryTheme.berry).font(.title2).frame(width: 32)
                VStack(alignment: .leading) {
                    Text(name).font(.headline)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let memory { Text("\(memory) MiB").monospacedDigit() }
                Image(systemName: "chevron.right")
            }.lineLimit(2).padding(14).modifier(LibraryGlassSurface())
        }.buttonStyle(.plain)
    }
}
