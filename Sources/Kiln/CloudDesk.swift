import AppKit
import SwiftUI

struct InfraMachine: Decodable, Identifiable {
  var id: String { token ?? name }
  let name, state: String
  var token, driver, version, base, run: String?
  var trustedProjects: [String]?
  var memory, cpus, idle: Int?
  var bytes: Int64?
  var intel, checkpoint, running: Bool?
  enum CodingKeys: String, CodingKey {
    case token = "id"
    case name, state, driver, version, base, run, trustedProjects, memory, cpus, idle, bytes, intel, checkpoint, running
  }
  var ready: Bool { state == "ready" }
  var isCluster: Bool { token != nil && run == nil && (driver == "kind" || driver == "k3s") }
  var isLive: Bool { running == true || ready || state == "starting" }
  static func inventory() async throws -> [Self] {
    let data = try await CITool.invoke(["infra", "list"], cli: true)
    return try JSONDecoder().decode(InfraInventory.self, from: data).machines
  }
  var title: String { driver == "docker" ? "Docker Engine" : driver == "kind" ? "kind" : "K3s" }
  var icon: String { driver == "docker" ? "shippingbox.fill" : "helm" }
  var resources: String {
    "\(cpus ?? 0) CPU  ·  \((memory ?? 0)/1024) GiB RAM  ·  \(ByteCountFormatter.string(fromByteCount: bytes ?? 0, countStyle: .file)) disk"
  }
}
private struct InfraInventory: Decodable { let machines: [InfraMachine] }

extension ContainerImage {
  func canDeploy(to machine: InfraMachine) -> Bool {
    machine.isCluster && machine.ready && reference.hasPrefix("localhost/kiln-build/")
      && (architecture == .arm64 || (architecture == .amd64 && machine.intel == true))
  }
}

struct ClusterReport: Decodable {
  struct Object: Decodable, Identifiable {
    let id, name, kind, state, detail: String
    let parents: [String]
    var containers: [String]?
    var routes: [Route]?
    var ports: [ServicePort]?
    var members: [Member]?
    var endpoints: [String: Bool]?
    var podReady: Bool?
    var warning, podIP, clusterIP: String?
    var resource: String { kind == "Ingress" ? "ingresses" : kind.lowercased() + "s" }
    var healthy: Bool {
      if let podReady { return podReady }
      return ["Ready", "Running", "Normal", "Complete", "Bound", "ClusterIP"].contains(state)
    }
  }
  struct Node: Decodable { let name, arch, version: String }
  struct Release: Decodable { let name, chart, status: String }
  let nodes: [Node]
  let releases: [Release]
  let namespaces: [String]
  let objects: [Object]
  func resources(for route: String, matching search: String) -> [Object] {
    let kinds: Set<String>
    switch route {
    case "kubernetes": kinds = ["Pod", "Deployment", "StatefulSet", "DaemonSet", "Job"]
    case "k8s-network": kinds = ["Ingress", "Service"]
    case "k8s-volumes": kinds = ["PersistentVolumeClaim"]
    case "k8s-events": kinds = ["Event"]
    case "k8s-topology": kinds = ["Ingress", "Service", "Deployment", "ReplicaSet", "Pod"]
    default: return []
    }
    let matches = objects.filter {
      kinds.contains($0.kind) && "\($0.name) \($0.kind) \($0.detail) \($0.state)".containsSearchTerms(search)
    }
    guard route == "kubernetes" else { return matches }
    return matches.sorted { !$0.healthy && $1.healthy }
  }
  func related(_ item: Object) -> [Object] {
    objects.filter { $0.parents.contains(item.id) || item.parents.contains($0.id) }
  }
  func pods(_ item: Object) -> [Object] {
    if item.kind == "Pod" { return [item] }
    let owners = Set(objects.filter { $0.kind == "ReplicaSet" && $0.parents.contains(item.id) }.map(\.id) + [item.id])
    return objects.filter { $0.kind == "Pod" && !owners.isDisjoint(with: $0.parents) }
  }
}

@MainActor
struct CloudDesk: View {
  var manage: Bool
  var search: String
  let route: String
  let refreshRequest, createRequest: Int
  @Binding var pendingBuild: ContainerImage?
  @Binding var selected: String
  var preview = false
  var sample: (InfraMachine, ClusterReport)?
  var containerSample: PodInventory?
  var open: (String) -> Void
  @State private var machines = [InfraMachine]()
  @State private var namespace = "default"
  @State private var tracedLink = ""
  var createOnOpen = false
  @State private var appNamespace = "default"
  @State private var access: KubeAccess?
  @State private var focus: PodFocus?
  @State private var containerRefresh = 0
  @State private var expandedWorkloads = Set<String>()
  private var tab: String { StudioTool.find(route)?.title ?? "Workloads" }
  @State private var report: ClusterReport?
  @State private var error = ""
  @State private var busy = ""
  @State private var inspect = ""
  @State private var output = ""
  @State private var creating = false
  @State private var pending: Prompt?
  @State private var deploying = false
  @State private var release = ""
  @State private var chart = ""
  @State private var installing = false
  @State private var builds: [ContainerImage] = []
  private struct Prompt: Identifiable {
    let title, text: String
    let args: [String]
    var id: String { title }
  }
  private var clusters: [InfraMachine] { machines.filter(\.isCluster) }
  private var active: InfraMachine? { clusters.first { $0.name == selected } }
  private var visible: [ClusterReport.Object] {
    report?.resources(for: route, matching: search) ?? []
  }
  var body: some View {
    GeometryReader { geometry in
      content(compact: geometry.size.width < 1080)
    }
  }

