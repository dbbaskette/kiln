import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import SystemConfiguration

struct AccessPicker: View {
    @Binding var access: PortAccess
    @State private var interfaces = [MacInterface]()
    @State private var names = [String: String]()

    private func reload() {
        interfaces = MacInterface.current()
        names.removeAll()
        for item in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            if let id = SCNetworkInterfaceGetBSDName(item) as String?,
                let name = SCNetworkInterfaceGetLocalizedDisplayName(item) as String?, id != name
            {
                names[id] = name
            }
        }
    }

    private var choices: [String] { Array(Set(interfaces.map(\.name))).sorted() }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Network access", selection: $access) {
                    Text("This Mac only").tag(PortAccess.mac)
                    Text("Local network").tag(PortAccess.lan)
                    Section("Specific interface") {
                        ForEach(choices, id: \.self) { name in
                            let label = interfaces.first { $0.name == name }?.label ?? name
                            Text((names[name].map { $0 + " · " } ?? "") + label).tag(PortAccess.interface(name))
                        }
                        if case .interface(let name) = access, !choices.contains(name) {
                            Text("\(name) · unavailable").tag(access)
                        }
                    }
                }.frame(maxWidth: 380)
                Button {
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.plain).help("Refresh network interfaces")
            }
            if access != .mac {
                if let addresses = try? access.addresses(on: interfaces) {
                    Label(
                        "Other devices can connect via " + addresses.dropFirst().joined(separator: ", ")
                            + ". Only share trusted services on trusted networks.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    Label(
                        "No matching interface. Connect to a network or change access before starting.",
                        systemImage: "wifi.slash"
                    )
                    .font(.callout).foregroundStyle(.red)
                }
            }
        }
        .onAppear(perform: reload)
        .help(
            "Local network uses private Wi-Fi and Ethernet addresses. Pick a specific interface by name to include a VPN or a public address. All options keep localhost."
        )
    }
}

struct ForwardEditor: View {
    @Binding var ports: [ContainerPort]
    var enabled = true
    var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("TCP forwarding", systemImage: "arrow.right.arrow.left").font(.headline)
                Spacer()
                Button("Add port") {
                    let used = Set(ports.map(\.host))
                    if let host = (8080...65535).first(where: { !used.contains($0) }) {
                        ports.append(.init(host: host, guest: 80))
                    }
                }.disabled(!enabled)
            }
            if ports.isEmpty {
                Text(
                    "Forward a Mac port to a service listening on the guest network. New ports are private to this Mac."
                )
                .font(.callout).foregroundStyle(.secondary)
            }
            ForEach($ports) { $port in
                Divider()
                HStack {
                    Text("Mac")
                    TextField("Mac port", value: $port.host, format: .number.grouping(.never)).frame(width: 70)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Text("Guest")
                    TextField("Guest port", value: $port.guest, format: .number.grouping(.never)).frame(width: 70)
                    Spacer()
                    Picker("Link", selection: $port.linkKind) {
                        ForEach(PortLink.allCases, id: \.self) { link in Text(link.rawValue).tag(link) }
                    }.labelsHidden().frame(width: 90).help(
                        "How to open or copy the service. Does not change the TCP traffic.")
                    Button {
                        let id = port.id
                        ports.removeAll { $0.id == id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }.help("Remove port")
                }.textFieldStyle(.roundedBorder)
                AccessPicker(access: $port.scope)
            }
            if let problem = ContainerPort.problem(ports) {
                Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.red)
            } else if !running, !ports.isEmpty {
                PortCheck(ports: ports)
            }
        }
    }
}

private struct PortCheck: View {
    let ports: [ContainerPort]
    @State private var problem = ""
    var body: some View {
        Group {
            if !problem.isEmpty {
                Text(problem).foregroundStyle(.orange).font(.callout)
            } else {
                Color.clear.frame(height: 0)
            }
        }.task(id: ports) {
            do {
                try await Task.sleep(nanoseconds: 400_000_000)
                try PortBinding.checkAvailable(PortBinding.plan(ports))
                problem = ""
            } catch is CancellationError { return } catch { problem = error.localizedDescription }
        }
    }
}

