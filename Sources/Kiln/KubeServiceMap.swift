import SwiftUI

extension ClusterReport {
  struct ServicePort: Decodable {
    let name, target, transport: String
    enum CodingKeys: String, CodingKey {
      case name, target, port
      case transport = "protocol"
    }
    let port: Int
    var label: String { "\(transport) \(port) → \(target)" }
  }
  struct Route: Decodable {
    let host, path, service, port: String
  }
  struct Member: Decodable, Identifiable {
    let name, image, state: String
    let ready: Bool
    let restarts: Int
    var id: String { name }
    var status: String {
      ready ? "Ready" : state == "Running" ? "Not ready" : state
    }
  }
  struct Link: Identifiable {
    let service: Object
    let port: ServicePort?
    let ingress: Object?
    let route: Route?
    var id: String {
      [service.id, port?.label, ingress?.id, route?.host, route?.path].compactMap { $0 }.joined(
        separator: "|")
    }
    var title: String {
      [service.name, port?.label, route.map { $0.host + $0.path }].compactMap { $0 }.joined(
        separator: " · ")
    }
    func endpoint(_ pod: Object) -> Bool? {
      service.endpoints.map { $0[pod.id] ?? false }
    }
    func state(_ pod: Object) -> String {
      if let available = service.endpoints?[pod.id] { return available ? "In service" : "Excluded" }
      return service.endpoints == nil ? "Matched" : "No endpoint"
    }
  }
  // Resolve once per snapshot. Preserve the preferred port/ingress order of serviceLinks.
  var traces: [String: Link] {
    var result = [String: Link]()
    let links = serviceLinks
    let replicas = Dictionary(grouping: objects.filter { $0.kind == "ReplicaSet" }, by: \.id)
    let byParent = Dictionary(grouping: objects.filter { $0.kind == "Pod" }.flatMap { pod in
      pod.parents.map { ($0, pod) }
    }, by: { $0.0 })
    for link in links.reversed() {
      result[link.service.id] = link
      if let ingress = link.ingress { result[ingress.id] = link }
      for (_, pod) in byParent[link.service.id] ?? [] {
        result[pod.id] = link
        for owner in pod.parents where owner != link.service.id {
          if let replica = replicas[owner]?.first {
            for parent in replica.parents { result[parent] = link }
          }
        }
      }
    }
    for object in objects where ["Deployment", "StatefulSet", "DaemonSet", "Job"].contains(object.kind) {
      if let link = byParent[object.id]?.compactMap({ result[$0.1.id] }).first {
        result[object.id] = link
      }
    }
    return result
  }

  var serviceLinks: [Link] {
    let ingresses = objects.filter { $0.kind == "Ingress" }
    var links = [Link]()
    var seen = Set<String>()
    for service in objects.filter({ $0.kind == "Service" }) {
      var ports: [ServicePort?] = service.ports ?? []
      if ports.isEmpty { ports.append(nil) }
      for port in ports {
        var matched = false
        for ingress in ingresses {
          for route in ingress.routes ?? [] where route.service == service.name {
            guard let port, route.port == String(port.port) || route.port == port.name else {
              continue
            }
            let link = Link(service: service, port: port, ingress: ingress, route: route)
            if seen.insert(link.id).inserted { links.append(link) }
            matched = true
          }
        }
        if !matched { links.append(Link(service: service, port: port, ingress: nil, route: nil)) }
      }
    }
    return links.sorted { a, b in
      if (a.ingress != nil) != (b.ingress != nil) { return a.ingress != nil }
      if (a.service.name == "kubernetes") != (b.service.name == "kubernetes") {
        return b.service.name == "kubernetes"
      }
      return a.title < b.title
    }
  }
}

struct KubeServiceMap: View {
  typealias Object = ClusterReport.Object
  typealias Link = ClusterReport.Link
  let report: ClusterReport
  let namespace: String
  let compact: Bool
  var initialLink = ""
  let inspect: (Object, String?) -> Void
  let focus: (Object, String) -> Void
  @State private var selectedLink = ""
  @State private var selectedObject = ""
  @State private var page = 0
  private let pageSize = 3