  private func content(compact: Bool) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          if !manage { MapSymbol(asset:"kube", fallback:"helm", size:44).foregroundStyle(.blue) }
          VStack(alignment: .leading, spacing: 4) {
            Text(manage ? "Infrastructure" : "Kubernetes").font(
              .system(size: 27, weight: .bold, design: .rounded))
            Text(
              manage
                ? "Dedicated Linux machines · separate from Local VMs"
                : "Local clusters · K3s and kind"
            ).foregroundStyle(.secondary)
          }
          Spacer()
          if !busy.isEmpty { ProgressView().controlSize(.small) }
          Button(manage ? "New Machine…" : "New Cluster…") { creating = true }.buttonStyle(
            CIActionStyle())
        }
        if !busy.isEmpty { Text(busy).foregroundStyle(.secondary) }
        if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        if !manage, let image = pendingBuild {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Label("Selected build", systemImage: "hammer").font(.headline)
              Text(image.reference).lineLimit(1).truncationMode(.middle).help(image.reference)
              Text("\(image.architecture.title) · \(image.digest.prefix(19))").font(.caption.monospaced())
              Text(active.map { image.canDeploy(to: $0) } == true
                ? "Check the cluster and namespace, then choose Deploy Image."
                : "Start or create a compatible cluster to deploy this build.").foregroundStyle(.secondary)
            }
            Spacer()
            Button("Clear") { pendingBuild = nil }
          }.padding(12).modifier(LibraryGlassSurface())
        }
        if manage { infrastructure }
        else if clusters.isEmpty {
          if busy.isEmpty && error.isEmpty { introduction }
        } else { dashboard(compact: compact) }
      }.frame(maxWidth: manage ? .infinity : 1320, alignment: .leading)
        .padding(22).frame(maxWidth: .infinity).disabled(!busy.isEmpty)
    }
    .task {
      if createOnOpen { creating = true }
      if !preview { refresh() }
      else if let sample {
        machines = [sample.0]
        selected = sample.0.name
        report = sample.1
        namespace = sample.1.namespaces.first ?? "default"
        access = KubeAccess(path: "~/.kube/config",connected:true,context:"kiln-dev",current:"team-staging")
      }
    }
    .onChange(of: refreshRequest) { _ in refresh() }
    .onChange(of: namespace) { _ in tracedLink = "" }
    .onChange(of: selected) { _ in
      tracedLink = ""
      if !preview { access = nil }
      focus = nil
      appNamespace = "default"
      expandedWorkloads.removeAll()
    }
    .onChange(of: route) { page in
      if page != "k8s-containers" { focus = nil }
      if !preview && page != "k8s-containers" && report == nil { refresh() }
    }
    .onChange(of: createRequest) { _ in
      if busy.isEmpty && pending == nil && !deploying && !installing && inspect.isEmpty { creating = true }
    }
    .sheet(isPresented: $creating) {
      NewInfrastructure(manage: manage, openBuilds: {
        creating = false
        open("builds")
      }) { args in
        creating = false
        if !manage { selected = args[2] }
        namespace = "default"
        run(args)
      }
    }
    .sheet(isPresented: $deploying) {
      DeployLocalImage(builds: builds, machine: selected, namespace: namespace,
                       image: pendingBuild?.id ?? "") { args in
        deploying = false
        open("kubernetes")
        run(args)
      }
    }
    .sheet(isPresented: $installing) { helmSheet }
    .sheet(isPresented: Binding(get: { !inspect.isEmpty }, set: { if !$0 { inspect = "" } })) {
      VStack(alignment: .leading) {
        HStack {
          Text(inspect).font(.title2.bold())
          Spacer()
          Button("Done") { inspect = "" }.keyboardShortcut(.cancelAction)
        }
        ScrollView([.vertical, .horizontal]) {
          Text(output).textSelection(.enabled).font(.system(.body, design: .monospaced)).padding(10)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      }.padding(22).frame(width: 700, height: 490)
    }
    .alert(item: $pending) { item in
      Alert(
        title: Text(item.title), message: Text(item.text), primaryButton: .cancel(),
        secondaryButton: .destructive(Text("Continue")) { run(item.args) })
    }
  }

  private var introduction: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(manage ? "Set up a Linux machine" : "Your first local cluster",
            systemImage: manage ? "server.rack" : "helm").font(.title2.bold())
      Text(
        manage
          ? "Choose Docker Engine for Docker CLI and Testcontainers. Manage disk, memory and checkpoints here for both engines and clusters."
          : "Choose New Cluster to start K3s for development or kind for version testing. For a disposable cluster per check, add a Kubernetes Job in Local CI."
      )
      Text(
        "Kiln automatically selects a prepared Linux Golden Image and makes a private copy. Your Mac’s current context stays unchanged."
      ).foregroundStyle(.secondary)
      HStack {
        Button("Open Image Builder") { open("builds") }
        Button(manage ? "Kubernetes" : "Local CI") { open(manage ? "kubernetes" : "runs") }
      }
    }.padding(22).frame(maxWidth: .infinity, alignment: .leading).modifier(LibraryGlassSurface())
  }

  @ViewBuilder private var infrastructure: some View {
    let live = machines.filter(\.isLive)
    HStack {
      Label("\(live.count) active", systemImage: "power").foregroundStyle(LibraryTheme.mint)
      Spacer()
      Text("\(live.reduce(0){$0+($1.memory ?? 0)}/1024) GiB allocated").monospacedDigit()
    }.font(.headline)
    if machines.isEmpty && busy.isEmpty && error.isEmpty { introduction }
    ForEach(machines.filter { "\($0.title) \($0.name)".containsSearchTerms(search) }) { machine in
      machineCard(machine)
    }
    Button("Docker Desktop migration guide") { open("migration") }
  }
  private func machineCard(_ m: InfraMachine) -> some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack(spacing: 14) {
        Image(systemName: m.icon).font(.title).foregroundStyle(.white).frame(width: 50, height: 50)
          .background(
            LinearGradient(
              colors: [.blue, LibraryTheme.violet], startPoint: .topLeading,
              endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 15))
        VStack(alignment: .leading, spacing: 3) {
          Text(m.name).font(.title3.bold())
          Text(
            "\(m.title) \(m.driver == "docker" ? "" : m.version ?? "") · ARM64\(m.intel == true ? " + Intel apps" : "")"
          ).foregroundStyle(.secondary)
        }
        Spacer()
        Text(m.state.capitalized).font(.callout.bold()).foregroundColor(
          m.ready ? LibraryTheme.mint : .secondary)
        machineActions(m)
      }
      if m.token != nil {
        HStack {
          Text(m.resources)
          if let count = m.trustedProjects?.count, count > 0 {
            Label("CI projects · \(count)", systemImage: "checkmark.shield")
          }
          Spacer()
          Text((m.idle ?? 0) > 0 ? "Idle stop · \(m.idle ?? 0)m" : "Manual stop")
          if m.checkpoint == true {
            Image(systemName: "checkmark.seal.fill").help("Checkpoint available")
          }
        }.foregroundStyle(.secondary).font(.callout)
        if m.ready && m.driver == "docker" {
          Text("The socket grants full control of this guest. Close its terminal to disconnect.")
            .foregroundStyle(.secondary)
          HStack {
            Button("Open Docker socket…") { terminal(["infra", "socket", m.name, "--yes"]) }
            Button("Testcontainers…") {
              terminal(["infra", "socket", m.name, "--yes", "--testcontainers"])
            }
          }
        }
      }
    }.padding(16).modifier(LibraryGlassSurface())
  }

  @ViewBuilder private func machineActions(_ m: InfraMachine) -> some View {
    if m.run != nil {
      Label("Managed by CI", systemImage: "lock.fill").foregroundStyle(.secondary)
    } else if m.token != nil {
      Button(m.ready ? "Stop…" : "Start") {
        if m.ready {
          pending = Prompt(
            title: "Stop \(m.name)?",
            text: "Running workloads will be interrupted. The disk stays on this Mac.",
            args: ["infra", "stop", m.name])
        } else {
          run(["infra", "start", m.name])
        }
      }
      Menu {
        if manage && m.isCluster {
          Button("Open Kubernetes") { selected = m.name; open("kubernetes") }
          Divider()
        }
        if m.driver != "docker" {
          Button("Trust CI Project…") { authorize(m, revoke: false) }
          Button("Revoke CI Project…") { authorize(m, revoke: true) }
            .disabled(m.trustedProjects?.isEmpty != false)
          Divider()
        }
        ForEach(["checkpoint", "restore", "delete"], id: \.self) { action in
          Button(action == "checkpoint" ? "Save Checkpoint…" : action.capitalized + "…") {
            let text =
              action == "delete"
              ? "This removes its disk, checkpoint, local data and Kiln’s kubectl entries. If this is the current context, the selection will be cleared. Restore your previous context first to keep it active."
              : action == "checkpoint"
                ? "This replaces the previous checkpoint."
                : "This replaces the current disk with the saved checkpoint."
            pending = Prompt(
              title: "\(action.capitalized) \(m.name)?", text: text,
              args: ["infra", action, m.name, "--id", m.id, "--yes"])
          }.disabled(m.state != "stopped" || (action == "restore" && m.checkpoint != true))
        }
      } label: {
        Image(systemName: "ellipsis.circle")
      }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Actions for \(m.name)")
    }
  }

  private func clusterHeader(_ machine: InfraMachine) -> some View {
    HStack(spacing: 12) {
      Text("Cluster").foregroundStyle(.secondary)
      if clusters.count == 1 {
        Text(machine.name).font(.headline).lineLimit(1).truncationMode(.middle).help(machine.name)
      } else {
        Picker("Cluster", selection: Binding(
          get: { selected },
          set: {
            selected = $0
            namespace = "default"
            report = nil
            refresh()
          })
        ) {
          ForEach(clusters) { Text($0.name).tag($0.name) }
        }.labelsHidden().frame(maxWidth: 180, alignment: .leading).accessibilityLabel("Cluster")
      }
      Label {
        Text(machine.state.capitalized)
      } icon: {
        Circle().frame(width: 7, height: 7)
      }.font(.callout.bold()).foregroundStyle(machine.ready ? LibraryTheme.mint : .secondary)
        .fixedSize()
      Text("\(machine.title) \(machine.version ?? "") · ARM64\(machine.intel == true ? " + Intel apps" : "")")
        .font(.callout).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      machineActions(machine)
    }
  }

  private func namespaceControls(_ report: ClusterReport) -> some View {
    HStack(spacing: 12) {
      Picker("Namespace", selection: Binding(
        get: { namespace },
        set: {
          namespace = $0
          if $0 != "kube-system" { appNamespace = $0 }
          refreshNamespace()
        })
      ) {
        ForEach(report.namespaces, id: \.self) { Text($0).tag($0) }
      }.frame(maxWidth: 280, alignment: .leading)
      if report.namespaces.contains("kube-system") {
        Picker("Namespace group", selection: Binding(
          get: { namespace == "kube-system" },
          set: { system in
            namespace = system ? "kube-system" : (report.namespaces.contains(appNamespace) ? appNamespace : "default")
            refreshNamespace()
          })
        ) {
          Text(report.namespaces.contains(appNamespace) ? appNamespace : "default").tag(false)
          Text("kube-system").tag(true)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
          .help("Switch between the application namespace and kube-system")
      }
    }
  }

  @ViewBuilder private func dashboard(compact: Bool) -> some View {
    if let active {
      VStack(alignment: .leading, spacing: 12) {
        clusterHeader(active)
        Divider()
        // Preserve the access bar and its polling task as the pane resizes.
        let controls = compact
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
          : AnyLayout(HStackLayout(alignment: .top, spacing: 28))
        controls {
          if let report, route != "k8s-containers" {
            namespaceControls(report)
          }
          KubeAccessBar(
            machine: active, refresh: containerRefresh, preview: preview,
            access: Binding(
              get: { access },
              set: { if self.active?.id == active.id { access = $0 } }
            )
          ).id(active.id)
        }
      }.padding(14).modifier(LibraryGlassSurface())
    }
    if let active, active.ready {
      if let report, route == "k8s-topology" {
        KubeServiceMap(report: report, namespace: namespace, compact: compact, initialLink: tracedLink, inspect: { object,container in
          if let container {
            run(["k8s","logs","--id",active.id,"--pod-uid",object.id,"-c",container,"-n",namespace,selected,object.name],
                title:"Logs · "+object.name+" / "+container)
          } else {
            run(["k8s","yaml",selected,object.resource,object.name,"-n",namespace],title:object.name)
          }
        }, focus:{ pod,container in
          focus = PodFocus(cluster:active.id,namespace:namespace,podUID:pod.id,name:container)
          open("k8s-containers")
        }).id(active.id+"/"+namespace)
      }
      HStack {
        // The menu remains available when the sidebar is hidden.
        Menu {
          ForEach(StudioArea.kubernetes.tools) { tool in
            Button { open(tool.id) } label: { Label(tool.title, systemImage: tool.icon) }
          }
        } label: {
          Text(tab).font(.title2.bold()).foregroundStyle(.primary)
        }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Kubernetes view, \(tab)")
        Spacer()
        if route == "k8s-helm" {
          Button("Install Chart…") { installing = true }
        } else if route == "kubernetes" {
          if let report {
            let issues = report.resources(for: route, matching: "").filter { !$0.healthy }.count
            Text(issues == 0 ? "No issues" : issues == 1 ? "1 needs attention" : "\(issues) need attention")
              .foregroundStyle(issues == 0 ? Color.secondary : Color.orange)
          }
        }
        if route != "k8s-containers" {
          Button("Deploy Image…") { loadBuilds() }.buttonStyle(CIActionStyle())
            .disabled(pendingBuild.map { !$0.canDeploy(to: active) } ?? false)
        }
      }
      if route == "k8s-containers" {
        KubeContainers(machine:active,access:access,search:search,refresh:containerRefresh,
                       focus:$focus,preview:preview,terminal:terminal,sample:containerSample).id(active.id)
      } else if let report {
        if route == "k8s-helm" {
          let releases = report.releases.filter { "\($0.name) \($0.chart) \($0.status)".containsSearchTerms(search) }
          if releases.isEmpty { Text(search.isEmpty ? "No Helm releases in \(namespace)." : "No matching releases.").foregroundStyle(.secondary) }
          ForEach(releases, id: \.name) { row in
            HStack {
              Text(row.name).bold()
              Text(row.chart)
              Spacer()
              Text(row.status)
            }.padding().modifier(LibraryGlassSurface())
          }
        } else {
          let visible = self.visible
          if visible.isEmpty {
            Text(search.isEmpty ? "No resources in \(namespace) for this view." : "No matching resources in \(namespace).").foregroundStyle(.secondary)
            if route == "kubernetes" && search.isEmpty {
              Button("Build an Image…") { open("builds") }
            }
          }
          let traces = route == "kubernetes" || route == "k8s-network" ? report.traces : [:]
          LazyVStack(spacing: 9) {
            ForEach(visible) { item in objectRow(item, report, trace: traces[item.id]) }
          }
        }
      }
    }
  }

  private func podLogs(_ pod: ClusterReport.Object, _ machine: InfraMachine, container: String?) {
    var args = ["k8s", "logs", "--id", machine.id, "--pod-uid", pod.id]
    if let container { args += ["-c", container] }
    run(args + [selected, pod.name, "-n", namespace], title: "Logs · " + pod.name)
  }

  private func objectRow(_ item: ClusterReport.Object, _ report: ClusterReport, trace: ClusterReport.Link?) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Circle().fill(item.healthy ? LibraryTheme.mint : Color.orange).frame(width: 8, height: 8)
        Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle).help(item.name)
        Spacer()
        Text(item.healthy || item.podReady != false ? item.state : "Not ready").foregroundStyle(.secondary)
        if route == "kubernetes", item.kind == "Pod", let active {
          if let names = item.containers, names.count > 1 {
            Menu("Logs") {
              ForEach(names, id: \.self) { name in
                Button(name) { podLogs(item, active, container: name) }
              }
            }.fixedSize()
          } else {
            Button("Logs") { podLogs(item, active, container: item.containers?.first) }.fixedSize()
          }
        }
        if item.kind != "Event" {
          Menu {
            Button("View YAML") {
              run(
                ["k8s", "yaml", selected, item.resource, item.name, "-n", namespace],
                title: item.name)
            }
            if item.kind == "Pod" {
              if route != "kubernetes", let active {
                Button("Logs") { podLogs(item, active, container: item.containers?.first) }
              }
              Button("Shell…") { terminal(["k8s", "shell", "-n", namespace, selected, item.name]) }
            }
            if item.kind == "Service" {
              ForEach(
                item.detail.components(separatedBy: ", ").filter { $0.hasSuffix("/TCP") },
                id: \.self
              ) { binding in
                let args = [
                  "k8s", "forward", selected, item.name, "-n", namespace, "--port",
                  String(binding.dropLast(4)),
                ]
                Button("Forward \(binding)…") { terminal(args) }
                Button("Open \(binding) in Browser…") { terminal(args + ["--open"]) }
              }
            }
            if item.kind == "Deployment" {
              Menu("Scale") {
                ForEach(0...8, id: \.self) { count in
                  Button("\(count) replicas") {
                    change("scale", item.name, ["--replicas", String(count)])
                  }
                }
              }
              Button("Restart…") { change("restart", item.name) }
              Button("Roll Back…") { change("rollback", item.name) }
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Actions for \(item.kind) \(item.name)")
        }
      }
      Text(item.kind + "  ·  " + item.detail).font(.callout).foregroundStyle(.secondary)
        .textSelection(.enabled)
      if let link = trace {
        let targets = report.pods(link.service)
        HStack {
          Text("\(link.service.name) · \(targets.filter(\.healthy).count) of \(targets.count) pods ready")
            .foregroundStyle(.secondary).lineLimit(1)
          Button("Trace route") { tracedLink = link.id; open("k8s-topology") }.buttonStyle(.link)
        }.font(.callout)
      }
      if route == "kubernetes", let active {
        let pods = report.pods(item)
        if !pods.isEmpty {
          DisclosureGroup("Containers", isExpanded: Binding(
            get: { expandedWorkloads.contains(item.id) },
            set: { if $0 { expandedWorkloads.insert(item.id) } else { expandedWorkloads.remove(item.id) } }
          )) {
            ForEach(pods) { pod in
              if item.kind != "Pod" { Text(pod.name).font(.callout).textSelection(.enabled) }
              ForEach(pod.containers ?? [], id: \.self) { name in
                Button {
                  focus = PodFocus(cluster: active.id, namespace: namespace, podUID: pod.id, name: name)
                  open("k8s-containers")
                } label: {
                  Label(name, systemImage: "cube")
                  Spacer()
                  Image(systemName: "chevron.right")
                }.buttonStyle(.plain).padding(.vertical,4)
              }
            }
          }
        }
      }
      if route == "k8s-topology" {
        ForEach(report.related(item)) { link in
          Label(
            link.kind + "   " + link.name,
            systemImage: link.parents.contains(item.id)
              ? "arrow.turn.down.right" : "arrow.turn.up.left"
          ).font(.caption).foregroundStyle(.blue)
        }
      }
    }.padding(14).modifier(LibraryGlassSurface())
  }
  private func change(_ action: String, _ target: String, _ args: [String] = []) {
    pending = Prompt(
      title: "\(action.capitalized) \(target)?",
      text: "Cluster \(selected) · \(namespace)  \(args.joined(separator:" "))",
      args: ["k8s", action, selected, "--workload", target, "-n", namespace, "--yes"] + args)
  }
  private var helmSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Install Helm Chart").font(.title2.bold())
      Text(
        "Only install trusted charts. A chart can change cluster resources outside \(namespace).")
      TextField("Release", text: $release)
      TextField("oci://registry/owner/chart", text: $chart)
      HStack {
        Spacer()
        Button("Cancel") { installing = false }.keyboardShortcut(.cancelAction)
        Button("Install") {
          installing = false
          run([
            "k8s", "helm", "-n", namespace, selected, "--", "install", release, chart, "--wait",
            "--timeout", "4m",
          ])
        }.disabled(!chart.hasPrefix("oci://") || release.isEmpty || release.hasPrefix("-"))
      }
    }.padding(22).frame(width: 450)
  }

  private func authorize(_ m: InfraMachine, revoke: Bool) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.message = "Select the Git root for this project."
    guard panel.runModal() == .OK, let root = panel.url else { return }
    let warning = revoke
      ? "Future checks from this checkout will lose access."
      : "Code from this checkout can run in a temporary namespace and reach services in this cluster. Use a disposable cluster for untrusted code."
    pending = Prompt(
      title: revoke ? "Revoke access to \(m.name)?" : "Trust this project on \(m.name)?",
      text: "\(root.path)\n\n\(warning)",
      args: ["infra", "trust", m.name, "--id", m.id, "--path", root.path, "--yes"]
        + (revoke ? ["--revoke"] : []))
  }

  private func refreshNamespace() {
    report = nil
    refresh()
  }
  private func refresh() { run([]) }
  private func run(_ args: [String], title: String? = nil) {
    guard busy.isEmpty else { return }
    busy = args.isEmpty ? "Refreshing…" : "Working on \(args.dropFirst(2).first ?? selected)…"
    error = ""
    Task {
      defer { busy = "" }
      if !args.isEmpty {
        do {
          let data = try await CITool.invoke(args, cli: true)
          if args.starts(with: ["k8s", "deploy"]) {
            pendingBuild = nil
          }
          if let title, let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            output = value["output"] as? String ?? ""
            inspect = title
            return
          }
        } catch { self.error = error.localizedDescription }
      }
      do {
        machines = try await InfraMachine.inventory()
        containerRefresh += 1
        if !manage && active == nil {
          report = nil
          selected = (clusters.first(where: \.ready) ?? clusters.first)?.name ?? ""
          namespace = "default"
        }
        if !manage, route != "k8s-containers", active?.ready == true {
          let data = try await CITool.invoke(
            ["k8s", "overview", selected, "-n", namespace], cli: true)
          report = try JSONDecoder().decode(ClusterReport.self, from: data)
        } else { report = nil }
      } catch {
        report = nil
        self.error = error.localizedDescription
      }
    }
  }
  private func loadBuilds() {
    guard let active, busy.isEmpty else { return }
    busy = "Checking local images…"
    error = ""
    Task {
      defer { busy = "" }
      do {
        let data = try await CITool.invoke(["image", "list"], cli: true)
        let choices = try JSONDecoder().decode([ContainerImage].self, from: data).filter { $0.canDeploy(to: active) }
        if let pendingBuild {
          guard let exact = choices.first(where: { $0.id == pendingBuild.id && $0.digest == pendingBuild.digest }) else {
            error = "This build changed or is missing. Clear the selection and choose another local image."
            return
          }
          builds = [exact]
        } else { builds = choices }
        deploying = true
      } catch { self.error = error.localizedDescription }
    }
  }
  private func terminal(_ args: [String]) {
    do {
      guard let tool = Bundle.main.url(forResource: "kiln", withExtension: nil, subdirectory: "CI"),
        let terminal = NSWorkspace.shared.urlForApplication(
          withBundleIdentifier: "com.apple.Terminal")
      else { throw ContainerIssue("Terminal or Kiln CLI unavailable.") }
      let line = ([tool.path] + args).map {
        "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'"
      }.joined(separator: " ")
      let script = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString + ".command")
      try Data(("#!/bin/sh\nrm -f -- \"$0\"\nexec " + line + "\n").utf8).write(
        to: script, options: .withoutOverwriting)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
      NSWorkspace.shared.open(
        [script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration(),
        completionHandler: nil)
    } catch { self.error = error.localizedDescription }
  }
}

