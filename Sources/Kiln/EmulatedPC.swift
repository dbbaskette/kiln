import AppKit
import Darwin

struct EmulatedPC: Codable, Equatable, Identifiable {
    enum System: String, Codable, CaseIterable {
        case linux = "Linux", windows = "Windows", other = "Other PC"
    }
    enum Firmware: String, Codable, CaseIterable { case uefi = "UEFI", bios = "Legacy BIOS" }

    var id = UUID()
    var name: String
    var system: System = .linux
    var firmware: Firmware = .uefi
    var cpu = 2
    var memory = 4096
    var diskGB = 64
    var iso: String?
    var network = true
    var forwards: [ContainerPort]?

    var key: String { "qemu:\(id.uuidString)" }

    var problem: String? {
        if let problem = LibraryDrop.importNameValidation(name, existing: []) { return problem }
        guard (1...16).contains(cpu) else { return "Choose 1 to 16 processors." }
        guard (512...131072).contains(memory) else { return "Choose 512 to 131072 MB of memory." }
        guard (1...2048).contains(diskGB) else { return "Choose 1 to 2048 GB of disk space." }
        if let ports = forwards, !ports.isEmpty {
            guard network else { return "Enable networking or remove the forwarded ports." }
            if let problem = ContainerPort.problem(ports) { return problem }
        }
        if let iso {
            let url = URL(fileURLWithPath: iso)
            if ["arm64", "aarch64"].contains(where: url.lastPathComponent.lowercased().contains) {
                return "This looks like an ARM installer. Choose Virtualize or select an x86-64 ISO."
            }
            guard iso.hasPrefix("/"), url.pathExtension.lowercased() == "iso",
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  FileManager.default.isReadableFile(atPath: iso) else {
                return "Choose a readable x86-64 ISO or eject the missing installer."
            }
        }
        return nil
    }
}

struct PCError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct PCStorage {
    static var standard: PCStorage {
        let support = ProcessInfo.processInfo.environment["TART_HOME"].map { URL(fileURLWithPath: $0) }
            ?? PreferenceFile.url.deletingLastPathComponent()
        return PCStorage(root: support.appendingPathComponent("Emulated", isDirectory: true))
    }

    let root: URL
    var prefix: URL? {
        ["/opt/homebrew", "/usr/local"].map { URL(fileURLWithPath: $0) }.first { base in
            ["qemu-img", "qemu-system-x86_64"].allSatisfy {
                FileManager.default.isExecutableFile(atPath: base.appendingPathComponent("bin/\($0)").path)
            }
        }
    }
    var setupMessage: String? {
        prefix == nil ? "Install QEMU with brew install qemu, then reopen this window." : nil
    }

    func directory(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    func read(_ id: UUID) throws -> EmulatedPC {
        let folder = directory(id)
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw PCError("The VM folder cannot be a symbolic link.")
        }
        let data = try Data(contentsOf: folder.appendingPathComponent("machine.json"))
        let pc = try JSONDecoder().decode(EmulatedPC.self, from: data)
        guard pc.id == id, (512...131072).contains(pc.memory), (1...2048).contains(pc.diskGB),
              (1...16).contains(pc.cpu) else { throw PCError("Invalid emulated VM configuration.") }
        return pc
    }

    func appendInventory(to snapshot: inout InventorySnapshot) {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            guard let id = UUID(uuidString: entry.lastPathComponent), let pc = try? read(id) else { continue }
            let running = processID(pc) != nil
            let state = running ? "running" : "stopped"
            let bytes = (try? entry.appendingPathComponent("disk.qcow2")
                .resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0
            let vm = VM(Source: "qemu", Name: pc.name, Disk: pc.diskGB, Size: bytes / 1_000_000_000,
                        Accessed: "", Running: running, State: state, pcID: pc.id)
            snapshot.machines.append(vm)
            snapshot.pcs[pc.key] = pc
            snapshot.allocatedStorage[pc.key] = Int64(bytes)
            snapshot.operatingSystems[pc.key] = pc.system.rawValue.lowercased()
            snapshot.details[pc.key] = VMDetails(OS: pc.system.rawValue, CPU: pc.cpu, Memory: pc.memory,
                                                Disk: pc.diskGB, DiskFormat: "qcow2", Size: VMStorageUsage.format(Int64(bytes)),
                                                Display: "QEMU", Running: running, State: state)
        }
    }

