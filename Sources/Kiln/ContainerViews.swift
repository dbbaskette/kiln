import SwiftUI
import AppKit

extension ContainerStatus.Phase {
    var tint: Color {
        switch self {
        case .running: return LibraryTheme.mint
        case .failed: return .red
        case .stopped: return .secondary
        default: return .orange
        }
    }
}

struct ContainerSidebar: View {
    @ObservedObject var desk: ContainerDesk
    let search: String
    let open: (String) -> Void
    var body: some View {
        let visible = desk.matches(desk.page != .workloads ? "" : search)
        VStack(spacing: 0) {
            ForEach(ContainerDesk.Page.allCases, id: \.self) { page in
                let selected = desk.page == page
                Button { desk.page = page } label: {
                    HStack {
                        Label(page.title, systemImage: page.icon)
                        Spacer()
                        if page == .images { Text("\(desk.images.count)").monospacedDigit() }
                        if page == .builds && desk.building { ProgressView().controlSize(.small) }
                    }.padding(.vertical, 8).padding(.horizontal, 11).contentShape(Rectangle())
                        .background(selected ? LibraryTheme.berry.opacity(0.12) : .clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(.plain).padding(.horizontal, 9).accessibilityAddTraits(selected ? .isSelected : [])
            }
            Divider().padding(.vertical, 8)
            Text("Saved containers").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 17).padding(.bottom, 5)
            if visible.isEmpty {
                Text(desk.page != .workloads ? "No saved containers." : search.isEmpty ? "Choose a starter to create a container." : "No matching containers.")
                    .font(.callout).foregroundStyle(.secondary).padding()
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(visible) { item in
                            let selected = desk.page == .workloads && desk.selection == item.id
                            Button {
                                desk.selection = item.id
                                desk.showImages = false
                            } label: {
                                HStack(spacing: 9) {
                                    RecipeIcon(recipe: .identify(item.spec.image), size: 31)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.spec.name).fontWeight(.medium)
                                        Text(item.spec.image).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
                                    }.lineLimit(1)
                                    Spacer()
                                    if item.architecture == .amd64 {
                                        Text("Intel").font(.caption2.weight(.semibold)).foregroundStyle(LibraryTheme.berry)
                                            .help("AMD64 via Rosetta")
                                    }
                                    Circle().fill(item.status.phase.tint).frame(width: 8, height: 8)
                                        .help(item.status.phase.rawValue.capitalized)
                                }.padding(9).contentShape(Rectangle())
                                    .background(selected ? LibraryTheme.berry.opacity(0.13) : .clear,
                                                in: RoundedRectangle(cornerRadius: 11))
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                                .accessibilityValue(item.status.phase.rawValue)
                        }
                    }.padding(.horizontal, 10)
                }
            }
            Divider()
            Menu {
                Button("Data services") { open("Data services") }
                Button("Compose Stacks") { open("stacks") }
                Button("Kubernetes") { open("kubernetes") }
                Button("Docker migration") { open("migration") }
                Button("Network & Ports") { open("network") }
            } label: {
                Label("Related tools", systemImage: "arrow.up.right")
            }.menuStyle(.borderlessButton).padding(12)
        }
    }
}

struct RecipeIcon: View {
    let recipe: ContainerRecipe
    var size: CGFloat = 42
    var body: some View {
        Image(systemName: recipe.icon).font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(recipe.color).frame(width: size, height: size)
            .background(recipe.color.opacity(0.13), in: RoundedRectangle(cornerRadius: size * 0.28))
    }
}