  var body: some View {
    let links = report.serviceLinks
    if let link = links.first(where: { $0.id == (selectedLink.isEmpty ? initialLink : selectedLink) }) ?? links.first {
      let pods = report.pods(link.service).sorted { a, b in
        let aIssue = a.podReady == false || link.endpoint(a) == false
        let bIssue = b.podReady == false || link.endpoint(b) == false
        if aIssue != bIssue { return aIssue }
        return a.name < b.name
      }
      let currentPage = min(page, max(0, (pods.count - 1) / pageSize))
      let slice = Array(pods.dropFirst(currentPage * pageSize).prefix(pageSize))
      let options = [link.ingress, link.service].compactMap { $0 } + slice
      let selected =
        options.first(where: { $0.id == selectedObject }) ?? slice.first(where: {
          $0.podReady == false || link.endpoint($0) == false
        }) ?? link.service
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
          Text("Service map").font(.title2.bold()).fixedSize()
          if links.count > 1 {
            Picker(
              "Connection",
              selection: Binding(
                get: { link.id },
                set: {
                  selectedLink = $0
                  selectedObject = ""
                  page = 0
                })
            ) {
              ForEach(links) { item in Text(item.title).tag(item.id) }
            }.labelsHidden().frame(maxWidth: 340, alignment: .leading).accessibilityLabel("Connection")
              .help(link.title)
          }
          Spacer(minLength: 0)
          if !pods.isEmpty {
            readiness(pods)
          }
        }
        let layout = compact
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
          : AnyLayout(HStackLayout(spacing: 16))
        layout {
          map(link, pods: pods, slice: slice, selected: selected, currentPage: currentPage)
          details(link, selected)
            .frame(width: compact ? nil : 316, alignment: .leading)
        }
        if slice.contains(where: { $0.members?.isEmpty == false }) {
          members(slice)
        }
      }.padding(16).modifier(LibraryGlassSurface())
    } else {
      Label(
        "No Services in \(namespace). The map appears when a Service is created.",
        systemImage: "network"
      )
      .font(.callout).foregroundStyle(.secondary)
    }
  }

  private func readiness(_ pods: [Object]) -> some View {
    let ready = pods.filter { $0.podReady == true }.count
    let known = pods.allSatisfy { $0.podReady != nil }
    let noun = pods.count == 1 ? "pod" : "pods"
    return Text(known ? "\(ready) of \(pods.count) \(noun) ready" : "\(pods.count) matching \(noun)")
      .foregroundStyle(known ? (ready < pods.count ? Color.orange : LibraryTheme.mint) : .secondary)
      .font(.callout.bold()).fixedSize()
  }

  private func map(
    _ link: Link, pods: [Object], slice: [Object], selected: Object, currentPage: Int
  ) -> some View {
    let endpoints = slice.map(link.endpoint)
    return VStack(spacing: 8) {
      HStack(spacing: 0) {
        if let ingress = link.ingress, let route = link.route {
          node(ingress, icon: "ing", detail: route.host + route.path, selected: selected)
          MapWires(available: [nil]).frame(width: compact ? 32 : 54, height: 24)
        }
        node(link.service, icon: "svc", detail: link.port?.label ?? link.service.detail,
             selected: selected)
        if slice.isEmpty {
          Text("No matching pods in this namespace").font(.callout).foregroundStyle(.secondary)
            .multilineTextAlignment(.center).padding(.leading, 16).frame(maxWidth: 260)
        } else {
          // The wire canvas and pod column share a centerline and identical row heights.
          MapWires(available: endpoints)
            .frame(width: compact && link.ingress != nil ? 36 : 76,
                   height: CGFloat(slice.count) * 84)
          VStack(spacing: 0) {
            ForEach(slice) { pod in
              node(pod, icon: "pod", detail: link.state(pod), selected: selected,
                   excluded: link.endpoint(pod) == false)
                .frame(height: 84)
            }
          }
        }
      }.frame(maxWidth: .infinity)
      if endpoints.contains(false) || pods.count > pageSize {
        HStack {
          if endpoints.contains(false) {
            Label("Excluded or missing endpoint", systemImage: "minus").foregroundStyle(.orange)
          }
          Spacer()
          if pods.count > pageSize {
            Button {
              page = currentPage - 1
              selectedObject = ""
            } label: {
              Image(systemName: "chevron.left")
            }
            .disabled(currentPage == 0).accessibilityLabel("Previous pods")
            Text("\(currentPage + 1) / \((pods.count + pageSize - 1) / pageSize)")
            Button {
              page = currentPage + 1
              selectedObject = ""
            } label: {
              Image(systemName: "chevron.right")
            }
            .disabled((currentPage + 1) * pageSize >= pods.count).accessibilityLabel("Next pods")
          }
        }.font(.callout)
      }
    }.padding(14).background(MapBackdrop())
  }

  private func node(
    _ item: Object, icon: String, detail: String, selected: Object, excluded: Bool = false
  ) -> some View {
    let isPod = item.kind == "Pod"
    let warning = item.podReady == false || excluded
    let color = warning ? Color.orange : .blue
    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
    return Button {
      selectedObject = item.id
    } label: {
      let fallback = isPod ? "cube" : icon == "ing" ? "arrow.turn.down.right" : "network"
      let kind = Text(item.kind).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      let name = Text(item.name).font(.headline)
      let description = nodeDetail(item, detail, warning: warning)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 9) {
          MapSymbol(asset: icon, fallback: fallback, size: compact ? 28 : 34)
            .foregroundStyle(.blue)
          VStack(alignment: .leading, spacing: 2) {
            kind
            name
            description
          }
        }
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 5) {
            MapSymbol(asset: icon, fallback: fallback, size: 18).foregroundStyle(.blue)
            kind
          }
          name
          description.minimumScaleFactor(0.88)
        }
      }
      .font(.callout).lineLimit(1).truncationMode(.middle)
      .padding(.horizontal, 10)
      .frame(maxWidth: 260, minHeight: 72, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor), in: shape)
      .overlay(shape.strokeBorder(selected.id == item.id ? color : Color.primary.opacity(0.15),
                                  lineWidth: selected.id == item.id ? 2 : 1))
      .contentShape(shape)
    }.buttonStyle(.plain).help(item.name + " · " + detail)
      .accessibilityAddTraits(selected.id == item.id ? .isSelected : [])
  }

  @ViewBuilder private func nodeDetail(_ item: Object, _ detail: String, warning: Bool) -> some View {
    if item.kind == "Pod" {
      let status = item.podReady.map { $0 ? "Ready" : "Not ready" } ?? item.state
      Text(status + " · " + detail)
        .foregroundStyle(warning ? Color.orange : item.podReady == true ? LibraryTheme.mint : .secondary)
    } else {
      Text(detail).foregroundStyle(.secondary)
    }
  }

  private func details(_ link: Link, _ item: Object) -> some View {
    let layout = compact
      ? AnyLayout(HStackLayout(spacing: 12))
      : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
    return layout {
      VStack(alignment: .leading, spacing: 4) {
        Text(item.kind + " · " + item.name).font(.headline).lineLimit(1).truncationMode(.middle)
          .help(item.name)
        Text(
          [item.state, item.clusterIP, item.podIP, item.detail].compactMap { $0 }.filter {
            !$0.isEmpty
          }.joined(separator: " · ")
        )
        .foregroundStyle(.secondary).textSelection(.enabled)
        if let warning = item.warning, !warning.isEmpty {
          Text("Last warning · " + warning).font(.callout).lineLimit(3).help(warning)
        }
        if item.kind == "Service" {
          Text(link.route.map { "Ingress · " + $0.host + $0.path } ?? "No matching ingress")
            .font(.callout).foregroundStyle(.secondary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      HStack {
        Button("View YAML") { inspect(item, nil) }
        if item.kind == "Pod", let first = item.members?.first {
          Button("View logs") { inspect(item, first.name) }
        }
      }.fixedSize()
    }
  }

  private func members(_ pods: [Object]) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("Containers").font(.headline)
      ForEach(pods) { pod in
        ForEach(pod.members ?? []) { member in
          Divider()
          HStack(spacing: 12) {
            Button {
              focus(pod, member.name)
            } label: {
              VStack(alignment: .leading) {
                Label(member.name, systemImage: "cube").fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(pod.name).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                  .truncationMode(.middle)
              }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Inspect " + pod.name + " / " + member.name)
            Text(member.image).lineLimit(1).truncationMode(.middle).help(member.image)
              .frame(maxWidth: .infinity, alignment: .leading)
            Text(member.status).foregroundStyle(member.ready ? LibraryTheme.mint : .secondary)
            Text(member.restarts == 1 ? "1 restart" : "\(member.restarts) restarts").foregroundStyle(.secondary)
            Button("Logs") { inspect(pod, member.name) }
          }.font(.callout)
        }
      }
    }
  }
}
