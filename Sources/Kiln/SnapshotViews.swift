import SwiftUI

enum CheckpointLabels {
    static let title = "Checkpoints & Reset"
    static let action = title + "…"
}

struct SnapshotLink: View {
    @EnvironmentObject var store: LibraryStore
    let vm: VM
    let origin: SnapshotOrigin
    var body: some View {
        HStack {
            Label(origin.title, systemImage: "square.3.layers.3d").lineLimit(1).truncationMode(.middle)
            Spacer()
            Button(CheckpointLabels.action) { store.snapshotVM = vm }.fixedSize()
        }.font(.callout.weight(.medium)).foregroundStyle(LibraryTheme.berry)
            .padding(10).background(LibraryTheme.berry.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct StorageSplit: View {
    let disk: DiskFootprint
    var body: some View {
        if let shared = disk.shared, let exclusive = disk.exclusive {
            HStack {
                Label(VMStorageUsage.format(shared) + " shared", systemImage: "square.on.square.fill")
                    .foregroundStyle(LibraryTheme.mint)
                Spacer()
                Label(VMStorageUsage.format(exclusive) + " private", systemImage: "square.fill")
                    .foregroundStyle(LibraryTheme.berry)
            }.font(.callout.weight(.medium)).monospacedDigit()
            GeometryReader { bounds in
                ZStack(alignment: .leading) {
                    LibraryTheme.berry
                    LibraryTheme.mint.frame(width: bounds.size.width * CGFloat(shared) / CGFloat(max(1, disk.allocated)))
                }.clipShape(Capsule())
            }.frame(height: 7).accessibilityHidden(true)
        } else {
            Text(VMStorageUsage.format(disk.allocated) + " allocated · APFS sharing unavailable")
        }
    }
}

struct SnapshotSheet: View {
    @EnvironmentObject var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let vm: VM
    let origin: SnapshotOrigin
    @State private var points = [Checkpoint]()
    @State private var disk: DiskFootprint?
    @State private var name = ""
    @State private var pending: SnapshotAction?
    @State private var working: String?
    @State private var problem: String?
    @State private var success: String?

    private var stopped: Bool {
        store.machines.contains { $0.key == vm.key && !$0.Running && $0.State.lowercased() == "stopped" }
        && !store.isQueued(vm.key) && store.startingVMs[vm.key] == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(CheckpointLabels.title).font(.system(size: 24, weight: .bold, design: .rounded))
                Spacer()
                if let working { ProgressView().controlSize(.small); Text(working).font(.callout) }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working != nil)
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    Image(systemName: "square.3.layers.3d").font(.system(size: 25, weight: .medium))
                        .foregroundStyle(.white).frame(width: 50, height: 50)
                        .background(LinearGradient(colors: [LibraryTheme.violet, LibraryTheme.action],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(vm.Name).font(.title2.bold())
                        Label(origin.title, systemImage: "lock.fill").font(.callout).foregroundStyle(.secondary)
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Reset to Golden…") { pending = .reset }
                        .disabled(!stopped || store.isBusy).fixedSize()
                }
                if let disk { StorageSplit(disk: disk) }
                Text("Shared blocks can belong to the base, other clones or checkpoints. Private blocks belong only to this disk.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(16).background(LinearGradient(colors: [LibraryTheme.violet.opacity(0.12), LibraryTheme.berry.opacity(0.06)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                     in: RoundedRectangle(cornerRadius: 16))
            HStack {
                Text("Checkpoints").font(.headline)
                Text("\(points.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if !stopped { Label("Shut down to make changes", systemImage: "power").foregroundStyle(.secondary) }
            }
            HStack {
                TextField("Name, e.g. Before OS update", text: $name).textFieldStyle(.roundedBorder).controlSize(.large)
                    .onSubmit { if canSave { perform(.save(name)) } }
                Button { perform(.save(name)) } label: {
                    Label("Save Checkpoint", systemImage: "plus.circle.fill")
                }.buttonStyle(.borderedProminent).tint(LibraryTheme.action).disabled(!canSave)
            }.disabled(!stopped || store.isBusy)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            } else if let success {
                Label(success, systemImage: "checkmark.circle.fill").foregroundStyle(LibraryTheme.mint)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if points.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath").font(.largeTitle).foregroundStyle(LibraryTheme.violet)
                            Text("Save a place to come back to").font(.headline)
                            Text("A checkpoint keeps the guest disk and firmware as they are now.").foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, minHeight: 165)
                    }
                    ForEach(points) { point in
                        HStack(spacing: 14) {
                            Image(systemName: "circle.inset.filled").foregroundStyle(LibraryTheme.violet)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(point.name).fontWeight(.medium).lineLimit(1).help(point.name)
                                Text(point.created.formatted(date: .abbreviated, time: .standard))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Roll Back…") { pending = .rollback(point) }
                            Button { pending = .delete(point) } label: { Image(systemName: "trash") }
                                .accessibilityLabel("Delete " + point.name).help("Delete checkpoint…")
                        }.padding(12).disabled(!stopped || store.isBusy)
                        Divider()
                    }
                }
            }.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            Text("Kiln saves a checkpoint before each reset or rollback. Your VM settings stay in place. Shared folders and external disks stay as they are.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(24).frame(width: 620, height: 620).background(LibraryBackdrop())
            .interactiveDismissDisabled(working != nil)
            .task { await reload() }
            .alert((pending?.title ?? "") + "?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                   presenting: pending) { action in
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                Button(action.title, role: .destructive) { perform(action) }
            } message: { action in
                switch action {
                case .delete(let point): Text("Permanently delete “\(point.name)” from \(vm.Name)? The current disk stays untouched.")
                case .reset: Text("Replace the guest disk and firmware of \(vm.Name) with \(origin.title)? Disk capacity returns to the saved size. Kiln saves a checkpoint first.")
                case .rollback(let point): Text("Replace the disk and firmware of \(vm.Name) with “\(point.name)” from \(point.created.formatted())? Kiln saves the current state first.")
                case .save: Text("")
                }
            }
    }

    private var canSave: Bool {
        stopped && !store.isBusy && working == nil && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 80
    }

    private func perform(_ action: SnapshotAction) {
        guard working == nil else { return }
        working = action.title + "…"
        problem = nil
        success = nil
        Task {
            defer { working = nil }
            do {
                try await store.runSnapshot(action, vm: vm, origin: origin)
                switch action {
                case .save: name = ""; success = "Checkpoint saved"
                case .rollback: success = "Rolled back. Your previous disk is saved below."
                case .reset: success = "Reset to \(origin.title). Your previous disk is saved below."
                case .delete: success = "Checkpoint deleted"
                }
                await reload()
            } catch { problem = error.localizedDescription }
        }
    }

    private func reload() async {
        let vault = store.goldenVault
        let url = vault.cloneFolder(vm).appendingPathComponent(vm.isTart ? "disk.img" : "disk.qcow2")
        do {
            let info = try await Task.detached { [origin] in
                (try vault.checkpoints(origin), DiskFootprint.read(url))
            }.value
            points = info.0
            disk = info.1
        } catch { problem = error.localizedDescription }
    }
}

struct CloneTree<Actions: View>: View {
    @EnvironmentObject var store: LibraryStore
    let machines: [VM]
    let select: (VM) -> Void
    let create: (VM) -> Void
    @ViewBuilder let actions: (VM) -> Actions

    private func group(_ vm: VM) -> String {
        if let pin = store.preferences.machines[vm.key]?.snapshot { return pin.baseID.uuidString }
        if let pin = store.preferences.machines[vm.key]?.stackedGoldenID { return pin.uuidString }
        if let quick = store.disposableOrigins[vm.key] { return quick.id.uuidString }
        let relationship = store.relationship(for: vm)
        return (relationship?.isInferred == true ? "Likely · " : "Source · ") + (relationship?.sourceName ?? "Unknown")
    }

    private func groupTitle(_ key: String) -> String {
        if let image = store.golden.images.first(where: { $0.id.uuidString == key }) { return image.name }
        if let saved = store.preferences.machines.values.compactMap(\.snapshot).first(where: { $0.baseID.uuidString == key }) {
            return saved.title + " · Unavailable"
        }
        return key
    }

    var body: some View {
        let groups = Dictionary(grouping: machines, by: group)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Text("Clones").font(.system(size: 28, weight: .bold, design: .rounded))
                Text("Choose a clone to open it. Use \(CheckpointLabels.title) to save a state or roll back.")
                    .foregroundStyle(.secondary)
                ForEach(groups.keys.sorted(by: { groupTitle($0).localizedStandardCompare(groupTitle($1)) == .orderedAscending }), id: \.self) { key in
                    let image = store.golden.images.first { $0.id.uuidString == key }
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Image(systemName: image == nil ? "square.on.square" : "lock.shield.fill")
                                .foregroundStyle(LibraryTheme.berry)
                            Text(groupTitle(key)).font(.headline).lineLimit(1).truncationMode(.middle)
                            if let image { GoldenBadge(image: image) }
                            Spacer()
                            if let image, let base = store.machines.first(where: { $0.key == image.key }) {
                                Button { create(base) } label: { Label("New Clone", systemImage: "plus") }
                                    .disabled(store.isBusy || base.Running)
                            }
                        }.padding(14).background(LibraryTheme.violet.opacity(0.09))
                        ForEach(groups[key] ?? []) { vm in
                            HStack {
                                CloneBranch(vm: vm, select: select)
                                if store.golden.image(vm.key) == nil {
                                    Button {
                                        if vm.Running { store.connect(vm) } else { store.start(vm) }
                                    } label: {
                                        Image(systemName: vm.Running ? "display" : "play.fill")
                                    }.help(vm.Running ? "Connect" : "Start").disabled(store.isBusy || store.isQueued(vm.key))
                                }
                                Menu { actions(vm) } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                    .accessibilityLabel("Actions for " + vm.Name)
                            }.padding(14).contextMenu { actions(vm) }
                        }
                    }.background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 15))
                        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.09)))
                }
            }.padding(24)
        }.background(LibraryBackdrop())
    }
}

