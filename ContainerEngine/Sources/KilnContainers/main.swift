import Containerization
import ContainerizationOCI
import ContainerizationExtras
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

// vmnet's ARP caches outlive the guest. Preserve the MAC as well as the IP.
private struct StackNIC: Containerization.Interface, VZInterface {
    let base: VmnetNetwork.Interface
    let macAddress: MACAddress?
    var ipv4Address: CIDRv4 { base.ipv4Address }
    var ipv4Gateway: IPv4Address? { base.ipv4Gateway }
    var ipv6Address: CIDRv6? { base.ipv6Address }
    var ipv6Gateway: IPv6Address? { base.ipv6Gateway }
    var mtu: UInt32 { base.mtu }

    func device() throws -> VZVirtioNetworkDeviceConfiguration {
        let config = try base.device()
        if let macAddress, let address = VZMACAddress(string: macAddress.description) { config.macAddress = address }
        return config
    }
}

// Keep addresses stable across restarts. All guests in this process share one vmnet subnet.
struct StackNetwork: Sendable {
    let interfaces: [String: any Containerization.Interface]

    init(_ names: [String]) throws {
        var network = try VmnetNetwork()
        var result: [String: any Containerization.Interface] = [:]
        for name in names {
            guard let interface = try network.createInterface(name) as? VmnetNetwork.Interface else { throw ContainerIssue("No stack address available.") }
            result[name] = StackNIC(base: interface, macAddress: try MACAddress(VZMACAddress.randomLocallyAdministered().string))
        }
        interfaces = result
    }
}

