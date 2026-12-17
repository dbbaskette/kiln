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
                    content.title = run.displayName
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
    static func title(_ page: String) -> String { StudioTool.find(page)?.destinationLabel ?? page }
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var cursor = 0
    @FocusState private var focused: Bool
    @ObservedObject var desk: CIDesk
    var workloads: [StudioTool] = []
    var select: (String) -> Void
    private var matches: [StudioTool] {
        let projects = desk.snapshot.projects.map { StudioTool(.projects, $0.id, $0.name, "folder", $0.path) }
        let runs = desk.snapshot.runs.filter {
            query.isEmpty ? $0.inProgress || $0.needsCleanup : $0.matches(query)
        }.prefix(12).map { run in
            StudioTool(.projects, "job:" + run.id, run.displayName + " · " + run.title, "clock.arrow.circlepath",
                       run.status + " · " + String(run.id.prefix(10)))
        }
        let library = (workloads + projects).filter { $0.matches(query) }
        let tools = StudioArea.allCases.flatMap { area in StudioTool.all.filter { $0.area == area && $0.matches(query) } }
        if query.isEmpty {
            return runs + library.filter { $0.terms.hasPrefix("running ") } + tools + library.filter { !$0.terms.hasPrefix("running ") }
        }
        let candidates = tools + library
        let exact = candidates.filter { $0.isExactMatch(query) }
        let rest = candidates.filter { !$0.isExactMatch(query) }
        return exact + rest.filter { $0.title.localizedCaseInsensitiveContains(query) }
            + rest.filter { !$0.title.localizedCaseInsensitiveContains(query) } + runs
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
                TextField("Find a VM, container, project, run or tool", text: $query).textFieldStyle(.plain).font(.title3).focused($focused)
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
                Text("No matches. Try a name, run ID, port or “running”.").foregroundStyle(.secondary)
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
                                            Text(item.title).font(.headline).lineLimit(1)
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
    @ObservedObject var store: LibraryStore
    var body: some View {
        Button { jump("activity") } label: {
            if !store.macQueue.isEmpty {
                Label("\(store.macQueue.count) waiting · " + store.macSlots.summary, systemImage: "clock")
            } else if let operation = store.operation {
                Label(operation.title + " · " + operation.stage, systemImage:operation.finishedAt == nil ? "clock" : "clock.arrow.circlepath")
            } else { Label("Activity",systemImage:"clock.arrow.circlepath") }
        }
        Divider()
        Text(store.macSlots.summary)
        Text("\(desk.snapshot.runs.filter(\.inProgress).count) active jobs")
        ForEach(desk.snapshot.runs.sorted(by: CIRun.activityOrder).prefix(6)) { run in
            Button { jump("job:" + run.id) } label: {
                Label(run.displayName + " · " + run.title + " · " + run.status, systemImage: RunMark(status: run.status).symbol)
            }
        }
        Divider()
        ForEach(["Dashboard", "live", "builds", "stacks", "kubernetes", "runs", "skills", "Environments", "verify", "network", "packages", "storage", "Resources"], id: \.self) { page in
            Button(StudioPalette.title(page)) { jump(page) }
        }
        Divider()
        Button("Refresh activity") { Task { await desk.refreshActivity() } }
        Button("Quit Kiln") { NSApp.terminate(nil) }
            .task { await desk.refreshActivity() }
    }
    private func jump(_ page: String) {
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
