import Containerization
import ContainerizationOCI
import Darwin
import Virtualization
import Foundation

let paths = ContainerPaths.standard
let args = Array(CommandLine.arguments.dropFirst())

let pinPrefix = "localhost/tart-internal/"
let assets = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("Resources/Linux")
let mib = UInt64(1024 * 1024)

final class OutputLog: Writer, @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var handle: FileHandle
    private var size: UInt64
    private var filter = SecretFilter([])
    func protect(_ values:[String]) {
        filter=SecretFilter(values+values.map{Data($0.utf8).base64EncodedString()})
    }
    func finish() {
        lock.lock()
        defer {lock.unlock()}
        try? handle.write(contentsOf:filter.push(Data(),final:true))
    }
    init(_ url: URL) throws {
        self.url = url
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url, options: .atomic) }
        let handle = try FileHandle(forWritingTo: url)
        self.handle = handle
        self.size = try handle.seekToEnd()
    }
    func write(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        if size > 4 * mib {
            try handle.close()
            let backup = url.appendingPathExtension("1")
            if FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.removeItem(at: backup) }
            try FileManager.default.moveItem(at: url, to: backup)
            try Data().write(to: url, options: .atomic)
            handle = try FileHandle(forWritingTo: url)
            size = 0
        }
        let safe=filter.push(data)
        try handle.write(contentsOf: safe)
        size += UInt64(safe.count)
    }
    func close() {}
}

func pin(_ id: UUID) -> String { pinPrefix + id.uuidString.lowercased() + ":root" }

func imageLock() throws -> ContainerLock {
    try ContainerLock(paths.root.appendingPathComponent("images.lock"), wait: true)
}

