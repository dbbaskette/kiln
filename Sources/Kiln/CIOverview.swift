import SwiftUI

func ciServiceSummary(_ names: [String], images: [String: String]?, containers: [String: String]? = nil) -> String {
  names.map { name in
    var label = images?[name].map { "\(name) · \($0)" } ?? name
    if let id = containers?[name] { label += " · " + String(id.prefix(8)) }
    return label
  }.joined(separator: ", ")
}

extension CIStep {
  var serviceSummary: String {
    ciServiceSummary(serviceNames ?? [], images: serviceImages, containers: serviceContainers)
  }
  var destination: String {
    switch platform {
    case "arm64", "amd64": return "Linux " + platform.uppercased() + " container"
    case "macos": return "macOS VM"
    case "linux-vm": return "Linux VM"
    case "kubernetes": return "Kubernetes"
    case "stack": return "Stack"
    case "host": return "This Mac"
    default: return platform
    }
  }
  var target: String {
    if let clusters, !clusters.isEmpty {
      return clusters.map { "\($0.driver) \($0.version) · \($0.namespace)" }.joined(separator: ", ")
    }
    if platform == "kubernetes" {
      return [driver, cluster, versions?.joined(separator: ", ")].compactMap { $0 }.joined(
        separator: " ")
    }
    return [base, image, vm, container.map { String($0.prefix(8)) }].compactMap { $0 }.joined(
      separator: " · ")
  }
  var location: String { target.isEmpty ? destination : destination + " · " + target }
}

extension CIRun {
  var displayName: String { sourceName ?? name }
  // Group related disposable clones only for filtering. Actions always target the recorded checkout.
  var scopeID: String { sourceID ?? project }
  var sourceLabel: String {
    var fields = [String]()
    if let initiator { fields.append(initiator) }
    if let sessionTag, !sessionTag.isEmpty { fields.append(sessionTag) }
    if oneOff == true { fields.append("One-off") }
    if sourceName != nil && name != sourceName { fields.append("Checkout " + name) }
    if let branch { fields.append(branch) }
    if let commit { fields.append(String(commit.prefix(8))) }
    return fields.joined(separator: " · ")
  }
  private var group: Int { status == "Queued" ? 1 : inProgress ? 0 : 2 }
  static func activityOrder(_ a: Self, _ b: Self) -> Bool {
    if a.group != b.group { return a.group < b.group }
    if a.status == "Queued", a.queuePosition != b.queuePosition {
      return (a.queuePosition ?? Int.max) < (b.queuePosition ?? Int.max)
    }
    if a.started != b.started {
      return a.inProgress ? a.started < b.started : a.started > b.started
    }
    return a.id < b.id
  }
  var currentIndex: Int? {
    steps.firstIndex { $0.status == "Running" } ?? steps.firstIndex { $0.status == "Failed" }
      ?? (inProgress ? steps.firstIndex { $0.status == "Waiting" } : steps.indices.last)
  }
  var progressLabel: String {
    if status == "Cleaning" { return "Cleaning up guests" }
    guard let i = currentIndex else { return detail ?? status }
    if let service = steps[i].startingService {
      return steps[i].status == "Failed" ? "Failed to start \(service)" : "Starting \(service)"
    }
    if oneOff == true {
      return status == "Queued" ? (queueStage ?? "Waiting for admission") : "One-off check"
    }
    return "\(i + 1)/\(steps.count) · \(steps[i].name)"
  }
  var scanLabel: String {
    if let step = steps.last(where: {
      $0.trivy == true || $0.findings != nil
        || ($0.trivy == nil && oneOff != true && $0.name == "Trivy security scan")
    }) {
      if let count = step.findings { return "Trivy · \(count) high/critical" }
      if step.status == "Waiting" { return "Trivy planned" }
      return "Trivy " + step.status.lowercased()
    }
    if scanningImages == true {
      return inProgress && status != "Cleaning" ? "Trivy running" : "Image scan incomplete"
    }
    if let imageFindings { return "Image scan · \(imageFindings) high/critical" }
    let counts = steps.compactMap(\.imageFindings)
    if !counts.isEmpty { return "Image scans · \(counts.reduce(0,+)) high/critical" }
    if scanRequested == true || mode == "scan" {
      return inProgress ? "Trivy planned" : "No scan result"
    }
    if mode == "GitHub" || mode == "workspace" { return "Scan unknown" }
    return "No Kiln scan"
  }
  var location: String {
    if mode == "GitHub" { return "GitHub runner" }
    guard let i = currentIndex else { return execution?.capitalized ?? "No guest recorded" }
    return steps[i].location
  }
  var queueTime: String? {
    guard let start = admitted ?? steps.compactMap(\.started).min() else { return nil }
    let wait = max(0, Int(start - started))
    let duration = wait >= 60 ? "\(wait / 60)m \(wait % 60)s" : "\(wait)s"
    return "\(duration) before start"
  }
  var retryable: Bool {
    status == "Failed" && cleaned == true && oneOff != true && execution == nil && bisect == nil
      && reproducing == nil && ["quick", "affected", "full", "release"].contains(mode)
  }
}