struct ServiceEndpoint: Identifiable, Equatable {
    let binding: PortBinding
    let scheme: String?
    var id: String { binding.id }
    var text: String { scheme.map { "\($0)://\(binding.id)" } ?? binding.id }
    init(_ binding: PortBinding, link: PortLink = .automatic) {
        self.binding = binding
        switch link {
        case .automatic:
            scheme =
                [443, 8443].contains(binding.guest)
                ? "https" : [22, 25, 53, 110, 143, 3306, 5432, 6379, 27017].contains(binding.guest) ? nil : "http"
        case .tcp: scheme = nil
        case .https: scheme = "https"
        case .http: scheme = "http"
        }
    }
    init?(web: String, guest: Int? = nil) {
        guard let url = URL(string: web), let scheme = url.scheme, ["http", "https"].contains(scheme),
            let host = url.host, VMConnection.isIPAddress(host), !host.contains(":"),
            let port = url.port, (1...65535).contains(port)
        else { return nil }
        self.binding = .init(address: host, host: port, guest: guest ?? port)
        self.scheme = scheme
    }
}

struct EndpointActions: View {
    let endpoint: ServiceEndpoint
    var showGuest = false
    @State private var code = false
    @State private var copied = false
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: endpoint.binding.shared ? "network" : "lock.fill")
                .foregroundStyle(endpoint.binding.shared ? .orange : .secondary)
                .help(endpoint.binding.shared ? "Network address" : "This Mac only")
            if endpoint.scheme != nil, let url = URL(string: endpoint.text) {
                Link(endpoint.text, destination: url).lineLimit(1).truncationMode(.middle)
                    .help("Open in Browser · " + endpoint.text)
            } else {
                Text(endpoint.text).textSelection(.enabled)
            }
            if showGuest { Text("→ \(String(endpoint.binding.guest))/tcp").foregroundStyle(.secondary) }
            Spacer(minLength: 4)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(endpoint.text, forType: .string)
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .help("Copy " + endpoint.text)
            .task(id: copied) {
                if copied {
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    copied = false
                }
            }
            if endpoint.binding.shared {
                Button {
                    code = true
                } label: {
                    Image(systemName: "qrcode")
                }
                .help("Show QR code for another device")
                .popover(isPresented: $code) {
                    VStack(spacing: 12) {
                        Text("Scan on the same network").font(.headline)
                        if let image = Self.qr(endpoint.text) {
                            Image(nsImage: image).interpolation(.none).resizable().frame(width: 200, height: 200)
                                .padding(18).background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                        }
                        Text(endpoint.text).font(.callout.monospaced()).textSelection(.enabled)
                    }.padding(20)
                }
            }
        }.font(.callout.monospacedDigit()).controlSize(.small)
    }
    static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

extension ContainerItem {
    var published: [ServiceEndpoint] {
        guard status.phase == .running else { return [] }
        // Older helpers only bind loopback.
        let bound =
            status.bindings ?? spec.ports.map { PortBinding(address: "127.0.0.1", host: $0.host, guest: $0.guest) }
        return bound.map { binding in
            ServiceEndpoint(binding, link: spec.ports.first(where: { $0.host == binding.host })?.linkKind ?? .automatic)
        }
    }
}

struct NetworkPanel: View {
    @ObservedObject var store: LibraryStore
    @ObservedObject var containers: ContainerDesk
    @ObservedObject var desk: CIDesk
    let query: String
    let openVM: (VM) -> Void
    let openContainer: (UUID) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var sharedOnly = false
    @State private var interfaces = [MacInterface]()
    @State private var pcBindings = [String: [PortBinding]]()
    @State private var legacy = [String: String]()

