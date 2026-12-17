import AppKit
import SwiftUI

enum ContainerRuntime {
    static var executable: URL {
        let environment = ProcessInfo.processInfo.environment
        if let helper = [environment["KILN_CONTAINER_HELPER"], environment["TART_CONTAINER_HELPER"]]
            .compactMap({ $0 }).first(where: { !$0.isEmpty }) {
            return URL(fileURLWithPath: helper)
        }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/KilnContainers")
    }

    static var problem: String? {
        guard #available(macOS 26, *) else { return "Containers require macOS 26 or later on Apple silicon." }
        #if !arch(arm64)
        return "Containers require Apple silicon."
        #else
        let linux = executable.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Linux")
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              ["vmlinux", "vminit.tar.gz"].allSatisfy({ FileManager.default.isReadableFile(atPath: linux.appendingPathComponent($0).path) })
        else { return "The bundled Linux runtime is missing. Build the full app with scripts/build-app.sh." }
        return nil
        #endif
    }

    static func process(_ args: [String]) throws -> Process {
        if let problem { throw ContainerIssue(problem) }
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        return process
    }

    static func images(_ args: [String]) throws -> [ContainerImage] {
        let result = try output(args)
        return result.isEmpty ? [] : try JSONDecoder().decode([ContainerImage].self, from: result)
    }

    static func approveSecret(_ id: UUID) throws {
        guard executable == Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/KilnContainers") else {
            throw ContainerIssue("Use the bundled container runtime for Keychain approval.")
        }
        _ = try output(["authorize-secret", id.uuidString])
    }

    static func installRosetta() throws {
        _ = try output(["install-rosetta"])
    }

    static func tags(_ repository: String) throws -> [String] {
        try JSONDecoder().decode([String].self, from: output(["tags", repository]))
    }

    private static func output(_ args: [String]) throws -> Data {
        let process = try process(args)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ContainerIssue(String(decoding: result.suffix(900), as: UTF8.self))
        }
        return result
    }

    @discardableResult static func start(_ spec: ContainerSpec) throws -> Process {
        let paths = ContainerPaths.standard
        if let issue = spec.problem { throw ContainerIssue(issue) }
        guard try paths.read(spec.id) == spec else { throw ContainerIssue("Settings changed. Refresh the library before starting.") }
        try PortBinding.checkAvailable(PortBinding.plan(spec.ports))
        let task = try process(["run", spec.id.uuidString])
        guard !ContainerLock.held(paths.lockFile(spec.id)) else { throw ContainerIssue("Already running.") }
        let diagnostic = paths.folder(spec.id).appendingPathComponent("runtime.log")
        try Data().write(to: diagnostic, options: .atomic)
        let output = try FileHandle(forWritingTo: diagnostic)
        defer { try? output.close() }
        task.standardOutput = output
        task.standardError = output
        try task.run()
        return task
    }

    static func stop(_ id: UUID) throws {
        let paths = ContainerPaths.standard
        guard ContainerLock.held(paths.lockFile(id)) else { return }
        try Data().write(to: paths.stopFile(id), options: .atomic)
    }

    static func terminalScript(_ id: UUID, helper: URL = executable) -> String {
        let escaped = helper.path.replacingOccurrences(of: "'", with: "'\\''")
        return "#!/bin/sh\nexec '\(escaped)' shell '\(id.uuidString)'\n"
    }

    @MainActor static func openShell(_ id: UUID) throws {
        let folder = ContainerPaths.standard.folder(id)
        let script = folder.appendingPathComponent("Shell.command")
        try Data(terminalScript(id).utf8).write(to: script, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw ContainerIssue("Terminal.app is unavailable.")
        }
        NSWorkspace.shared.open([script], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
    }
}

struct ContainerItem: Identifiable, Equatable {
    let spec: ContainerSpec
    let status: ContainerStatus
    var disk: ContainerArchitecture?
    var architecture: ContainerArchitecture { disk ?? spec.preference }
    var id: UUID { spec.id }
    var searchTerms: String {
        let ports = spec.ports.map { "\($0.host) \($0.guest)" }.joined(separator: " ")
        return "\(spec.name) \(spec.image) \(architecture.searchTerms) \(status.phase.rawValue) \(status.ip ?? "") \(ports)"
    }
}

