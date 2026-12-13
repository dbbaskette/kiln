import SwiftUI
import UserNotifications

@MainActor
final class ActivityMonitor: ObservableObject {
    let desk = CIDesk()
    private var seen = Set<String>()
    private var started = false
    func poll() async {
        while !Task.isCancelled {
            await desk.refresh()
            let completed = desk.snapshot.runs.filter { $0.local && $0.finished != nil }
            let recent = completed.filter { !seen.contains($0.id) }
            if started && UserDefaults.standard.bool(forKey: "studioJobAlerts") {
                for run in recent.prefix(4) {
                    let content = UNMutableNotificationContent()
                    content.title = run.name
                    content.body = run.title + " · " + run.status
                    try? await UNUserNotificationCenter.current().add(
                        UNNotificationRequest(identifier: run.id, content: content, trigger: nil))
                }
            }
            seen.formUnion(completed.map(\.id))
            started = true
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
    }
}

extension Notification.Name {
    static let studioRoute = Notification.Name("StudioRoute")
    static let studioPalette = Notification.Name("StudioPalette")
}

struct StudioPalette: View {
    static let pages = [
        "Dashboard", "verify", "Environments", "Checkpoints", "Data services", "security", "Performance",
        "Dependencies", "packages", "Artifacts", "Resources", "skills", "github",
    ]
    static func destination(_ url: URL) -> String? {
        guard url.scheme == "tart-studio", url.host == "open", url.query == nil, url.fragment == nil else { return nil }
        return pages.first { url.path == "/" + $0.lowercased().replacingOccurrences(of: " ", with: "-") }
    }
    static func title(_ page: String) -> String {
        [
            "verify": "Studio Verify", "packages": "Package Library", "skills": "Agent workspaces",
            "github": "GitHub runner",
            "security": "Security",
        ][page] ?? page
    }
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    var select: (String) -> Void
    private var matches: [String] {
        Self.pages.filter { query.isEmpty || Self.title($0).localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        VStack {
            TextField("Go to a project tool", text: $query).font(.title3).onSubmit {
                if let page = matches.first {
                    select(page)
                    dismiss()
                }
            }
            List(matches, id: \.self) { page in
                Button(Self.title(page)) {
                    select(page)
                    dismiss()
                }.buttonStyle(.plain)
            }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }.padding(18).frame(width: 400, height: 400)
    }
}

struct StudioMenu: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var desk: CIDesk
    var body: some View {
        Text("\(desk.snapshot.runs.filter(\.active).count) active jobs")
        ForEach(desk.snapshot.runs.prefix(4)) { run in Text(run.name + " · " + run.status) }
        Divider()
        ForEach(["Dashboard", "verify", "Environments", "security", "Resources"], id: \.self) { page in
            Button(StudioPalette.title(page)) {
                NSApp.activate(ignoringOtherApps: true)
                if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.title.contains("Tart Studio") }) {
                    window.makeKeyAndOrderFront(nil)
                } else {
                    openWindow(id: "library")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    NotificationCenter.default.post(name: .studioRoute, object: page)
                }
            }
        }
        Divider()
        Button("Refresh activity") { Task { await desk.refresh() } }
        Button("Quit Tart Studio") { NSApp.terminate(nil) }
            .task { await desk.refresh() }
    }
}