struct InfrastructureBases {
  let prepared: [String]
  let other: [String]
  var suggested: String? {
    prepared.contains("Docker Buildx") ? "Docker Buildx" : prepared.first
  }

  init(vault: GoldenVault = GoldenVault(root: CloneInference.vmRoot, pcStorage: .standard)) throws {
    let candidates = try vault.load().images.filter {
      $0.pcID == nil && $0.os == "linux"
        && $0.name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9 ._-]{0,95}\z"#, options: .regularExpression) != nil
        && vault.isIntact($0) && (try? VMInventory.state(at: vault.folder($0))) == "stopped"
    }
    prepared = candidates.filter { $0.note == GoldenImage.builderNote }.map(\.name).sorted()
    other = candidates.filter { $0.note != GoldenImage.builderNote }.map(\.name).sorted()
  }
}

private struct NewInfrastructure: View {
  var manage: Bool
  var openBuilds: () -> Void
  var submit: ([String]) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var name = "dev"
  @State private var driver = "k3s"
  @State private var version = "1.37"
  @State private var memory = 6
  @State private var cpus = 4
  @State private var idle = 30
  @State private var bases: InfrastructureBases?
  @State private var base = ""
  @State private var baseError: String?
  @State private var advanced = false
  @State private var intel = false
  @State private var registerContext = true
  @State private var configPath = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(manage ? "New Infrastructure" : "New Cluster", systemImage: "cpu").font(.title.bold())
      Picker("Engine", selection: $driver) {
        Text("K3s · Development").tag("k3s")
        Text("kind · Testing").tag("kind")
        if manage { Text("Docker Engine").tag("docker") }
      }.labelsHidden().pickerStyle(.segmented)
      Text(
        driver == "docker"
          ? "Compatibility VM for the Docker CLI and Testcontainers. Start the socket separately."
          : "Keeps the disk between starts. Use a Kubernetes CI step to remove a cluster automatically after testing."
      ).foregroundStyle(.secondary)
      Form {
        TextField("Name", text: $name)
        if driver != "docker" {
          Picker("Kubernetes", selection: $version) {
            Text("1.37").tag("1.37")
            Text("1.36").tag("1.36")
          }
        }
        Stepper("\(cpus) vCPU", value: $cpus, in: 4...16)
        Stepper("\(memory) GiB RAM", value: $memory, in: 4...32)
        Stepper(
          idle == 0 ? "Stop manually" : "Stop after \(idle) minutes", value: $idle, in: 0...240,
          step: 15)
        Toggle("Enable Intel apps with Rosetta", isOn: $intel)
      }
      Text(
        "Idle time counts from your last Kiln command. Background services can be interrupted. Choose 0 to stop manually."
      ).font(.callout).foregroundStyle(.secondary)
      baseSettings
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Create & Start") {
          submit(
            [
              "infra", "create", name, "--base", base, "--driver", driver, "--version", version,
              "--cpus", String(cpus), "--memory", String(memory * 1024), "--idle", String(idle),
            ] + (intel ? ["--intel"] : []) + accessOptions)
        }.buttonStyle(CIActionStyle()).disabled(name.isEmpty || base.isEmpty)
      }
    }.padding(24).frame(width: 500)
      .task {
        do {
          let choices = try await Task.detached(priority: .userInitiated) {
            try InfrastructureBases()
          }.value
          bases = choices
          base = choices.suggested ?? ""
          advanced = base.isEmpty
        } catch { baseError = error.localizedDescription }
      }
  }

  private var accessOptions: [String] {
    if driver == "docker" { return [] }
    if !registerContext { return ["--no-kubectl"] }
    return configPath.isEmpty ? [] : ["--kubeconfig",configPath]
  }
  @ViewBuilder private var baseSettings: some View {
    if let baseError {
      Text(baseError).foregroundStyle(.red).textSelection(.enabled)
    } else if let bases {
      if base.isEmpty {
        HStack {
          Text("No prepared base image is available. Set up Docker Buildx in Build Image → Builder.")
            .fixedSize(horizontal: false, vertical: true)
          Button("Open Builds") { openBuilds() }
        }
      }
      if !bases.prepared.isEmpty || !bases.other.isEmpty {
        DisclosureGroup("Advanced", isExpanded: $advanced) {
          VStack(alignment: .leading, spacing: 6) {
            if bases.prepared.count == 1 && bases.other.isEmpty {
              LabeledContent("Base image", value: base)
            } else {
              Picker("Base image", selection: $base) {
                if base.isEmpty { Text("Choose an image").tag("") }
                ForEach(bases.prepared, id: \.self) { Text($0).tag($0) }
                if !bases.other.isEmpty {
                  Section("Other Linux Golden Images") {
                    ForEach(bases.other, id: \.self) { Text($0).tag($0) }
                  }
                }
              }
            }
            Text(bases.prepared.contains(base)
              ? "Kiln copies this Linux VM and leaves the original unchanged."
              : "Use a dedicated Linux VM with Docker and the Tart guest agent installed.")
              .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if driver != "docker" {
              Toggle("Add a read-only kubectl context on this Mac",isOn:$registerContext)
              if registerContext {
                TextField("Kubeconfig",text:$configPath,prompt:Text("~/.kube/config"))
                Text("Your current context stays selected until you choose Make Current.").font(.caption).foregroundStyle(.secondary)
              }
            }
          }.padding(.top, 6)
        }
      }
    } else {
      ProgressView("Checking base images…").controlSize(.small)
    }
  }
}