@MainActor
struct CIOverview: View {
  @ObservedObject var desk: CIDesk
  let query: String
  let pipelines: Bool
  private var projects: [CIProject] { desk.snapshot.projects }
  private var scope: String { desk.overviewScope }
  private var scopedProject: CIProject? { projects.first { $0.id == scope } }
  private var runs: [CIRun] {
    desk.snapshot.runs.filter { (scope.isEmpty || $0.scopeID == scope) && $0.matches(query) }
      .sorted(by: CIRun.activityOrder)
  }
  private var choices: [CIRun] {
    var seen = Set(projects.map(\.id))
    return desk.snapshot.runs.filter { !$0.scopeID.isEmpty && seen.insert($0.scopeID).inserted }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Text(pipelines ? "Pipelines" : "CI Overview").font(
          .system(size: 26, weight: .bold, design: .rounded))
        Spacer()
        if !pipelines {
          SettingsButton(page: .remote).labelStyle(.iconOnly).help("Remote Dashboard")
          Picker("Project", selection: $desk.overviewScope) {
            Text("All projects").tag("")
            ForEach(projects) { Text(desk.projectTitle($0)).tag($0.id) }
            ForEach(choices) { row in
              Text(row.displayName + " · " + String(row.scopeID.prefix(6))).tag(row.scopeID)
            }
            if !scope.isEmpty && scopedProject == nil
              && !choices.contains(where: { $0.scopeID == scope })
            {
              Text("Unavailable project").tag(scope)
            }
          }.labelsHidden().frame(maxWidth: 210)
          launch
        }
      }
      if let error = desk.error {
        HStack {
          Text(error).foregroundStyle(.red)
          Button("Dismiss") { desk.error = nil }
        }
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if pipelines { pipelineList } else { overview }
        }.padding(2)
      }
    }
  }

  @ViewBuilder private var launch: some View {
    if projects.isEmpty {
      Button("Add Project…") { desk.add() }.buttonStyle(CIActionStyle())
    } else {
      Menu {
        if let project = scopedProject {
          modes(project)
        } else {
          ForEach(projects) { project in
            Menu(desk.projectTitle(project)) { modes(project) }
          }
        }
      } label: {
        Label("Run CI", systemImage: "play.fill").font(.headline)
          .foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 7)
          .background(LibraryTheme.action.gradient, in: Capsule())
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(!scope.isEmpty && scopedProject == nil)
        .help("Preview a saved pipeline before starting a new run")
    }
  }

  @ViewBuilder private func modes(_ project: CIProject) -> some View {
    Button("Quick Test") { desk.command(["run", project.id, "quick"]) }.disabled(
      !project.supports("quick"))
    Button("Affected checks…") { desk.command(["run", project.id, "affected"]) }.disabled(
      !project.supports("full"))
    Button("Full CI") { desk.command(["run", project.id, "full"]) }.disabled(
      !project.supports("full"))
    Button("Release Test") { desk.command(["run", project.id, "release"]) }.disabled(
      !project.supports("release"))
    Divider()
    Button("Scan with Trivy") { desk.startScan(project.id) }.disabled(desk.scanning || project.pipelineError != nil)
    Button("Open repository") { desk.select(project.id) }
  }

  @ViewBuilder private var overview: some View {
    let all = runs
    let active = all.filter { $0.inProgress && $0.status != "Queued" }
    let waiting = all.filter { $0.status == "Queued" }
    let history = all.filter { !$0.inProgress }
    HStack {
      Label("\(active.count) in progress", systemImage: "waveform.path.ecg").foregroundStyle(.blue)
      Divider().frame(height: 14)
      Label("\(waiting.count) queued", systemImage: "clock")
      Spacer()
      Button("Insights") { desk.select("insights") }.buttonStyle(.link)
      Button("Failures") { desk.select("failures") }.buttonStyle(.link)
      Button("All runs") { desk.select("runs") }.buttonStyle(.link)
    }.font(.headline)
    ForEach(active) { item in
      liveRow(item)
      if item.networkIndex != nil {
        CIConnections(run: item) { desk.openRun(item.id) }.id(item.id)
      }
    }
    if !waiting.isEmpty {
      Text("Queued · oldest request first").font(.headline).padding(.top, 4)
      Text("Jobs compete for the local runner when it becomes available. Start order can change.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      ForEach(waiting) { item in liveRow(item) }
    }
    if active.isEmpty && waiting.isEmpty, let recent = history.first(where: { $0.networkIndex != nil }) {
      HStack {
        Text("Last run with services").font(.title3.bold())
        RunMark(status: recent.status)
        Text(recent.status).foregroundStyle(statusColor(recent.status))
        Spacer()
        Text(Date(timeIntervalSince1970: recent.started), style: .relative).foregroundStyle(.secondary)
      }
      CIConnections(run: recent) { desk.openRun(recent.id) }.id(recent.id)
      Divider()
    }
    if !history.isEmpty {
      summary(history)
      HStack {
        Text("Recent runs").font(.title3.bold())
        Spacer()
        Button("Issues") {
          desk.select(scopedProject?.id ?? "runs")
          desk.filter = "Issues"
        }
        .buttonStyle(.link)
      }
      ForEach(history.prefix(15)) { row in
        recentRow(row)
        Divider()
      }
    }
    if all.isEmpty {
      Text(query.isEmpty ? "No runs in this scope yet." : "No matching runs.")
        .foregroundStyle(.secondary).padding(.vertical, 20)
      Button("Browse pipelines") { desk.select("pipelines") }
    }
  }

  private func liveRow(_ row: CIRun) -> some View {
    let queued = row.status == "Queued"
    return Button {
      desk.openRun(row.id)
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          RunMark(status: row.status)
          Text(row.displayName).font(.headline).lineLimit(1)
          Text(row.title).lineLimit(1).truncationMode(.middle)
          Spacer()
          Text(row.status).foregroundStyle(statusColor(row.status)).fontWeight(.semibold)
          TimelineView(.periodic(from: .now, by: 1)) { _ in
            Text(row.duration).monospacedDigit()
          }
          Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }
        if !row.sourceLabel.isEmpty {
          Text(row.sourceLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        HStack {
          Label(row.location, systemImage: "cpu").lineLimit(1).truncationMode(.middle)
          Spacer()
          scan(row)
        }.font(.callout)
        if queued, let index = row.networkIndex {
          Label(row.steps[index].serviceSummary, systemImage: "server.rack")
            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
        if !row.steps.isEmpty {
          HStack(spacing: 4) {
            ForEach(row.steps.indices, id: \.self) { i in
              let step = row.steps[i]
              Capsule().fill(
                step.status == "Waiting" ? Color.secondary.opacity(0.24) : statusColor(step.status)
              )
              .frame(height: 4).help("\(i+1). \(step.name) · \(step.status)")
            }
          }.accessibilityHidden(true)
        }
        HStack {
          if queued, let position = row.queuePosition {
            Text("#\(position)").bold().monospacedDigit()
            if let start = row.estimatedStart {
              Text("Est. " + Date(timeIntervalSince1970: start).formatted(date: .omitted, time: .shortened))
            }
          }
          Text(queued ? (row.queueStage ?? "Waiting for admission") : row.progressLabel).lineLimit(
            1)
          Spacer()
          Text(
            "Submitted \(Date(timeIntervalSince1970:row.started).formatted(date:.omitted,time:.standard))"
          )
        }.font(.caption).foregroundStyle(.secondary)
      }.padding(13).contentShape(Rectangle())
        .background(
          queued ? Color.secondary.opacity(0.055) : Color.blue.opacity(0.07),
          in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 12).stroke(
            queued ? Color.secondary.opacity(0.2) : Color.blue.opacity(0.35)))
    }.buttonStyle(.plain).help(row.path ?? row.id)
  }

  private func scan(_ run: CIRun) -> some View {
    Label(run.scanLabel, systemImage: "shield.lefthalf.filled").font(.caption.weight(.medium))
      .foregroundStyle(.secondary).fixedSize()
      .help(
        "Kiln reports its own Trivy checks. Commands inside a custom script may run other tools.")
  }

  private func recentRow(_ row: CIRun) -> some View {
    HStack(spacing: 10) {
      Button {
        desk.openRun(row.id)
      } label: {
        HStack(alignment: .top, spacing: 9) {
          RunMark(status: row.status)
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(row.displayName).fontWeight(.semibold)
              Text(row.title)
              Spacer()
              Text(row.status).foregroundStyle(statusColor(row.status))
              Text(row.duration).monospacedDigit()
            }.lineLimit(1)
            HStack {
              Text(row.location).lineLimit(1).truncationMode(.middle)
              Spacer()
              scan(row)
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
              Text(row.sourceLabel).lineLimit(1)
              Spacer()
              Text(Date(timeIntervalSince1970: row.started), style: .relative)
            }.font(.caption).foregroundStyle(.secondary)
          }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).help(row.path ?? row.id)
      if row.hasIssue {
        Menu("Resolve") {
          Button("Open log") { desk.openRun(row.id) }
          if let project = projects.first(where: { $0.id == row.project }) {
            if row.diagnosable { Button("Investigate") { desk.investigate(row) } }
            if row.retryable && project.supports(row.mode) {
              Button("Retry on current checkout…") { desk.command(["run", project.id, row.mode]) }
            }
          }
        }.fixedSize()
      }
    }
  }

  @ViewBuilder private func summary(_ history: [CIRun]) -> some View {
    let sample = Array(
      history.filter { ["Passed", "Failed"].contains($0.status) && $0.finished != nil }.prefix(30))
    if !sample.isEmpty {
      let passed = sample.filter { $0.status == "Passed" }.count
      let total = sample.reduce(0.0) { $0 + max(0, ($1.finished ?? $1.started) - $1.started) }
      let mean = Int(total / Double(sample.count))
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Last \(sample.count) results").font(.headline)
          Spacer()
          Text("\(Int((Double(passed)*100/Double(sample.count)).rounded()))% passed")
          Divider().frame(height: 13)
          Text("Avg \(mean / 60)m \(mean % 60)s")
        }.monospacedDigit()
        HStack(spacing: 4) {
          ForEach(sample.reversed()) { run in
            Button {
              desk.openRun(run.id)
            } label: {
              RoundedRectangle(cornerRadius: 3).fill(statusColor(run.status)).frame(height: 14)
            }.buttonStyle(.plain)
              .accessibilityLabel("\(run.displayName) \(run.title), \(run.status), \(run.duration)")
              .help("\(run.displayName) · \(run.title) · \(run.status) · \(run.duration)")
          }
        }
        Text("Oldest to newest · includes queue time and cleanup").font(.caption).foregroundStyle(
          .secondary)
      }.padding(.vertical, 8)
    }
  }

  @ViewBuilder private var pipelineList: some View {
    let matches = projects.filter { ($0.name + " " + $0.path).containsSearchTerms(query) }
    if matches.isEmpty {
      Text(
        projects.isEmpty
          ? "Add a trusted Git repository to configure checks." : "No matching repositories.")
      Button("Add Project…") { desk.add() }
    }
    ForEach(matches) { project in
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Button(project.name) { desk.select(project.id) }.buttonStyle(.link).font(.headline)
          Spacer()
          if project.pipelineError == nil {
            Text(project.source).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            if project.configured {
              AskKilnButton(kind: .pipeline) { .pipeline(project) }
            }
            Button(project.pipelineAction) { desk.editPipeline(project.path, generate: !project.configured) }
            if project.configured {
              Menu {
                Button("Regenerate from project…") { desk.editPipeline(project.path, generate: true) }
              } label: { Image(systemName: "ellipsis.circle") }.fixedSize().accessibilityLabel("Pipeline actions")
            }
          } else {
            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) }
          }
          Menu("Run CI") { modes(project) }.fixedSize()
        }
        Text(project.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        if let error = project.pipelineError {
          Label("Pipeline unreadable · " + error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else {
          Label(
            project.scan == "off"
              ? "Automatic scan off" : "Trivy before Full and Release · \(project.scan)",
            systemImage: "shield.lefthalf.filled"
          ).font(.callout.weight(.medium))
        }
        ForEach(["quick", "full", "release"], id: \.self) { mode in
          ForEach(project.steps.indices, id: \.self) { i in
            let step = project.steps[i]
            if (step["when"] as? String ?? "quick") == mode {
              HStack {
                Text(mode.capitalized).font(.caption.bold()).frame(width: 60, alignment: .leading)
                Text(step["name"] as? String ?? "Check")
                Spacer()
                Text(step["image"] as? String ?? step["platform"] as? String ?? "Linux")
                  .foregroundStyle(.secondary).lineLimit(1)
              }.font(.callout)
            }
          }
        }
      }.padding(15).modifier(LibraryGlassSurface())
    }
  }
}