enum ContainerRecipe: String, CaseIterable, Identifiable {
    case web = "Web server", shell = "Linux shell", valkey = "Valkey", redis = "Redis", custom = "Custom image"
    var id: Self { self }
    var icon: String {
        switch self {
        case .web: return "globe"
        case .shell: return "terminal"
        case .valkey, .redis: return "square.3.layers.3d"
        case .custom: return "shippingbox"
        }
    }
    var color: Color {
        switch self {
        case .web: return .blue
        case .shell: return LibraryTheme.mint
        case .valkey: return .teal
        case .redis: return LibraryTheme.berry
        case .custom: return LibraryTheme.violet
        }
    }
    var spec: ContainerSpec {
        switch self {
        case .web: return .init(name: "web", image: "nginx:alpine", ports: [.init(host: 8080, guest: 80)])
        case .shell: return .init(name: "alpine", image: "alpine:3.22", command: ["sleep", "infinity"], cpus: 1, memory: 256)
        case .valkey: return .init(name: "valkey", image: "valkey/valkey:9-alpine", ports: [.init(host: 6379, guest: 6379)])
        case .redis: return .init(name: "redis", image: "redis:7-alpine", ports: [.init(host: 6379, guest: 6379)])
        case .custom: return .init(name: "", image: "")
        }
    }
    static func identify(_ image: String) -> Self {
        let basename = image.split(separator: "/").last?.split(separator: ":").first
        switch basename {
        case "nginx": return .web
        case "alpine": return .shell
        case "valkey": return .valkey
        case "redis": return .redis
        default: return .custom
        }
    }
}