func runtime(spec: ContainerSpec, log: OutputLog, packages: PackageSession?, delivery:SecretDelivery) async throws -> (LinuxContainer,ToolBridge?) {
    let id = spec.id
    let lock = try imageLock()
    defer { lock.unlock() }
    let initfs = paths.root.appendingPathComponent("vminit-0.60.0.ext4")
    if !FileManager.default.fileExists(atPath: initfs.path) {
        let temporary = initfs.appendingPathExtension("partial")
        if FileManager.default.fileExists(atPath: temporary.path) { try FileManager.default.removeItem(at: temporary) }
        try await EXT4Unpacker(capacityInBytes: 512 * mib).unpack(
            archive: assets.appendingPathComponent("vminit.tar.gz"), compression: .gzip, at: temporary)
        try FileManager.default.moveItem(at: temporary, to: initfs)
    }
    let rootfs = paths.disk(id)
    let image: Containerization.Image
    let arch: ContainerArchitecture
    if let disk = try paths.diskArchitecture(id) {
        arch = disk
        try arch.requireRuntime()
        image = try await storage(arch).get(reference: pin(id))
    } else {
        if FileManager.default.fileExists(atPath: paths.stopFile(id).path) { throw CancellationError() }
        try report(id, .init(phase: .pulling, message: spec.image))
        (image, arch) = try await fetch(spec.image, preference: spec.preference)
        try Task.checkCancellation()
        try report(id, .init(phase: .preparing, message: "Preparing \(arch.title) disk…"))
        let temporary = rootfs.appendingPathExtension("partial")
        defer { try? FileManager.default.removeItem(at: temporary) }
        if FileManager.default.fileExists(atPath: temporary.path) { try FileManager.default.removeItem(at: temporary) }
        _ = try await EXT4Unpacker(capacityInBytes: 4096 * mib).unpack(image, for: arch.platform, at: temporary)
        try Task.checkCancellation()
        _ = try await storage(arch).tag(existing: image.reference, new: pin(id))
        try Data(arch.rawValue.utf8).write(to: paths.platformFile(id), options: .atomic)
        try FileManager.default.moveItem(at: temporary, to: rootfs)
    }
    // ContainerManager.create(image:) hardcodes .current when reading the
    // image configuration. The kernel stays ARM even for an Intel rootfs.
    let process = try await image.config(for: arch.platform).config
    let vmm = VZVirtualMachineManager(
        kernel: Kernel(path: assets.appendingPathComponent("vmlinux"), platform: .linuxArm),
        initialFilesystem: .block(format: "ext4", source: initfs.path, destination: "/", options: ["ro"]),
        rosetta: arch == .amd64)
    let memory = UInt64(spec.memory) * mib
    let name = id.uuidString.lowercased()
    try log.write(Data("Linux \(arch.title) · \(arch == .amd64 ? "Rosetta" : "Native")\n".utf8))
    var bridge:ToolBridge?
    if !spec.registry, paths.root.path == ToolCatalog.root.deletingLastPathComponent().appendingPathComponent("Containers").path,
       !FileManager.default.fileExists(atPath:paths.folder(id).appendingPathComponent("ci-owner").path),
       FileManager.default.fileExists(atPath: ToolCatalog.root.appendingPathComponent("tools.json").path) {
        let descriptor = try await image.descriptor(for: arch.platform)
        bridge = try ToolBridge.open(["container:"+id.uuidString,"image:"+descriptor.digest],resources:assets.deletingLastPathComponent())
    }
    let tools = bridge
    let container = try LinuxContainer(name,
        rootfs: .block(format: "ext4", source: rootfs.path, destination: "/"), vmm: vmm,
        vm: VMResources(cpus: spec.cpus, memoryInBytes: memory + VMResources.guestMemoryOverhead)) { config in
        if let process { config.process = .init(from: process) }
        if spec.network {
            var network = try VmnetNetwork()
            guard let interface = try network.createInterface(name), let gateway = interface.ipv4Gateway else {
                throw ContainerIssue("Could not create a Linux network interface.")
            }
            config.interfaces = [interface]
            config.dns = .init(nameservers: [gateway.description])
        }
        if delivery.entries.isEmpty { config.bootLog = .file(path: paths.folder(id).appendingPathComponent("boot.log")) }
        config.cpus = spec.cpus
        config.memoryInBytes = memory
        config.hostname = spec.name
        config.hosts = .default
        if !spec.command.isEmpty { config.process.arguments = spec.command }
        guard !config.process.arguments.isEmpty else { throw ContainerIssue("This image needs a command.") }
        if config.process.workingDirectory.isEmpty { config.process.workingDirectory = "/" }
        config.process.stdout = log
        config.process.stderr = log
        for entry in spec.environment {
            let key = String(entry.prefix { $0 != "=" }) + "="
            config.process.environmentVariables.removeAll { $0.hasPrefix(key) }
            config.process.environmentVariables.append(entry)
        }
        delivery.apply(to:&config)
        if let packages {
            config.mounts.append(.share(source: packages.directory.path, destination: "/kiln-packages", options: ["ro"]))
        }
        if let tools {
            let target = "/studio-mcp"
            guard !spec.mounts.contains(where:{$0.guest == target || $0.guest.hasPrefix(target+"/")}) else {
                throw ContainerIssue("Keep /studio-mcp free for assigned MCP tools.")
            }
            config.mounts.append(.share(source:tools.directory.path,destination:target,options:[]))
        }
        for folder in spec.mounts {
            config.mounts.append(.share(source: folder.host, destination: folder.guest, options: folder.readOnly ? ["ro"] : []))
        }
        if spec.registry {
            config.sockets.append(.init(source: URL(fileURLWithPath: "/tmp/tart-registry.sock"),
                                         destination: URL(fileURLWithPath: paths.socket), direction: .outOf))
        }
    }
    return (container,tools)
}

func report(_ id: UUID, _ status: ContainerStatus) throws {
    try JSONEncoder().encode(status).write(to: paths.statusFile(id), options: .atomic)
}