func runtime(group: StackNetwork?, service: String, spec: ContainerSpec, log: OutputLog, packages: PackageSession?, delivery:SecretDelivery) async throws -> (LinuxContainer,ToolBridge?) {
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
        if let expected = spec.stackManifest {
            guard try await image.descriptor(for: arch.platform).digest == expected else {
                throw ContainerIssue("The image changed after scanning. Preview and scan again.")
            }
        }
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
       (spec.stackMCP == true || !FileManager.default.fileExists(atPath:paths.folder(id).appendingPathComponent("ci-owner").path)),
       FileManager.default.fileExists(atPath: ToolCatalog.root.appendingPathComponent("tools.json").path) {
        let descriptor = try await image.descriptor(for: arch.platform)
        bridge = try ToolBridge.open(["container:"+id.uuidString,"image:"+descriptor.digest],resources:assets.deletingLastPathComponent())
    }
    var skillFolder: URL?
    if !spec.registry, paths.root.path == ToolCatalog.root.deletingLastPathComponent().appendingPathComponent("Containers").path,
       !FileManager.default.fileExists(atPath: paths.folder(id).appendingPathComponent("ci-owner").path),
       FileManager.default.fileExists(atPath: ToolCatalog.root.appendingPathComponent("skills/library.json").path) {
        let descriptor = try await image.descriptor(for: arch.platform)
        skillFolder = try SkillMount.resolve(["container:"+id.uuidString,"image:"+descriptor.digest],resources:assets.deletingLastPathComponent())
    }
    let skills = skillFolder
    let tools = bridge
    let container = try LinuxContainer(name,
        rootfs: .block(format: "ext4", source: rootfs.path, destination: "/"), vmm: vmm,
        vm: VMResources(cpus: spec.cpus, memoryInBytes: memory + VMResources.guestMemoryOverhead)) { config in
        if let process { config.process = .init(from: process) }
        if spec.network {
            let nic: (any Containerization.Interface)?
            if let group {
                nic = group.interfaces[service]
            } else {
                var network = try VmnetNetwork()
                nic = try network.createInterface(name)
            }
            guard let interface = nic, let gateway = interface.ipv4Gateway else {
                throw ContainerIssue("Could not create a Linux network interface.")
            }
            config.interfaces = [interface]
            config.dns = .init(nameservers: [gateway.description])
        }
        if delivery.entries.isEmpty { config.bootLog = .file(path: paths.folder(id).appendingPathComponent("boot.log")) }
        config.cpus = spec.cpus
        config.memoryInBytes = memory
        config.hostname = spec.name
        var hosts = Hosts.default
        var peers = spec.stackHosts ?? [:]
        for (key, nic) in group?.interfaces ?? [:] { peers[key] = nic.ipv4Address.address.description }
        for (name, ip) in peers {
            guard name.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}$"#, options: .regularExpression) != nil,
                  inet_addr(ip) != INADDR_NONE else { throw ContainerIssue("Invalid stack address.") }
            hosts.entries.append(.init(ipAddress: ip, hostnames: [name]))
        }
        config.hosts = hosts
        if spec.composeCommand != nil || spec.composeEntrypoint != nil {
            let entry = spec.composeEntrypoint ?? process?.entrypoint ?? []
            let command = spec.composeCommand ?? (spec.composeEntrypoint == nil ? (process?.cmd ?? []) : [])
            config.process.arguments = entry + command
        }
        if let directory = spec.composeWorkdir { config.process.workingDirectory = directory }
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
        if let skills {
            guard !spec.mounts.contains(where: { $0.guest == "/kiln-skills" || $0.guest.hasPrefix("/kiln-skills/") }) else {
                throw ContainerIssue("Reserve /kiln-skills for assigned skills.")
            }
            config.mounts.append(.share(source: skills.path, destination: "/kiln-skills", options: ["ro"]))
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

func checkHealth(_ container: LinuxContainer, arguments: [String], timeout: Int) async -> Bool {
    var config = container.config.process
    config.arguments = arguments
    config.stdin = nil
    config.stdout = nil
    config.stderr = nil
    do {
        let child = try await container.exec(UUID().uuidString.lowercased(), configuration: config)
        do {
            try await child.start()
            let result = try await child.wait(timeoutInSeconds: Int64(timeout))
            try? await child.delete()
            return result.exitCode == 0
        } catch {
            try? await child.kill(.init(rawValue: SIGKILL))
            try? await child.delete()
            return false
        }
    } catch { return false }
}

func report(_ id: UUID, _ status: ContainerStatus) throws {
    try JSONEncoder().encode(status).write(to: paths.statusFile(id), options: .atomic)
}

func runContainer(_ id: UUID, group: StackNetwork? = nil, service: String = "") async throws {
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
        let preparation = Task { try await runtime(group: group, service: service, spec: spec, log: log, packages: packages, delivery: delivery) }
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
            if spec.stackHosts != nil, let arch = try paths.diskArchitecture(id) {
                status.manifest = try await storage(arch).get(reference: pin(id)).descriptor(for: arch.platform).digest
            }
            try report(id, status)
            let monitor = Task {
                var n = 0
                let flag = paths.folder(id).appendingPathComponent("pause")
                while !Task.isCancelled {
                    let pause = spec.stackHosts != nil && FileManager.default.fileExists(atPath: flag.path)
                        && !FileManager.default.fileExists(atPath: paths.stopFile(id).path)
                    if pause != (status.paused == true) {
                        do {
                            try await container.withVirtualMachineInstance { vm in
                                if pause { try await vm.pause() } else { try await vm.resume() }
                            }
                            status.paused = pause
                        } catch { status.message = "Pause or resume unavailable." }
                        try? report(id, status)
                    }
                    if pause {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        continue
                    }
                    if FileManager.default.fileExists(atPath: paths.stopFile(id).path) {
                        try? report(id, .init(phase: .stopping))
                        try? await container.kill(.init(rawValue: SIGTERM))
                        try? await Task.sleep(nanoseconds: 6_000_000_000)
                        if !Task.isCancelled { try? await container.kill(.init(rawValue: SIGKILL)) }
                        return
                    }
                    if let test = spec.stackHealth, n % (max(1, spec.stackInterval ?? 5) * 4) == 0 {
                        status.healthy = await checkHealth(container, arguments: test, timeout: spec.stackTimeout ?? 5)
                        try? report(id, status)
                    }
                    if n % 12 == 0, let stats = try? await container.statistics(categories: spec.stackHosts == nil ? .memory : [.memory, .network, .cpu]) {
                        status.used = stats.memory?.usageBytes
                        status.cpuMicros = stats.cpu?.usageUsec
                        status.networkBytes = stats.networks?.filter { $0.interface != "lo" }.reduce(0) { $0 + $1.receivedBytes + $1.transmittedBytes }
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
    if action == "build-secrets" {
        guard args.count == 3 else { throw ContainerIssue("Missing build clone.") }
        return try deliverBuildSecrets(run: value, vm: args[2])
    }
    if action == "publish-layout" {
        guard args.count == 4, let arch = ContainerArchitecture(rawValue: args[2]), arch != .automatic else {
            throw ContainerIssue("Missing publish layout.")
        }
        return try await publishBuild(value, architecture: arch, layout: URL(fileURLWithPath:args[3]))
    }
    if action == "group" {
        guard args.count == 3 else { throw ContainerIssue("Missing stack owner.") }
        let owner = args[2]
        let group = try StackNetwork(value.split(separator: ",").map(String.init))
        // Only the owning controller holds the write end. Exit on its loss.
        for try await line in FileHandle.standardInput.bytes.lines {
            let fields = line.split(separator: " ").map(String.init)
            guard fields.count == 2, group.interfaces[fields[0]] != nil,
                  let id = UUID(uuidString: fields[1]),
                  try String(contentsOf: paths.folder(id).appendingPathComponent("ci-owner"), encoding: .utf8) == owner
            else { throw ContainerIssue("Invalid stack launch.") }
            Task {
                var code = "0"
                do { try await runContainer(id, group: group, service: fields[0]) }
                catch { code = "1" }
                try? Data(code.utf8).write(to: paths.folder(id).appendingPathComponent("finished"), options: .atomic)
            }
        }
        return
    }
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
    case "platforms":
        let ref = ContainerSpec.reference(value)
        _ = try Reference.parse(ref)
        guard !ref.hasPrefix(pinPrefix) else { throw ContainerIssue("Reserved image name.") }
        var choices = Set<ContainerArchitecture>()
        for arch in [ContainerArchitecture.arm64, .amd64] {
            if try await storage(arch).getOrNil(reference: ref) != nil { choices.insert(arch) }
        }
        if !ref.hasPrefix("localhost/kiln-build/") && !ref.contains("/kiln-local/") {
            do { choices.formUnion(try await available(ref)) }
            catch { if choices.isEmpty { throw error } }
        }
        _ = try preference.resolve(available: choices)
        try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(choices.map(\.rawValue).sorted()))
        return
    case "scan-layout":
        guard args.count == 4, preference != .automatic else { throw ContainerIssue("Missing scan destination.") }
        let (image, arch) = try await fetch(value, preference: preference)
        let directory = URL(fileURLWithPath: args[3])
        guard !FileManager.default.fileExists(atPath: directory.path) else { throw ContainerIssue("Choose a new folder.") }
        try await storage(arch).save(references: [image.reference], out: directory, platform: arch.platform)
        print(try await image.descriptor(for: arch.platform).digest)
        return
    case "import-layout":
        guard args.count == 4, preference != .automatic, !value.hasPrefix(pinPrefix) else {
            throw ContainerIssue("Expected a local OCI layout and explicit platform.")
        }
        let arch = preference
        _ = try await storage(arch).load(from: URL(fileURLWithPath: args[3]),
                                         as: ContainerSpec.reference(value), platform: arch.platform)
        return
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
