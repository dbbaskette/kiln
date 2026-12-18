import AppKit
import Charts
import SwiftUI

struct PodContainer: Decodable, Identifiable, Equatable {
  let uid, pod, namespace, name, role, node, owner, image, digest, created, state, message: String
  let ports: [String]
  let ready: Bool
  let restarts: Int
  var started, reason, finished, sampled: String?
  var exitCode: Int?
  var cpu, memory, cpuLimit, memoryLimit: Double?
  var id: String { "\(uid)/\(role)/\(name)" }
  var completed: Bool { state == "Completed" && exitCode == 0 }
  var issue: Bool { !completed && (state != "Running" || !ready) }
  var status: String { state == "Running" && !ready ? "Not ready" : state }
  var indicator: Color { completed ? .secondary : issue ? .orange : LibraryTheme.mint }
  var explanation: String {
    switch state {
    case "CrashLoopBackOff":
      return "Kubernetes is delaying the next restart after repeated failures."
    case "ErrImagePull", "ImagePullBackOff":
      return "Check the image reference and registry permissions."
    case "Running" where !ready:
      return "The process is running but has not passed readiness checks."
    default: return message
    }
  }
  func matches(_ query: String) -> Bool {
    [pod, namespace, name, role, node, owner, image, digest, state, reason ?? ""].joined(
      separator: " "
    ).containsSearchTerms(query)
  }
  func args(_ action: String, machine: InfraMachine) -> [String] {
    [
      "k8s", action, "--id", machine.id, "-n", namespace, "-c", name, "--pod-uid", uid,
      machine.name, pod,
    ]
  }
  func dimensions(_ cpu: Bool) -> String {
    let v = cpu ? self.cpu : memory
    guard let v else { return "—" }
    return v.formatted(.number.precision(.fractionLength(0...1))) + (cpu ? "m" : " MiB")
  }
}

private struct ContainerLogs: Decodable { let output: String }

struct PodInventory: Decodable {
  struct Event: Decodable { let at, reason, message: String }
  let containers: [PodContainer]
  let events: [String: [Event]]
}

struct PodFocus: Equatable {
  let cluster, namespace, podUID: String
  var name: String?
}

private struct UsagePoint: Identifiable {
  let date: Date
  let memory: Double
  let series: Int
  let restarts: Int
  var id: Date { date }
}

