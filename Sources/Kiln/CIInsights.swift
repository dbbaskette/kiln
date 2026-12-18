import Charts
import SwiftUI

struct CIImpact: Decodable {
    let changed: Int
    let base, reason: String
    let omitted: [String]
}

struct ImpactSummary: View {
    let impact: CIImpact
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if impact.reason.isEmpty {
                Label("\(impact.changed) changed files since \(impact.base.prefix(8)) · \(impact.omitted.count) checks omitted",
                      systemImage: "arrow.triangle.branch")
                if !impact.omitted.isEmpty {
                    Text(impact.omitted.joined(separator: " · ")).foregroundStyle(.secondary)
                }
            } else {
                Label("All Full CI checks included", systemImage: "checklist")
                Text(impact.reason).foregroundStyle(.secondary)
            }
            Text("Use Full CI for final verification.").font(.caption)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct CIInsightsReport: Decodable {
    struct Metrics: Decodable {
        let count, passed, failed, seconds, wait, timed, omitted: Int
        var success: String { count == 0 ? "—" : (Double(passed) / Double(count)).formatted(.percent.precision(.fractionLength(1))) }
        var elapsed: String { Self.duration(seconds) }
        var averageWait: String { timed == 0 ? "—" : Self.duration(wait / timed) }

        static func duration(_ seconds: Int) -> String {
            if seconds >= 3600 { return "\(seconds / 3600)h \(seconds / 60 % 60)m" }
            if seconds >= 60 { return "\(seconds / 60)m \(seconds % 60)s" }
            return "\(seconds)s"
        }
    }
    struct Row: Decodable, Identifiable {
        let id, name: String
        let metrics: Metrics
        enum CodingKeys: CodingKey { case id, name }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            name = try fields.decode(String.self, forKey: .name)
            metrics = try Metrics(from: decoder)
        }
    }
    let totals: Metrics
    let daily, projects, agents: [Row]
    let saved: Int64
    let hits, downloads: Int
}

struct CIInsights: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @State private var report: CIInsightsReport?
    @State private var days = 30
    @State private var revision = 0
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("CI Insights").font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                Picker("History", selection: $days) {
                    ForEach([7, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }.help("Refresh insights")
            }
            if let error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            } else if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if report.totals.count == 0 {
                            Text("No completed checks in this period.").foregroundStyle(.secondary)
                            Button("Open CI Overview") { desk.select("Dashboard") }
                        } else {
                            HStack(spacing: 12) {
                                metric("Completed", String(report.totals.count))
                                metric("Pass rate", report.totals.success)
                                metric("Total time", report.totals.elapsed)
                                metric("Avg. wait", report.totals.averageWait)
                            }
                            trend(report.daily)
                            Text("All projects · Time includes setup, queuing and cleanup. Wait uses \(report.totals.timed) runs with recorded admission times. Affected runs omitted \(report.totals.omitted) checks.")
                                .font(.callout).foregroundStyle(.secondary)
                            breakdown("Projects", report.projects, projects: true)
                            breakdown("Started by", report.agents, projects: false)
                            Text("Source labels are local hints. Older runs may have no recorded initiator.").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Package Library · all time", systemImage: "shippingbox").font(.headline)
                                Text("\(ByteCountFormatter.string(fromByteCount: report.saved, countStyle: .file)) of downloads avoided · \(report.hits) hits · \(report.downloads) downloads")
                            }
                            Spacer()
                            Button("Package Library") { desk.select("packages") }
                        }.padding(14).modifier(LibraryGlassSurface())
                    }.padding(2)
                }
            } else if !desk.preview { ProgressView("Reading local history…") }
        }
        .task(id: "\(days)-\(revision)") {
            guard !desk.preview else { return }
            report = nil
            error = nil
            do {
                let raw = try await CITool.invoke(["run", "insights", "--days", String(days)], cli: true)
                try Task.checkCancellation()
                report = try JSONDecoder().decode(CIInsightsReport.self, from: raw)
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).foregroundStyle(.secondary)
            Text(value).font(.system(.title2, design: .rounded).bold()).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).modifier(LibraryGlassSurface())
    }

    private func trend(_ rows: [CIInsightsReport.Row]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Runs by active day").font(.headline)
            Chart(rows) { row in
                BarMark(x: .value("Day", String(row.name.suffix(5))), y: .value("Runs", row.metrics.passed))
                    .foregroundStyle(by: .value("Result", "Passed"))
                BarMark(x: .value("Day", String(row.name.suffix(5))), y: .value("Runs", row.metrics.failed))
                    .foregroundStyle(by: .value("Result", "Failed"))
            }
            .chartForegroundStyleScale(["Passed": LibraryTheme.mint, "Failed": Color.orange])
            .chartXAxis {
                AxisMarks(values: stride(from: 0, to: rows.count, by: max(1, (rows.count + 6) / 7)).map {
                    String(rows[$0].name.suffix(5))
                })
            }.frame(height: 175)
        }.padding(16).modifier(LibraryGlassSurface())
    }

    private func breakdown(_ title: String, _ rows: [CIInsightsReport.Row], projects: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold())
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
                GridRow {
                    Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Runs")
                    Text("Passed")
                    Text("Failed")
                    Text("Total time")
                    Text("Avg. wait")
                }.foregroundStyle(.secondary)
                ForEach(rows.filter { $0.name.containsSearchTerms(query) }) { row in
                    GridRow {
                        if projects {
                            Button(row.name) { desk.visit("Dashboard", project: row.id) }
                                .buttonStyle(.link).lineLimit(1).help(row.id)
                        } else { Text(row.name) }
                        Text(String(row.metrics.count))
                        Text(row.metrics.success)
                        Text(String(row.metrics.failed)).foregroundStyle(row.metrics.failed > 0 ? Color.orange : .secondary)
                        Text(row.metrics.elapsed)
                        Text(row.metrics.averageWait)
                    }.monospacedDigit()
                }
            }
        }.padding(16).modifier(LibraryGlassSurface())
    }
}
