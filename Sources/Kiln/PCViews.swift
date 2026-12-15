import SwiftUI
import UniformTypeIdentifiers

struct PCSystemPicker: View {
    @Binding var pc: EmulatedPC
    let problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ForEach(EmulatedPC.System.allCases, id: \.self) { system in
                    let selected = pc.system == system
                    Button {
                        pc.system = system
                    } label: {
                        VStack(spacing: 0) {
                            GuestLandscape(artwork: system == .linux ? .desert : system == .windows ? .aurora : .orbit)
                                .aspectRatio(2.15, contentMode: .fit).clipped()
                            HStack {
                                Text(system.rawValue).fontWeight(.semibold)
                                Spacer()
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? LibraryTheme.berry : .secondary)
                            }.padding(12)
                        }
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? LibraryTheme.berry : .secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                Label("Full PC emulation", systemImage: "cpu").font(.headline)
                Text("Choose this for an Intel operating system. QEMU translates the entire PC, so booting and installing will take longer. For Intel apps on ARM, choose Virtualize.")
                Text(pc.system == .windows ? "For Windows installers that work without TPM or Secure Boot." : "Bring an x86-64 ISO. macOS requires Virtualize.")
                    .foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true).padding(16).modifier(LibraryGlassSurface())
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").textSelection(.enabled)
            }
        }
    }
}

struct PCSettingsForm: View {
    @Binding var pc: EmulatedPC
    let creating: Bool
    var running = false
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if creating {
                TextField("VM name", text: $pc.name).textFieldStyle(.roundedBorder).controlSize(.large)
            }
            HStack(spacing: 12) {
                Image(systemName: "opticaldisc").font(.system(size: 26)).foregroundStyle(LibraryTheme.violet)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pc.iso.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Drop an x86-64 ISO here")
                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(pc.iso ?? "")
                    Text(pc.iso == nil ? "Optional · You can attach one later." : "Read only · Eject after installation.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if pc.iso != nil {
                    Button { pc.iso = nil } label: { Image(systemName: "eject.fill") }
                        .help("Eject installer").accessibilityLabel("Eject installer")
                }
                Button(pc.iso == nil ? "Choose ISO…" : "Change…") {
                    let panel = NSOpenPanel()
                    if let iso = UTType(filenameExtension: "iso") { panel.allowedContentTypes = [iso] }
                    if panel.runModal() == .OK { pc.iso = panel.url?.path }
                }
            }.padding(15).background(Color.accentColor.opacity(targeted ? 0.14 : 0.04), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.accentColor.opacity(targeted ? 1 : 0.4), style: StrokeStyle(lineWidth: 1, dash: [5])))
                .dropDestination(for: URL.self) { urls, _ in
                    guard urls.count == 1, let url = urls.first, url.isFileURL, url.pathExtension.lowercased() == "iso" else { return false }
                    pc.iso = url.path
                    return true
                } isTargeted: { targeted = $0 }
            HStack(spacing: 16) {
                Stepper("\(pc.cpu) CPUs", value: $pc.cpu, in: 1...16).fixedSize()
                Picker("Memory", selection: $pc.memory) {
                    ForEach([512,1024,2048,4096,8192,16384,32768], id: \.self) { ram in
                        Text(ram < 1024 ? "\(ram) MB" : "\(ram / 1024) GB").tag(ram)
                    }
                }
                if creating {
                    Picker("Disk", selection: $pc.diskGB) {
                        ForEach([16,32,64,128,256,512,1024], id: \.self) { size in Text("\(size) GB").tag(size) }
                    }
                }
            }
            if creating {
                Picker("Firmware", selection: $pc.firmware) {
                    ForEach(EmulatedPC.Firmware.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Text("The disk grows as you use it. Choose Legacy BIOS only for older installers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Share this Mac’s internet connection (NAT)", isOn: $pc.network)
            if !creating {
                ForwardEditor(ports: Binding(get: { pc.forwards ?? [] }, set: { pc.forwards = $0.isEmpty ? nil : $0 }),
                              enabled: pc.network, running: running)
            }
        }
    }
}

struct PCDetailView<Actions: View>: View {
    @EnvironmentObject private var store: LibraryStore
    let vm: VM
    let pc: EmulatedPC
    let stop: () -> Void
    @ViewBuilder let actions: () -> Actions
    @State private var draft: EmulatedPC?
    @State private var original: EmulatedPC?

    var body: some View {
        let current = draft ?? pc
        let starting = !vm.Running && store.pcProcesses[pc.id] != nil
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Button { store.artworkVM = vm } label: {
                    MachineArtwork(name: pc.key).frame(height: 154).clipped()
                        .overlay(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom))
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(pc.name).font(.system(size: 26, weight: .bold, design: .rounded)).lineLimit(1)
                                Text("\(pc.system.rawValue)  ·  x86-64  ·  QEMU").fontWeight(.medium)
                            }.foregroundStyle(.white).padding(18)
                        }.clipShape(RoundedRectangle(cornerRadius: 20))
                }.buttonStyle(.plain).help("Change artwork…").accessibilityLabel("Change artwork for \(pc.name)")
                if let origin = store.preferences.machines[vm.key]?.snapshot { SnapshotLink(vm: vm, origin: origin) }
                HStack {
                    VMStateBadge(vm: vm)
                    FavoriteButton(vm: vm)
                    Spacer()
                    Menu("More", content: actions).fixedSize()
                    if vm.Running { Button("Stop…", action: stop) }
                    Button {
                        if vm.Running { store.connect(vm) } else { store.start(vm) }
                    } label: {
                        Label(vm.Running ? "Show Display" : starting ? "Starting…" : "Start", systemImage: vm.Running ? "display" : "play.fill")
                    }.buttonStyle(.borderedProminent).disabled(starting || (!vm.Running && (current != pc || pc.problem != nil || store.pcStorage.setupMessage != nil)))
                }
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Hardware").font(.title3.weight(.semibold))
                        Spacer()
                        Text("\(pc.firmware.rawValue)  ·  \(pc.diskGB) GB QCOW2").foregroundStyle(.secondary)
                    }
                    PCSettingsForm(pc: Binding(get: { draft ?? pc }, set: { value in
                        if draft == nil { original = pc }
                        draft = value
                    }), creating: false, running: vm.Running)
                        .disabled(vm.Running || starting)
                    if let message = current.problem ?? store.pcStorage.setupMessage {
                        Label(message, systemImage: "exclamationmark.triangle").textSelection(.enabled)
                    } else if vm.Running {
                        Text("Shut down inside the guest before changing hardware or ejecting the ISO.").foregroundStyle(.secondary)
                    }
                    if current != pc {
                        if original != pc { Text("Settings changed elsewhere. Revert to load the latest version.").foregroundStyle(.secondary) }
                        HStack {
                            Button("Revert") { draft = nil; original = nil }
                            Spacer()
                            Button("Save Changes") { store.savePC(current); if store.pcs[pc.key] == current { draft = nil } }
                                .buttonStyle(.borderedProminent).disabled(original != pc || current.problem != nil || vm.Running || starting)
                        }
                    }
                }.padding(20).modifier(LibraryGlassSurface())
            }.frame(maxWidth: 820).padding(24).frame(maxWidth: .infinity)
        }.background(LibraryBackdrop())
            .onChange(of: pc) { _ in
                if draft == original || draft == pc { draft = nil; original = nil }
            }
    }
}