private struct CloneBranch: View {
    @EnvironmentObject var store: LibraryStore
    let vm: VM
    let select: (VM) -> Void
    @State private var disk: DiskFootprint?

    var body: some View {
        let snapshot = store.preferences.machines[vm.key]?.snapshot
        let quick = store.temporaryGuests[vm.key] != nil
        HStack(spacing: 12) {
            Image(systemName: "arrow.turn.down.right").foregroundStyle(.tertiary)
            Button { select(vm) } label: {
                HStack(spacing: 12) {
                    MachineArtwork(name: vm.key).frame(width: 62, height: 43).clipShape(RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(quick ? "Disposable Clone" : vm.Name).fontWeight(.semibold).foregroundStyle(Color.primary).lineLimit(1).truncationMode(.middle)
                        if let disk, let shared = disk.shared {
                            ViewThatFits(in: .horizontal) {
                                Text(VMStorageUsage.format(disk.exclusive) + " private · " + VMStorageUsage.format(shared) + " shared").fixedSize()
                                Text(VMStorageUsage.format(disk.exclusive) + " private").lineLimit(1)
                            }.font(.caption)
                        } else {
                            Text(quick ? "Removed after shutdown" : store.diskLayouts[vm.key] == .stacked ? "Linked Clone" : "Local clone")
                        }
                    }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            VMStateBadge(vm: vm).fixedSize()
            if snapshot != nil && store.golden.image(vm.key) == nil {
                Button { store.snapshotVM = vm } label: {
                    ViewThatFits(in: .horizontal) {
                        Text(CheckpointLabels.action).fixedSize()
                        Image(systemName: "clock.arrow.circlepath")
                    }
                }.help(CheckpointLabels.title).accessibilityLabel(CheckpointLabels.title)
            }
        }
            .task(id: "\(vm.id)-\(vm.State)-\(store.storageBusy)") {
                guard snapshot != nil, !store.storageBusy else { return }
                let url = store.goldenVault.cloneFolder(vm).appendingPathComponent(vm.isTart ? "disk.img" : "disk.qcow2")
                disk = await Task.detached(priority: .utility) { DiskFootprint.read(url) }.value
            }
    }
}
