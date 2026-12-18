import AppKit
import SwiftUI

struct SecurityReport: Decodable {
    struct Risk: Codable {
        let reason: String
        let expires: Double
    }
    struct Finding: Decodable, Identifiable {
        let id, rule, severity, target, package, installed, fixed, change: String
        var risk: Risk?
        var line: Int?
        var location: String { target + (line.map { " · line \($0)" } ?? "") }
        func status(at now: Date) -> String {
            if change == "accepted", let risk, risk.expires <= now.timeIntervalSince1970 { return "existing" }
            return change
        }
        func matches(_ term: String) -> Bool {
            term.isEmpty || [rule, severity, target, package, installed, fixed, risk?.reason ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
    }
    let latest: Bool
    let previous: String?
    let policy: String
    let blocked: Int
    let rows: [Finding]
    static let categories = ["new", "existing", "resolved", "accepted"]

    func status(_ row: Finding, at now: Date) -> String {
        latest ? row.status(at: now) : row.change
    }

    func filtered(_ category: String, query: String, at now: Date) -> [Finding] {
        rows.filter { (category == "all" || status($0, at: now) == category) &&
            $0.matches(query.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}

extension CIRun {
    var hasScan: Bool { local && steps.contains { $0.findings != nil } }
    var scanAttempt: Bool {
        local && (mode == "scan" || steps.contains { ($0.trivy == true || ($0.trivy == nil && oneOff != true && $0.name == "Trivy security scan")) && $0.status != "Skipped" })
    }
}

extension CIDesk {
    static let cacheProject = String(repeating: "0", count: 32)

    func security(project: String, run: String? = nil) {
        if snapshot.projects.contains(where: { $0.id == project }) { studioID = project }
        securityProject = project
        securityRun = run
        select("security")
    }

    func startScan(_ target: String) {
        guard !scanning, !preview else { return }
        scanning = true
        error = nil
        let cache = target == Self.cacheProject
        let project = snapshot.projects.first { $0.id == target || $0.path == target }?.id
        let source = project ?? snapshot.runs.first { $0.path == target && $0.scanAttempt }?.project
        security(project: cache ? Self.cacheProject : source ?? target)
        let requested = securityProject
        Task {
            defer { scanning = false }
            do {
                let data = try await CITool.invoke(cache ? ["scan-cache"] : ["run", target, "scan"])
                let result = try JSONDecoder().decode(CIRun.self, from: data)
                await refresh()
                if securityProject == requested {
                    securityProject = result.project
                    securityRun = nil
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func scanFolder() {
        let panel = NSOpenPanel()
        panel.title = "Scan a trusted Git repository"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Scan folder"
        if panel.runModal() == .OK, let url = panel.url { startScan(url.resolvingSymlinksInPath().path) }
    }
}

struct SecurityCenter: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @State private var report: SecurityReport?
    @State private var loaded: String?
    @State private var scope = "all"
    @State private var accepting: SecurityReport.Finding?
    @State private var revoking: SecurityReport.Finding?
    @State private var saving = false
    @State private var guide = false

    private var scans: [CIRun] { desk.snapshot.runs.filter(\.scanAttempt) }
    private var projects: [CIProject] { desk.snapshot.projects }
    private var sources: [String] {
        var seen = Set(projects.map(\.id) + [CIDesk.cacheProject])
        return scans.compactMap { seen.insert($0.project).inserted ? $0.project : nil }
    }
    private var target: String {
        desk.securityProject ?? desk.studioProject?.id ?? ""
    }
    private var project: CIProject? { projects.first { $0.id == target } }
    private var history: [CIRun] {
        scans.filter { $0.project == target }.sorted { a, b in
            let left = a.steps.first { $0.findings != nil }?.finished ?? a.started
            let right = b.steps.first { $0.findings != nil }?.finished ?? b.started
            return left > right
        }
    }
    private var completed: [CIRun] { history.filter(\.hasScan) }
    private var selected: CIRun? { desk.securityRun == nil ? completed.first : completed.first { $0.id == desk.securityRun } }
    private var latestAttempt: CIRun? { history.first }
    private var display: SecurityReport? { desk.preview ? desk.previewSecurity : (loaded == selected?.id ? report : nil) }
    private var running: Bool { desk.scanning || history.contains { $0.active } }
    private var cache: Bool { target == CIDesk.cacheProject }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Security").font(.system(.largeTitle, design: .rounded).bold())
                Button { guide.toggle() } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("How comparisons work")
                    .popover(isPresented: $guide) { helpText }
                Spacer()
                Button("Scan folder…") { desk.scanFolder() }.disabled(desk.scanning)
                Button { desk.startScan(project?.id ?? (cache ? CIDesk.cacheProject : latestAttempt?.path ?? target)) } label: {
                    Label(cache ? "Scan Cache" : "Scan now", systemImage: "shield.lefthalf.filled")
                }.buttonStyle(CIActionStyle()).disabled(target.isEmpty || running || saving)
            }
            HStack {
                Picker("Source", selection: Binding(get: { target }, set: { desk.security(project: $0) })) {
                    if target.isEmpty { Text("Choose source…").tag("") }
                    ForEach(projects) { p in Text(desk.projectTitle(p)).tag(p.id) }
                    ForEach(sources, id: \.self) { id in
                        Text(scans.first { $0.project == id }?.path ?? id).tag(id)
                    }
                    if !target.isEmpty && !cache && project == nil && !sources.contains(target) { Text(target).tag(target) }
                    Divider()
                    Text("Package Library").tag(CIDesk.cacheProject)
                }.frame(maxWidth: 310, alignment: .leading)
                if let project {
                    Button { desk.editPipeline(project.path) } label: {
                        Label("Policy", systemImage: "slider.horizontal.3")
                    }.help("Edit the Trivy policy in Pipeline")
                }
                Spacer()
                if !completed.isEmpty {
                    Picker("Scan", selection: Binding(get: { selected?.id ?? "" }, set: { desk.securityRun = $0 })) {
                        ForEach(completed) { run in
                            Text(scanDate(run) + " · " + String(run.id.prefix(6))).tag(run.id)
                        }
                    }.labelsHidden().fixedSize()
                }
            }
            if let error = desk.error {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { desk.error = nil }
                }
            }
            if desk.securityRun != nil && selected == nil {
                Button("Requested scan unavailable · Show latest") { desk.securityRun = nil }
            }
            if running {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking with Trivy…").foregroundStyle(.secondary)
                    Spacer()
                    if let run = history.first(where: { $0.active && $0.mode == "scan" }) {
                        Button("Cancel") { desk.command(["cancel", run.id]) }
                    }
                }
            } else if let run = latestAttempt, !run.hasScan {
                HStack {
                    Label("Last attempt incomplete. No comparison saved.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("View log") { showRun(run) }
                }
            }
            if let report = display, let run = selected {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    findings(report, run: run, now: context.date)
                }
            } else if selected == nil && !running {
                VStack(spacing: 12) {
                    Image(systemName: cache ? "shippingbox" : "shield.lefthalf.filled")
                        .font(.system(size: 44)).foregroundStyle(LibraryTheme.berry)
                    Text("Start your first scan").font(.title2.bold())
                    Text(cache ? "Check indexed public packages for known vulnerabilities with Trivy." :
                        "Check dependencies, secrets and configuration in the working copy, including uncommitted files.")
                        .foregroundStyle(.secondary).frame(maxWidth: 360)
                    Text("Scan folder works without adding a project.").font(.callout)
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if loaded != selected?.id { ProgressView().controlSize(.small) }
        }
        .task(id: (selected?.id ?? "") + "/" + (completed.first?.id ?? "")) {
            scope = "all"
            guard !desk.preview, let id = selected?.id else { return }
            await load(id)
        }
        .sheet(item: $accepting) { row in
            AcceptRisk(finding: row) { reason, expiry in
                update(["id": row.id, "reason": reason, "expires": expiry.timeIntervalSince1970])
            }
        }
        .alert("Revoke this acceptance?", isPresented: Binding(get: { revoking != nil },
            set: { if !$0 { revoking = nil } }), presenting: revoking) { row in
                Button("Revoke", role: .destructive) { update(["id": row.id, "revoke": true]) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("The next scan will evaluate this finding against the project policy.") }
    }

    private func showRun(_ run: CIRun) {
        desk.select(nil)
        desk.selectedRun = run.id
    }

    private func scanDate(_ run: CIRun) -> String {
        Date(timeIntervalSince1970: run.steps.first { $0.findings != nil }?.finished ?? run.started)
            .formatted(date: .abbreviated, time: .shortened)
    }

    private func load(_ id: String, input: String? = nil) async {
        do {
            let data = try await CITool.invoke([input == nil ? "security" : "risk", id], input: input)
            guard !Task.isCancelled, id == selected?.id else { return }
            report = try JSONDecoder().decode(SecurityReport.self, from: data)
            loaded = id
        } catch {
            if !Task.isCancelled {
                desk.error = error.localizedDescription
                if input == nil { report = nil; loaded = id }
            }
        }
    }

    private func update(_ fields: [String: Any]) {
        guard !desk.preview, let id = loaded, let data = try? JSONSerialization.data(withJSONObject: fields) else { return }
        saving = true
        Task {
            defer { saving = false }
            await load(id, input: String(decoding: data, as: UTF8.self))
        }
    }

    private var helpText: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("High and critical findings").font(.headline)
            Text("Each completed scan compares with the previous report for this source. The first scan sets the baseline for Block new. A regression keeps blocking retries until fixed or accepted.")
            Text("Accept a specific finding with a reason and expiration. A changed version, severity or target needs a new decision. Exceptions stay on this Mac.")
            Text("Scan Cache checks known vulnerabilities by package and version. It doesn’t inspect archive contents. A resolved cache finding may mean a package was removed.")
        }.fixedSize(horizontal: false, vertical: true).frame(width: 310).padding(18)
    }

    private func findings(_ report: SecurityReport, run: CIRun, now: Date) -> some View {
        let rows = report.filtered(scope, query: query, at: now)
        let counts = Dictionary(grouping: report.rows) { report.status($0, at: now) }
        let previous = completed.first { $0.id == report.previous }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(SecurityReport.categories, id: \.self) { category in
                    Button { scope = scope == category ? "all" : category } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: icon(category)).foregroundStyle(tint(category))
                                Text(category.capitalized).font(.callout.weight(.medium))
                            }
                            Text("\(counts[category]?.count ?? 0)").font(.system(size: 26, weight: .bold, design: .rounded))
                        }.padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white.opacity(scope == category ? 0.21 : 0.04), in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(scope == category ? .isSelected : [])
                }
            }.padding(8).foregroundStyle(.white)
                .background(LinearGradient(colors: [Color(red: 0.11, green: 0.1, blue: 0.22),
                    Color(red: 0.26, green: 0.22, blue: 0.48)], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 18))
            HStack {
                if !report.latest { Text("Historical").fontWeight(.semibold) }
                if report.blocked > 0 {
                    Label("Blocked · \(report.blocked)", systemImage: "hand.raised.fill").foregroundStyle(.orange)
                        .help("Recorded when this scan ran. Scan again to apply changed decisions.")
                }
                Text(previous.map { "Compared with " + scanDate($0) } ?? (report.previous == nil ? "First scan · baseline" : "Prior scan unavailable"))
                    .foregroundStyle(.secondary).lineLimit(1)
                if let count = run.packageCount { Text("· \(count) versions").foregroundStyle(.secondary) }
                Spacer()
                if scope != "all" { Button("Show all") { scope = "all" } }
                Button("View log") { showRun(run) }
            }.font(.callout)
            if rows.isEmpty {
                Text(report.rows.isEmpty ? "No high or critical findings in this scan." : "No findings match this filter.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            finding(row, report: report, now: now)
                            if row.id != rows.last?.id { Divider() }
                        }
                    }.padding(.horizontal, 16)
                }.modifier(LibraryGlassSurface())
            }
        }
    }

    private func finding(_ row: SecurityReport.Finding, report: SecurityReport, now: Date) -> some View {
        let status = report.status(row, at: now)
        let accepted = status == "accepted"
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(row.severity).font(.caption.bold()).foregroundStyle(row.severity == "CRITICAL" ? Color.red : .orange)
                Text(row.rule).font(.body.monospaced().weight(.semibold)).textSelection(.enabled)
                Label(status.capitalized, systemImage: icon(status)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                AskKilnButton(kind: .finding) { .finding(row) }.controlSize(.small)
                if report.latest && status != "resolved" {
                    Button(accepted ? "Revoke…" : "Accept risk…") {
                        if accepted { revoking = row } else { accepting = row }
                    }.disabled(saving || running).controlSize(.small)
                }
            }
            Text(row.package.isEmpty ? row.location : "\(row.package) \(row.installed)  ·  \(row.target)")
                .textSelection(.enabled).lineLimit(3).help(row.target)
            if !row.fixed.isEmpty { Text("Fixed in \(row.fixed)").font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
            if let risk = row.risk {
                let date = Date(timeIntervalSince1970: risk.expires).formatted(date: .abbreviated, time: .shortened)
                Text("\(accepted ? "Until" : "Expired") \(date)  ·  \(risk.reason)").font(.callout)
                    .foregroundStyle(.secondary).textSelection(.enabled)
            }
        }.padding(.vertical, 12)
    }

    private func icon(_ category: String) -> String {
        switch category {
        case "new": return "plus.circle.fill"
        case "resolved": return "checkmark.circle.fill"
        case "accepted": return "clock.fill"
        default: return "arrow.triangle.2.circlepath"
        }
    }

    private func tint(_ category: String) -> Color {
        switch category {
        case "new": return Color(red: 1, green: 0.68, blue: 0.45)
        case "resolved": return Color(red: 0.34, green: 0.91, blue: 0.76)
        case "accepted": return Color(red: 0.86, green: 0.72, blue: 1)
        default: return Color(red: 0.59, green: 0.79, blue: 1)
        }
    }
}

private struct AcceptRisk: View {
    let finding: SecurityReport.Finding
    let save: (String, Date) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reason = ""
    @State private var expiry = Date.now.addingTimeInterval(30 * 86400)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Accept risk temporarily").font(.title2.bold())
            Text("\(finding.rule)  ·  \(finding.package) \(finding.installed)  ·  \(finding.target)").lineLimit(3)
            TextField("Reason for accepting this risk", text: $reason, axis: .vertical).lineLimit(3...6)
            DatePicker("Expires", selection: $expiry, in: Date.now...)
            Text("This exception applies to this source and finding on this Mac. Run a new scan to reevaluate the policy.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Accept risk") { save(reason, expiry); dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || reason.count > 500 || expiry <= .now)
            }
        }.padding(22).frame(width: 440)
    }
}