private struct DeployLocalImage: View {
  let builds: [ContainerImage]
  let machine, namespace: String
  @State var image: String
  let submit: ([String]) -> Void
  @State private var workload = "app"
  @State private var port = "8080"
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text("Deploy to \(machine) · \(namespace)").font(.title2.bold())
      Text(
        "Load a local build without publishing. Kiln waits for the application port before reporting success."
      )
      if builds.isEmpty {
        Text("Build a compatible image in Containers → Builds first.").foregroundStyle(.secondary)
      } else {
        Picker("Image", selection: $image) {
          Text("Choose a build").tag("")
          ForEach(builds) { row in
            Text("\(row.architecture.title) · \(row.reference.suffix(46))").tag(row.id)
          }
        }
        if let row = builds.first(where: { $0.id == image }) {
          Text(row.digest).font(.caption.monospaced()).textSelection(.enabled)
        }
        TextField("Deployment", text: $workload)
        TextField("Container port", text: $port)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Deploy") {
          if let row = builds.first(where: { $0.id == image }) {
            submit([
              "k8s", "deploy", machine, "--image", row.reference, "--arch",
              row.architecture.rawValue, "-n", namespace, "--workload", workload, "--port", port,
              "--yes",
            ])
          }
        }.disabled(image.isEmpty || workload.isEmpty || !(1...65535).contains(Int(port) ?? 0))
      }
    }.padding(22).frame(width: 500)
  }
}
struct MigrationDesk: View {
  var open: (String) -> Void
  @State private var rows = [String]()
  @State private var folder = ""
  @State private var issue = ""
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("Move from Docker Desktop").font(.largeTitle.bold())
        Text(
          "Review one Compose project at a time. Kiln leaves your original files, contexts, images and volumes untouched."
        ).foregroundStyle(.secondary)
        HStack {
          Button("Review Compose Project…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let url = panel.url else { return }
            folder = url.path
            rows = []
            issue = "Reading Compose settings…"
            Task {
              do {
                let data = try await CITool.invoke(["stack", "plan", "--path", folder], cli: true)
                let plan = try JSONDecoder().decode(StackPlan.self, from: data)
                rows = plan.nodes.map { n in
                  let image = n.buildRequired ? "Local build required" : n.image
                  return
                    "\(n.name) · \(image) · \(n.platform ?? "guest") · \(n.mounts.count) mounts · \(n.ports.count) ports"
                }
                issue = "Review named volumes and external secrets before testing."
              } catch { issue = error.localizedDescription }
            }
          }.buttonStyle(CIActionStyle())
          Text(folder).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
        }
        if !issue.isEmpty { Text(issue).textSelection(.enabled) }
        ForEach(rows, id: \.self) { Text($0).font(.body.monospaced()).textSelection(.enabled) }
        step(
          "1", "Rebuild or pull images",
          "Use a Dockerfile, a Compose service or Buildpacks. Prefer native ARM64 and check the platform for Intel-only dependencies.",
          "builds")
        step(
          "2", "Move data deliberately",
          "Kiln creates separate volumes. Export a database dump from your current engine and restore into a new volume. Keep the original until you have verified the data.",
          "stacks")
        step(
          "3", "Connect Docker clients",
          "Create a Docker Engine machine for clients that need the Docker API. Open a private socket and use its DOCKER_HOST in one terminal. Bind mounts refer to paths inside that machine.",
          "infrastructure")
        step(
          "4", "Try the cluster",
          "Use a local image in a fresh namespace. Check readiness, logs and service ports before switching development traffic.",
          "kubernetes")
      }.padding(24)
    }
  }
  private func step(_ index: String, _ name: String, _ message: String, _ page: String) -> some View
  {
    HStack(alignment: .top, spacing: 15) {
      Text(index).font(.headline).foregroundStyle(.white).frame(width: 30, height: 30).background(
        LibraryTheme.violet.gradient, in: Circle())
      VStack(alignment: .leading, spacing: 6) {
        Text(name).font(.headline)
        Text(message).foregroundStyle(.secondary)
      }
      Spacer()
      Button("Open") { open(page) }
    }.padding(18).modifier(LibraryGlassSurface())
  }
}
