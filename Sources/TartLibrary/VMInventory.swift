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
                let info = try metadata(at: directory, capacity: capacity)
                machines.append(VM(Source: "local", Name: name, Disk: info.Disk,
                                   Size: Int((VMStorageUsage.allocatedBytes(at: directory) ?? 0) / 1_000_000_000),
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
        return try metadata(at: directory, capacity: diskCapacityGB)
    }

    private static func metadata(at directory: URL, capacity: CapacityReader) throws -> VMDetails {
        let configURL = directory.appendingPathComponent("config.json")
        let config = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: configURL))
        let state = try state(at: directory)
        let format = config.diskFormat ?? "raw"
        let stacked = FileManager.default.fileExists(atPath: directory.appendingPathComponent("overlay.asif").path)
        let diskFormat = stacked ? "asif" : format
        let disk = directory.appendingPathComponent(stacked ? "overlay.asif" : "disk.img")
        let size = state == "running" && diskFormat == "asif" ? nil : capacity(disk, diskFormat)
        return VMDetails(OS: config.os, CPU: config.cpuCount, Memory: config.memorySize / 1_048_576,
                         Disk: size, DiskFormat: format,
                         Size: VMStorageUsage.format(VMStorageUsage.allocatedBytes(at: directory)),
                         Display: "\(config.display.width)x\(config.display.height)",
                         Running: state == "running", State: state)
    }

    private static func diskCapacityGB(_ disk: URL, _ format: String) -> Int? {
        if format == "raw" {
            return (try? disk.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { $0 / 1_000_000_000 }
        }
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
        struct Display: Decodable { let width: Int; let height: Int }
    }

    private struct InventoryError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message.isEmpty ? "Could not read Tart's VM inventory." : message }
    }
}