struct CIRunPlan: View {
  let run: CIRun
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(run.displayName).fontWeight(.semibold).help(run.path ?? run.name)
        if !run.sourceLabel.isEmpty { Text(run.sourceLabel).truncationMode(.middle) }
        Spacer()
        if run.cleaned == true {
          Label("Cleaned", systemImage: "checkmark.circle").foregroundStyle(LibraryTheme.mint)
        }
      }.lineLimit(1)
      if let path = run.path {
        Text(path).lineLimit(1).truncationMode(.middle).help(path).textSelection(.enabled)
      }
      if run.status == "Queued" {
        Text(run.queueStage ?? "Waiting for admission").foregroundStyle(.orange)
      }
      HStack {
        Label(run.scanLabel, systemImage: "shield.lefthalf.filled")
          .help("Only scans managed by Kiln are reported here.")
        Spacer()
        if let timing = run.queueTime { Text(timing).lineLimit(1) }
      }
      HStack {
        Text(
          "Submitted \(Date(timeIntervalSince1970:run.started).formatted(date:.omitted,time:.standard))"
        )
        Spacer()
        if let fingerprint = run.fingerprint {
          Text("Files \(fingerprint.prefix(10))").textSelection(.enabled)
        }
      }.lineLimit(1).monospacedDigit()
      if !run.steps.isEmpty {
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(run.steps.indices, id: \.self) { index in
              let step = run.steps[index]
              VStack(alignment: .leading, spacing: 3) {
                HStack {
                  RunMark(status: step.status)
                  Text("\(index+1). \(step.name)").fontWeight(.medium).foregroundStyle(.primary)
                  Spacer()
                  if let start = step.started {
                    Text(Date(timeIntervalSince1970: start), style: .time).monospacedDigit()
                      .help(
                        Date(timeIntervalSince1970: start).formatted(
                          date: .abbreviated, time: .standard))
                  }
                  Text(step.status).foregroundStyle(statusColor(step.status))
                }.lineLimit(1).help(step.name)
                Text(step.location).lineLimit(2).help(step.location).textSelection(.enabled)
                if !step.serviceSummary.isEmpty {
                  Label(step.serviceSummary, systemImage: "server.rack").textSelection(.enabled)
                }
                if let count = step.findings { Text("\(count) high or critical findings") }
                if let cache = step.cache { Text("Cache · \(cache)").lineLimit(1) }
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: min(CGFloat(run.steps.count) * 64, 148))
      }
    }.font(.caption).foregroundStyle(.secondary)
  }
}
