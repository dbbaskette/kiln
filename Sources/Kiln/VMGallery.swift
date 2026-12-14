import SwiftUI

struct VMAllocation: Equatable {
    var running = 0
    var cpu = 0
    var memoryMB = 0
    var unknown = 0

    init(machines: [VM], details: [String: VMDetails]) {
        for vm in machines where vm.isLocal && vm.Running {
            running += 1
            guard let config = details[vm.key] else { unknown += 1; continue }
            cpu += config.CPU
            memoryMB += config.Memory
        }
    }

    static func memory(_ mb: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(mb) * 1_048_576, countStyle: .memory)
    }
}

enum GalleryOrder: String, CaseIterable {
    case favorites = "Favorites first"
    case running = "Running first"
    case name = "Name"

    func sorted(_ machines: [VM], preferences: [String: VMPreferences]) -> [VM] {
        machines.sorted { a, b in
            if self == .running, a.Running != b.Running { return a.Running }
            let left = preferences[a.key], right = preferences[b.key]
            if self == .favorites, (left?.favorite == true) != (right?.favorite == true) {
                return left?.favorite == true
            }
            let order = VMIdentity.displayName(a.Name, preference: left?.displayName)
                .localizedStandardCompare(VMIdentity.displayName(b.Name, preference: right?.displayName))
            return order == .orderedSame ? a.Name < b.Name : order == .orderedAscending
        }
    }
}

