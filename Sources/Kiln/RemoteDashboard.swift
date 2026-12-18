import AppKit
import CoreImage
import SwiftUI

enum SettingsPage: String {
    case ai, remote
    static let key = "kiln.settings.page"
}

struct KilnSettings: View {
    @ObservedObject var dashboard: RemoteDashboard
    @AppStorage(SettingsPage.key) private var page = SettingsPage.ai

    var body: some View {
        TabView(selection: $page) {
            AISettingsView().tabItem { Label("AI", systemImage: "sparkles") }.tag(SettingsPage.ai)
            RemoteDashboardSettings(dashboard: dashboard)
                .tabItem { Label("Remote Dashboard", systemImage: "iphone.and.arrow.forward") }
                .tag(SettingsPage.remote)
        }
        .frame(width: 610, height: 600)
    }
}

struct SettingsButton: View {
    var page: SettingsPage?
    @AppStorage(SettingsPage.key) private var selected = SettingsPage.ai
    var body: some View {
        if #available(macOS 14, *) {
            ModernSettingsButton(page: page, selected: $selected)
        } else {
            Button {
                if let page { selected = page }
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            } label: { Self.label(page) }
        }
    }

    static func label(_ page: SettingsPage?) -> some View {
        Label(page == .remote ? "Remote Dashboard" : page == .ai ? "AI Settings" : "Settings",
              systemImage: page == .remote ? "wifi" : "gearshape")
    }

    @available(macOS 14, *)
    private struct ModernSettingsButton: View {
        let page: SettingsPage?
        @Binding var selected: SettingsPage
        @Environment(\.openSettings) private var openSettings
        var body: some View {
            Button {
                if let page { selected = page }
                openSettings()
            } label: { SettingsButton.label(page) }
        }
    }
}

/// Owned by the app, not the Settings window. EOF on the control pipe ends the listener.
@MainActor final class RemoteDashboard: ObservableObject {
    struct Interface: Decodable, Identifiable {
        let name, ip, subnet: String
        var id: String { ip }
    }

    struct Sharing: Decodable {
        let address, local, code, fingerprint: String
        let devices: Int
    }

    @Published private(set) var interfaces: [Interface] = []
    @Published private(set) var sharing: Sharing?
    @Published private(set) var starting = false
    @Published private(set) var issue = ""
    @Published var address = ""
    private var child: Process?
    private var control: FileHandle?

    private let helper: (String) throws -> Process

    init(helper: ((String) throws -> Process)? = nil) {
        self.helper = helper ?? Self.bundledHelper
    }

    private static func bundledHelper(_ argument: String) throws -> Process {
        guard let url = Bundle.main.url(forResource: "dashboard", withExtension: "py", subdirectory: "CI")
        else { throw ContainerIssue("The dashboard helper is missing from the app.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", url.path, argument]
        process.standardError = FileHandle.nullDevice
        return process
    }

    func refresh() async {
        guard child == nil else { return }
        do {
            let process = try helper("interfaces")
            let result = try await Task.detached(priority: .utility) {
                let pipe = Pipe()
                process.standardOutput = pipe
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return try JSONDecoder().decode([Interface].self, from: data)
            }.value
            guard child == nil, !Task.isCancelled else { return }
            interfaces = result
            if !result.contains(where: { $0.ip == address }) { address = result.first?.ip ?? "" }
            issue = result.isEmpty ? "Connect to a private Wi-Fi or Ethernet network, then refresh." : ""
        } catch { issue = "Unable to read local network addresses." }
    }

    func start() {
        guard child == nil, interfaces.contains(where: { $0.ip == address }) else { return }
        issue = ""
        do {
            let process = try helper(address)
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            try process.run()
            child = process
            control = input.fileHandleForWriting
            starting = true
            Task {
                struct Failure: Decodable { let error: String }
                do {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        guard child === process else { return }
                        let data = Data(line.utf8)
                        if let failure = try? JSONDecoder().decode(Failure.self, from: data) {
                            issue = failure.error
                            break
                        }
                        sharing = try JSONDecoder().decode(Sharing.self, from: data)
                        starting = false
                    }
                } catch { issue = "Lost contact with the dashboard." }
                if child === process {
                    if issue.isEmpty { issue = "Sharing ended. Check your network and try again." }
                    stop()
                }
            }
        } catch { issue = "Could not start the dashboard helper." }
    }

