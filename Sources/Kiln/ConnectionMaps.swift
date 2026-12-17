import SwiftUI

// Shared styling for native, accessible diagram nodes. Only the wires are drawn.
struct MapSymbol: View {
  let asset: String
  var fallback = "cube"
  var size: CGFloat = 34

  private static let icons: [String: NSImage] = {
    var result = [String: NSImage]()
    for name in ["kube", "pg", "val", "ing", "svc", "pod"] {
      if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Maps") {
        result[name] = NSImage(contentsOf: url)
      }
    }
    return result
  }()

  var body: some View {
    Group {
      if let icon = Self.icons[asset] {
        Image(nsImage: icon).resizable().scaledToFit()
          .clipShape(RoundedRectangle(cornerRadius: asset == "val" ? size * 0.22 : 0))
      } else {
        Image(systemName: fallback).font(.system(size: size * 0.77))
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }
}

struct MapBackdrop: View {
  var dark = false
  var body: some View {
    ZStack {
      if dark { Color(red: 0.105, green: 0.098, blue: 0.192) } else { Color.blue.opacity(0.066) }
      Canvas { ctx, size in
        var dots = Path()
        for x in stride(from: CGFloat(8), to: size.width, by: 16) {
          for y in stride(from: CGFloat(8), to: size.height, by: 16) {
            dots.addEllipse(in: CGRect(x: x, y: y, width: 1.65, height: 1.65))
          }
        }
        ctx.fill(dots, with: .color((dark ? Color.white : .blue).opacity(0.16)))
      }.padding(.vertical, 34)
    }.clipShape(RoundedRectangle(cornerRadius: 15)).accessibilityHidden(true)
  }
}

struct MapWires: View {
  let available: [Bool?]
  var ci = false
  var body: some View {
    Canvas { ctx, size in
      let middle = size.height / 2 - (ci ? 0 : 21)
      let join = size.width * 0.22
      let line = ci ? Color.mint : .blue
      let normal = ci ? Color.white.opacity(0.55) : line
      func wire(_ path: Path, _ color: Color, dashed: Bool = false) {
        ctx.stroke(
          path, with: .color(color), style: StrokeStyle(lineWidth: 1.6, dash: dashed ? [4, 4] : []))
      }
      wire(
        Path { p in
          p.move(to: CGPoint(x: 0, y: middle))
          p.addLine(to: CGPoint(x: join, y: middle))
        }, normal)
      for (i, state) in available.enumerated() {
        let y = size.height * (CGFloat(i) + 0.5) / CGFloat(available.count)
        let end = size.width - (ci ? 0 : 4)
        let ink = state == false ? Color.orange : (state == nil ? normal : line)
        let bend = min(12, abs(middle - y), end - join)
        let start = CGPoint(x: join, y: middle)
        wire(
          Path { p in
            p.move(to: start)
            p.addLine(to: CGPoint(x: join, y: y + (y < middle ? bend : -bend)))
            p.addQuadCurve(to: CGPoint(x: join + bend, y: y), control: CGPoint(x: join, y: y))
            p.addLine(to: CGPoint(x: end, y: y))
          }, ink, dashed: state == false)
        if !ci {
          wire(
            Path { p in
              p.move(to: CGPoint(x: end - 6, y: y - 5))
              if state == false {
                p.addLine(to: CGPoint(x: end + 3, y: y + 5))
                p.move(to: CGPoint(x: end - 6, y: y + 5))
                p.addLine(to: CGPoint(x: end + 3, y: y - 5))
              } else {
                p.addLine(to: CGPoint(x: end, y: y))
                p.addLine(to: CGPoint(x: end - 6, y: y + 5))
              }
            }, ink)
        }
      }
    }.accessibilityHidden(true)
  }
}

extension CIRun {
  var networkSteps: [Int] { steps.indices.filter { steps[$0].serviceNames?.isEmpty == false } }
  var networkIndex: Int? {
    if let i = currentIndex, networkSteps.contains(i) { return i }
    return networkSteps.last { steps[$0].started != nil } ?? networkSteps.first
  }
  func serviceStatus(_ name: String, index: Int) -> String {
    let step = steps[index]
    if step.failedService == name || (step.startingService == name && step.status == "Failed") {
      return "Failed"
    }
    if step.status == "Skipped" || step.status == "Waiting" { return step.status }
    if step.startingService == name {
      return step.status == "Running" ? "Starting" : step.status
    }
    guard step.serviceContainers?[name] != nil else {
      return step.status == "Running" ? "Waiting" : "Not recorded"
    }
    if cleaned == true { return "Removed" }
    if needsCleanup { return "Check cleanup" }
    if status == "Cleaning" { return "Cleaning" }
    return "Ready"
  }
}

struct CIConnections: View {
  let run: CIRun
  let openRun: (() -> Void)?
  @State private var selection: String?
  @State private var chosenStep: Int?
  @State private var logService: String?
  @State private var output = ""
  private let pink = Color(red: 1, green: 0.56, blue: 0.76)
  private var index: Int? {
    if let chosenStep, run.networkSteps.contains(chosenStep) { return chosenStep }
    return run.networkIndex
  }
  var body: some View {
    if let i = index {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text(run.displayName).font(.headline).lineLimit(1)
          Text(run.title).lineLimit(1)
          Spacer()
          Text(run.scanLabel).font(.callout).foregroundStyle(.secondary)
          if let openRun { Button("Open run", action: openRun).buttonStyle(.link) }
        }
        timeline(i)
        diagram(i)
        inspector(i)
      }
      .sheet(isPresented: Binding(get: { logService != nil }, set: { if !$0 { logService = nil } }))
      {
        VStack(alignment: .leading) {
          HStack {
            Text("Service log · " + (logService ?? "")).font(.title3.bold())
            Spacer()
            Button("Done") { logService = nil }.keyboardShortcut(.cancelAction)
          }
          ScrollView([.horizontal, .vertical]) {
            Text(output).textSelection(.enabled).font(.body.monospaced())
          }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }.padding(20).frame(width: 660, height: 420)
          .task(id: logService) {
            guard let logService else { return }
            repeat {
              do {
                let data = try await CITool.invoke(["service-log", run.id + "/" + logService])
                output = try JSONDecoder().decode(CITool.Output.self, from: data).log
                if !run.inProgress { break }
                try await Task.sleep(nanoseconds: 3_000_000_000)
              } catch {
                if !Task.isCancelled { output = error.localizedDescription }
                break
              }
            } while !Task.isCancelled
          }
      }
    }
  }

  private func timeline(_ selected: Int) -> some View {
    ScrollViewReader { proxy in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(run.steps.indices, id: \.self) { i in
            let step = run.steps[i]
            Button {
              chosenStep = i
              selection = nil
            } label: {
              VStack(alignment: .leading, spacing: 3) {
                HStack {
                  RunMark(status: step.status)
                  Rectangle().fill(statusColor(step.status).opacity(0.55)).frame(height: 1)
                }
                Text("\(i+1). \(step.name)").fontWeight(.semibold).lineLimit(1)
                  .foregroundStyle(i == selected ? LibraryTheme.berry : Color.primary)
                Text(step.status).foregroundStyle(.secondary)
              }.frame(width: 132, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!run.networkSteps.contains(i)).id(i)
              .help(step.name + " · " + step.location)
          }
          VStack(alignment: .leading, spacing: 3) {
            Image(systemName: run.cleaned == true ? "checkmark.circle.fill" : "trash")
            Text("Cleanup").fontWeight(.semibold)
            Text(
              run.cleaned == true ? "Verified" : run.needsCleanup ? "Needs attention" : "After run")
          }.foregroundStyle(run.needsCleanup ? Color.orange : .secondary)
        }.font(.callout).padding(.vertical, 3)
      }.onAppear { proxy.scrollTo(selected, anchor: .center) }
        .onChange(of: selected) { proxy.scrollTo($0, anchor: .center) }
    }
  }

  private func chosen(_ step: CIStep) -> String {
    if let selection, selection.isEmpty || step.serviceNames?.contains(selection) == true {
      return selection
    }
    if let problem = step.failedService ?? step.startingService { return problem }
    return step.serviceNames?.first(where: { $0 == "postgres" }) ?? step.serviceNames?.first ?? ""
  }
  private func node(
    _ name: String, _ title: String, _ caption: String, _ status: String,
    _ graphic: String, _ fallback: String, selected: Bool
  ) -> some View {
    Button {
      selection = name
    } label: {
      HStack(spacing: 9) {
        MapSymbol(asset: graphic, fallback: fallback, size: 30).foregroundStyle(pink)
        VStack(alignment: .leading, spacing: 3) {
          Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
          Text(caption).font(.caption).foregroundStyle(.white.opacity(0.82)).lineLimit(1)
            .truncationMode(.middle)
          Label(status, systemImage: "circle.fill").font(.caption.bold())
            .foregroundStyle(
              status == "Failed"
                ? Color.orange
                : ["Running", "Ready", "Passed"].contains(status) ? .mint : .white.opacity(0.8))
        }
      }.padding(.horizontal, 11).frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
        .background(
          selected ? pink.opacity(0.13) : Color.white.opacity(0.08),
          in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(
          RoundedRectangle(cornerRadius: 12).stroke(
            selected ? pink : .white.opacity(0.25), lineWidth: selected ? 2 : 1)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).help(title + " · " + caption + " · " + status)
  }
  private func diagram(_ i: Int) -> some View {
    let step = run.steps[i]
    let names = step.serviceNames ?? []
    let vm = ["linux-vm", "macos"].contains(step.platform)
    let selected = chosen(step)
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("Private run network", systemImage: "lock").fontWeight(.semibold)
        Spacer()
        Text("\(names.count) service container\(names.count == 1 ? "" : "s")")
      }.font(.callout)
      HStack(spacing: 0) {
        node(
          "", vm ? step.destination : "Test container", step.target, step.status, "",
          vm ? "desktopcomputer" : "shippingbox", selected: selected.isEmpty)
        ZStack {
          MapWires(
            available: names.map { name in
              switch run.serviceStatus(name, index: i) {
              case "Failed": return false
              case "Ready": return true
              default: return nil
              }
            }, ci: true)
          VStack(spacing: 0) {
            ForEach(names, id: \.self) { name in
              Text(verbatim: step.servicePorts?[name].map { "TCP \($0)" } ?? "TCP")
                .font(.caption.monospaced()).padding(.horizontal, 4)
                .background(Color(red: 0.105, green: 0.098, blue: 0.192)).frame(height: 92)
            }
          }.padding(.leading, 18)
        }.frame(width: 116, height: CGFloat(names.count) * 92)
        VStack(spacing: 0) {
          ForEach(names, id: \.self) { name in
            let image = step.serviceImages?[name] ?? ""
            let title =
              [
                "postgres": "PostgreSQL", "valkey": "Valkey", "redis": "Redis", "mysql": "MySQL",
                "rabbitmq": "RabbitMQ", "mariadb": "MariaDB", "mongodb": "MongoDB", "nats": "NATS",
              ][name] ?? name
            node(
              name, title, image, run.serviceStatus(name, index: i),
              name == "postgres" ? "pg" : name == "valkey" ? "val" : "", "server.rack",
              selected: selected == name
            )
            .frame(height: 92)
          }
        }
      }
      Label(
        run.cleaned == true
          ? "Cleanup verified · No service containers or disks remain"
          : run.needsCleanup
            ? "Cleanup incomplete · Review this run"
            : "External services use disposable containers by default", systemImage: "trash"
      )
      .font(.callout).foregroundStyle(.white.opacity(0.84))
    }.foregroundStyle(.white).padding(16).background(MapBackdrop(dark: true))
  }
  private func inspector(_ i: Int) -> some View {
    let step = run.steps[i]
    let name = chosen(step)
    let uid = step.serviceContainers?[name].map { String($0.prefix(8)) }
    return HStack {
      VStack(alignment: .leading, spacing: 4) {
        Text(name.isEmpty ? step.name : name + " · " + run.serviceStatus(name, index: i)).font(
          .headline)
        Text(
          name.isEmpty
            ? step.location
            : [step.serviceImages?[name], uid.map { "Container " + $0 }].compactMap { $0 }.joined(
              separator: " · ")
        )
        .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        if !name.isEmpty && run.serviceStatus(name, index: i) == "Failed" {
          Text(
            step.startingService == name
              ? "Startup failed before the test could run." : "The service exited early."
          ).foregroundStyle(.orange)
        }
      }
      Spacer()
      if !name.isEmpty {
        Button("View logs") {
          output = "Loading…"
          logService = name
        }.disabled(uid == nil)
      } else if let openRun {
        Button("Run console", action: openRun)
      }
    }
  }
}
