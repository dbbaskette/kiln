import Darwin
import Foundation

/// Tart 2.37's list command aborts the whole inventory when diskutil cannot
/// inspect a running ASIF disk. Keep CLI results authoritative when available,
/// but enumerate initialized local directories on that specific failure.
enum VMInventory {
    typealias Runner = ([String]) -> CommandResult
    typealias CapacityReader = (URL, String) -> Int?

    static func load(root: URL = CloneInference.vmRoot,
                     run: Runner = { TartProcess.run($0) },
                     capacity: CapacityReader = diskCapacityGB) throws -> [VM] {
        let result = run(["list", "--format", "json"])
        if result.succeeded { return try decode([VM].self, result) }
        guard result.isTransientDiskImageBusy else { throw InventoryError(result.output) }

        let manager = FileManager.default
        let directories: [URL]
        do {
            directories = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentAccessDateKey])
        } catch CocoaError.fileReadNoSuchFile {
            directories = []
        }
        var machines: [VM] = []
        for directory in directories.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = directory.lastPathComponent
            guard manager.fileExists(atPath: directory.appendingPathComponent("config.json").path),
                  manager.fileExists(atPath: directory.appendingPathComponent("nvram.bin").path),
                  VMDiskLayout.inspect(name: name, root: root) != .unknown else { continue }
            do {
                let accessed = try directory.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate
                // `tart get` updates the VM's access timestamp. Avoid touching
                // every VM's recency merely because another VM's disk is busy.
                let allocated = VMStorageUsage.allocatedBytes(at: directory)
                let info = try metadata(at: directory, allocated: allocated, capacity: capacity)
                machines.append(VM(Source: "local", Name: name, Disk: info.Disk,
                                   Size: Int((allocated ?? 0) / 1_000_000_000),
                                   Accessed: accessed.map { ISO8601DateFormatter().string(from: $0) } ?? "Unknown",
                                   Running: info.Running, State: info.State))
            } catch {
                // CI may delete a completed VM between enumeration and inspection.
                if !manager.fileExists(atPath: directory.path) { continue }
                throw error
            }
        }
        // Query OCI separately so a busy local disk cannot hide cached images,
        // including tag aliases and stacked records understood by Tart.
        machines += try decode([VM].self, run(["list", "--source", "oci", "--format", "json"]))
        return machines
    }

    static func details(name: String, root: URL = CloneInference.vmRoot,
                        run: Runner = { TartProcess.run($0) }) throws -> VMDetails {
        let result = run(["get", name, "--format", "json"])
        if result.succeeded { return try decode(VMDetails.self, result) }
        guard result.isTransientDiskImageBusy else { throw InventoryError(result.output) }
        let directory = root.appendingPathComponent(name, isDirectory: true)
        return try metadata(at: directory, allocated: VMStorageUsage.allocatedBytes(at: directory), capacity: diskCapacityGB)
    }

    // MARK: Reading the VM directory

    /// What the VM directory says by itself. Reading it starts no Tart or
    /// diskutil process, so it takes about a millisecond where `tart list`
    /// takes seconds.
    struct LocalInventory: Equatable {
        var machines: [VM] = []
        var details: [String: VMDetails] = [:]
        var allocatedStorage: [String: Int64] = [:]
        /// Every folder in the VM directory, including ones this reader skipped.
        var directoryNames: Set<String> = []
        var layouts: [String: VMDiskLayout] = [:]
        var candidates: [CloneCandidate] = []
        var recordedParents: [String: String] = [:]
    }

    /// `known` carries sizes measured earlier so a frequent caller does not
    /// walk every disk again; VMs missing from it are measured.
    static func loadLocal(root: URL = CloneInference.vmRoot, reusingStorage known: [String: Int64]? = nil) -> LocalInventory {
        var inventory = LocalInventory()
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentAccessDateKey, .creationDateKey]
        guard let entries = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: keys) else { return inventory }
        let formatter = ISO8601DateFormatter()
        let calendar = Calendar.current
        for directory in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let values = try? directory.resourceValues(forKeys: Set(keys)), values.isDirectory == true else { continue }
            let name = directory.lastPathComponent
            inventory.directoryNames.insert(name)
            let layout = VMDiskLayout.inspect(name: name, root: root)
            inventory.layouts[name] = layout
            guard layout != .unknown,
                  manager.fileExists(atPath: directory.appendingPathComponent("nvram.bin").path),
                  let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")) else { continue }
            if layout == .standalone, let parent = CloneInference.recordedParent(at: directory) {
                inventory.recordedParents[name] = parent
            } else if layout == .standalone, let created = values.creationDate,
               let fingerprint = CloneInference.fingerprint(for: data) {
                inventory.candidates.append(CloneCandidate(name: name, fingerprint: fingerprint, createdAt: created))
            }
            let allocated = known?[name] ?? VMStorageUsage.allocatedBytes(at: directory)
            guard let info = try? metadata(at: directory, allocated: allocated, capacity: fileCapacityGB,
                                           data: data, layout: layout) else { continue }
            // A directory walk can update atime. Match the day shown in Overview
            // so our own disk measurements do not publish a second snapshot.
            let accessed = values.contentAccessDate.map { formatter.string(from: calendar.startOfDay(for: $0)) }
            inventory.machines.append(VM(Source: "local", Name: name, Disk: info.Disk,
                                         Size: Int((allocated ?? 0) / 1_000_000_000),
                                         Accessed: accessed ?? "Unknown",
                                         Running: info.Running, State: info.State))
            inventory.details[name] = info
            if let allocated { inventory.allocatedStorage[name] = allocated }
        }
        return inventory
    }

    /// Live state comes from the directory; Tart's slower listing adds cached
    /// images and the capacities only it can read. A local VM that only Tart
    /// could read stays listed for as long as its folder exists.
    static func merge(local: LocalInventory, enriched: [VM]) -> [VM] {
        let listed = Dictionary(enriched.filter(\.isLocal).map { ($0.Name, $0) }, uniquingKeysWith: { first, _ in first })
        var machines = local.machines.map { vm in
            vm.Disk == nil ? replacingDisk(of: vm, with: listed[vm.Name]?.Disk) : vm
        }
        let read = Set(local.machines.map(\.Name))
        machines += enriched.filter { $0.isLocal && !read.contains($0.Name) && local.directoryNames.contains($0.Name) }
        machines.sort { $0.Name < $1.Name }
        return machines + enriched.filter { !$0.isLocal }
    }

    /// A running ASIF disk cannot be inspected, so a listing made then has no
    /// capacity for it. Keep the capacity Tart last reported.
    static func carryingCapacity(_ listed: [VM], from previous: [VM]) -> [VM] {
        let known = Dictionary(previous.compactMap { vm in vm.Disk.map { (vm.id, $0) } }, uniquingKeysWith: { first, _ in first })
        return listed.map { $0.Disk == nil ? replacingDisk(of: $0, with: known[$0.id]) : $0 }
    }

    private static func replacingDisk(of vm: VM, with disk: Int?) -> VM {
        VM(Source: vm.Source, Name: vm.Name, Disk: disk, Size: vm.Size, Accessed: vm.Accessed,
           Running: vm.Running, State: vm.State)
    }

    private static func metadata(at directory: URL, allocated: Int64?, capacity: CapacityReader,
                                 data: Data? = nil, layout: VMDiskLayout? = nil) throws -> VMDetails {
        let configURL = directory.appendingPathComponent("config.json")
        let config = try JSONDecoder().decode(Configuration.self, from: data ?? Data(contentsOf: configURL))
        let state = try state(at: directory)
        let format = config.diskFormat ?? "raw"
        let stacked = layout.map { $0 == .stacked } ?? FileManager.default.fileExists(atPath: directory.appendingPathComponent("overlay.asif").path)
        let diskFormat = stacked ? "asif" : format
        let disk = directory.appendingPathComponent(stacked ? "overlay.asif" : "disk.img")
        let size = state == "running" && diskFormat == "asif" ? nil : capacity(disk, diskFormat)
        return VMDetails(OS: config.os, CPU: config.cpuCount, Memory: config.memorySize / 1_048_576,
                         Disk: size, DiskFormat: diskFormat,
                         Size: VMStorageUsage.format(allocated),
                         Display: "\(config.display.width)x\(config.display.height)\(config.display.unit ?? "")",
                         Running: state == "running", State: state)
    }

    /// Capacity a stat can answer. ASIF needs diskutil, so Tart's listing supplies it.
    private static func fileCapacityGB(_ disk: URL, _ format: String) -> Int? {
        guard format == "raw" else { return nil }
        return (try? disk.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { $0 / 1_000_000_000 }
    }

    private static func diskCapacityGB(_ disk: URL, _ format: String) -> Int? {
        if format == "raw" { return fileCapacityGB(disk, format) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["image", "info", "--plist", disk.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let bytes = (info["Size Info"] as? [String: Any])?["Total Bytes"] as? NSNumber
            ?? info["Size"] as? NSNumber
        return bytes.map { $0.intValue / 1_000_000_000 }
    }

    /// Same query as Tart's PIDLock.pid(): F_GETLK on config.json. This only
    /// reads lock ownership; it neither acquires a lock nor opens a VM disk.
    static func state(at directory: URL) throws -> String {
        if try runningPID(at: directory) != nil { return "running" }
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent("state.vzvmsave").path)
            ? "suspended" : "stopped"
    }

    static func runningPID(at directory: URL) throws -> pid_t? {
        let fd = open(directory.appendingPathComponent("config.json").path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_RDLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(fd, F_GETLK, &lock) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return lock.l_type != F_UNLCK && lock.l_pid > 0 ? lock.l_pid : nil
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ result: CommandResult) throws -> T {
        guard result.succeeded else { throw InventoryError(result.output) }
        return try JSONDecoder().decode(type, from: Data(result.output.utf8))
    }

    private struct Configuration: Decodable {
        let os: String
        let cpuCount: Int
        let memorySize: Int
        let diskFormat: String?
        let display: Display
        struct Display: Decodable { let width: Int; let height: Int; let unit: String? }
    }

    private struct InventoryError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message.isEmpty ? "Could not read Tart's VM inventory." : message }
    }
}

