import SwiftUI
import UserNotifications

@MainActor
final class ActivityMonitor: ObservableObject {
    let desk = CIDesk()
    private var seen = Set<String>()
    private var lastPoll: TimeInterval?
    private var nextReminderCheck = Date.distantPast
    private func checkSecretExpiry() async {
        let defaults = UserDefaults.standard
        guard Date() >= nextReminderCheck, defaults.bool(forKey: "studioSecretReminders"),
            Bundle.main.bundleIdentifier == "dev.local.tartlibrary"
        else { return }
        nextReminderCheck = Date().addingTimeInterval(3600)
        let last = defaults.object(forKey: "lastSecretReminder") as? Date ?? .distantPast
        guard !Calendar.current.isDateInToday(last) else { return }
        do {
            let due = try await Task.detached { try SecretVault().list().contains { $0.due } }.value
            guard due, defaults.bool(forKey: "studioSecretReminders") else { return }
            let content = UNMutableNotificationContent()
            content.title = "Kiln Secrets"
            content.body = "Review credentials that have expired or expire within a week."
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "studio-secret-expiry", content: content, trigger: nil))
            defaults.set(Date(), forKey: "lastSecretReminder")
        } catch { /* Try again on the next check without blocking job alerts. */  }
    }
    func poll() async {
        while !Task.isCancelled {
            let started = Date().timeIntervalSince1970
            await desk.refreshActivity()
            let completed = desk.snapshot.runs.filter { $0.local && $0.finished != nil }
            let recent = completed.filter { !seen.contains($0.id) && ($0.finished ?? 0) >= (lastPoll ?? started) }
            if lastPoll != nil && UserDefaults.standard.bool(forKey: "studioJobAlerts") {
                for run in recent.prefix(4) {
                    let content = UNMutableNotificationContent()
                    content.title = run.name
                    content.body = run.title + " · " + run.status
                    try? await UNUserNotificationCenter.current().add(
                        UNNotificationRequest(identifier: run.id, content: content, trigger: nil))
                }
            }
            await checkSecretExpiry()
            seen = Set(completed.map(\.id))
            lastPoll = started
            try? await Task.sleep(nanoseconds: 10_000_000_000)
        }
    }
}

extension Notification.Name {
    static let studioRoute = Notification.Name("StudioRoute")
}

struct StudioPalette: View {
    static func destination(_ url: URL) -> String? {
        guard let scheme = url.scheme, ["kiln", "tart-studio"].contains(scheme), url.host == "open", url.query == nil, url.fragment == nil,
            url.user == nil, url.password == nil, url.port == nil
        else { return nil }
        return StudioTool.all.first { url.path == "/" + $0.id.lowercased().replacingOccurrences(of: " ", with: "-") }?
            .id
    }
    static func title(_ page: String) -> String { StudioTool.find(page)?.title ?? page }
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var cursor = 0
    @FocusState private var focused: Bool
    @ObservedObject var desk: CIDesk
    var select: (String) -> Void
    private var matches: [StudioTool] {
        let projects = desk.snapshot.projects.filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        }
        .map { StudioTool(.projects, $0.id, $0.name, "folder", $0.path) }
        let tools = StudioTool.all.filter { $0.matches(query) }
        return query.isEmpty
            ? tools + projects
            : tools.filter { $0.title.localizedCaseInsensitiveContains(query) } + projects
                + tools.filter { !$0.title.localizedCaseInsensitiveContains(query) }
    }
    private func open(_ tool: StudioTool) {
        dismiss()
        select(tool.id)
    }
    var body: some View {
        let results = matches
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a tool or project", text: $query).textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit { if results.indices.contains(cursor) { open(results[cursor]) } }
                    .onChange(of: query) { _ in cursor = 0 }
                    .onMoveCommand { direction in
                        if direction == .up { cursor = max(0, cursor - 1) }
                        if direction == .down { cursor = min(max(0, results.count - 1), cursor + 1) }
                    }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 6)
            Divider()
            if results.isEmpty {
                Text("No matches. Try “scan”, “trace” or a project name.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { i, item in
                                Button {
                                    open(item)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: item.icon).font(.title3).frame(width: 24).foregroundStyle(
                                            item.area.tint)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.title).font(.headline)
                                            Text(item.hint).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                        Text(item.area.rawValue).foregroundStyle(.secondary)
                                        Image(systemName: "return").opacity(i == cursor ? 1 : 0)
                                    }.padding(9).contentShape(Rectangle())
                                        .background(
                                            i == cursor ? LibraryTheme.berry.opacity(0.12) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 10))
                                }.buttonStyle(.plain).id(i).accessibilityAddTraits(i == cursor ? .isSelected : [])
                            }
                        }
                    }.onChange(of: cursor) { _ in proxy.scrollTo(cursor) }
                        .onChange(of: query) { _ in proxy.scrollTo(0, anchor: .top) }
                }
            }
            Divider()
            Text("↑ ↓  Move       ↩  Open       esc  Close").font(.callout).foregroundStyle(.secondary)
        }.padding(18).frame(width: 508, height: 445).onAppear { focused = true }
            .task { await desk.refresh() }
    }
}

struct StudioMenu: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var desk: CIDesk
    var body: some View {
        Text("\(desk.snapshot.runs.filter(\.active).count) active jobs")
        ForEach(desk.snapshot.runs.prefix(4)) { run in Text(run.name + " · " + run.status) }
        Divider()
        ForEach(["Dashboard", "runs", "skills", "Environments", "verify", "Resources"], id: \.self) { page in
            Button(StudioPalette.title(page)) {
                NSApp.activate(ignoringOtherApps: true)
                if let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.title.contains("Kiln") }) {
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
        Button("Refresh activity") { Task { await desk.refreshActivity() } }
        Button("Quit Kiln") { NSApp.terminate(nil) }
            .task { await desk.refreshActivity() }
    }
}
