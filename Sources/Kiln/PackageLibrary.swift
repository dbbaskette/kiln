import SwiftUI

struct PackageInventory: Decodable {
    struct Release: Decodable, Identifiable {
        let kind, name, version: String
        let bytes: Int64
        let added: TimeInterval
        let matches: [String]
        var localBytes: Int64?
        var coordinate: String {
            let separator = kind == "pip" ? "==" : (["Maven", "Gradle"].contains(kind) ? ":" : "@")
            return name + separator + version
        }
        var id: String { kind + "/" + coordinate }
    }

    let storage: [String: Int64]
    let packages: [Release]

    static let sources = ["npm", "Maven", "pip", "Gradle", "SwiftPM", "Cargo", "Go"]
    struct Traffic: Decodable {
        let host, hits, downloads: Int
        let saved: Int64
    }
    var enabled: Bool?
    var stats: [String: Traffic]?

    struct Group: Identifiable {
        let name, kind: String
        let versions: [Release]
        let bytes: Int64
        var id: String { kind + "/" + name }
        var flagged: Bool { versions.contains { !$0.matches.isEmpty } }
    }

    func groups(query: String, scope: String, order: String) -> [Group] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let filtered = packages.filter { entry in
            guard scope == "All" || scope == entry.kind || (scope == "Findings" && !entry.matches.isEmpty) else { return false }
            guard !terms.isEmpty else { return true }
            let local = entry.localBytes ?? 0
            let source = local == 0 ? "Kiln" : local == entry.bytes ? "Mac" : "Mixed Mac Kiln"
            let fields = ([entry.kind, entry.coordinate, source] + entry.matches).joined(separator: " ")
            return terms.allSatisfy { fields.localizedCaseInsensitiveContains($0) }
        }
        let grouped = Dictionary(grouping: filtered) { $0.kind + "/" + $0.name }
        return grouped.values.map { releases in
            let sorted = releases.sorted { $0.added > $1.added }
            return Group(name: sorted[0].name, kind: sorted[0].kind, versions: sorted,
                         bytes: sorted.reduce(0) { $0 + $1.bytes })
        }.sorted { a, b in
            if order == "Largest", a.bytes != b.bytes { return a.bytes > b.bytes }
            if order == "Recent", a.versions[0].added != b.versions[0].added {
                return a.versions[0].added > b.versions[0].added
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

private let coral = Color(red: 1, green: 0.46, blue: 0.40)
private let aqua = Color(red: 0.28, green: 0.87, blue: 0.81)

// Isometric cartons drawn at the display's scale, with a folded band across each lid.
private struct ParcelStack: View {
    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / 168, size.height / 114)
            context.scaleBy(x: scale, y: scale)
            func box(_ x: CGFloat, _ y: CGFloat, _ tint: Color) {
                func face(_ points: [(CGFloat, CGFloat)], _ color: Color) {
                    var path = Path()
                    for (i, point) in points.enumerated() {
                        let p = CGPoint(x: x + point.0, y: y + point.1)
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    path.closeSubpath()
                    context.fill(path, with: .color(color))
                }
                face([(0,16),(32,0),(64,16),(32,32)], tint)
                face([(0,16),(32,32),(32,65),(0,49)], tint.opacity(0.82))
                face([(32,32),(64,16),(64,49),(32,65)], tint.opacity(0.52))
                face([(12,10),(20,6),(52,22),(52,34),(44,38),(44,26)], .white.opacity(0.68))
                face([(5,36),(17,42),(17,51),(5,45)], .white.opacity(0.85))
            }
            box(13, 40, aqua)
            box(82, 40, Color(red: 0.72, green: 0.62, blue: 1))
            box(47.5, 1, coral)
            for (x, y, r) in [(25.0, 25.0, 6.0), (134, 16, 4), (157, 79, 7), (11, 97, 3)] {
                let mark = Path(roundedRect: CGRect(x: x-1, y: y-r, width: 2, height: 2*r), cornerRadius: 1)
                context.fill(mark, with: .color(.white.opacity(0.8)))
                context.fill(Path(roundedRect: CGRect(x: x-r, y: y-1, width: 2*r, height: 2), cornerRadius: 1),
                             with: .color(.white.opacity(0.8)))
            }
        }.frame(width: 157, height: 106).accessibilityHidden(true)
    }
}

struct PackageLibrary: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @State private var loaded: PackageInventory?
    @State private var scope = "All"
    @State private var order = "Largest"
    @State private var expanded = Set<String>()
    @State private var busy = false
    @State private var error: String?
    @State private var clearing: String?
    @State private var showingStorage = false
    @State private var showingSetup = false
    @State private var showingGuide = false
    @State private var copied: String?
    private var inventory: PackageInventory? { desk.preview ? desk.previewPackages : loaded }
    private var active: Bool { desk.snapshot.runs.contains { $0.active } }
    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Package Library").font(.system(.largeTitle, design: .rounded).bold())
                Button { showingGuide.toggle() } label: {
                    Image(systemName: "questionmark.circle")
                }.buttonStyle(.plain).foregroundStyle(.secondary).help("How shared downloads work")
                    .popover(isPresented: $showingGuide) { guide }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button { Task { await refresh() } } label: {
                    Image(systemName: "arrow.clockwise")
                }.disabled(busy).help("Refresh packages")
                Button { showingStorage = true } label: {
                    Label("Storage & limits", systemImage: "internaldrive")
                }.disabled(desk.preview || busy)
                Button { desk.startScan(CIDesk.cacheProject) } label: {
                    Label("Scan Cache", systemImage: "shield.lefthalf.filled")
                }.buttonStyle(CIActionStyle()).disabled(desk.scanning || inventory?.packages.isEmpty != false)
                    .help("Check all cached package versions for known vulnerabilities with Trivy")
                Menu {
                    ForEach(PackageInventory.sources, id: \.self) { kind in
                        Button("Clear \(kind) downloads…", role: .destructive) { clearing = kind }
                            .disabled(desk.preview || ((inventory?.storage[kind] ?? 0) == 0 && inventory?.stats?[kind] == nil))
                    }
                } label: { Label("Manage", systemImage: "slider.horizontal.3") }
                    .fixedSize().disabled(busy || (active && !desk.preview))
                    .help(active ? "Wait for running jobs to finish" : "Manage shared storage")
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
            }
            if let inventory {
                summary(inventory)
                browser(inventory)
            }
        }
        .sheet(isPresented: $showingStorage) {
            PackageStorage(desk: desk) { Task { await refresh() } }
        }
        .task { await refresh() }
        .onChange(of: active) { value in if !value { Task { await refresh() } } }
        .alert("Clear shared \(clearing ?? "") downloads?", isPresented: Binding(
            get: { clearing != nil }, set: { if !$0 { clearing = nil } }
        ), presenting: clearing) { kind in
            Button("Clear downloads", role: .destructive) { Task { await refresh(clear: kind) } }
            Button("Cancel", role: .cancel) {}
        } message: { kind in
            Text("Remove \(size(inventory?.storage[kind] ?? 0)) of \(kind) data for all projects. Future runs may download it again. This resets its history. Your Mac’s package caches stay untouched.")
        }
    }

    private func refresh(clear: String? = nil, sharing: Bool? = nil) async {
        guard !desk.preview, !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            if let sharing { _ = try await CITool.invoke(["package-sharing", sharing ? "enable" : "disable"]) }
            if let clear { _ = try await CITool.invoke(["clear-packages", clear]) }
            let data = try await CITool.invoke(["packages"])
            loaded = try JSONDecoder().decode(PackageInventory.self, from: data)
        } catch { self.error = error.localizedDescription }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("One library, seven sources").font(.headline)
            Text("Kiln checks your Mac for public packages on demand. Verified matches stay in place. Kiln stores missing downloads separately and refreshes registry metadata online.")
            Text("Bytes reused counts repeat transfers, including Mac hits. Kiln storage excludes your Mac’s own files. Clearing a source resets its history.")
            Text("Scan Cache checks indexed releases with Trivy. An empty Findings list doesn’t guarantee coverage or safety.")
        }.fixedSize(horizontal: false, vertical: true).frame(width: 320).padding(18)
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Connect a guest", systemImage: "desktopcomputer").font(.title3.bold())
            Text("Enable “Share public packages from this Mac” in the VM or container settings before starting it. Use Shared networking for Tart. Run the command in a fresh guest shell.")
            command("macOS VM or clone", ". '/Volumes/My Shared Files/KilnPackages/setup.sh'")
            command("Linux container", ". /kiln-packages/setup.sh")
            Text("Linux VM").font(.headline)
            Text("Mount the Tart share, then source setup.sh inside KilnPackages. Close the shell to return to your usual settings.")
            Divider()
            Text("Use public dependencies only. Kiln never shares your home directory or registry credentials. Local CI sets up supported steps automatically when enabled.")
                .foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true).frame(width: 365).padding(20)
    }

    private func command(_ title: String, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button(copied == line ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(line, forType: .string)
                    copied = line
                }.controlSize(.small)
            }
            Text(line).font(.caption.monospaced()).textSelection(.enabled)
        }
    }

    private func tint(_ kind: String) -> Color {
        switch kind {
        case "npm": return .red
        case "Maven": return .purple
        case "pip": return .blue
        case "Gradle": return .teal
        case "SwiftPM": return .orange
        case "Cargo": return .brown
        case "Go": return .cyan
        default: return LibraryTheme.berry
        }
    }

    private func metric(_ value: String, _ label: String, color: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 26, weight: .bold, design: .rounded)).foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.65)
            Text(label).font(.callout).foregroundStyle(.white.opacity(0.82))
        }
    }

    @ViewBuilder private func summary(_ data: PackageInventory) -> some View {
        let traffic = (data.stats ?? [:]).values
        let mac = traffic.reduce(0) { $0 + $1.host }
        let pool = traffic.reduce(0) { $0 + $1.hits }
        let downloads = traffic.reduce(0) { $0 + $1.downloads }
        let transfers = mac + pool + downloads
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    metric(size(traffic.reduce(0) { $0 + $1.saved }), "Bytes reused", color: aqua)
                    Spacer()
                    metric(size(data.storage.values.reduce(0, +)), "Kiln storage")
                    Spacer()
                    metric(transfers == 0 ? "—" : "\(100 * (mac + pool) / max(1, transfers))%", "Hit rate")
                }
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        ForEach([mac, pool, downloads].indices, id: \.self) { i in
                            [aqua, Color(red: 0.73, green: 0.65, blue: 1), coral][i]
                                .frame(width: proxy.size.width * CGFloat([mac, pool, downloads][i]) / CGFloat(max(1, transfers)))
                        }
                    }.frame(maxWidth: .infinity).background(.white.opacity(0.13)).clipShape(Capsule())
                }.frame(height: 7).accessibilityHidden(true)
                HStack(spacing: 5) {
                    Circle().fill(aqua).frame(width: 8)
                    Text("\(mac) from Mac")
                    Spacer()
                    Circle().fill(Color(red: 0.73, green: 0.65, blue: 1)).frame(width: 8)
                    Text("\(pool) from Kiln")
                    Spacer()
                    Circle().fill(coral).frame(width: 8)
                    Text("\(downloads) downloads")
                }.font(.callout.weight(.medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            ParcelStack()
        }.padding(.horizontal, 22).padding(.vertical, 14).foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(red: 0.09, green: 0.10, blue: 0.21),
                Color(red: 0.28, green: 0.20, blue: 0.49), Color(red: 0.48, green: 0.28, blue: 0.67)],
                startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 20))
        HStack(spacing: 12) {
            Toggle("Prefer Mac caches for Local CI", isOn: Binding(
                get: { data.enabled == true },
                set: { value in Task { await refresh(sharing: value) } }
            )).toggleStyle(.switch).font(.headline).disabled(busy)
                .help("Read verified Mac downloads first, then Kiln storage. Only missing public packages are downloaded.")
            Spacer()
            Button { showingSetup.toggle() } label: {
                Label("Connect a guest", systemImage: "desktopcomputer")
            }.popover(isPresented: $showingSetup) { setup }
        }
    }

    @ViewBuilder private func browser(_ data: PackageInventory) -> some View {
        let rows = data.groups(query: query, scope: scope, order: order)
        HStack(spacing: 4) {
            ForEach(["All"] + PackageInventory.sources + ["Findings"], id: \.self) { kind in
                Button { scope = kind } label: {
                    HStack(spacing: 4) {
                        if kind == "Findings" {
                            Image(systemName: "shield").font(.caption)
                        } else if kind != "All" {
                            Circle().fill(tint(kind)).frame(width: 7, height: 7)
                        }
                        Text(kind).font(.callout.weight(.semibold))
                    }.padding(.horizontal, 7).padding(.vertical, 6).contentShape(Capsule())
                        .background(scope == kind ? tint(kind).opacity(0.18) : .clear, in: Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(scope == kind ? .isSelected : [])
                .help(kind + (data.stats?[kind].map { " · " + size($0.saved) + " reused" } ?? ""))
            }
            Spacer(minLength: 0)
            Menu {
                Picker("Sort", selection: $order) {
                    ForEach(["Largest", "Recent", "Name"], id: \.self) { Text($0) }
                }
            } label: { Image(systemName: "arrow.up.arrow.down") }
            .menuStyle(.borderlessButton).fixedSize().help("Sort by " + order)
        }.lineLimit(1).minimumScaleFactor(0.75)
        if rows.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: scope == "Findings" ? "shield" : "shippingbox").font(.largeTitle)
                    .foregroundStyle(LibraryTheme.berry)
                Text(data.packages.isEmpty ? "Ready for your first download" :
                    (scope == "Findings" ? "No matching scan findings" : "No matching packages")).font(.headline)
                Text(data.packages.isEmpty ? "Connect a guest or enable Mac caches and run a pipeline." :
                    (scope == "Findings" ? "Use Scan Cache to check all cached versions for high and critical vulnerabilities." :
                    "Try a different search or source.")).foregroundStyle(.secondary)
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { group in
                        row(group)
                        if group.id != rows.last?.id { Divider() }
                    }
                }.padding(.horizontal, 14)
            }.modifier(LibraryGlassSurface())
            let count = rows.reduce(0) { $0 + $1.versions.count }
            HStack {
                Text("\(rows.count) \(rows.count == 1 ? "package" : "packages")  ·  \(count) \(count == 1 ? "version" : "versions")  ·  \(size(rows.reduce(0) { $0 + $1.bytes })) in indexed packages")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let scan = desk.snapshot.runs.first(where: { $0.project == CIDesk.cacheProject && $0.hasScan }) {
                    Button("Last cache report") { desk.security(project: CIDesk.cacheProject, run: scan.id) }
                        .buttonStyle(.link)
                }
            }
        }
    }

    @ViewBuilder private func row(_ group: PackageInventory.Group) -> some View {
        let open = expanded.contains(group.id)
        let symbol = ["npm": "npm", "Maven": "M", "Gradle": "Gr", "SwiftPM": "S",
                      "pip": "pip", "Cargo": "Cr", "Go": "Go"][group.kind] ?? "?"
        let local = group.versions.reduce(Int64(0)) { $0 + ($1.localBytes ?? 0) }
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if open { expanded.remove(group.id) } else { expanded.insert(group.id) }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text(symbol).font(.system(size: symbol.count > 2 ? 13 : 16, weight: .black, design: .rounded))
                    .foregroundStyle(tint(group.kind)).frame(width: 36, height: 32)
                    .background(tint(group.kind).opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityLabel(group.kind)
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(group.versions.count == 1 ? group.versions[0].version : "\(group.versions.count) versions")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                if local > 0 {
                    Label(local == group.bytes ? "Mac" : "Mixed", systemImage: "laptopcomputer")
                        .font(.caption.bold()).foregroundStyle(.teal)
                        .help(size(local) + " served from your Mac’s package cache")
                }
                if group.flagged {
                    Image(systemName: "exclamationmark.shield.fill").foregroundStyle(.orange)
                        .help("Reported by Trivy").accessibilityLabel("Scan findings")
                }
                Text(size(group.bytes)).monospacedDigit()
            }.padding(.vertical, 11).contentShape(Rectangle())
        }.buttonStyle(.plain).help(group.name + (open ? " · Hide versions" : " · Show versions"))
        if open {
            ForEach(group.versions) { version in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(version.version).font(.body.monospaced()).textSelection(.enabled)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(version.coordinate, forType: .string)
                            copied = version.id
                        } label: { Image(systemName: copied == version.id ? "checkmark" : "doc.on.doc") }
                            .buttonStyle(.borderless).help("Copy " + version.coordinate)
                        Spacer()
                        Text(Date(timeIntervalSince1970: version.added), style: .date).foregroundStyle(.secondary)
                        Text(size(version.bytes)).monospacedDigit().frame(minWidth: 74, alignment: .trailing)
                    }
                    ForEach(version.matches, id: \.self) { finding in
                        Label(finding, systemImage: "exclamationmark.shield").foregroundStyle(.orange).textSelection(.enabled)
                    }
                }.padding(.leading, 68).padding(.bottom, 10)
            }
        }
    }
}
