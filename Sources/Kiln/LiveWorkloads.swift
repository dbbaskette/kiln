import SwiftUI

struct RunPreview: Decodable, Identifiable {
    struct Check: Decodable {
        let name, platform, image: String
        let services, secrets: [String]
    }
    let memory: Int
    let checks: [Check]
    var args = [String]()
    var id: String { args.joined(separator: "/") }
    enum CodingKeys: CodingKey { case memory, checks }
}

struct RunPreviewSheet: View {
    let plan: RunPreview
    @ObservedObject var desk: CIDesk
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Review \(plan.args.last?.capitalized ?? "") run", systemImage: "play.circle.fill")
                .font(.system(.title, design: .rounded).bold())
            if let project = desk.snapshot.projects.first(where: { $0.id == plan.args.dropFirst().first }) {
                Label(project.name, systemImage: "folder").font(.headline)
                Text(project.path).lineLimit(1).truncationMode(.middle).help(project.path).font(.caption)
            }
            Text("\(plan.memory) MiB guest budget including stacks · Separate Mac steps use their base settings.")
            ScrollView {
                ForEach(plan.checks.indices, id: \.self) { i in
                    let check = plan.checks[i]
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(i + 1). \(check.name)").font(.headline)
                        Text(check.platform + " · " + check.image).foregroundStyle(.secondary)
                        if !check.services.isEmpty { Label(check.services.joined(separator: ", "), systemImage: "server.rack") }
                        if !check.secrets.isEmpty { Label(check.secrets.joined(separator: ", "), systemImage: "key") }
                    }.padding().frame(maxWidth: .infinity, alignment: .leading).modifier(LibraryGlassSurface())
                }
            }
            Text("Networked guests receive a disposable copy including uncommitted files. Only run trusted code.").font(.callout)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start run") { dismiss(); desk.command(plan.args, confirmed: true) }.buttonStyle(CIActionStyle())
            }
        }.padding(24).frame(width: 520, height: 468)
    }
}

struct LiveWorkloads: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var containers: ContainerDesk
    @ObservedObject var desk: CIDesk
    let query: String
    let open: (String) -> Void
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
                    let footprint = StudioMemory.footprintMiB.map { "\($0) MiB" } ?? "usage unavailable"
                    Text("Kiln app \(footprint)  ·  GitHub runner \(desk.snapshot.agent.status)")
                    HStack {
                        Button("Resource limits") { open("Resources") }
                        Button("Network & Ports") { open("network") }
                    }.buttonStyle(.bordered)
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.colorScheme, .dark).foregroundStyle(.white)
                    .background(LinearGradient(colors: [.indigo, LibraryTheme.berry], startPoint: .leading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
                if let error = desk.error { Text(error).foregroundStyle(.orange) }
                let entries = workloads
                if entries.isEmpty {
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
                Text("Open a workload to manage it. A job can also appear in the VM list. Memory shows reservations or configured limits, not resident usage.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(22)
        }.background(LibraryBackdrop())
        .task(id: phase) {
            guard !desk.preview else { return }
            while !Task.isCancelled {
                await containers.refresh()
                await desk.refresh()
                try? await Task.sleep(nanoseconds: phase == .active ? 4_000_000_000 : 25_000_000_000)
            }
        }
    }

    private struct Entry: Identifiable {
        let id, name, subtitle: String
        let memory: Int?
        let symbol, destination: String
    }

    private var workloads: [Entry] {
        var rows = jobs.map { job in
            Entry(id: "job:" + job.id, name: job.name, subtitle: job.title + " · " + job.status + " · " + job.duration,
                  memory: job.estimate, symbol: job.needsCleanup ? "exclamationmark.triangle" : "hammer",
                  destination: job.mode == "stack" && !job.needsCleanup ? "stacks" : "job:" + job.id)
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
        Button { open(destination) } label: {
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