    private struct Service: Identifiable {
        let id, name, kind, icon: String
        let endpoints: [ServiceEndpoint]
        var note = ""
        let open: () -> Void
        var shared: Bool { endpoints.contains { $0.binding.shared } || note.hasPrefix("Softnet") }
        func matches(_ query: String) -> Bool {
            let fields = [name, kind, note, shared ? "shared LAN" : "local"] + endpoints.map {
                $0.text + " " + String($0.binding.guest)
            }
            return fields.joined(separator: " ").containsSearchTerms(query)
        }
    }

    private var services: [Service] {
        var rows = [Service]()
        for item in containers.items where !item.published.isEmpty {
            rows.append(
                .init(
                    id: item.id.uuidString, name: item.spec.name, kind: "Container", icon: "cube",
                    endpoints: item.published, open: { openContainer(item.id) }))
        }
        for vm in store.machines where vm.isLocal && vm.Running {
            let options = store.preferences.machines[vm.key]?.runOptions
            let ports = store.pcs[vm.key]?.forwards ?? options?.forwards ?? []
            let session = store.vmPorts[vm.key]
            let bindings = session?.bindings ?? pcBindings[vm.key] ?? []
            var notes = [String]()
            if let value = legacy[vm.key] { notes.append("Softnet · \(value) · automatic egress interface") }
            if let session, !session.message.isEmpty { notes.append(session.message) }
            if bindings.isEmpty && session == nil && !ports.isEmpty {
                notes.append("Saved rules apply on the next start from Kiln.")
            }
            if !bindings.isEmpty || !notes.isEmpty {
                rows.append(
                    .init(
                        id: vm.id, name: vm.Name, kind: vm.isEmulated ? "Emulated PC" : "Tart VM",
                        icon: "desktopcomputer",
                        endpoints: bindings.map { binding in
                            ServiceEndpoint(
                                binding,
                                link: session?.links[binding.host] ?? ports.first(where: { $0.host == binding.host })?
                                    .linkKind ?? .automatic)
                        },
                        note: notes.joined(separator: "\n"), open: { openVM(vm) }))
            }
        }
        for run in desk.snapshot.runs where run.mode == "environment" && run.active {
            let urls = [run.endpoint].compactMap { $0 } + (run.sharedEndpoints ?? [])
            let endpoints = urls.compactMap { ServiceEndpoint(web: $0, guest: run.guestPort) }
            if !endpoints.isEmpty {
                rows.append(
                    .init(
                        id: run.id, name: run.name, kind: "Environment", icon: "square.stack.3d.up",
                        endpoints: endpoints,
                        open: { desk.visit("Environments", project: run.project) }))
            }
        }
        if store.registryRuntime.state == .running {
            rows.append(
                .init(
                    id: "registry", name: "OCI registry", kind: "Registry", icon: "shippingbox",
                    endpoints: [ServiceEndpoint(.init(address: "127.0.0.1", host: 5001, guest: 5001))],
                    open: { NotificationCenter.default.post(name: .studioRoute, object: "images") }))
        }
        return rows.sorted { $0.shared && !$1.shared }
    }

