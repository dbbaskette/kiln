import AppKit
import SwiftUI

extension ContainerSpec {
    var commandText: String {
        command.map { word in
            if !word.isEmpty && !word.contains(where: { $0.isWhitespace || "'\"\\".contains($0) }) { return word }
            return "\"" + word.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }.joined(separator: " ")
    }
}

struct ContainerEditor: View {
    @ObservedObject var desk: ContainerDesk
    @Environment(\.dismiss) private var dismiss
    @State private var spec: ContainerSpec
    @State private var command: String
    @State private var environment: String
    @State private var page = 0
    @State private var error: String?
    private let existing: Bool
    private let disk: ContainerArchitecture?

    init(desk: ContainerDesk, initial: ContainerSpec) {
        self.desk = desk
        let item = desk.items.first { $0.id == initial.id }
        existing = item != nil
        disk = item?.disk
        _spec = State(initialValue: initial)
        _command = State(initialValue: initial.commandText)
        _environment = State(initialValue: initial.environment.joined(separator: "\n"))
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                RecipeIcon(recipe: .identify(spec.image), size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(existing ? "Edit container" : "New container").font(.title2.bold())
                    Text("Linux  ·  Persistent disk").foregroundStyle(.secondary)
                }
                Spacer()
                if !existing {
                    Menu("Use preset") {
                        ForEach(ContainerRecipe.allCases) { recipe in
                            Button {
                                var value = recipe.spec
                                var index = 1
                                while desk.items.contains(where: { $0.spec.name == value.name }) {
                                    index += 1
                                    value.name = "\(recipe.spec.name)-\(index)"
                                }
                                value.architecture = spec.architecture
                                spec = value
                                command = value.commandText
                                environment = ""
                                error = nil
                                page = 0
                            } label: { Label(recipe.rawValue, systemImage: recipe.icon) }
                        }
                    }.fixedSize().help("Replace settings with a starter configuration")
                }
            }.padding(.top, 22).padding(.horizontal, 24)
            Picker("Settings", selection: $page) {
                Text("General").tag(0)
                Text("Ports & folders").tag(1)
                Text("Environment").tag(2)
                Text("Secrets").tag(3)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 24)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch page {
                    case 0: general
                    case 1: sharing
                    case 2: variables
                    default:
                        SecretBindingsEditor(bindings:Binding(get:{spec.secretBindings ?? []},set:{spec.secretBindings=$0.isEmpty ? nil:$0}),
                           grant:.init(scope:"container",target:spec.id.uuidString,label:spec.name.isEmpty ? "New container":spec.name))
                           .padding(16).modifier(LibraryGlassSurface())
                        Text("Use Kiln Secrets to import, rotate or revoke secrets.").font(.callout).foregroundStyle(.secondary)
                    }
                }.textFieldStyle(.roundedBorder).padding(.horizontal, 24).padding(.vertical, 4)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal)
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { save(false) }
                Button { save(true) } label: {
                    Label(existing ? "Save & Start" : "Create & Start", systemImage: "play.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 15).padding(.vertical, 8)
                        .background(LibraryTheme.action, in: Capsule())
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 24).padding(.bottom, 20)
        }.frame(width: 630, height: 570).background(LibraryBackdrop())
    }

    @ViewBuilder private var general: some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("Name").fontWeight(.medium)
                    TextField("my-service", text: $spec.name)
                }
                GridRow {
                    Text("OCI image").fontWeight(.medium)
                    HStack {
                        TextField("nginx:alpine", text: $spec.image).disabled(disk != nil)
                        if disk == nil && !desk.images.isEmpty {
                            Menu("On this Mac") {
                                ForEach(desk.images) { image in
                                    Button("\(image.reference) · \(image.architecture.title)") {
                                        spec.image = image.reference
                                        spec.architecture = image.architecture
                                    }
                                }
                            }.fixedSize()
                        }
                    }
                }
            }
            if disk == nil {
                Text("Missing images download on first start. Short names use Docker Hub.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.padding(15).modifier(LibraryGlassSurface())
        Group {
            if let disk {
                VStack(alignment: .leading, spacing: 7) {
                    PlatformBadge(architecture: disk)
                    Text("Duplicate settings to use a different image or architecture on a new disk.")
                        .font(.callout).foregroundStyle(.secondary)
                    if disk == .amd64 { RosettaSetup() }
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment:.leading) {
                    PlatformPicker(choice: Binding(get: { spec.preference }, set: { spec.architecture = $0 }))
                    ImagePlatformCheck(reference:spec.image)
                }
            }
        }.padding(15).modifier(LibraryGlassSurface())
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Command").fontWeight(.medium)
                TextField("Use image defaults", text: $command).font(.body.monospaced())
            }
            Text("Overrides the entry point and arguments. Quote values that contain spaces.")
                .font(.callout).foregroundStyle(.secondary)
            Divider().padding(.vertical, 3)
            HStack {
                Stepper(spec.cpus == 1 ? "1 CPU core" : "\(spec.cpus) CPU cores", value: $spec.cpus, in: 1...16).fixedSize()
                Spacer()
                Picker("Memory", selection: $spec.memory) {
                    ForEach([256,512,1024,2048,4096,8192,16384,32768], id: \.self) { mb in
                        Text(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB").tag(mb)
                    }
                }.fixedSize()
            }
        }.padding(16).modifier(LibraryGlassSurface())
    }

    @ViewBuilder private var sharing: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("Networking", isOn: $spec.network).toggleStyle(.switch)
            }
            Toggle("Share public packages from this Mac", isOn: Binding(
                get: { spec.sharedPackages == true }, set: { spec.sharedPackages = $0 ? true : nil }
            )).disabled(spec.sharedPackages != true && (!spec.network || spec.secretBindings?.isEmpty == false))
            if spec.sharedPackages == true {
                Text("In a guest shell, run . /kiln-packages/setup.sh to use the Package Library for public dependencies.")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            ForwardEditor(ports: $spec.ports, enabled: spec.network)
            if spec.ports.contains(where: { $0.scope != .mac }) {
                Text("macOS may ask to allow incoming connections for KilnContainers. Sharing continues after Kiln quits until you stop this container.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(16).modifier(LibraryGlassSurface())
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Shared folders", systemImage: "folder").font(.headline)
                Spacer()
                Button("Add folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.allowsMultipleSelection = true
                    if panel.runModal() == .OK { add(panel.urls) }
                }
            }
            Text("Drop folders here. Writable mounts allow the container to change files on your Mac.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !spec.mounts.isEmpty {
                Text("Keep databases on the Linux disk. Mac folders may reject Linux ownership changes.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach($spec.mounts) { $mount in
                Divider()
                Text(mount.host).lineLimit(1).truncationMode(.middle).help(mount.host)
                HStack {
                    TextField("/workspace", text: $mount.guest)
                    Toggle("Read only", isOn: $mount.readOnly)
                    Button { let id = mount.id; spec.mounts.removeAll { $0.id == id } } label: { Image(systemName: "minus.circle") }.help("Remove folder")
                }
            }
        }.padding(16).modifier(LibraryGlassSurface())
            .dropDestination(for: URL.self) { urls, _ in
                let folders = urls.filter { LibraryDrop.folder([$0]) != nil }
                add(folders)
                return !folders.isEmpty
            }
    }

    private var variables: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Environment variables").font(.headline)
            Text("Enter one NAME=value per line. Values override image defaults.").foregroundStyle(.secondary)
            TextEditor(text: $environment).font(.body.monospaced()).frame(height: 205)
                .scrollContentBackground(.hidden).padding(8).background(.background, in: RoundedRectangle(cornerRadius: 9))
            let suspect=environment.split(separator:"\n").map{String($0.prefix{$0 != "="})}.filter{SecretBinding.sensitive($0)}
            if !suspect.isEmpty {
                Label("Possible credentials · "+suspect.joined(separator:", "), systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                Button("Use the Secrets tab instead") {page=3}.buttonStyle(.link)
            }
            Label("Saved as plain text on this Mac. Avoid storing secrets here.", systemImage: "lock.open")
                .foregroundStyle(.secondary)
        }.padding(16).modifier(LibraryGlassSurface())
    }

    private func add(_ urls: [URL]) {
        for folder in urls {
            spec.mounts.append(.init(host: folder.path, guest: "/mnt/" + folder.lastPathComponent))
        }
    }

    private func save(_ start: Bool) {
        do {
            spec.image = spec.image.trimmingCharacters(in: .whitespacesAndNewlines)
            spec.command = command.allSatisfy(\.isWhitespace) ? [] : try ArgumentTokenizer.parse(command, stripTart: false)
            spec.environment = environment.split(whereSeparator: \.isNewline).map(String.init)
            try desk.save(spec, start: start)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