@MainActor
struct KubeContainers: View {
  let machine: InfraMachine
  let access: KubeAccess?
  let search: String
  let refresh: Int
  @Binding var focus: PodFocus?
  let preview: Bool
  let terminal: ([String]) -> Void
  var sample: PodInventory?
  @State private var data: PodInventory?
  @State private var samples = [String: [UsagePoint]]()
  @State private var selected = ""
  @State private var tab = "Details"
  @State private var scope = "All"
  @State private var namespace = ""
  @State private var sort = "Name"
  @State private var descending = false
  @State private var showInit = false
  @State private var last: Date?
  @State private var error = ""
  @State private var logs = ""
  @State private var reloadLogs = 0
  @State private var systemList = ""
  @Environment(\.scenePhase) private var phase
  private var key: String { "kube.containers." + machine.id }
  private var pod: PodFocus? { focus?.cluster == machine.id ? focus : nil }
  private func system(_ item: PodContainer) -> Bool {
    item.namespace == "kube-system"
      || systemList.split(whereSeparator: { $0 == "," || $0.isWhitespace }).contains(
        Substring(item.namespace))
  }
  private var matching: [PodContainer] {
    (data?.containers ?? []).filter {
      (namespace.isEmpty || $0.namespace == namespace) && (pod == nil || $0.uid == pod?.podUID)
        && $0.matches(search)
    }
  }
  private func matches(_ row: PodContainer, _ mode: String) -> Bool {
    switch mode {
    case "Apps": return !system(row)
    case "System": return system(row)
    case "Issues": return row.issue
    default: return true
    }
  }
  private func ordered(_ a: PodContainer, _ b: PodContainer) -> Bool {
    let (l, r) = descending ? (b, a) : (a, b)
    switch sort {
    case "Restarts" where l.restarts != r.restarts: return l.restarts < r.restarts
    case "State" where l.status != r.status: return l.status < r.status
    case "CPU" where l.cpu != r.cpu: return (l.cpu ?? -1) < (r.cpu ?? -1)
    case "Memory" where l.memory != r.memory: return (l.memory ?? -1) < (r.memory ?? -1)
    default: return (l.name, l.pod, l.id) < (r.name, r.pod, r.id)
    }
  }
  private var rows: [PodContainer] {
    matching.filter { matches($0, scope) && (showInit || !$0.completed || $0.role != "Init") }
      .sorted(by: ordered)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let data {
        filters(data)
        if !error.isEmpty {
          Label(
            "Snapshot from \(last?.formatted() ?? "earlier") · \(error)",
            systemImage: "exclamationmark.triangle"
          )
          .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        let visible = rows
        let active =
          selected.isEmpty
          ? (visible.first(where: \.issue) ?? visible.first) : visible.first { $0.id == selected }
        if visible.isEmpty {
          Text("No containers match these filters.").foregroundStyle(.secondary)
          Button("Clear Filters") {
            focus = nil
            namespace = ""
            scope = "All"
            showInit = true
          }
        } else {
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
              table(visible, active).frame(minWidth: 520)
              if let active { inspector(active).frame(width: 340) }
            }
            VStack(alignment: .leading, spacing: 14) {
              table(visible, selected.isEmpty ? nil : active, inline: true)
            }
          }
        }
        if matching.contains(where: { $0.role == "Init" && $0.completed }) {
          Toggle("Show completed init containers", isOn: $showInit)
        }
        if let last {
          Text(
            "Updated \(last.formatted(date:.omitted,time:.standard)) · CPU in millicores · — means no sample"
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      } else if !error.isEmpty {
        Text(error).foregroundStyle(.orange).textSelection(.enabled)
      } else {
        ProgressView("Reading pod containers…").controlSize(.small)
      }
    }
    .task(id: refresh) {
      if data == nil {
        scope = UserDefaults.standard.string(forKey: key + ".scope") ?? "All"
        namespace = UserDefaults.standard.string(forKey: key + ".namespace") ?? ""
        systemList = UserDefaults.standard.string(forKey: key + ".system") ?? ""
        follow()
      }
      if preview {
        data = sample
        return
      }
      repeat {
        do {
          let raw = try await CITool.invoke(
            ["k8s", "containers", machine.name, "--id", machine.id], cli: true)
          guard !Task.isCancelled else { return }
          let result = try JSONDecoder().decode(PodInventory.self, from: raw)
          data = result
          last = Date()
          error = ""
          record(result)
          if let pod, let name = pod.name,
            let row = result.containers.first(where: { $0.uid == pod.podUID && $0.name == name })
          {
            selected = row.id
            focus?.name = nil
          }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        repeat {
          do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
        } while phase != .active && !Task.isCancelled
      } while !Task.isCancelled
    }
    .onChange(of: scope) {
      if !preview && pod == nil { UserDefaults.standard.set($0, forKey: key + ".scope") }
    }
    .onChange(of: namespace) {
      if !preview && pod == nil { UserDefaults.standard.set($0, forKey: key + ".namespace") }
    }
    .onChange(of: systemList) {
      if !preview { UserDefaults.standard.set($0, forKey: key + ".system") }
    }
  }

  private func follow() {
    if let pod {
      namespace = pod.namespace
      scope = "All"
      showInit = true
    }
  }

  private func record(_ snapshot: PodInventory) {
    let ids = Set(snapshot.containers.map(\.id))
    samples = samples.filter { ids.contains($0.key) }
    let format = ISO8601DateFormatter()
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let cutoff = Date().addingTimeInterval(-600)
    for row in snapshot.containers {
      var points = (samples[row.id] ?? []).filter { $0.date > cutoff }
      if let value = row.memory, let stamp = row.sampled,
        let date = format.date(from: stamp) ?? fractional.date(from: stamp),
        date > (points.last?.date ?? cutoff)
      {
        var series = points.last?.series ?? 0
        if let last = points.last,
          last.restarts != row.restarts || date.timeIntervalSince(last.date) > 60
        {
          series += 1
        }
        points.append(UsagePoint(date: date, memory: value, series: series, restarts: row.restarts))
      }
      samples[row.id] = points
    }
  }

  private func filters(_ snapshot: PodInventory) -> some View {
    let items = matching.filter { showInit || !$0.completed || $0.role != "Init" }
    let names = Set(snapshot.containers.map(\.namespace) + [namespace]).subtracting([""]).sorted()
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Picker("Namespace", selection: $namespace) {
          Text("All namespaces").tag("")
          ForEach(names, id: \.self) { Text($0).tag($0) }
        }.frame(maxWidth: 295).disabled(pod != nil)
        Spacer()
        Menu {
          ForEach(["Name", "State", "Restarts", "CPU", "Memory"], id: \.self) { field in
            Button {
              sort = field
              descending = field != "Name"
            } label: {
              if field == sort { Label(field, systemImage: "checkmark") } else { Text(field) }
            }
          }
          Divider()
          Toggle("Descending", isOn: $descending)
        } label: {
          Label(sort, systemImage: "arrow.up.arrow.down")
        }.fixedSize()
        Menu {
          Text("System namespaces")
          ForEach(names, id: \.self) { name in
            Toggle(
              name,
              isOn: Binding(
                get: {
                  name == "kube-system"
                    || systemList.split(separator: ",").contains(Substring(name))
                },
                set: { value in
                  var list = Set(systemList.split(separator: ",").map(String.init))
                  if value { list.insert(name) } else { list.remove(name) }
                  systemList = list.sorted().joined(separator: ",")
                })
            ).disabled(name == "kube-system")
          }
        } label: {
          Image(systemName: "slider.horizontal.3")
        }.fixedSize().accessibilityLabel("System namespaces")
      }
      if pod != nil {
        HStack {
          Text("Pod · \(items.first?.pod ?? "No longer available")").lineLimit(1)
          Button("Show All Pods") { focus = nil }.buttonStyle(.link)
        }
      }
      Picker("Filter containers", selection: $scope) {
        ForEach(["All", "Apps", "System", "Issues"], id: \.self) { s in
          Text("\(s)  \(items.filter { matches($0,s) }.count)").tag(s)
        }
      }.pickerStyle(.segmented).labelsHidden()
    }
  }

  private func table(_ all: [PodContainer], _ active: PodContainer?, inline: Bool = false)
    -> some View
  {
    LazyVStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Container / Pod").frame(maxWidth: .infinity, alignment: .leading)
        Text("State").frame(width: 117, alignment: .leading)
        Text("Restarts").frame(width: 50, alignment: .trailing)
        Text("CPU").frame(width: 46, alignment: .trailing)
        Text("Memory").frame(width: 68, alignment: .trailing)
      }.font(.caption).foregroundStyle(.secondary).padding(8)
      ForEach([false, true], id: \.self) { sys in
        let items = all.filter { system($0) == sys }
        if !items.isEmpty {
          Text("\(sys ? "System" : "Applications")  \(items.count)").font(.caption.bold())
            .padding(7).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary)
          ForEach(items) { item in
            Button {
              selected = inline && selected == item.id ? "" : item.id
              tab = "Details"
            } label: {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text(item.name).font(.headline)
                  Text("\(item.namespace) / \(item.pod)").font(.caption).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle).frame(
                  maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 5) {
                  Circle().fill(item.indicator).frame(width: 7, height: 7)
                  Text(item.status).lineLimit(1).minimumScaleFactor(0.8)
                }.frame(width: 117, alignment: .leading)
                Text("\(item.restarts)").frame(width: 50, alignment: .trailing)
                Text(item.dimensions(true)).frame(width: 46, alignment: .trailing)
                Text(item.dimensions(false)).frame(width: 68, alignment: .trailing)
              }.font(.callout).monospacedDigit().padding(8).contentShape(Rectangle())
            }.buttonStyle(.plain).background(
              active?.id == item.id ? LibraryTheme.berry.opacity(0.16) : .clear
            )
            .help("\(item.namespace) / \(item.pod) · \(item.status)")
            .accessibilityLabel(
              "\(item.name), \(item.pod), \(item.status), \(item.ready ? "ready" : "not ready"), \(item.restarts) restarts"
            )
            .accessibilityAddTraits(active?.id == item.id ? .isSelected : [])
            if inline && selected == item.id { inspector(item).padding(.vertical, 8) }
            Divider()
          }
        }
      }
    }
  }

  private func inspector(_ row: PodContainer) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(row.name, systemImage: "cube").font(.headline).lineLimit(1).truncationMode(.middle)
        Spacer()
        Text(row.status).foregroundStyle(row.indicator).font(.callout.bold())
      }
      Picker(
        "Container details",
        selection: Binding(
          get: { tab },
          set: { value in
            selected = row.id
            if value == "Logs" { previous = row.restarts > 0 && row.issue }
            tab = value
          })
      ) {
        ForEach(["Details", "Logs", "Events", "Terminal"], id: \.self) { Text($0).tag($0) }
      }.labelsHidden().pickerStyle(.segmented)
      AskKilnButton(kind: .pod) {
        let usePrevious = tab == "Logs" ? previous : row.issue
        let args = row.args("logs", machine: machine) + (usePrevious && row.restarts > 0 ? ["--previous"] : [])
        return .pod(row, events: data?.events[row.uid] ?? [], logArgs: preview ? nil : args)
      }.disabled(!error.isEmpty)
      if tab == "Details" {
        details(row)
      } else if tab == "Logs" {
        logView(row).id(row.id)
      } else if tab == "Events" {
        if let reason = row.reason {
          Text("Last exit · \(reason) · \(row.finished ?? "")").font(.callout.bold())
        }
        let events = data?.events[row.uid] ?? []
        if events.isEmpty { Text("No recent pod events.").foregroundStyle(.secondary) }
        ForEach(events.indices, id: \.self) { index in
          let event = events[index]
          Text("\(event.reason)  ·  \(event.at)").font(.caption.bold())
          Text(event.message).font(.callout).textSelection(.enabled)
          Divider()
        }
      } else {
        Text(
          "Open a shell in \(row.namespace) / \(row.pod) using the cluster’s guest administrator. The image needs sh."
        )
        .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
        Button("Open Shell…") { terminal(row.args("shell", machine: machine)) }
          .disabled(row.state != "Running" || !error.isEmpty || preview)
        if let command = access?.command(
          "-n \(row.namespace) logs \(row.pod) -c \(row.name)"
            + (row.issue && row.restarts > 0 ? " --previous" : ""))
        {
          Text(command).font(.callout.monospaced()).textSelection(.enabled)
          Button("Copy Log Command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
          }
        }
      }
    }.padding(13).frame(maxWidth: .infinity, alignment: .leading).modifier(LibraryGlassSurface())
  }

  @ViewBuilder private func details(_ row: PodContainer) -> some View {
    if row.issue || row.reason != nil && !row.completed {
      VStack(alignment: .leading, spacing: 5) {
        if let reason = row.reason {
          Text("Last exit · \(reason) \(row.exitCode.map { "(\($0))" } ?? "")").bold()
        }
        if !row.explanation.isEmpty {
          Text(row.explanation).fixedSize(horizontal: false, vertical: true)
        }
        if row.restarts > 0 {
          Button("Previous Logs") {
            selected = row.id
            previous = true
            tab = "Logs"
          }.buttonStyle(.link)
        }
      }.foregroundStyle(.orange)
    }
    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
      field("Pod", row.pod)
      field("Namespace", row.namespace)
      field("Owner", row.owner)
      field("Image", row.image)
      field(
        "Role",
        row.role + " · " + (row.ready ? "Ready" : "Not ready") + " · \(row.restarts) restarts")
      field("CPU", row.dimensions(true) + (row.cpuLimit.map { " / \($0.formatted())m" } ?? ""))
      field(
        "Memory", row.dimensions(false) + (row.memoryLimit.map { " / \($0.formatted()) MiB" } ?? "")
      )
    }.font(.callout)
    let history = samples[row.id] ?? []
    if history.count > 1 {
      Text("Memory · MiB").font(.caption.bold())
      Chart {
        ForEach(history) { point in
          LineMark(
            x: .value("Time", point.date), y: .value("MiB", point.memory),
            series: .value("Restart", point.series)
          )
          .foregroundStyle(LibraryTheme.berry)
        }
        if let limit = row.memoryLimit {
          RuleMark(y: .value("Limit", limit)).foregroundStyle(.orange).lineStyle(
            StrokeStyle(dash: [4, 4]))
        }
      }.frame(height: 95)
    } else if row.memory == nil && row.state == "Running" {
      Text("No usage sample. Check whether the cluster provides the Metrics API.").font(.caption)
        .foregroundStyle(.secondary)
    }
    DisclosureGroup("Runtime details") {
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
        field("Node", row.node)
        if let date = ISO8601DateFormatter().date(from: row.created) {
          field("Pod age", date.formatted(.relative(presentation: .numeric)))
        }
        field("Created", row.created)
        if let started = row.started { field("Started", started) }
        if let finished = row.finished { field("Last exit", finished) }
        field("Ports", row.ports.joined(separator: ", "))
        field("Image ID", row.digest)
        if let stamp = row.sampled { field("Sample", stamp) }
      }.font(.callout).padding(.top, 6)
    }
  }

  private func field(_ key: String, _ value: String) -> some View {
    GridRow(alignment: .top) {
      Text(key).foregroundStyle(.secondary)
      Text(value.isEmpty ? "—" : value).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true).frame(
          maxWidth: .infinity, alignment: .leading)
    }
  }

  @State private var previous = false
  private func logView(_ row: PodContainer) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Toggle("Previous instance", isOn: $previous).disabled(row.restarts == 0)
        Spacer()
        Button("Refresh") { reloadLogs += 1 }
      }.disabled(!error.isEmpty || preview)
      ScrollView([.horizontal, .vertical]) {
        Text(logs).font(.caption.monospaced()).textSelection(.enabled)
      }.frame(height: 190)
    }
    .task(id: "\(row.id)-\(previous)-\(reloadLogs)-\(error.isEmpty)") {
      guard !preview && error.isEmpty else {
        logs = "Logs unavailable."
        return
      }
      logs = "Reading logs…"
      do {
        let args =
          row.args("logs", machine: machine) + (previous && row.restarts > 0 ? ["--previous"] : [])
        let result = try await CITool.invoke(args, cli: true)
        guard !Task.isCancelled else { return }
        let text = try JSONDecoder().decode(ContainerLogs.self, from: result).output
        logs = text.isEmpty ? "No log entries for this instance." : text
      } catch { if !Task.isCancelled { logs = error.localizedDescription } }
    }
  }
}