struct ContainerWorkspace: View {
    @ObservedObject var desk: ContainerDesk
    let search: String
    var preview = false
    var sampleLog = ""
    var sidebarVisible = true
    var published: [RegistryImage] = []
    let deploy: (ContainerImage) -> Void
    let useInKit: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reference = ""
    @State private var showBuilder = false
    @State private var rebuild: ImageBuildRecord?
    @State private var platform: ContainerArchitecture = .automatic
    @State private var tags: [String] = []
    @State private var browsing = false
    @State private var filterTag = ""
    @State private var loadingTags = false
    @State private var log = ""
    @State private var follow = true
    @State private var query = ""
    @State private var showLog = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let problem = ContainerRuntime.problem, !preview {
                    Link("Browse Docker Hub ↗",destination:URL(string:"https://hub.docker.com/")!)
                    Label(problem, systemImage: "info.circle").padding().modifier(LibraryGlassSurface())
                } else {
                    if let operation = desk.operation {
                        HStack { ProgressView().controlSize(.small); Text(operation).lineLimit(1) }
                    }
                    if desk.page == .builds {
                        ImageBuildHistory(desk: desk, query: search, preview: preview, deploy: deploy) { previous in
                            rebuild = previous
                            showBuilder = true
                        }
                    } else if desk.showImages { catalog }
                    else if let item = desk.selected, desk.matches(search).contains(where: { $0.id == item.id }) { detail(item) }
                    else if !search.isEmpty {
                        Label("No matching containers. Try a name, image, port or status.", systemImage: "magnifyingglass")
                            .foregroundStyle(.secondary).padding()
                    }
                    else { starters }
                }
            }.frame(maxWidth: 940, alignment: .leading).padding(24).frame(maxWidth: .infinity)
        }.background(LibraryBackdrop())
        .task {
            guard !preview else { return }
            desk.library()
            while !Task.isCancelled {
                await desk.refresh()
                let idle = desk.running == 0 && desk.pending.isEmpty
                try? await Task.sleep(nanoseconds: scenePhase == .active ? (idle ? 4_000_000_000 : 1_000_000_000) : 12_000_000_000)
            }
        }
        .onChange(of: desk.matches(search).map(\.id)) { _ in desk.reconcileSelection(search) }
        .onChange(of: desk.selection) { _ in desk.reconcileSelection(search) }
        .onChange(of: search) { _ in desk.reconcileSelection(search) }
        .onChange(of: desk.page) { _ in desk.reconcileSelection("") }
        .task(id: desk.selection) {
            guard !preview, let id = desk.selection else { log = sampleLog; return }
            log = ""
            query = ""
            follow = true
            showLog = true
            while !Task.isCancelled {
                if desk.page == .workloads && showLog {
                    let tail = await Task.detached(priority: .utility) { ContainerPaths.standard.tail(id) }.value
                    if !Task.isCancelled && log != tail { log = tail }
                }
                try? await Task.sleep(nanoseconds: scenePhase == .active && desk.selected?.status.phase == .running ? 800_000_000 : 4_000_000_000)
            }
        }
        .alert("Container image", isPresented: Binding(get: { desk.upgrade != nil }, set: { if !$0 { desk.upgrade = nil } }), presenting: desk.upgrade) { change in
            if change.current != change.latest {
                Button("Prepare replacement…") {
                    var spec = change.item.spec
                    spec.id = UUID()
                    spec.architecture = change.item.architecture
                    spec.secretBindings = nil
                    spec.secretContext = nil
                    spec.mounts = []
                    spec.environment = []
                    spec.ports = []
                    spec.sharedPackages = false
                    desk.new(spec)
                }
            }
            Button("Close", role: .cancel) {}
        } message: { change in
            Text(change.current == change.latest ? "Your pinned image is current." :
                 "Current \(change.current)\nDownloaded \(change.latest)\nReview a new disk without copying ports, secrets, environment or mounts. Keep the original for rollback.")
        }
        .onChange(of: desk.buildRequest) { _ in
            guard desk.page == .builds, !preview else { return }
            rebuild = nil
            showBuilder = true
        }
        .sheet(isPresented: $showBuilder) { ImageBuilderSheet(desk: desk, previous: rebuild) }
        .sheet(item: $desk.editor) { spec in ContainerEditor(desk: desk, initial: spec) }
        .alert("Container operation failed", isPresented: Binding(get: { desk.error != nil }, set: { if !$0 { desk.error = nil } })) {
            Button("OK") { desk.error = nil }
        } message: { Text(desk.error ?? "") }
        .alert("Delete container and disk?", isPresented: Binding(get: { desk.removal != nil }, set: { if !$0 { desk.removal = nil } }), presenting: desk.removal) { item in
            Button("Delete", role: .destructive) { desk.remove(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("Permanently delete \(item.spec.name), its Linux filesystem and logs? Mounted Mac folders and downloaded images stay intact.")
        }
        .alert("Remove local image?", isPresented: Binding(get: { desk.forget != nil }, set: { if !$0 { desk.forget = nil } }), presenting: desk.forget) { image in
            Button("Remove", role: .destructive) { desk.library(["forget", image.reference, image.architecture.rawValue]) }
            Button("Cancel", role: .cancel) {}
        } message: { image in Text("Remove the \(image.architecture.title) copy of \(image.reference)? Existing container disks keep their pinned layers.") }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(desk.page.title).font(.system(size: 26, weight: .bold, design: .rounded))
                Text(desk.page == .builds ? "Local images and build history" :
                     desk.page == .images ? "Browse images and pull from a registry" :
                     "\(desk.running) running  ·  \(desk.items.count) total  ·  Apple Containerization")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !sidebarVisible {
                Picker("View", selection: $desk.page) {
                    ForEach(ContainerDesk.Page.allCases, id: \.self) { page in
                        Label(page.title, systemImage: page.icon).tag(page)
                    }
                }.labelsHidden().fixedSize()
            }
        }
    }

    private var starters: some View {
        VStack(alignment: .leading, spacing: 20) {
            GuestLandscape(artwork: .harbor).frame(height: 176).clipped()
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Start a local service").font(.system(size: 24, weight: .bold, design: .rounded))
                        Text("Standalone container · review storage and Mac ports before starting.")
                    }.foregroundStyle(.white).padding(22)
                }.clipShape(RoundedRectangle(cornerRadius: 20))
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 12) {
                ForEach(ContainerRecipe.allCases) { recipe in
                    Button { desk.new(recipe.spec) } label: {
                        HStack(spacing: 12) {
                            RecipeIcon(recipe: recipe)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(recipe.rawValue).font(.headline)
                                Text(recipe == .custom ? "Enter an OCI reference" : recipe.spec.image)
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "plus.circle").foregroundStyle(.secondary)
                        }.padding(17).modifier(LibraryGlassSurface())
                    }.buttonStyle(.plain)
                }
            }
            Label("Each container gets a private Linux disk. Stop it when you’re done to release its memory.", systemImage: "internaldrive")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if desk.building { ProgressView().controlSize(.small) }
                else { Image(systemName: "shippingbox.fill").foregroundStyle(LibraryTheme.berry) }
                Text(desk.buildMessage ?? "Build with Buildpacks, a Dockerfile, Compose or a script")
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                Button("Build Image…") { rebuild = nil; showBuilder = true }.disabled(desk.building || preview)
                Button { desk.library() } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(desk.loading).help("Refresh local images")
            }.padding(14).modifier(LibraryGlassSurface())
            HStack {
                TextField("alpine:3.22 or ghcr.io/owner/image:tag", text: $reference)
                    .textFieldStyle(.roundedBorder).controlSize(.large)
                    .onSubmit { if !desk.loading { pull() } }
                Button(loadingTags ? "Finding tags…" : "Browse Tags") { browse() }
                    .controlSize(.large).disabled(loadingTags || reference.trimmingCharacters(in: .whitespaces).isEmpty)
                    .popover(isPresented: $browsing) { tagPicker }
                Button("Pull Image", action: pull).buttonStyle(LibraryPrimaryButtonStyle()).controlSize(.large)
                    .disabled(desk.loading || reference.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            RegistryShelf(reference:$reference, useInKit:useInKit) { image in
                var spec = ContainerRecipe.identify(image).spec
                spec.image = image
                spec.architecture = platform
                if spec.name.isEmpty { spec.name = String(image.prefix { $0 != ":" }) }
                desk.new(spec)
            }
            ImagePlatformCheck(reference:reference)
            PlatformPicker(choice: $platform).padding(15).modifier(LibraryGlassSurface())
            let registryMatches = published.filter {
                ("registry " + $0.reference + " " + ($0.digest ?? "")).containsSearchTerms(search)
            }
            if !registryMatches.isEmpty {
                Text("Local registry").font(.title3.bold())
                ForEach(registryMatches) { image in
                    HStack {
                        Label(image.reference, systemImage: "externaldrive.connected.to.line.below")
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        Button("Pull") { desk.library(["pull", image.reference, platform.rawValue]) }.disabled(desk.loading)
                    }.padding(14).modifier(LibraryGlassSurface())
                }
            }
            if desk.images.isEmpty && published.isEmpty && !desk.loading {
                Label("Pull an image above, or create a container from a preset.", systemImage: "shippingbox")
                    .foregroundStyle(.secondary).padding(16).modifier(LibraryGlassSurface())
            }
            let matches = desk.images.filter {
                [$0.reference, $0.digest, $0.architecture.searchTerms, "local"].joined(separator: " ").containsSearchTerms(search)
            }
            if !matches.isEmpty {
                Text("On this Mac").font(.title3.bold()).padding(.top, 4)
            } else if registryMatches.isEmpty && (!desk.images.isEmpty || !published.isEmpty) {
                Text("No matching images.").foregroundStyle(.secondary)
            }
            ForEach(matches) { image in
                HStack(spacing: 12) {
                    RecipeIcon(recipe: .identify(image.reference))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(image.reference).font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Text("\(ByteCountFormatter.string(fromByteCount: image.bytes, countStyle: .file))  ·  \(image.digest.prefix(19))")
                            .font(.caption.monospaced()).foregroundStyle(.secondary).help(image.digest)
                        if !image.command.isEmpty {
                            Text(image.command.joined(separator: " ")).foregroundStyle(.secondary).lineLimit(1).font(.caption)
                        }
                    }
                    Spacer()
                    if image.reference.hasPrefix("localhost/kiln-build/") {
                        Label("Local build", systemImage: "hammer.fill").font(.caption).foregroundStyle(LibraryTheme.berry)
                    }
                    PlatformBadge(architecture: image.architecture, compact: true)
                    Menu {
                        if image.reference.hasPrefix("localhost/kiln-build/") {
                            Button("Deploy to Kubernetes…") { deploy(image) }
                        }
                        Button("Copy image reference") { copy(image.reference) }
                        Button("Add to development kit…") {
                            useInKit(image.reference)
                        }
                        Button("Copy manifest digest") { copy(image.digest) }
                        if !image.reference.hasPrefix("localhost/kiln-build/") {
                            Button("Pull again") { desk.library(["pull", image.reference, image.architecture.rawValue]) }.disabled(desk.loading)
                        }
                        Divider()
                        Button("Remove…", role: .destructive) { desk.forget = image }.disabled(desk.loading)
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                    Button("Run…") {
                        var spec = ContainerRecipe.identify(image.reference).spec
                        spec.image = image.reference
                        spec.architecture = image.architecture
                        if spec.name.isEmpty { spec.name = String(image.reference.split(separator: "/").last?.prefix { $0 != ":" && $0 != "@" } ?? "") }
                        desk.new(spec)
                    }
                }.padding(16).modifier(LibraryGlassSurface())
            }
        }
    }

    private func browse() {
        let input = reference
        loadingTags = true
        Task {
            defer { loadingTags = false }
            do {
                let result = try await Task.detached { try ContainerRuntime.tags(input) }.value
                guard reference == input else { return }
                tags = result.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
                filterTag = ""
                browsing = true
            } catch { desk.error = error.localizedDescription }
        }
    }

    private var tagPicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a tag").font(.headline)
            TextField("Filter \(tags.count) tags", text: $filterTag).textFieldStyle(.roundedBorder)
            ScrollView {
                let matches = tags.filter { filterTag.isEmpty || $0.localizedCaseInsensitiveContains(filterTag) }
                if matches.isEmpty { Text("No matching tags.").foregroundStyle(.secondary) }
                LazyVStack(spacing: 4) {
                    ForEach(matches, id: \.self) { ref in
                        Button {
                            reference = ref
                            browsing = false
                        } label: {
                            HStack {
                                Text(String(ref.split(separator: ":").last ?? "")).monospaced().lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.left").foregroundStyle(.secondary)
                            }.padding(7).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.padding(16).frame(width: 340, height: 340)
    }

    private func pull() {
        let ref = ContainerSpec.reference(reference)
        guard !ref.isEmpty else { return }
        desk.library(["pull", ref, platform.rawValue])
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func cover(_ image: String) -> GuestArtwork {
        switch ContainerRecipe.identify(image) {
        case .web: return .harbor
        case .valkey, .redis: return .desert
        case .shell: return .alpine
        case .custom: return .orbit
        }
    }

    private func detail(_ item: ContainerItem) -> some View {
        let spec = item.spec, status = item.status
        let active = status.phase.active, running = status.phase == .running
        let busy = desk.pending.contains(item.id)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(spec.name).font(.system(size: 26, weight: .bold, design: .rounded))
                    Text(spec.image).font(.callout).foregroundStyle(.white.opacity(0.88)).textSelection(.enabled)
                    PlatformBadge(architecture: item.architecture)
                        .padding(.top, 4)
                }.foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                HStack(spacing: 9) {
                    Button {
                        do { try ContainerRuntime.openShell(item.id) }
                        catch { desk.error = error.localizedDescription }
                    } label: { Label("Terminal", systemImage: "terminal").padding(.horizontal, 6).padding(.vertical, 5) }
                        .buttonStyle(.plain).foregroundStyle(.white)
                        .opacity(running && !busy ? 1 : 0.55)
                        .disabled(!running || busy).help("Open an interactive /bin/sh session in Terminal")
                    Menu {
                        Button("Edit…") { desk.editor = spec }.disabled(active || busy)
                        Button("Restart") { desk.stop(item, restart: true) }.disabled(!running || busy)
                        if !spec.image.hasPrefix("localhost/kiln-build/") {
                            Button("Pull and compare update…") { desk.checkUpdate(item) }
                                .disabled(item.disk == nil || busy || desk.loading)
                        }
                        Button("Duplicate Settings…") {
                            var copy = spec
                            copy.id = UUID()
                            copy.architecture = item.architecture
                            copy.ports = []
                            copy.mounts = []
                            copy.environment = []
                            copy.secretBindings=nil
                            copy.secretContext=nil
                            desk.new(copy)
                        }
                        Button("Show in Finder") { NSWorkspace.shared.open(ContainerPaths.standard.folder(item.id)) }
                        Divider()
                        Button("Delete…", role: .destructive) { desk.removal = item }.disabled(active || busy)
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                    Button {
                        if active { desk.stop(item) } else { desk.launch(spec) }
                    } label: {
                        Label(active ? "Stop" : "Start", systemImage: active ? "stop.fill" : "play.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(LibraryTheme.action, in: Capsule())
                    }.buttonStyle(.plain).disabled(busy || status.phase == .stopping)
                        .opacity(busy || status.phase == .stopping ? 0.6 : 1)
                }.padding(7).background(Color(red: 0.09, green: 0.07, blue: 0.22).opacity(0.94), in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 1))
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .background {
                ZStack {
                    let ink = Color(red: 0.09, green: 0.07, blue: 0.22)
                    ink
                    GuestLandscape(artwork: cover(spec.image))
                        .frame(maxWidth: 560)
                        .mask(LinearGradient(colors: [.clear, .black, .black, .black], startPoint: .leading, endPoint: .trailing))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    LinearGradient(colors: [ink, ink.opacity(0.76), .clear, .clear], startPoint: .leading, endPoint: .trailing)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .environment(\.colorScheme, .dark)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: item.id)
            HStack(spacing: 12) {
                Label(status.phase.rawValue.capitalized, systemImage: "circle.fill").foregroundStyle(status.phase.tint)
                if let ip = status.ip { Text(ip).textSelection(.enabled) }
                else if !spec.network { Text("Offline") }
                Spacer()
                Label(spec.cpus == 1 ? "1 CPU" : "\(spec.cpus) CPUs", systemImage: "cpu")
                Label("\(status.used.map { "\($0 / 1048576) / " } ?? "")\(spec.memory) MB", systemImage: "memorychip")
                    .help("Linux memory in use and configured limit")
                if let start = status.started { Text(start, style: .timer).monospacedDigit() }
            }.font(.callout).padding(15).modifier(LibraryGlassSurface())
            if item.architecture == .amd64 || (item.architecture == .automatic && status.phase == .failed) { RosettaSetup() }
            if !status.message.isEmpty {
                Text(status.message).foregroundStyle(status.phase == .failed ? Color.red : .secondary)
                    .textSelection(.enabled)
            }
            if !spec.ports.isEmpty || !spec.mounts.isEmpty {
                VStack(spacing: 10) {
                    if running {
                        ForEach(item.published) { endpoint in
                            EndpointActions(endpoint: endpoint, showGuest: true)
                        }
                    } else {
                        ForEach(spec.ports) { port in
                            HStack {
                                Label(port.scope.label, systemImage: port.scope == .mac ? "lock" : "network")
                                Spacer()
                                Text("\(String(port.host)) → \(String(port.guest))/tcp").monospacedDigit()
                            }
                        }
                    }
                    ForEach(spec.mounts) { mount in
                        HStack {
                            Label(mount.host, systemImage: "folder").lineLimit(1).truncationMode(.middle).help(mount.host)
                            Spacer()
                            Text("→  \(mount.guest)").textSelection(.enabled)
                            Text(mount.readOnly ? "Read only" : "Read & write").foregroundStyle(.secondary)
                        }
                    }
                }.padding(15).modifier(LibraryGlassSurface())
            }
            HStack {
                Picker("View", selection: $showLog) {
                    Text("Logs").tag(true)
                    Text("Configuration").tag(false)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if showLog {
                    TextField("Filter logs", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 162)
                    Toggle("Follow", isOn: $follow)
                    Button { copy(filteredLog) } label: { Image(systemName: "doc.on.doc") }.help("Copy displayed logs")
                }
            }
            if showLog {
                logPanel
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("Command", value: spec.command.isEmpty ? "Image default" : spec.command.joined(separator: " "))
                    if let bindings=spec.secretBindings,!bindings.isEmpty {
                        LabeledContent("Keychain secrets",value:bindings.map(\.key).joined(separator:", "))
                    }
                    LabeledContent("Environment keys", value: spec.environment.map { String($0.prefix { $0 != "=" }) }.joined(separator: ", "))
                    LabeledContent("Disk", value: "Persistent · EXT4")
                    LabeledContent("Image architecture") { PlatformBadge(architecture: item.architecture) }
                    LabeledContent("Guest kernel", value: "Linux 6.18.56 · ARM64")
                    Button("Edit Settings…") { desk.editor = spec }.disabled(active || busy)
                }.padding(18).modifier(LibraryGlassSurface())
            }
            Text("Containers keep running when the library closes. Stop releases memory and keeps the Linux disk.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var filteredLog: String {
        if query.isEmpty { return log }
        return log.components(separatedBy: .newlines).filter { $0.localizedCaseInsensitiveContains(query) }.joined(separator: "\n")
    }

    private var logPanel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(filteredLog.isEmpty ? (query.isEmpty ? "Waiting for output…" : "No matches") : filteredLog)
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .foregroundStyle(Color(white: 0.92)).frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(height: 1).id("end")
            }
            .onChange(of: filteredLog) { _ in if follow { proxy.scrollTo("end") } }
            .onChange(of: follow) { _ in if follow { proxy.scrollTo("end") } }
        }.padding(16).frame(height: 245)
            .background(Color(red: 0.075, green: 0.072, blue: 0.115), in: RoundedRectangle(cornerRadius: 15))
    }
}