/// Everything the library shows that can be read without starting Tart.
struct InventorySnapshot: Equatable {
    var pcs: [String: EmulatedPC] = [:]
    var machines: [VM] = []
    var details: [String: VMDetails] = [:]
    var operatingSystems: [String: String] = [:]
    var clipboardDisabled: Set<String> = []
    var clipboardEnabled: Set<String> = []
    var suspendable: Set<String> = []
    var recordedParents: [String: String] = [:]
    var inferredCloneSources: [String: String] = [:]
    var diskLayouts: [String: VMDiskLayout] = [:]
    var allocatedStorage: [String: Int64] = [:]

    /// `enriched` is Tart's last listing. `storage` carries sizes from an
    /// earlier capture so a frequent tick does not measure every disk again;
    /// pass nil to measure them all.
    static func capture(root: URL = CloneInference.vmRoot, enriched: [VM] = [],
                        storage: [String: Int64]? = nil) -> InventorySnapshot {
        let local = VMInventory.loadLocal(root: root, reusingStorage: storage)
        var snapshot = InventorySnapshot(machines: VMInventory.merge(local: local, enriched: enriched),
                                         details: local.details, allocatedStorage: local.allocatedStorage)
        for vm in snapshot.machines where vm.isLocal {
            let name = vm.Name
            snapshot.operatingSystems[name] = local.details[name]?.OS.lowercased()
                ?? VMIdentity.operatingSystem(name: name, root: root)
            snapshot.diskLayouts[name] = local.layouts[name] ?? VMDiskLayout.inspect(name: name, root: root)
            if snapshot.allocatedStorage[name] == nil {
                snapshot.allocatedStorage[name] = storage?[name]
                    ?? VMStorageUsage.allocatedBytes(at: root.appendingPathComponent(name))
            }
            if vm.Running, let options = VMRuntimeOptions.inspect(name: name, root: root) {
                if options.suspendable { snapshot.suspendable.insert(name) }
                if options.clipboardDisabled { snapshot.clipboardDisabled.insert(name) } else { snapshot.clipboardEnabled.insert(name) }
            }
        }
        snapshot.recordedParents = local.recordedParents
        snapshot.inferredCloneSources = CloneInference.infer(candidates: local.candidates)
        return snapshot
    }
}
