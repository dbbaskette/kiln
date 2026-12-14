import SwiftUI

struct StackMap: View {
    let nodes: [StackPlan.Node]
    let live: CIRun?
    @Binding var focus: String?

    private var layout: [String: CGPoint] {
        var depths = [String: Int](), counts = [Int: Int](), points = [String: CGPoint]()
        for node in nodes {
            let depth = (node.depends.compactMap { depths[$0] }.max() ?? -1) + 1
            depths[node.name] = depth
            let row = counts[depth, default: 0]
            counts[depth] = row + 1
            points[node.name] = CGPoint(x: 85 + depth * 204, y: 42 + row * 88)
        }
        return points
    }

    var body: some View {
        let points = layout
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for node in nodes {
                        for dep in node.depends {
                            guard let p = points[dep], let q = points[node.name] else { continue }
                            let hot = focus == node.name || focus == dep
                            var line = Path()
                            line.move(to: p)
                            line.addCurve(to: q, control1: CGPoint(x: p.x + 145, y: p.y),
                                          control2: CGPoint(x: q.x - 145, y: q.y))
                            context.stroke(line, with: .color(hot ? LibraryTheme.berry : .secondary.opacity(0.48)), lineWidth: hot ? 3 : 1.5)
                        }
                    }
                }
                ForEach(nodes) { node in
                    let status = live?.steps.first { $0.name == node.name }?.status
                    let tint = node.kind == "vm" ? LibraryTheme.berry : LibraryTheme.mint
                    Button { focus = focus == node.name ? nil : node.name } label: {
                        HStack {
                            Image(systemName: node.kind == "vm" ? "desktopcomputer" : "shippingbox.fill").foregroundStyle(tint)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(node.name).font(.headline).lineLimit(1)
                                Text(status ?? "\(node.memory) MiB").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if let status { RunMark(status: status) }
                        }.padding(10).frame(width: 158, height: 68)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(tint.opacity(focus == node.name ? 1 : 0.45), lineWidth: 2))
                    }.buttonStyle(.plain).position(points[node.name] ?? .zero)
                }
            }.frame(width: (points.values.map(\.x).max() ?? 0) + 85, height: (points.values.map(\.y).max() ?? 0) + 42)
        }.frame(height: min(268, (points.values.map(\.y).max() ?? 0) + 47))
    }
}

struct RecipeBuilder: View {
    @Binding var source: String
    let bases: [String]
    @State private var services = [Row]()
    @State private var problem = ""

    struct Row: Identifiable {
        let id = UUID()
        var name = "web"
        var image = "nginx:alpine"
        var vm = false
        var memory = 512
        var port = "80"
        var parent: UUID?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Add container") { services.append(Row(name: "service\(services.count + 1)")) }
                Button("Add Tart VM") {
                    services.append(Row(name: "mac\(services.count + 1)", image: bases.first ?? "", vm: true, memory: 4096, port: ""))
                }.disabled(bases.isEmpty)
                Spacer()
                Button("Create draft") { generate() }.disabled(services.isEmpty)
            }
            Text("Create a new recipe, then review and customize the generated YAML before saving.").foregroundStyle(.secondary)
            ScrollView {
                ForEach($services) { $row in
                    VStack {
                        HStack {
                            Image(systemName: row.vm ? "desktopcomputer" : "shippingbox")
                            TextField("Name", text: $row.name)
                            if row.vm {
                                Picker("Base", selection: $row.image) {
                                    ForEach(bases, id: \.self) { Text($0).tag($0) }
                                }
                            } else {
                                TextField("OCI image", text: $row.image)
                                TextField("Guest port", text: $row.port).frame(width: 88)
                            }
                            Button { services.removeAll { $0.id == row.id } } label: {
                                Image(systemName: "minus.circle")
                            }
                        }
                        HStack {
                            Picker("Start after", selection: $row.parent) {
                                Text("No dependency").tag(nil as UUID?)
                                ForEach(services.filter { $0.id != row.id }) { option in
                                    Text(option.name).tag(Optional(option.id))
                                }
                            }
                            Stepper("\(row.memory) MiB", value: $row.memory, in: (row.vm ? 1024 : 256)...32768, step: 256)
                        }
                    }.padding(12).modifier(LibraryGlassSurface())
                }
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
        }.textFieldStyle(.roundedBorder)
    }

    private func generate() {
        var text = ""
        for vm in [false, true] {
            let rows = services.filter { $0.vm == vm }
            guard !rows.isEmpty else { continue }
            text += vm ? "x-kiln:\n  machines:\n" : "services:\n"
            let indent = vm ? "    " : "  "
            for row in rows {
                guard row.name.range(of: #"\A[a-z][a-z0-9_-]*\z"#, options: .regularExpression) != nil,
                      services.filter({ $0.name == row.name }).count == 1,
                      row.image.range(of: #"\A[A-Za-z0-9][A-Za-z0-9:/@_.-]*\z"#, options: .regularExpression) != nil
                else { problem = "Use unique lowercase service names and a valid image or base."; return }
                text += "\(indent)\"\(row.name)\":\n"
                text += "\(indent)  \(vm ? "base" : "image"): \"\(row.image)\"\n"
                text += "\(indent)  \(vm ? "memory" : "mem_limit"): \(row.memory)\(vm ? "" : "m")\n"
                if !vm && !row.port.isEmpty {
                    guard let value = UInt16(row.port), value > 0 else { problem = "Choose a port between 1 and 65535."; return }
                    text += "\(indent)  ports: [\"\(value)\"]\n"
                }
                if let dep = services.first(where: { $0.id == row.parent }) {
                    text += "\(indent)  depends_on: [\"\(dep.name)\"]\n"
                }
            }
        }
        source = text
    }
}