    var body: some View {
        let all = services
        let count = all.filter(\.shared).count
        let visible = all.filter { (!sharedOnly || $0.shared) && $0.matches(query) }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Network & Ports").font(.system(.largeTitle, design: .rounded).bold())
                Spacer()
                Button {
                    store.refreshLocalState()
                    store.refreshRegistryRuntime()
                    Task { await refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Refresh ports")
            }
            HStack {
                Label("\(count) shared", systemImage: "network").foregroundStyle(
                    count > 0 ? Color.orange : LibraryTheme.mint)
                Text(all.count == 1 ? "· 1 service" : "· \(all.count) services").foregroundStyle(.secondary)
                Spacer()
                Toggle("Shared only", isOn: $sharedOnly).toggleStyle(.switch).controlSize(.small)
            }.font(.headline).padding(14).modifier(LibraryGlassSurface())
            if visible.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "point.3.connected.trianglepath.dotted").font(.system(size: 38)).foregroundStyle(
                        LibraryTheme.violet)
                    Text(all.isEmpty ? "No published ports" : "No matching services").font(.title2.bold())
                    Text(
                        "Add a port in a VM’s Network settings or a container’s Ports & folders, or launch a development environment."
                    )
                    .frame(maxWidth: 400).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(visible) { service in
                            VStack(alignment: .leading, spacing: 11) {
                                HStack {
                                    Label(service.name, systemImage: service.icon).font(.headline).lineLimit(1)
                                    Text(service.kind).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Details", action: service.open).controlSize(.small)
                                }
                                if !service.note.isEmpty {
                                    Text(service.note).font(.callout).foregroundStyle(.secondary)
                                }
                                ForEach(service.endpoints.filter { !sharedOnly || $0.binding.shared }) { endpoint in
                                    Divider()
                                    if !desk.preview && endpoint.binding.shared
                                        && !interfaces.contains(where: { $0.address == endpoint.binding.address })
                                    {
                                        Text("\(endpoint.text) · Interface unavailable. Restart after reconnecting.")
                                            .foregroundStyle(.orange)
                                    } else {
                                        EndpointActions(endpoint: endpoint, showGuest: true)
                                    }
                                }
                            }.padding(16).modifier(LibraryGlassSurface())
                        }
                    }.padding(2)
                }
            }
            Text(
                "Only Kiln forwards are listed. Bridged guests have their own IP. If a link times out, check macOS firewall prompts and Wi-Fi client isolation."
            )
            .foregroundStyle(.secondary).font(.caption)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LibraryBackdrop())
            .task(id: scenePhase) {
                guard scenePhase == .active, !desk.preview else { return }
                while !Task.isCancelled {
                    await refresh()
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
    }

    private func refresh() async {
        if desk.preview { return }
        interfaces = MacInterface.current()
        await containers.refresh()
        await desk.refresh()
        let machines = store.machines.filter { $0.isLocal && $0.Running }
        let pcs = store.pcs
        let storage = store.pcStorage
        let runtime = await Task.detached(priority: .utility) {
            var running = [String: [PortBinding]]()
            var softnet = [String: String]()
            for vm in machines {
                if let pc = pcs[vm.key], let pid = storage.processID(pc),
                    let args = VMRuntimeOptions.processArguments(pid)
                {
                    running[vm.key] = PortBinding.qemuBindings(args)
                } else if vm.isTart,
                    let pid = try? VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(vm.Name)),
                    let args = VMRuntimeOptions.processArguments(pid)
                {
                    softnet[vm.key] = PortBinding.softnetRules(args)
                }
            }
            return (running, softnet)
        }.value
        pcBindings = runtime.0
        legacy = runtime.1
    }
}

extension PortBinding {
    static func qemuBindings(_ arguments: [String]) -> [Self] {
        guard let i = arguments.firstIndex(of: "-nic"), arguments.indices.contains(i + 1) else { return [] }
        return arguments[i + 1].split(separator: ",").compactMap { option in
            let prefix = "hostfwd=tcp:"
            guard option.hasPrefix(prefix) else { return nil }
            let parts = option.dropFirst(prefix.count).components(separatedBy: "-:")
            guard parts.count == 2, let guest = Int(parts[1]), let colon = parts[0].lastIndex(of: ":"),
                let host = Int(parts[0][parts[0].index(after: colon)...])
            else { return nil }
            let ip = String(parts[0][..<colon])
            guard VMConnection.isIPAddress(ip) else { return nil }
            return Self(address: ip, host: host, guest: guest)
        }
    }
    static func softnetRules(_ arguments: [String]) -> String? {
        let flag = "--net-softnet-expose"
        for (index, arg) in arguments.enumerated() {
            if arg == flag, arguments.indices.contains(index + 1) { return arguments[index + 1] }
            if arg.hasPrefix(flag + "=") { return String(arg.dropFirst(flag.count + 1)) }
        }
        return nil
    }
}
