import AppKit
import SwiftUI

struct CIFailureGroup: Decodable, Identifiable {
  struct Occurrence: Decodable, Identifiable {
    let id, project, checkout, job, status, revision, platform, guest: String
    let started: Double
    var scopeID: String?
    let wait: Int?
    var context: String {
      [checkout == project ? "" : checkout, job, platform, guest, revision]
        .filter { !$0.isEmpty }.joined(separator: " · ")
    }
  }
  let id, category, title: String
  let items: [Occurrence]
  var delay: Bool { category == "Delay" }
  func reviewed(_ marks: [String: [String]]) -> Bool {
    guard let ids = marks[id] else { return false }
    let seen = Set(ids)
    return items.allSatisfy { seen.contains($0.id) }
  }
  func matches(_ query: String) -> Bool {
    let header = "\(category) \(title)"
    return items.contains { item in
      let text = "\(header) \(item.project) \(item.context) \(item.id) \(item.status)"
      return query.split(whereSeparator: \.isWhitespace).allSatisfy {
        text.localizedCaseInsensitiveContains(String($0))
      }
    }
  }
  var summary: String {
    let lines = items.map { row in
      let wait = row.wait.map { " · \($0)s before start" } ?? ""
      return "\(row.project) · \(row.context) · \(row.status)\(wait) · \(row.id)"
    }
    return (["\(category) · \(title)"] + lines).joined(separator: "\n")
  }
}

@MainActor
struct CIFailures: View {
  @ObservedObject var desk: CIDesk
  let query: String
  private static let key = "kiln.ci.reviewedFailures"
  private enum Scope { case open, reviewed, delays }
  @State private var scope = Scope.open
  @State private var marks =
    UserDefaults.standard.dictionary(forKey: CIFailures.key) as? [String: [String]] ?? [:]
  @State private var groups: [CIFailureGroup] = []
  @State private var selected: CIFailureGroup.Occurrence?
  @State private var error: String?
  @State private var loaded = false

  var body: some View {
    let results = groups.filter { (desk.studioID == nil || $0.items.first?.scopeID == desk.studioID) && $0.matches(query) }
    let open = results.filter { !$0.delay && !$0.reviewed(marks) }
    let reviewed = results.filter { !$0.delay && $0.reviewed(marks) }
    let delays = results.filter(\.delay)
    let rows = scope == .open ? open : scope == .reviewed ? reviewed : delays
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Failures").font(.system(size: 26, weight: .bold, design: .rounded))
        Spacer()
        Picker("Show", selection: $scope) {
          Text("Open · \(open.count)").tag(Scope.open)
          Text("Reviewed · \(reviewed.count)").tag(Scope.reviewed)
          Text("Delays · \(delays.count)").tag(Scope.delays)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
      }
      if desk.studioID != nil {
        HStack {
          Text(desk.studioProject?.name ?? "Selected checkout").bold()
          Button("Show all projects") { desk.studioID = nil }.buttonStyle(.link)
        }
      }
      Text(
        scope == .delays
          ? "Runs that waited at least 5 minutes, including passes. Earlier runs use time to first step."
          : "Grouped across retained runs. A new occurrence reopens a reviewed group."
      )
      .foregroundStyle(.secondary)
      if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
      if !loaded && error == nil {
        ProgressView("Reading run history…")
      } else if rows.isEmpty && error == nil {
        Text(
          query.isEmpty
            ? "No \(scope == .delays ? "delays" : scope == .open ? "open failures" : "reviewed failures") in retained history."
            : "No matching groups in this view."
        )
        .padding(.vertical)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          ForEach(rows) { group in
            if let latest = group.items.first { card(group, latest) }
          }
        }.padding(2)
      }
    }
    .sheet(item: $selected) { CIFailureLog(row: $0) }
    .task {
      guard !desk.preview else {
        loaded = true
        return
      }
      while !Task.isCancelled {
        do {
          let data = try await CITool.invoke(["run", "failures"], cli: true)
          try Task.checkCancellation()
          groups = try JSONDecoder().decode([CIFailureGroup].self, from: data)
          error = nil
          loaded = true
        } catch is CancellationError { return } catch { self.error = error.localizedDescription }
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
      }
    }
  }

  private func card(_ group: CIFailureGroup, _ latest: CIFailureGroup.Occurrence) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Label(group.category, systemImage: group.delay ? "clock" : "exclamationmark.triangle.fill")
          .foregroundStyle(group.delay ? Color.orange : .red)
        Text(latest.project).bold().lineLimit(1).help(latest.project)
        Spacer()
        Text(Date(timeIntervalSince1970: latest.started), style: .relative).foregroundStyle(
          .secondary)
      }
      Text(group.title).font(.headline)
      Text(latest.context).foregroundStyle(.secondary).textSelection(.enabled)
      HStack {
        if latest.status == "Failed" {
          AskKilnButton(kind: .failure) { .failure(latest.id, latest.project + " · " + latest.job) }
        }
        Button("Latest log") { selected = latest }
        if let run = desk.snapshot.runs.first(where: { $0.id == latest.id }), run.diagnosable {
          Button("Investigate") { desk.investigate(run) }
        }
        Button("Copy summary") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(group.summary, forType: .string)
        }
        Spacer()
        if !group.delay {
          Button(group.reviewed(marks) ? "Reopen" : "Mark reviewed") {
            marks[group.id] = group.reviewed(marks) ? nil : group.items.map(\.id)
            UserDefaults.standard.set(marks, forKey: Self.key)
          }
        }
      }.controlSize(.small)
      Divider()
      DisclosureGroup("\(group.items.count) \(group.items.count == 1 ? "run" : "runs")") {
        ForEach(group.items) { row in
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              RunMark(status: row.status)
              Text(row.status)
              if let wait = row.wait, group.delay {
                Text("\(wait / 60)m \(wait % 60)s wait").monospacedDigit()
              }
              Spacer()
              Text(
                Date(timeIntervalSince1970: row.started).formatted(
                  date: .abbreviated, time: .shortened))
              Button("Log \(row.id.prefix(8))") { selected = row }.buttonStyle(.link)
            }
            Text(row.context).foregroundStyle(.secondary).textSelection(.enabled)
          }.font(.callout).padding(.vertical, 4)
        }
      }
    }.padding(14).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
  }
}

// Retained failures can be older than the loaded Runs window. Inspect the exact ID.
private struct CIFailureLog: View {
  let row: CIFailureGroup.Occurrence
  @Environment(\.dismiss) private var dismiss
  @State private var output: String?
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("\(row.project) · \(row.job)").font(.headline)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      Text("Log tail · " + row.id).foregroundStyle(.secondary).textSelection(.enabled)
      ScrollView {
        Text(output ?? "Loading…").font(.system(.callout, design: .monospaced))
          .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
      }
    }.padding(20).frame(width: 720, height: 480)
      .task(id: row.id) {
        do {
          let data = try await CITool.invoke(["inspect", row.id])
          let log = try JSONDecoder().decode(CITool.Output.self, from: data).log
          output = log.isEmpty ? "No retained log for this run." : log
        } catch { output = error.localizedDescription }
      }
  }
}
