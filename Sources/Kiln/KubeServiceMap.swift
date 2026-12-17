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
    func state(_ pod: Object) -> String {
      if let available = service.endpoints?[pod.id] { return available ? "In service" : "Excluded" }
      return service.endpoints == nil ? "Matched" : "No endpoint"
    }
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
  let inspect: (Object, String?) -> Void
  let focus: (Object, String) -> Void
  @State private var selectedLink = ""
  @State private var selectedObject = ""
  @State private var page = 0
  private let pageSize = 3

  var body: some View {
    let links = report.serviceLinks
    if let link = links.first(where: { $0.id == selectedLink }) ?? links.first {
      let pods = report.pods(link.service).sorted { a, b in
        if a.podReady != b.podReady { return a.podReady == false || b.podReady == true }
        return a.name < b.name
      }
      let currentPage = min(page, max(0, (pods.count - 1) / pageSize))
      let slice = Array(pods.dropFirst(currentPage * pageSize).prefix(pageSize))
      let options = [link.ingress, link.service].compactMap { $0 } + slice
      let selected =
        options.first(where: { $0.id == selectedObject }) ?? slice.first(where: {
          $0.podReady == false || link.service.endpoints?[$0.id] == false
        }) ?? link.service
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Service map").font(.title3.bold())
          Spacer()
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
            }.labelsHidden().frame(maxWidth: 340).accessibilityLabel("Connection")
          }
        }
        map(link, pods: pods, slice: slice, selected: selected, currentPage: currentPage)
        details(link, selected)
        if !slice.isEmpty { members(slice) }
      }
    } else {
      Label(
        "No Services in \(namespace). The map appears when a Service is created.",
        systemImage: "network"
      )
      .font(.callout).foregroundStyle(.secondary)
    }
  }

  private func map(
    _ link: Link, pods: [Object], slice: [Object], selected: Object, currentPage: Int
  ) -> some View {
    let ready = pods.filter { $0.podReady == true }.count
    let hasStatus = pods.allSatisfy { $0.podReady != nil }
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label(
          namespace + " / " + link.service.name,
          systemImage: "point.3.connected.trianglepath.dotted"
        )
        .font(.headline).lineLimit(1).truncationMode(.middle)
        Spacer()
        if !pods.isEmpty {
          Text(hasStatus ? "\(ready) of \(pods.count) pods ready" : "\(pods.count) matching pods")
            .foregroundStyle(hasStatus && ready < pods.count ? Color.orange : LibraryTheme.mint)
            .font(.callout.bold()).fixedSize()
        }
      }
      HStack(spacing: 0) {
        if let ingress = link.ingress, let route = link.route {
          resource(
            ingress, icon: "ing", detail: route.host + route.path, selected: selected,
            incoming: false, outgoing: true)
          Rectangle().fill(Color.blue).frame(width: 44, height: 1.6)
            .overlay(Text(route.port).font(.caption.monospaced()).lineLimit(1).offset(y: -13))
            .offset(y: -21)
        }
        resource(
          link.service, icon: "svc", detail: link.port?.label ?? link.service.detail,
          selected: selected, incoming: link.ingress != nil, outgoing: !slice.isEmpty)
        if slice.isEmpty {
          Text("No matching pods in this namespace").font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        } else {
          MapWires(
            available: slice.map {
              link.service.endpoints == nil ? nil : link.service.endpoints?[$0.id] ?? false
            }
          )
          .frame(width: 64, height: CGFloat(slice.count) * 86)
          VStack(spacing: 0) {
            ForEach(slice) { pod in
              let available = link.service.endpoints?[pod.id]
              let color =
                (link.service.endpoints != nil && available != true) || pod.podReady == false
                ? Color.orange : Color.blue
              Button {
                selectedObject = pod.id
              } label: {
                HStack(spacing: 7) {
                  MapSymbol(asset: "pod", size: 30).foregroundStyle(.blue)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(pod.name).font(.callout.bold()).lineLimit(1).truncationMode(.middle)
                    Text(
                      pod.podReady == true
                        ? "Ready" : pod.podReady == false ? "Not ready" : pod.state
                    )
                    .foregroundStyle(pod.podReady == true ? LibraryTheme.mint : .secondary)
                    Text(link.state(pod)).foregroundStyle(color)
                  }.font(.caption)
                }.padding(8).frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
                  .background(
                    color.opacity(selected.id == pod.id ? 0.09 : 0),
                    in: RoundedRectangle(cornerRadius: 11)
                  )
                  .overlay(
                    RoundedRectangle(cornerRadius: 11).stroke(
                      color.opacity(selected.id == pod.id ? 1 : 0))
                  )
                  .contentShape(Rectangle())
              }.buttonStyle(.plain).help(pod.name + " · " + pod.detail).frame(height: 86)
            }
          }.frame(minWidth: 154, maxWidth: .infinity)
        }
      }.frame(minHeight: 130)
      HStack {
        Label("Configured route", systemImage: "arrow.right").foregroundStyle(.blue)
        if slice.contains(where: {
          link.service.endpoints != nil && link.service.endpoints?[$0.id] != true
        }) {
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
          Text("\(currentPage+1) / \((pods.count + pageSize-1)/pageSize)")
          Button {
            page = currentPage + 1
            selectedObject = ""
          } label: {
            Image(systemName: "chevron.right")
          }
          .disabled((currentPage + 1) * pageSize >= pods.count).accessibilityLabel("Next pods")
        }
      }.font(.caption)
    }.padding(15).background(MapBackdrop())
  }

  private func resource(
    _ item: Object, icon: String, detail: String, selected: Object, incoming: Bool, outgoing: Bool
  ) -> some View {
    Button {
      selectedObject = item.id
    } label: {
      VStack(spacing: 4) {
        HStack(spacing: 0) {
          Rectangle().fill(incoming ? Color.blue : .clear).frame(height: 1.6)
            .overlay(alignment: .trailing) {
              if incoming {
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.blue)
              }
            }
          MapSymbol(
            asset: icon, fallback: icon == "ing" ? "arrow.turn.down.right" : "network", size: 42
          )
          .foregroundStyle(.blue).padding(4)
          .overlay(Circle().stroke(Color.blue.opacity(selected.id == item.id ? 1 : 0)))
          Rectangle().fill(outgoing ? Color.blue : .clear).frame(height: 1.6)
        }
        Text(item.kind).font(.headline)
        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          .help(detail)
      }.frame(maxWidth: .infinity).contentShape(Rectangle())
    }.buttonStyle(.plain).help(item.name + " · " + detail)
  }

  private func details(_ link: Link, _ item: Object) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(item.kind + " · " + item.name).font(.headline).lineLimit(1).truncationMode(.middle)
          .help(item.name)
        Spacer()
        if item.kind == "Pod", let first = item.members?.first {
          Button("View logs") { inspect(item, first.name) }
        }
        Button("View YAML") { inspect(item, nil) }
      }
      Text(
        [item.state, item.detail, item.podIP, item.clusterIP].compactMap { $0 }.filter {
          !$0.isEmpty
        }.joined(separator: " · ")
      )
      .foregroundStyle(.secondary).textSelection(.enabled)
      if let warning = item.warning, !warning.isEmpty {
        Text("Last warning · " + warning).font(.callout).lineLimit(3).help(warning)
      }
      if item.kind == "Service", let port = link.port {
        Text(
          "Service port \(String(port.port)) maps to \(port.target) · \(link.route?.host ?? "No matching ingress")"
        )
        .font(.callout).foregroundStyle(.secondary)
      }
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
                Label(member.name, systemImage: "cube").fontWeight(.medium)
                Text(pod.name).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                  .truncationMode(.middle)
              }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Inspect " + pod.name + " / " + member.name)
            Text(member.image).lineLimit(1).truncationMode(.middle).help(member.image)
              .frame(maxWidth: .infinity, alignment: .leading)
            Text(member.status).foregroundStyle(member.ready ? LibraryTheme.mint : .secondary)
            Text("\(member.restarts) restarts").foregroundStyle(.secondary)
            Button("Logs") { inspect(pod, member.name) }
          }.font(.callout)
        }
      }
    }
  }
}