    func renew() {
        do { try control?.write(contentsOf: Data("renew\n".utf8)) }
        catch { issue = "Could not create a new code. Restart sharing." }
    }

    func stop() {
        try? control?.close()
        if let child, child.isRunning { child.terminate() }
        control = nil
        child = nil
        sharing = nil
        starting = false
    }

    static func qr(_ value: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(value.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage,
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: image.extent.size)
    }
}

struct RemoteDashboardSettings: View {
    @ObservedObject var dashboard: RemoteDashboard

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("Remote Dashboard", systemImage: "wifi").font(.title.bold())
                Spacer()
                if dashboard.sharing != nil {
                    Button("Stop sharing", role: .destructive) { dashboard.stop() }
                }
            }
            Text("Follow CI from a phone or computer on the same network. Paired devices can see project and step names, services, scan counts and Mac health. Logs and controls stay on this Mac.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
            if let sharing = dashboard.sharing {
                connected(sharing)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Sharing is off", systemImage: "lock").font(.headline)
                    HStack {
                        Picker("Network address", selection: $dashboard.address) {
                            if dashboard.interfaces.isEmpty { Text("No private address").tag("") }
                            ForEach(dashboard.interfaces) { item in
                                Text("\(item.name) · \(item.ip)").tag(item.ip)
                            }
                        }
                        Button("Refresh") { Task { await dashboard.refresh() } }
                    }
                    Text("Use a trusted network. Kiln listens on port 8484 until you stop sharing, the address changes or Kiln quits. A new pairing code is required after each restart.")
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
                    Button(dashboard.starting ? "Starting…" : "Start sharing") { dashboard.start() }
                        .buttonStyle(CIActionStyle()).disabled(dashboard.address.isEmpty)
                }.disabled(dashboard.starting).padding(18).modifier(LibraryGlassSurface())
            }
            if !dashboard.issue.isEmpty { Text(dashboard.issue).foregroundStyle(.orange) }
            Spacer(minLength: 0)
        }.padding(22).frame(width: 610, height: 600).background(LibraryBackdrop())
            .task { await dashboard.refresh() }
    }

    private func connected(_ sharing: RemoteDashboard.Sharing) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 20) {
                if let image = RemoteDashboard.qr(sharing.address) {
                    Image(nsImage: image).interpolation(.none).resizable().frame(width: 142, height: 142)
                        .padding(16).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel("Scan to open \(sharing.address)")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Label("Sharing · \(sharing.devices) paired", systemImage: "dot.radiowaves.left.and.right")
                        .foregroundStyle(LibraryTheme.mint).font(.headline)
                    Text("Scan the QR code or open").font(.callout)
                    Text(sharing.local).bold().textSelection(.enabled)
                    if sharing.local != sharing.address { Text(sharing.address).textSelection(.enabled) }
                    if !sharing.code.isEmpty {
                        Text(sharing.code).font(.title.monospacedDigit().bold()).tracking(3)
                            .textSelection(.enabled)
                    }
                    Button("New pairing code") { dashboard.renew() }
                }
            }
            Divider()
            Text("Check the certificate before entering the code").font(.headline)
            Text("Kiln uses a self-signed HTTPS certificate. Match its SHA-256 fingerprint below on your device. If you can’t verify it, don’t enter the code.")
                .fixedSize(horizontal: false, vertical: true)
            Text(sharing.fingerprint).font(.caption.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Text("Codes work once for 5 minutes. Sessions last up to 12 hours. Stop sharing to disconnect everyone.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(.secondary)
        }.padding(16).modifier(LibraryGlassSurface())
    }
}