    func create(_ pc: EmulatedPC) throws {
        if let problem = pc.problem ?? setupMessage { throw PCError(problem) }
        guard let prefix else { throw PCError("QEMU is unavailable.") }
        let folder = directory(pc.id)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let tool = Process()
            tool.executableURL = prefix.appendingPathComponent("bin/qemu-img")
            tool.currentDirectoryURL = folder
            tool.arguments = ["create", "-q", "-f", "qcow2", "disk.qcow2", "\(Int64(pc.diskGB) * 1_000_000_000)"]
            try tool.run()
            tool.waitUntilExit()
            guard tool.terminationStatus == 0 else { throw PCError("QEMU could not create the disk.") }
            if pc.firmware == .uefi {
                try fm.copyItem(at: prefix.appendingPathComponent("share/qemu/edk2-i386-vars.fd"),
                                to: folder.appendingPathComponent("nvram.fd"))
            }
            try write(pc)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private func write(_ pc: EmulatedPC) throws {
        try JSONEncoder().encode(pc).write(to: directory(pc.id).appendingPathComponent("machine.json"), options: .atomic)
    }

    func update(_ pc: EmulatedPC) throws {
        let old = try read(pc.id)
        guard processID(old) == nil else { throw PCError("Shut down this PC before editing it.") }
        guard old.diskGB == pc.diskGB, old.firmware == pc.firmware else { throw PCError("The disk and firmware cannot be changed here.") }
        if let problem = pc.problem { throw PCError(problem) }
        try write(pc)
    }

    // Never signal a process based on a stale pidfile alone.
    func processID(_ pc: EmulatedPC) -> pid_t? {
        let file = directory(pc.id).appendingPathComponent("qemu.pid")
        guard let value = try? String(contentsOf: file, encoding: .utf8),
              let pid = Int32(value.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
              let args = VMRuntimeOptions.processArguments(pid),
              args.first.map({ URL(fileURLWithPath: $0).lastPathComponent }) == "qemu-system-x86_64",
              let index = args.firstIndex(of: "-uuid"), args.indices.contains(index+1),
              args[index+1] == pc.id.uuidString else { return nil }
        return pid
    }

    func arguments(_ pc: EmulatedPC, display: Bool = true) throws -> [String] {
        try arguments(pc, display: display, bindings: PortBinding.plan(pc.forwards ?? []))
    }

    private func arguments(_ pc: EmulatedPC, display: Bool, bindings: [PortBinding]) throws -> [String] {
        let forwards = bindings.map { ",hostfwd=tcp:\($0.id)-:\($0.guest)" }.joined()
        guard let prefix else { throw PCError("QEMU is unavailable. Run brew install qemu.") }
        if let problem = pc.problem { throw PCError(problem) }
        var args = ["-name", "guest=" + pc.name.replacingOccurrences(of: ",", with: ",,"), "-uuid", pc.id.uuidString,
                    "-pidfile", "qemu.pid", "-machine", "q35", "-accel", "tcg,thread=multi", "-cpu", "max",
                    "-smp", String(pc.cpu), "-m", String(pc.memory), "-display", display ? "cocoa" : "none",
                    "-vga", "std", "-device", "qemu-xhci", "-device", "usb-tablet",
                    "-monitor", "none", "-serial", "none", "-nic", pc.network ? "user,model=e1000" + forwards : "none"]
        if pc.firmware == .uefi {
            let rom = prefix.appendingPathComponent("share/qemu/edk2-x86_64-code.fd").path
            args += ["-drive", "if=pflash,format=raw,readonly=on,file=\(rom)",
                     "-drive", "if=pflash,format=raw,file=nvram.fd"]
        }
        args += ["-drive", "file=disk.qcow2,format=qcow2,if=ide,index=0"]
        if let iso = pc.iso {
            args += ["-drive", "file=\(iso.replacingOccurrences(of: ",", with: ",,")),format=raw,media=cdrom,readonly=on,if=ide,index=2",
                     "-boot", "order=c,once=d,menu=on"]
        }
        return args
    }

    func launch(_ pc: EmulatedPC, display: Bool = true) throws -> Process {
        guard processID(pc) == nil, let prefix else { throw PCError("The PC is running or QEMU is unavailable.") }
        guard try read(pc.id) == pc else { throw PCError("The settings changed. Refresh the library and try again.") }
        let folder = directory(pc.id)
        let gate = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard gate >= 0 else { throw PCError("Cannot open the PC folder.") }
        defer { close(gate) }
        guard flock(gate, LOCK_EX | LOCK_NB) == 0 else { throw PCError("Disk maintenance is active.") }
        let log = folder.appendingPathComponent("last-run.log")
        try Data().write(to: log, options: .atomic)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = prefix.appendingPathComponent("bin/qemu-system-x86_64")
        process.currentDirectoryURL = folder
        let bindings = try PortBinding.plan(pc.forwards ?? [])
        try PortBinding.checkAvailable(bindings)
        process.arguments = try arguments(pc, display: display, bindings: bindings)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        try process.run()
        return process
    }
}

extension LibraryStore {
    func createPC(_ pc: EmulatedPC, start: Bool) async throws {
        if let problem = nameProblem(pc.name) { throw PCError(problem) }
        busyCount += 1
        defer { busyCount -= 1 }
        let storage = pcStorage
        try await Task.detached(priority: .userInitiated) { try storage.create(pc) }.value
        if creating == nil { revealName = pc.key }
        refreshLocalState()
        if start { startPC(pc) }
    }

    func requireStopped(_ pc: EmulatedPC) throws {
        guard try pcStorage.read(pc.id) == pcs[pc.key], pcProcesses[pc.id] == nil,
              pcStorage.processID(pc) == nil else {
            throw PCError("This PC is running or has changed. Shut it down and refresh before continuing.")
        }
    }

    func savePC(_ pc: EmulatedPC) {
        guard canModify(pc.key), temporaryGuests[pc.key] == nil else { return }
        do {
            try requireStopped(pc)
            try pcStorage.update(pc)
            pcs[pc.key] = pc
            refreshLocalState()
        } catch { errorMessage = error.localizedDescription }
    }

    func startPC(_ pc: EmulatedPC) {
        guard canModify(pc.key), pcProcesses[pc.id] == nil else { return }
        do {
            let process = try pcStorage.launch(pc)
            pcProcesses[pc.id] = process
            Task {
                // The pidfile is written asynchronously after QEMU opens the disk.
                try? await Task.sleep(nanoseconds: 500_000_000)
                refreshLocalState()
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        process.waitUntilExit()
                        continuation.resume()
                    }
                }
                pcProcesses[pc.id] = nil
                cleanQuickGuest(pc.key, pc: pc)
                refreshLocalState()
                if process.terminationStatus != 0 && process.terminationStatus != SIGTERM {
                    let url = pcStorage.directory(pc.id).appendingPathComponent("last-run.log")
                    let reason = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                    errorMessage = "\(pc.name) exited unexpectedly.\n\(reason.suffix(900))"
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func showPC(_ vm: VM) {
        guard let pc = pcs[vm.key], let pid = pcStorage.processID(pc),
              let app = NSRunningApplication(processIdentifier: pid) else {
            refreshLocalState()
            errorMessage = "The QEMU display isn't available. Check whether the guest is still starting."
            return
        }
        app.unhide()
        let activated: Bool
        if #available(macOS 14, *) {
            NSApp.yieldActivation(to: app)
            activated = app.activate(from: .current, options: .activateAllWindows)
        } else {
            activated = app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
        if !activated { errorMessage = "Select the QEMU window in the Dock to show this PC." }
    }

    func stopMachine(_ vm: VM) {
        guard canModify(vm.key) else { return }
        if vm.isTart { run(["stop", vm.Name]); return }
        defer { refreshLocalState() }
        guard let pc = pcs[vm.key], let pid = pcStorage.processID(pc),
              Darwin.kill(pid, SIGTERM) == 0 else {
            errorMessage = "Couldn't identify a running QEMU process for this PC."
            return
        }
    }
}
