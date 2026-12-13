import SwiftUI

struct PackageInventory: Decodable {
    struct Release: Decodable, Identifiable {
        let kind, name, version: String
        let bytes: Int64
        let added: TimeInterval
        let matches: [String]
        var coordinate: String { name + (kind == "npm" ? "@" : ":") + version }
        var id: String { kind + "/" + coordinate }
    }

    let storage: [String: Int64]
    let packages: [Release]

    struct Group: Identifiable {
        let name, kind: String
        let versions: [Release]
        let bytes: Int64
        var id: String { kind + "/" + name }
        var flagged: Bool { versions.contains { !$0.matches.isEmpty } }
    }

    func groups(query: String, scope: String, order: String) -> [Group] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = packages.filter { entry in
            (scope == "All" || scope == entry.kind || (scope == "Findings" && !entry.matches.isEmpty)) &&
            (term.isEmpty || entry.coordinate.localizedCaseInsensitiveContains(term) ||
                entry.matches.contains { $0.localizedCaseInsensitiveContains(term) })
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
                Button { desk.startScan(CIDesk.cacheProject) } label: {
                    Label("Scan Cache", systemImage: "shield.lefthalf.filled")
                }.buttonStyle(CIActionStyle()).disabled(desk.scanning || inventory?.packages.isEmpty != false)
                    .help("Check all cached package versions for known vulnerabilities with Trivy")
                Menu {
                    ForEach(["npm", "Maven"], id: \.self) { kind in
                        Button("Clear \(kind) downloads…", role: .destructive) { clearing = kind }
                            .disabled(desk.preview || (inventory?.storage[kind] ?? 0) == 0)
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
        .task { await refresh() }
        .onChange(of: active) { value in if !value { Task { await refresh() } } }
        .alert("Clear shared \(clearing ?? "") downloads?", isPresented: Binding(
            get: { clearing != nil }, set: { if !$0 { clearing = nil } }
        ), presenting: clearing) { kind in
            Button("Clear downloads", role: .destructive) { Task { await refresh(clear: kind) } }
            Button("Cancel", role: .cancel) {}
        } message: { kind in
            Text("Remove \(size(inventory?.storage[kind] ?? 0)) of \(kind) data for all projects. Future runs may download it again. Project files and private caches stay in place.")
        }
    }

    private func refresh(clear: String? = nil) async {
        guard !desk.preview, !busy else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            if let clear { _ = try await CITool.invoke(["clear-packages", clear]) }
            let data = try await CITool.invoke(["packages"])
            loaded = try JSONDecoder().decode(PackageInventory.self, from: data)
        } catch { self.error = error.localizedDescription }
    }

    private var guide: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Shared across projects").font(.headline)
            Text("Hybrid’s npm lockfile tool keeps public tarballs. Local CI’s Maven 3.9 image reuses Maven Central releases. Enable dependency caching in Pipeline to collect downloads.")
            Text("The storage total includes metadata. Private project caches stay separate. Versions are listed by download date.")
            Text("Scan Cache checks the shared inventory for known vulnerabilities. Findings match exact versions from the latest cache and project reports. An empty list does not mean a package was scanned or is safe.")
        }.fixedSize(horizontal: false, vertical: true).frame(width: 310).padding(18)
    }

    private func summary(_ data: PackageInventory) -> some View {
        let npm = data.storage["npm"] ?? 0
        let maven = data.storage["Maven"] ?? 0
        let total = npm + maven
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(size(total)).font(.system(size: 32, weight: .bold, design: .rounded))
                    Text("shared downloads").foregroundStyle(.white.opacity(0.8))
                }
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(total > 0 ? aqua : Color.white.opacity(0.15))
                        if npm > 0 {
                            Rectangle().fill(coral).frame(width: proxy.size.width * CGFloat(npm) / CGFloat(total))
                        }
                    }.clipShape(Capsule())
                }.frame(height: 9).accessibilityHidden(true)
                HStack(spacing: 6) {
                    Circle().fill(coral).frame(width: 9)
                    Text("npm").bold()
                    Text(size(npm)).monospacedDigit()
                    Spacer().frame(width: 12)
                    Circle().fill(aqua).frame(width: 9)
                    Text("Maven").bold()
                    Text(size(maven)).monospacedDigit()
                }.fixedSize()
            }
            ParcelStack()
        }.padding(.horizontal, 24).padding(.vertical, 12).foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(red: 0.11, green: 0.1, blue: 0.22),
                Color(red: 0.31, green: 0.25, blue: 0.54)], startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder private func browser(_ data: PackageInventory) -> some View {
        let rows = data.groups(query: query, scope: scope, order: order)
        HStack {
            Picker("Source", selection: $scope) {
                ForEach(["All", "npm", "Maven", "Findings"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 320)
            Spacer()
            Picker("Sort", selection: $order) {
                ForEach(["Largest", "Recent", "Name"], id: \.self) { Text($0) }
            }.fixedSize()
        }
        if rows.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: scope == "Findings" ? "shield" : "shippingbox").font(.largeTitle)
                    .foregroundStyle(LibraryTheme.berry)
                Text(data.packages.isEmpty ? "Ready for your first download" :
                    (scope == "Findings" ? "No matching scan findings" : "No matching packages")).font(.headline)
                Text(data.packages.isEmpty ? "Run a Maven 3.9 pipeline or update a lockfile with Kiln Hybrid." :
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
            Text("\(rows.count) \(rows.count == 1 ? "package" : "packages")  ·  \(count) \(count == 1 ? "version" : "versions")  ·  \(size(rows.reduce(0) { $0 + $1.bytes })) excluding index data")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func row(_ group: PackageInventory.Group) -> some View {
        let open = expanded.contains(group.id)
        let npm = group.kind == "npm"
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                if open { expanded.remove(group.id) } else { expanded.insert(group.id) }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text(npm ? "npm" : "M").font(.system(size: npm ? 12 : 18, weight: .black, design: .rounded))
                    .foregroundStyle(.white).frame(width: 36, height: 32)
                    .background(npm ? Color(red: 0.81, green: 0.23, blue: 0.21) : Color(red: 0.02, green: 0.49, blue: 0.5),
                                in: RoundedRectangle(cornerRadius: 9)).accessibilityLabel(group.kind)
                VStack(alignment: .leading, spacing: 3) {
                    Text(group.name).font(.body.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(group.versions.count == 1 ? group.versions[0].version : "\(group.versions.count) versions")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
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
