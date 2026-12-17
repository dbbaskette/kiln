import SwiftUI
import UserNotifications

struct StudioSecrets: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @State private var items = [SecretInfo]()
    @State private var containers = [ContainerSpec]()
    @State private var selected: UUID?
    @State private var filter = "All"
    @State private var issue = ""
    @State private var loading = true
    @State private var creating = false
    @State private var importing = false
    @State private var rotating: SecretInfo?
    @State private var deleting: SecretInfo?
    @State private var granting: SecretInfo?
    @State private var revision = 0
    @AppStorage("studioSecretReminders") private var reminders = false
    @State private var checking: UUID?
    @State private var approved: UUID?
    private var matches: [SecretInfo] {
        items.filter { i in
            (filter == "All" || (filter == "Expiring" ? i.due : i.grants.isEmpty))
                && (query.isEmpty
                    || ([i.reference] + i.grants.map(\.label)).joined(separator: " ").localizedCaseInsensitiveContains(
                        query))
        }
    }
    private var current: SecretInfo? { matches.first { $0.id == selected } ?? matches.first }
    private var destinations: [SecretGrant] {
        desk.snapshot.projects.flatMap { project in
            ["environment", "ci", "agent", "build"].map { SecretGrant(scope: $0, target: project.id, label: project.name) }
        } + containers.map { SecretGrant(scope: "container", target: $0.id.uuidString, label: $0.name) }
    }
    private var warnings: [String] {
        let names = containers.flatMap { spec in
            spec.environment.compactMap { pair -> String? in
                let name = String(pair.prefix { $0 != "=" })
                return SecretBinding.sensitive(name) ? spec.name + " · " + name : nil
            }
        }
        var result = names
        for project in desk.snapshot.projects {
            let services = project.settings["services"] as? [String: [String: Any]] ?? [:]
            for (service, config) in services {
                for name in (config["env"] as? [String: String] ?? [:]).keys where SecretBinding.sensitive(name) {
                    result.append(project.name + " · " + service + " · " + name)
                }
            }
        }
        return result.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Kiln Secrets").font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                Button {
                    revision += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Refresh Keychain")
                Button("Import .env…") { importing = true }
                Button {
                    creating = true
                } label: {
                    Label("New secret", systemImage: "plus")
                }.buttonStyle(CIActionStyle())
            }
            if !issue.isEmpty {
                HStack {
                    Text(issue).foregroundStyle(.red).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { issue = "" }
                }
            }
            if !warnings.isEmpty {
                DisclosureGroup {
                    ScrollView {
                        VStack(alignment: .leading) {
                            ForEach(warnings, id: \.self) { name in Text(name).textSelection(.enabled) }
                            Text("Move these values to Keychain and remove the original assignments.").foregroundStyle(
                                .secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 90)
                } label: {
                    Label(
                        "\(warnings.count) potential plaintext credentials",
                        systemImage: "exclamationmark.triangle.fill"
                    ).foregroundStyle(.orange)
                }
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                VStack(spacing: 18) {
                    SecretEmblem().frame(width: 158, height: 132)
                    Text("Keep credentials out of project files").font(.title2.bold())
                    Text(
                        "Save a value once in this Mac’s Keychain. Choose which apps and checks can use it, then attach its name in the container or pipeline editor."
                    ).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 400)
                    Button("Create your first secret") { creating = true }.buttonStyle(CIActionStyle())
                }.frame(maxWidth: .infinity, maxHeight: .infinity).modifier(LibraryGlassSurface())
            } else {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("Filter", selection: $filter) {
                            ForEach(["All", "Expiring", "Unassigned"], id: \.self) { Text($0) }
                        }.labelsHidden().pickerStyle(.segmented)
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(matches) { item in entry(item) }
                            }
                        }
                        Toggle(
                            "Expiry reminders",
                            isOn: Binding(
                                get: { reminders },
                                set: { enable in
                                    if !enable {
                                        reminders = false
                                        return
                                    }
                                    Task {
                                        do {
                                            reminders = try await UNUserNotificationCenter.current()
                                                .requestAuthorization(options: [.alert])
                                            if !reminders {
                                                issue = "Enable notifications for Kiln in System Settings."
                                            }
                                        } catch { issue = error.localizedDescription }
                                    }
                                })
                        ).disabled(desk.preview).help(
                            "Check daily while Kiln is open for expired secrets and those due within a week.")
                        Text("\(matches.count) of \(items.count) secrets").font(.caption).foregroundStyle(.secondary)
                    }.frame(minWidth: 196, idealWidth: 235, maxWidth: 270)
                    Divider()
                    ScrollView {
                        if let current {
                            detail(current).id(current.id)
                        } else {
                            Text("No matching secrets. Try a different filter or search.").foregroundStyle(.secondary)
                        }
                    }.frame(minWidth: 330, maxWidth: .infinity)
                }
            }
        }
        .task(id: revision) { await reload() }
        .sheet(isPresented: $creating) { SecretEditor { item in saved(item) } }
        .sheet(item: $rotating) { item in SecretEditor(original: item) { saved($0) } }
        .sheet(isPresented: $importing) {
            SecretImport(existing: Set(items.map(\.reference))) {
                filter = "All"
                revision += 1
            }
        }
        .sheet(item: $granting) { item in
            GrantEditor(item: item, targets: destinations, projects: desk.snapshot.projects) { revision += 1 }
        }
        .alert(
            "Delete this secret from Keychain?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
        ) { item in
            Button("Delete", role: .destructive) { change(item, grants: nil) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(
                "Future launches using \(item.reference) will fail. Stop running workloads separately. This cannot be undone."
            )
        }
    }

    private func saved(_ item: SecretInfo) {
        filter = "All"
        selected = item.id
        revision += 1
    }

    private func entry(_ item: SecretInfo) -> some View {
        let active = current?.id == item.id
        return Button {
            selected = item.id
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.due ? "clock.badge.exclamationmark" : "key.fill")
                    .foregroundStyle(item.due ? Color.orange : LibraryTheme.berry)
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.reference).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text(
                        item.expired
                            ? "Expired"
                            : item.due
                                ? "Expires soon"
                                : item.grants.isEmpty ? "No access granted" : "\(item.grants.count) authorized"
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if active { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
            }.padding(11).contentShape(Rectangle())
                .background(active ? LibraryTheme.berry.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain).help(item.reference).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func detail(_ item: SecretInfo) -> some View {
        let activity = desk.preview ? [] : SecretUse.read(item.id)
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("On this Mac", systemImage: "lock.shield.fill").font(.callout.weight(.medium)).foregroundStyle(
                    Color(red: 0.63, green: 0.95, blue: 0.89))
                Text(item.reference).font(.system(size: 23, weight: .bold, design: .rounded)).textSelection(.enabled)
                    .lineLimit(2).minimumScaleFactor(0.72)
                Text("Updated " + item.updated.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(
                    .white.opacity(0.82))
                Button("Rotate…") { rotating = item }.buttonStyle(.bordered)
            }.padding(18).padding(.trailing, 100).frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .trailing) {
                    SecretEmblem().frame(width: 116, height: 105).padding(.trailing, 7)
                }
                .foregroundStyle(.white).environment(\.colorScheme, .dark)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.10, green: 0.09, blue: 0.23), Color(red: 0.27, green: 0.16, blue: 0.46)],
                        startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 20))
            HStack {
                Label(item.expired ? "Expired" : "Expiration", systemImage: "calendar")
                Spacer()
                Text(item.expires?.formatted(date: .abbreviated, time: .shortened) ?? "None").foregroundStyle(
                    item.due ? Color.orange : Color.secondary)
            }
            Divider()
            HStack {
                Text("Workload access").font(.title3.bold())
                Spacer()
                Button("Manage…") { granting = item }
            }
            if item.grants.isEmpty {
                Text("No workloads can use this secret. Choose Manage to authorize one.").foregroundStyle(.secondary)
            }
            ForEach(item.grants) { grant in
                HStack {
                    Image(systemName: icon(grant.scope)).frame(width: 26).foregroundStyle(LibraryTheme.berry)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(grant.label).fontWeight(.medium)
                        Text(grant.title).font(.callout).foregroundStyle(.secondary)
                        if let use = activity.first(where: { $0.grant == grant.id }) {
                            Text("\(use.count) reads · Last " + use.date.formatted()).font(.caption).foregroundStyle(
                                .secondary)
                        }
                    }
                    Spacer()
                    Button("Revoke") { change(item, grants: item.grants.filter { $0.id != grant.id }) }.controlSize(
                        .small)
                }
                Divider()
            }
            Text("Use in a project").font(.headline)
            Text(
                "Add this mapping under a Linux step in .kiln-ci.yml or application in .kiln.yml. Replace NAME with your app’s variable."
            ).font(.callout).foregroundStyle(.secondary)
            let snippet = "secrets:\n  NAME: {ref: '\(item.reference)', delivery: file}"
            HStack {
                Text(snippet).font(.callout.monospaced()).textSelection(.enabled)
                Spacer()
                Button {
                    let p = NSPasteboard.general
                    p.clearContents()
                    p.setString(snippet, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }.help("Copy reference only")
            }.padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 11))
            Text("Changes take effect at the next launch. Existing processes retain their copy.").font(.callout)
                .foregroundStyle(.secondary)
            if !item.expired && !item.grants.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 7) {
                        Label("Unattended runs", systemImage: "lock.badge.clock").font(.headline)
                        Text(
                            "Check that KilnContainers can read this item. If macOS asks, choose Always Allow only if you trust this helper."
                        ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Button("Check Keychain access…") { check(item) }.disabled(checking != nil || desk.preview)
                            if checking == item.id { ProgressView().controlSize(.small) }
                            if approved == item.revision {
                                Label("Read succeeded", systemImage: "checkmark.circle").foregroundStyle(
                                    LibraryTheme.mint)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
            Button("Delete secret…", role: .destructive) { deleting = item }
        }.padding(.horizontal, 2).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func check(_ item: SecretInfo) {
        checking = item.id
        approved = nil
        issue = ""
        Task {
            defer { checking = nil }
            do {
                try await Task.detached { try ContainerRuntime.approveSecret(item.id) }.value
                approved = item.revision
            } catch { issue = error.localizedDescription }
        }
    }
    private func icon(_ scope: String) -> String {
        ["agent": "sparkles", "container": "cube", "ci": "checkmark.seal", "environment": "square.stack.3d.up"][scope]
            ?? "lock"
    }
    private func change(_ item: SecretInfo, grants: [SecretGrant]?) {
        guard !desk.preview else { return }
        Task {
            do {
                try await Task.detached {
                    if let grants {
                        try SecretVault().update(item, grants: grants)
                    } else {
                        try SecretVault().delete(item)
                    }
                }.value
                revision += 1
            } catch { self.issue = error.localizedDescription }
        }
    }

    private func reload() async {
        defer { loading = false }
        if desk.preview {
            let grants = [
                SecretGrant(scope: "container", target: "demo", label: "catalog-api"),
                SecretGrant(scope: "ci", target: "site", label: "Storefront"),
            ]
            items = [
                SecretInfo(reference: "shared/npm", expires: Date().addingTimeInterval(40 * 86400), grants: grants),
                SecretInfo(reference: "catalog/database", grants: Array(grants.prefix(1))),
                SecretInfo(reference: "dev/payments", expires: Date().addingTimeInterval(3 * 86400)),
                SecretInfo(reference: "shared/maven", grants: Array(grants.suffix(1))),
                SecretInfo(reference: "storefront/session"),
            ]
            return
        }
        do {
            let result = try await Task.detached { () throws -> ([SecretInfo], [ContainerSpec]) in
                let paths = ContainerPaths.standard
                let folders =
                    (try? FileManager.default.contentsOfDirectory(at: paths.machines, includingPropertiesForKeys: nil))
                    ?? []
                let values = folders.compactMap { folder -> ContainerSpec? in
                    guard let id = UUID(uuidString: folder.lastPathComponent), id != ContainerSpec.registryID,
                        !FileManager.default.fileExists(atPath: folder.appendingPathComponent("ci-owner").path)
                    else { return nil }
                    return try? paths.read(id)
                }
                return (try SecretVault().list(), values.sorted { $0.name < $1.name })
            }.value
            guard !Task.isCancelled else { return }
            items = result.0
            containers = result.1
            issue = ""
        } catch { issue = error.localizedDescription }
    }
}

struct SecretEmblem: View {
    var body: some View {
        GeometryReader { g in
            let size = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(
                    LinearGradient(
                        colors: [.indigo, .purple.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing))
                ForEach(0..<24, id: \.self) { n in
                    Capsule().fill(Color.white.opacity(n % 3 == 0 ? 0.85 : 0.35)).frame(
                        width: 2, height: n % 3 == 0 ? 9 : 4
                    ).offset(y: -size * 0.42).rotationEffect(.degrees(Double(n) * 15))
                }
                Circle().fill(.black.opacity(0.28)).padding(size * 0.2)
                Image(systemName: "key.fill").font(.system(size: size * 0.38, weight: .bold)).foregroundStyle(
                    LinearGradient(colors: [.white, .mint], startPoint: .topLeading, endPoint: .bottomTrailing)
                ).rotationEffect(.degrees(-27)).shadow(color: .black.opacity(0.3), radius: 4, y: 3)
            }.frame(width: size, height: size).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.accessibilityHidden(true)
    }
}

private struct GrantEditor: View {
    let item: SecretInfo
    let targets: [SecretGrant]
    let projects: [CIProject]
    let done: () -> Void
    @Environment(\.dismiss) var dismiss
    @State private var selection = Set<String>()
    @State private var error = ""
    @State private var saving = false
    var choices: [SecretGrant] { targets + item.grants.filter { old in !targets.contains { $0.id == old.id } } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Access to \(item.reference)").font(.title2.bold())
            Text(
                "Grant only trusted workloads. Any code they run can read and transmit this value, including future changes. Local CI and agent-run checks have separate permissions."
            ).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(["container", "environment", "ci", "agent"], id: \.self) { scope in
                    let group = choices.filter { $0.scope == scope }
                    if let first = group.first {
                        Section(first.title) {
                            ForEach(group) { grant in
                                Toggle(
                                    isOn: Binding(
                                        get: { selection.contains(grant.id) },
                                        set: { yes in
                                            if yes { selection.insert(grant.id) } else { selection.remove(grant.id) }
                                        })
                                ) {
                                    VStack(alignment: .leading) {
                                        Text(grant.label)
                                        Text(projects.first { $0.id == grant.target }?.path ?? grant.target).font(
                                            .caption
                                        ).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                if choices.isEmpty { Text("Add a project or save a container first.") }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save access") {
                    let grants = choices.filter { selection.contains($0.id) }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await Task.detached { try SecretVault().update(item, grants: grants) }.value
                            done()
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 510, height: 490).disabled(saving)
            .onAppear { selection = Set(item.grants.map(\.id)) }
    }
}