func runContainer(_ id: UUID) async throws {
    let lease = try ContainerLock(paths.lockFile(id))
    defer { lease.unlock() }
    try? FileManager.default.removeItem(at: paths.stopFile(id))
    let log = try OutputLog(paths.logfile(id))
    defer {log.finish()}
    var protected=false
    do {
        let spec = try paths.read(id)
        if let issue = spec.problem { throw ContainerIssue(issue) }
        if spec.registry {
            guard spec == ContainerSpec.registry(at: paths.registry.appendingPathComponent("data")) else {
                throw ContainerIssue("Unexpected registry configuration.")
            }
        }
        try report(id, .init(phase: .preparing))
        try log.write(Data("\n— \(Date().formatted()) · \(spec.image) —\n".utf8))
        let delivery=try SecretDelivery(spec:spec,paths:paths)
        protected = !delivery.entries.isEmpty
        log.protect(delivery.entries.map{$0.1})
        let packages = spec.sharedPackages == true
            ? try PackageSession(resources: assets.deletingLastPathComponent()) : nil
        defer { packages?.close() }
        let preparation = Task { try await runtime(spec: spec, log: log, packages: packages, delivery: delivery) }
        let cancellation = Task {
            while !Task.isCancelled {
                if FileManager.default.fileExists(atPath: paths.stopFile(id).path) {
                    preparation.cancel()
                    return
                }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        defer { cancellation.cancel() }
        let (container, tools) = try await preparation.value
        defer {tools?.close()}
        cancellation.cancel()
        guard !FileManager.default.fileExists(atPath: paths.stopFile(id).path) else { throw CancellationError() }
        try report(id, .init(phase: .starting))
        let ip = container.interfaces.first?.ipv4Address.address.description
        let bindings = try PortBinding.plan(spec.ports)
        let relays = try PortRelay.start(bindings, ip: ip)
        defer { relays.forEach { $0.stop() } }
        try await container.create()
        do {
            // vmnet publishes the private bridge when the VM is created.
            // Finish setup before starting the image entry point.
            if let packages {
                guard let ip else { throw ContainerIssue("Package sharing needs a guest address.") }
                try await packages.start(ip: ip)
            }
            if let tools, tools.wantsHTTP, let ip {
                do { try await tools.startHTTP(ip: ip) }
                catch { try log.write(Data("MCP HTTP unavailable. Use the stdio adapter.\n".utf8)) }
            }
            try await container.start()
            let server = try ShellServer(path: paths.shell(id), container: container)
            defer { server.closeListener() }
            var status = ContainerStatus(phase: .running, ip: ip, started: Date(), bindings: bindings)
            try report(id, status)
            let monitor = Task {
                var n = 0
                while !Task.isCancelled {
                    if FileManager.default.fileExists(atPath: paths.stopFile(id).path) {
                        try? report(id, .init(phase: .stopping))
                        try? await container.kill(.init(rawValue: SIGTERM))
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        if !Task.isCancelled { try? await container.kill(.init(rawValue: SIGKILL)) }
                        return
                    }
                    if n % 12 == 0, let usage = try? await container.statistics(categories: .memory).memory {
                        status.used = usage.usageBytes
                        try? report(id, status)
                    }
                    n += 1
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            let exit: ExitStatus
            do { exit = try await container.wait() }
            catch { monitor.cancel(); await monitor.value; throw error }
            monitor.cancel()
            await monitor.value
            try await container.stop()
            let requested = FileManager.default.fileExists(atPath: paths.stopFile(id).path)
            let failed = !requested && exit.exitCode != 0
            try report(id, .init(phase: failed ? .failed : .stopped, message: requested ? "" : "Exit \(exit.exitCode)", exit: exit.exitCode))
        } catch {
            try? await container.stop()
            throw error
        }
    } catch is CancellationError {
        try report(id, .init(phase: .stopped))
    } catch {
        if FileManager.default.fileExists(atPath: paths.stopFile(id).path) {
            try report(id, .init(phase: .stopped))
            return
        }
        let reason = protected ? "Protected launch failed. Check the image, command and file delivery requirements." : String(describing: error)
        try? log.write(Data("\n\(reason)\n".utf8))
        try? report(id, .init(phase: .failed, message: String(reason.prefix(500))))
        throw ContainerIssue(reason)
    }
}

func main() async throws {
    umask(0o077)
    signal(SIGPIPE, SIG_IGN)
    guard let action = args.first else { throw ContainerIssue("Missing action.") }
    #if STUDIO_SECRET_SMOKE
    if action == "test-secrets" {return try await testSecretDelivery()}
    #endif
    if action == "install-rosetta" {
        try await VZLinuxRosettaDirectoryShare.installRosetta()
        return
    }
    try ContainerPaths.makeFolder(paths.root)
    let value = args.dropFirst().first ?? ""
    if action == "authorize-secret" {
        guard let id = UUID(uuidString: value) else { throw ContainerIssue("Invalid secret ID.") }
        return try SecretVault().checkRuntimeAccess(id)
    }
    if action == "tags" {
        let ref = ContainerSpec.reference(value)
        let parsed = try Reference.parse(ref)
        let client = try RegistryClient(reference: ref, insecure: localRegistry(ref))
        let tags = try await client.tags(name: parsed.path)
        let references = tags.map { parsed.name + ":" + $0 }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(references))
        return
    }
    if action == "run" || action == "shell" || action == "remove" {
        guard let id = UUID(uuidString: value) else { throw ContainerIssue("Invalid container ID.") }
        if action == "run" { return try await runContainer(id) }
        if action == "shell" { return try terminal(path: paths.shell(id)) }
        let lease = try ContainerLock(paths.lockFile(id))
        defer { lease.unlock() }
        guard id != ContainerSpec.registryID else { throw ContainerIssue("The registry is managed in VM Images.") }
        _ = try paths.read(id)
        let lock = try imageLock()
        defer { lock.unlock() }
        let state = paths.store.appendingPathComponent("containers/" + id.uuidString.lowercased())
        if FileManager.default.fileExists(atPath: state.path) { try FileManager.default.removeItem(at: state) }
        try FileManager.default.removeItem(at: paths.folder(id))
        for arch in [ContainerArchitecture.arm64, .amd64] {
            try await storage(arch).delete(reference: pin(id), performCleanup: true)
        }
        return
    }
    let lock = try imageLock()
    defer { lock.unlock() }
    guard let preference = ContainerArchitecture(rawValue: args.dropFirst(2).first ?? "automatic") else {
        throw ContainerIssue("Unsupported platform.")
    }
    switch action {
    case "update-check":
        guard let id = UUID(uuidString: value), let arch = try paths.diskArchitecture(id) else {
            throw ContainerIssue("Start the container once before checking its pinned image.")
        }
        let spec = try paths.read(id)
        let current = try await storage(arch).get(reference: pin(id))
        let (latest, _) = try await fetch(spec.image, preference: arch, refresh: true)
        var images = [ContainerImage]()
        for image in [current, latest] {
            let descriptor = try await image.descriptor(for: arch.platform)
            images.append(ContainerImage(reference: spec.image, digest: descriptor.digest, bytes: 0, command: [], architecture: arch))
        }
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(images))
        return
    case "pull": _ = try await fetch(value, preference: preference, refresh: true)
    case "list": break
    case "forget":
        guard !value.hasPrefix(pinPrefix) else { throw ContainerIssue("Reserved reference.") }
        try await storage(preference == .automatic ? .arm64 : preference).delete(reference: value, performCleanup: true)
    default: throw ContainerIssue("Unknown action.")
    }
    try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(try await catalog()))
}

do { try await main() }
catch { fputs("\(error)\n", stderr); exit(1) }