struct FavoriteButton: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM

    var body: some View {
        let pinned = store.preferences.machines[vm.key]?.favorite == true
        let title = pinned ? "Remove from Favorites" : "Add to Favorites"
        Button { store.toggleFavorite(vm) } label: {
            Image(systemName: pinned ? "star.fill" : "star")
                .foregroundStyle(pinned ? Color.orange : .secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

struct ArtworkMenu: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM

    var body: some View {
        Button { store.artworkVM = vm } label: {
            Label("Artwork…", systemImage: "photo")
        }
    }
}

extension VM {
    var launchTitle: String {
        Running ? "Connect" : State.lowercased() == "suspended" ? "Resume" : "Start"
    }
    var launchIcon: String { Running ? "display" : "play.fill" }
}

enum LibraryLayout: String {
    case gallery, list
}

struct VMGallery<Actions: View>: View {
    @EnvironmentObject private var store: LibraryStore
    @AppStorage("galleryOrder") private var order = GalleryOrder.favorites
    @AppStorage("libraryLayout") private var layout = LibraryLayout.gallery
    let title: String
    let machines: [VM]
    let select: (VM) -> Void
    let stop: (VM) -> Void
    @ViewBuilder let actions: (VM) -> Actions

    var body: some View {
        let allocation = VMAllocation(machines: store.machines, details: store.detailsByName)
        let ordered = order.sorted(machines, preferences: store.preferences.machines)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 26, weight: .bold, design: .rounded))
                    if allocation.running == 0 {
                        Text("No VMs running").foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 6) {
                            Circle().fill(LibraryTheme.mint).frame(width: 7, height: 7)
                            Text("\(allocation.running) running")
                            if allocation.unknown == 0 {
                                Text("·  \(allocation.cpu) vCPU  ·  \(VMAllocation.memory(allocation.memoryMB)) allocated")
                            }
                        }.foregroundStyle(.secondary).monospacedDigit()
                            .help("Resources assigned to all running VMs on this Mac")
                    }
                }.lineLimit(1)
                Spacer()
                Picker("Layout", selection: $layout) {
                    Label("Gallery", systemImage: "square.grid.2x2").tag(LibraryLayout.gallery)
                    Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
                }.labelsHidden().pickerStyle(.segmented).fixedSize().help("Gallery or compact list")
                Menu {
                    Picker("Sort by", selection: $order) {
                        ForEach(GalleryOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                    .fixedSize().help("Sort by \(order.rawValue.lowercased())")
            }.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 17)
            GeometryReader { bounds in
                ScrollView {
                    if layout == .gallery {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 460), spacing: 18)], spacing: 18) {
                            ForEach(ordered) { vm in
                                tile(vm).contextMenu { actions(vm) }
                            }
                        }.padding(.horizontal, 24).padding(.vertical, 5)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(ordered) { vm in
                                line(vm, compact: bounds.size.width < 810).contextMenu { actions(vm) }
                                if vm.id != ordered.last?.id { Divider().padding(.leading, 14) }
                            }
                        }
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, 22)
                    }
                }
            }.padding(.bottom, 20)
        }
        .background(LibraryBackdrop())
    }

    private func titleBlock(_ vm: VM, compact: Bool) -> some View {
        let info = store.preferences.machines[vm.key]
        let display = VMIdentity.displayName(vm.Name, preference: info?.displayName)
        let relation = store.relationship(for: vm)
        let fallback = vm.isEmulated ? "Emulated PC · x86-64" : store.diskLayouts[vm.key]?.label ?? "Local VM"
        let subtitle: String
        if let image = store.golden.image(vm.key) { subtitle = "Golden \(image.label) · Protected" }
        else if store.temporaryGuests[vm.key] != nil { subtitle = "Disposable · Deleted on shutdown" }
        else if info?.maintenanceFamily != nil { subtitle = "Maintenance clone" }
        else { subtitle = relation?.label ?? info?.purpose ?? (display != vm.Name ? vm.Name : fallback) }
        return VStack(alignment: .leading, spacing: 4) {
            Text(display).font(.system(size: compact ? 14 : 17, weight: .semibold, design: .rounded))
            Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
        }.lineLimit(1).truncationMode(.middle)
    }

    private func hardware(_ vm: VM) -> some View {
        let details = store.detailsByName[vm.key]
        return HStack(spacing: 14) {
            if let details {
                Label("\(details.CPU)", systemImage: "cpu").help("\(details.CPU) virtual CPUs")
                    .accessibilityLabel("\(details.CPU) virtual CPUs")
                Label(VMAllocation.memory(details.Memory), systemImage: "memorychip").help("Assigned memory")
                    .accessibilityLabel("Memory \(VMAllocation.memory(details.Memory))")
            }
            Label(vm.Disk.map { "\($0) GB" } ?? "—", systemImage: "internaldrive")
                .help("Disk capacity · \(vm.diskCapacityLabel)").accessibilityLabel("Disk \(vm.diskCapacityLabel)")
        }.font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.88)
    }

    private func controls(_ vm: VM) -> some View {
        HStack(spacing: 9) {
            Menu { actions(vm) } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16)).frame(width: 23, height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More actions for \(vm.Name)").help("More actions")
            if let image = store.golden.image(vm.key) {
                Button {
                    select(vm)
                } label: {
                    Label("View base", systemImage: "lock.fill")
                }.buttonStyle(.borderedProminent).help("View " + image.label + " and create a clone")
            } else {
            if vm.Running {
                Button { stop(vm) } label: {
                    Image(systemName: "stop.fill").font(.system(size: 10)).frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain).disabled(store.isBusy)
                .accessibilityLabel("Stop \(vm.Name)").help("Stop \(vm.Name)…")
            }
            Button {
                if vm.Running { store.connect(vm) } else { store.start(vm) }
            } label: {
                Label(store.macButtonTitle(vm), systemImage: store.isQueued(vm.key) ? "clock" : vm.launchIcon)
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.vertical, 7).padding(.horizontal, 13)
                    .background(LibraryTheme.action, in: Capsule())
            }.buttonStyle(.plain).fixedSize()
                .disabled((store.isBusy && !vm.Running) || store.signingIn.contains(vm.key) || (!vm.Running && store.isQueued(vm.key)))
                .accessibilityLabel("\(store.macButtonTitle(vm)) \(vm.Name)")
            }
        }.fixedSize()
    }

    private func poster(_ vm: VM) -> some View {
        MachineArtwork(name: vm.key)
    }

    private func tile(_ vm: VM) -> some View {
        let os = store.operatingSystems[vm.key]
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let system = os == "darwin" ? "macOS" : os == "linux" ? "Linux" : "VM"
        let intel = store.preferences.machines[vm.key]?.wantsIntelApps(linux: os == "linux") == true
        let badge = vm.isEmulated ? "\(store.pcs[vm.key]?.system.rawValue ?? "PC") · x86-64" : system + (intel ? " · Intel setup" : "")
        return VStack(spacing: 0) {
            Button { select(vm) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    poster(vm).aspectRatio(2.4, contentMode: .fit)
                        .overlay(alignment: .topTrailing) {
                            if let image = store.golden.image(vm.key) { GoldenBadge(image: image).padding(11) }
                        }
                        .overlay(alignment: .topLeading) {
                            Label(badge,
                                  systemImage: os == "darwin" ? "apple.logo" : os == "linux" ? "terminal" : "desktopcomputer")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 9).padding(.vertical, 5)
                                .background(.black.opacity(0.47), in: Capsule()).padding(11)
                        }
                    VStack(alignment: .leading, spacing: 12) {
                        titleBlock(vm, compact: false).padding(.trailing, 24)
                        hardware(vm)
                    }.padding(.horizontal, 16).padding(.vertical, 14)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open \(vm.Name)")
            .overlay(alignment: .bottomTrailing) {
                FavoriteButton(vm: vm).padding(.trailing, 12).padding(.bottom, 51)
            }
            Divider().padding(.horizontal, 15)
            HStack(spacing: 4) {
                VMStateBadge(vm: vm)
                Spacer(minLength: 1)
                controls(vm)
            }.padding(.horizontal, 14).padding(.vertical, 11)
        }
        .background(Color(nsColor: .controlBackgroundColor), in: shape).clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.09)))
        .shadow(color: .black.opacity(0.045), radius: 4, y: 2)
    }

    private func line(_ vm: VM, compact: Bool) -> some View {
        HStack(spacing: 10) {
            Button { select(vm) } label: {
                HStack(spacing: 13) {
                    if !compact || store.preferences.machines[vm.key]?.artworkID != nil {
                        poster(vm).frame(width: compact ? 44 : 68, height: compact ? 34 : 42)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        titleBlock(vm, compact: true)
                        if compact { hardware(vm) }
                    }
                    Spacer(minLength: 0)
                    if !compact { hardware(vm).fixedSize() }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Open \(vm.Name)")
            FavoriteButton(vm: vm)
            VMStateBadge(vm: vm).frame(width: 86, alignment: .leading)
            controls(vm).frame(width: 169, alignment: .trailing)
        }.padding(.horizontal, 14).padding(.vertical, 13)
    }
}