@MainActor
final class ContainerDesk: ObservableObject {
    @Published var items: [ContainerItem] = []
    @Published var buildMessage: String?
    @Published var building = false
    @Published var images: [ContainerImage] = []
    @Published var selection: UUID?
    @Published var editor: ContainerSpec?
    enum Page: String, CaseIterable {
        case workloads = "containers", images = "catalog", builds
        var title: String { self == .workloads ? "Workloads" : StudioTool.find(route)?.title ?? rawValue }
        var icon: String { StudioTool.find(route)?.icon ?? "cube" }
        var route: String { rawValue }
    }
    @Published var historyRevision = 0
    @Published var buildRequest = 0
    func requestBuild() {
        guard !building, page == .builds else { return }
        buildRequest += 1
    }
    // Page changes clear the previous view's query. Preserve an explicit palette selection once.
    private var pendingDigest: String?
    func revealImage(digest: String) -> String {
        pendingDigest = page == .images ? nil : digest
        page = .images
        return digest
    }
    func consumeSearch(for page: Page) -> String {
        defer { pendingDigest = nil }
        return page == .images ? pendingDigest ?? "" : ""
    }
    @Published var page = Page.workloads
    var showImages: Bool {
        get { page == .images }
        set { page = newValue ? .images : .workloads }
    }
    func useBuild(_ reference: String, arch: String, start: Bool) throws {
        let slug = String(reference.split(separator: "/").last?.prefix { $0 != ":" } ?? "image")
            .replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression)
        let name = String(slug.prefix(45)) + "-" + String(UUID().uuidString.prefix(6)).lowercased()
        let spec = ContainerSpec(name: name, image: reference, architecture: ContainerArchitecture(rawValue: arch))
        if start { try save(spec, start: true) } else { new(spec) }
    }
    @Published var error: String?
    @Published var operation: String?
    @Published var pending: Set<UUID> = []
    struct Upgrade: Identifiable {
        let item: ContainerItem
        let current, latest: String
        var id: UUID { item.id }
    }
    @Published var upgrade: Upgrade?

    func checkUpdate(_ item: ContainerItem) {
        guard !loading else { return }
        loading = true
        operation = "Checking " + item.spec.image
        Task {
            defer {
                operation = nil
                loading = false
                if !queued.isEmpty { library(queued.removeFirst()) }
            }
            do {
                let result = try await Task.detached {
                    try ContainerRuntime.images(["update-check", item.id.uuidString, item.architecture.rawValue])
                }.value
                guard result.count == 2 else { throw ContainerIssue("Could not compare image manifests.") }
                upgrade = Upgrade(item: item, current: result[0].digest, latest: result[1].digest)
            } catch { self.error = error.localizedDescription }
        }
    }

    @Published var removal: ContainerItem?
    @Published var forget: ContainerImage?
    private var scanning = false
    private var revision = 0
    @Published private(set) var loading = false
    private var queued: [[String]] = []
    private let paths = ContainerPaths.standard
    var selected: ContainerItem? { items.first { $0.id == selection } }
    var running: Int { items.filter { $0.status.phase == .running }.count }

    func refresh() async {
        guard !scanning else { return }
        scanning = true
        let before = revision
        defer { scanning = false }
        let paths = paths
        let updated = await Task.detached(priority: .utility) {
            let folders = (try? FileManager.default.contentsOfDirectory(at: paths.machines, includingPropertiesForKeys: nil)) ?? []
            return folders.compactMap { folder -> ContainerItem? in
                guard let id = UUID(uuidString: folder.lastPathComponent), id != ContainerSpec.registryID,
                      !FileManager.default.fileExists(atPath: folder.appendingPathComponent("ci-owner").path),
                      let spec = try? paths.read(id) else { return nil }
                return ContainerItem(spec: spec, status: paths.status(id), disk: try? paths.diskArchitecture(id))
            }.sorted { $0.spec.name.localizedStandardCompare($1.spec.name) == .orderedAscending }
        }.value
        guard before == revision else { return }
        if items != updated { items = updated }
        if selected == nil { selection = updated.first?.id }
    }

    func library(_ arguments: [String] = ["list"]) {
        guard ContainerRuntime.problem == nil else { return }
        if loading {
            if arguments != ["list"] || !queued.contains(arguments) { queued.append(arguments) }
            return
        }
        loading = true
        if arguments[0] != "list" { operation = arguments[0] == "pull" ? "Pulling \(arguments[1])…" : "Removing image…" }
        Task {
            do {
                let result = try await Task.detached { try ContainerRuntime.images(arguments) }.value
                if images != result { images = result }
            } catch { self.error = error.localizedDescription }
            operation = nil
            loading = false
            if !queued.isEmpty { library(queued.removeFirst()) }
        }
    }

    func matches(_ search: String) -> [ContainerItem] {
        guard !search.isEmpty else { return items }
        return items.filter { $0.searchTerms.containsSearchTerms(search) }
    }

    func reconcileSelection(_ search: String) {
        guard page == .workloads else { return }
        let visible = matches(search)
        if !visible.contains(where: { $0.id == selection }) { selection = visible.first?.id }
    }

    func new(_ value: ContainerSpec) {
        var spec = value
        var number = 1
        while items.contains(where: { $0.spec.name == spec.name }) {
            number += 1
            spec.name = "\(value.name)-\(number)"
        }
        editor = spec
    }

    func save(_ spec: ContainerSpec, start: Bool) throws {
        guard !items.contains(where: { $0.id != spec.id && $0.spec.name == spec.name }) else {
            throw ContainerIssue("Choose a unique container name.")
        }
        if start, let issue = ContainerRuntime.problem { throw ContainerIssue(issue) }
        try paths.save(spec)
        revision += 1
        let item = ContainerItem(spec: spec, status: paths.status(spec.id), disk: try? paths.diskArchitecture(spec.id))
        if let index = items.firstIndex(where: { $0.id == spec.id }) { items[index] = item }
        else { items.append(item) }
        showImages = false
        selection = spec.id
        if start { launch(spec) }
        Task { await refresh() }
    }

    func launch(_ spec: ContainerSpec) {
        guard pending.insert(spec.id).inserted else { return }
        Task {
            defer { pending.remove(spec.id) }
            do {
                let paths = paths
                try await Task.detached(priority: .userInitiated) {
                    let process = try ContainerRuntime.start(spec)
                    for _ in 0..<100 {
                        if ContainerLock.held(paths.lockFile(spec.id)) { return }
                        if !process.isRunning {
                            if process.terminationStatus != 0 {
                                throw ContainerIssue(paths.status(spec.id).message.nonempty ?? "Could not start the container. See runtime.log.")
                            }
                            return
                        }
                        try await Task.sleep(nanoseconds: 50_000_000)
                    }
                    throw ContainerIssue("Startup is taking longer than expected. Check the container log.")
                }.value
            } catch { self.error = error.localizedDescription }
            await refresh()
            library()
        }
    }

    func stop(_ item: ContainerItem, restart: Bool = false) {
        guard pending.insert(item.id).inserted else { return }
        Task {
            do {
                try ContainerRuntime.stop(item.id)
                for _ in 0..<100 where ContainerLock.held(paths.lockFile(item.id)) {
                    try await Task.sleep(nanoseconds: 150_000_000)
                }
                pending.remove(item.id)
                if restart && !ContainerLock.held(paths.lockFile(item.id)) { launch(item.spec) }
                else if ContainerLock.held(paths.lockFile(item.id)) { error = "Still stopping. Waiting for the current operation to finish." }
            } catch { pending.remove(item.id); self.error = error.localizedDescription }
            await refresh()
        }
    }

    func remove(_ item: ContainerItem) {
        guard pending.insert(item.id).inserted else { return }
        Task {
            defer { pending.remove(item.id) }
            do { _ = try await Task.detached { try ContainerRuntime.images(["remove", item.id.uuidString]) }.value }
            catch { self.error = error.localizedDescription }
            await refresh()
        }
    }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}
