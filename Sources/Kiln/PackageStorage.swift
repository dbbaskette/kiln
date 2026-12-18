import SwiftUI

struct PackageStorageReport: Decodable {
    struct Policy: Codable, Equatable {
        var days, limitMiB: Int
    }

    struct Group: Decodable, Identifiable {
        let id: String
        let bytes, eligible: Int64
        let count: Int
        let lastUsed: TimeInterval
    }

    let policy: Policy
    let groups: [Group]
    let scanner: Int64
    let duplicateNpm: Int64
    var total: Int64 { groups.reduce(0) { $0 + $1.bytes } }
    var eligible: Int64 { groups.reduce(0) { $0 + $1.eligible } }
}

struct PackageStorage: View {
    @ObservedObject var desk: CIDesk
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var report: PackageStorageReport?
    @State private var policy = PackageStorageReport.Policy(days: 0, limitMiB: 0)
    @State private var busy = false
    @State private var error: String?
    @State private var confirm = false
    @State private var cleared: String?

    private func size(_ amount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: amount, countStyle: .binary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Package storage", systemImage: "internaldrive").font(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            if let cleared { Text(cleared).foregroundStyle(.secondary) }
            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        usage(report)
                        limits(report)
                        projects
                    }.padding(.trailing, 6)
                }
                .disabled(busy)
            } else if !busy {
                Button("Try again") { Task { await load() } }
            }
            Spacer(minLength: 0)
        }
        .padding(22).frame(width: 610, height: 570).interactiveDismissDisabled(busy)
        .task { await load() }
        .alert("Clean eligible caches?", isPresented: $confirm) {
            Button("Clean now", role: .destructive) { Task { await load(clean: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Kiln checks for identical npm payloads within each project and removes older matching caches, including their indexes and logs. It also applies the saved limits. Future runs may download packages again.")
        }
    }

    private func usage(_ report: PackageStorageReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Managed caches").font(.headline)
                Spacer()
                Text(size(report.total)).font(.headline.monospacedDigit())
            }
            if policy.limitMiB > 0 {
                ProgressView(value: min(1, Double(report.total) / (Double(policy.limitMiB) * 1048576)))
            }
            ForEach(report.groups.filter { $0.bytes > 0 }) { group in
                HStack {
                    Text(title(group.id)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if group.eligible > 0 {
                        Text(size(group.eligible) + " eligible").foregroundStyle(.secondary)
                    }
                    Text(size(group.bytes)).monospacedDigit()
                }
            }
            if report.duplicateNpm > 0 {
                Text("Potential duplicate npm caches · " + size(report.duplicateNpm) + " · Verified on Clean now")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Label("Trivy database and policies", systemImage: "shield")
                Spacer()
                Text(size(report.scanner)).monospacedDigit()
            }
            Text("Trivy, native Mac caches, images and build layers are outside these limits.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func limits(_ report: PackageStorageReport) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                Text("Automatic cleanup").font(.headline)
                HStack {
                    Picker("Unused for", selection: $policy.days) {
                        Text("No expiry").tag(0)
                        ForEach([7, 14, 30, 60, 90, 180, 365], id: \.self) { Text("\($0) days").tag($0) }
                    }
                    Picker("Budget", selection: $policy.limitMiB) {
                        Text("No limit").tag(0)
                        ForEach([256, 512, 1024, 2048, 4096, 8192, 16384, 32768], id: \.self) {
                            Text(size(Int64($0) * 1048576)).tag($0)
                        }
                    }
                }
                Text("After jobs and guest sessions finish, Kiln removes expired items, then the least recently used items until usage fits the budget.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Save limits") { Task { await load(save: true) } }.disabled(policy == report.policy)
                    Spacer()
                    if policy == report.policy {
                        Text(size(report.eligible) + " eligible").foregroundStyle(.secondary)
                        Button("Clean now…") { confirm = true }.disabled(report.eligible == 0)
                    } else {
                        Text("Save to recalculate eligible storage.").foregroundStyle(.secondary)
                    }
                }
            }.padding(6)
        }
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("CI projects").font(.headline)
            Text("Caching applies to eligible steps. Secret grants bypass package caches.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(desk.snapshot.projects) { project in
                HStack {
                    Text(desk.projectTitle(project)).lineLimit(1).truncationMode(.middle).help(project.path)
                    Spacer()
                    Text(project.pipelineError != nil ? "Unavailable" :
                            project.settings["cache"] as? Bool == false ? "Off" : "Allowed")
                        .foregroundStyle(.secondary)
                    Button("Edit Pipeline…") {
                        dismiss()
                        DispatchQueue.main.async { desk.editPipeline(project.path, generate: false) }
                    }.disabled(project.pipelineError != nil || !project.configured)
                }
            }
        }
    }

    private func title(_ id: String) -> String {
        if id == "shared" { return "Shared downloads" }
        if id == "legacy" { return "Older npm and Maven stores" }
        if let project = desk.snapshot.projects.first(where: { $0.id == id }) { return desk.projectTitle(project) }
        return "Former project · " + String(id.prefix(8))
    }

    private func load(save: Bool = false, clean: Bool = false) async {
        guard !busy else { return }
        busy = true
        error = nil
        cleared = nil
        defer { busy = false }
        do {
            if save {
                let data = try JSONEncoder().encode(policy)
                _ = try await CITool.invoke(["package-policy"], input: String(decoding: data, as: UTF8.self))
            }
            if clean {
                let data = try await CITool.invoke(["package-clean"])
                let result = try JSONDecoder().decode([String: Int64].self, from: data)
                cleared = "Cleaned " + size(result["freed"] ?? 0) + " of cached files."
                onChange()
            }
            let data = try await CITool.invoke(["package-storage"])
            let next = try JSONDecoder().decode(PackageStorageReport.self, from: data)
            policy = next.policy
            report = next
        } catch { self.error = error.localizedDescription }
    }
}
