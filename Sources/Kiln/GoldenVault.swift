import Foundation
import Darwin

struct GoldenImage: Codable, Identifiable, Equatable {
    let id: UUID
    let family: UUID
    let version: Int
    let name: String
    let pcID: UUID?
    let identity: String
    let created: Date
    let os: String
    let cpu, memory: Int
    let capacity: Int?
    let note: String
    let digest: String
    let files: [String]
    let stamp: [String]
    var key: String { pcID.map { "qemu:" + $0.uuidString } ?? name }
    var label: String { "v\(version).0" }
}

struct GoldenCatalog: Codable, Equatable {
    var images: [GoldenImage] = []
    var current: [UUID: UUID] = [:]

    func image(_ key: String) -> GoldenImage? {
        images.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }
    }

    func versions(_ family: UUID) -> [GoldenImage] {
        images.filter { $0.family == family }.sorted { $0.version > $1.version }
    }

    func preferred(_ image: GoldenImage) -> Bool { current[image.family] == image.id }

    func commandProblem(_ args: [String], advanced: Bool = false) -> String? {
        guard let command = args.first, !images.isEmpty else { return nil }
        // Free-form commands can reorder flags, supply multiple names, attach
        // disks or overwrite a target. Unknown commands must fail closed.
        if advanced && !["list","get","ip","--help","--version","help","run","set","rename","delete","stop","exec","suspend","clone","prune","create","import","push","pull","logout","export"].contains(command) {
            return "Golden Images are protected. Use the library controls for changes and cloning."
        }
        let reason = "Golden Images are locked. Create a clone to use or change this VM."
        switch command {
        case "run", "delete", "set", "rename", "exec", "suspend", "create", "import", "stop":
            // Structured calls put the target in a known position. Avoid
            // confusing a flag value (e.g. "4") with a machine name.
            let targets: [String]
            if advanced || command == "delete" || command == "rename" { targets = Array(args.dropFirst()) }
            else if command == "run" || command == "import" { targets = Array(args.suffix(1)) }
            else { targets = Array(args.dropFirst().prefix(1)) }
            if targets.contains(where: { image($0) != nil }) { return reason }
            if advanced && args.contains(where: { $0 == "--disk" || $0 == "--dir" || $0.contains("/") }) { return reason }
        case "clone":
            if args.contains(where: { $0.hasPrefix("--overwrite") }) || args.last.flatMap(image) != nil { return reason }
        case "export" where advanced:
            return "Use Export in the VM menu to choose a safe destination."
        case "prune":
            if !args.contains("caches") || args.contains(where: { $0.contains("vms") }) { return reason }
        default: break
        }
        return nil
    }
}

/// The vault lives beside the VM library so clonefile stays on the same
/// volume. Nothing in this directory is a registered or bootable Tart VM.
struct GoldenVault {
    let root: URL
    let pcStorage: PCStorage
    var projectDirectory = ToolCatalog.root.appendingPathComponent("projects")
    private let fm = FileManager.default
    var vault: URL { root.deletingLastPathComponent().appendingPathComponent("kiln-golden") }
    var index: URL { vault.appendingPathComponent("catalog.json") }
    func snapshot(_ image: GoldenImage) -> URL { vault.appendingPathComponent(image.id.uuidString) }
    func folder(_ image: GoldenImage) -> URL {
        image.pcID.map(pcStorage.directory) ?? root.appendingPathComponent(image.name)
    }

    func load() throws -> GoldenCatalog {
        guard fm.fileExists(atPath: vault.path) else { return GoldenCatalog() }
        guard ToolCatalog.vm(vault) != nil else { throw PCError("Check the Golden Images folder.") }
        guard fm.fileExists(atPath: index.path) else {
            guard try fm.contentsOfDirectory(atPath: vault.path).isEmpty else {
                throw PCError("The Golden Images index is missing. Check the vault before changing VMs.")
            }
            return GoldenCatalog()
        }
        let catalog = try JSONDecoder().decode(GoldenCatalog.self, from: Data(contentsOf: index))
        guard Set(catalog.images.map(\.id)).count == catalog.images.count,
              Set(catalog.images.map { $0.key.lowercased() }).count == catalog.images.count else {
            throw PCError("Duplicate Golden Image entries.")
        }
        for item in catalog.images {
            guard LibraryDrop.importNameValidation(item.name, existing: []) == nil, item.version > 0,
                  item.files.count == item.stamp.count, item.digest.count == 64,
                  item.files == Self.tartFiles && item.pcID == nil ||
                  item.pcID != nil && [Self.pcFiles, Self.pcFiles + ["nvram.fd"]].contains(item.files),
                  catalog.versions(item.family).contains(where: catalog.preferred) else {
                throw PCError("Invalid Golden Images index.")
            }
        }
        return catalog
    }

    private static let tartFiles = ["config.json", "nvram.bin", "disk.img"]
    private static let pcFiles = ["machine.json", "disk.qcow2"]
    private func save(_ catalog: GoldenCatalog) throws {
        try JSONEncoder().encode(catalog).write(to: index, options: .atomic)
    }

    // A directory lock serializes catalog writers across app instances.
    private func withLock<T>(_ work: () throws -> T) throws -> T {
        try fm.createDirectory(at: vault, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(vault.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PCError("Cannot open the Golden Images folder.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw PCError("Another Golden Image operation is active.") }
        return try work()
    }

    func select(_ item: GoldenImage) throws -> GoldenCatalog {
        try withLock {
            var catalog = try load()
            guard catalog.images.contains(item), isIntact(item) else { throw PCError("The base changed. Restore a copy first.") }
            catalog.current[item.family] = item.id
            try save(catalog)
            return catalog
        }
    }

    private func stamps(_ directory: URL, _ files: [String]) throws -> [String] {
        guard ToolCatalog.vm(directory) != nil else { throw PCError("Missing or linked machine folder.") }
        return try files.map { name in
            var info = stat()
            guard lstat(directory.appendingPathComponent(name).path, &info) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
                throw PCError("Missing or linked \(name). Choose a self-contained VM.")
            }
            return "\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec)"
        }
    }

    func attachmentProblem(_ options: VMRunOptions, shares: [SharedDirectory], catalog: GoldenCatalog) -> String? {
        guard !catalog.images.isEmpty else { return nil }
        let mounts = options.disks.filter { !$0.readOnly }.map(\.path) + shares.filter { !$0.readOnly }.map(\.path)
        let protected = ([vault] + catalog.images.map(folder)).map {
            $0.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/"
        }
        for path in mounts {
            let mount = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/"
            if protected.contains(where: { $0.hasPrefix(mount) || mount.hasPrefix($0) }) {
                return "A writable attachment includes a Golden Image. Share a narrower folder or use read-only access."
            }
        }
        return nil
    }

    func isIntact(_ image: GoldenImage) -> Bool {
        let dir = folder(image)
        return ToolCatalog.vm(dir) == image.identity && (try? stamps(dir, image.files)) == image.stamp
    }

    private func copy(_ files: [String], from source: URL, to destination: URL) throws {
        _ = try stamps(source, files)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for name in files {
                let from = source.appendingPathComponent(name), to = destination.appendingPathComponent(name)
                guard clonefile(from.path, to.path, UInt32(CLONE_NOFOLLOW)) == 0 else {
                    throw PCError("Couldn’t clone \(name). The vault requires APFS on the same volume. \(String(cString: strerror(errno)))")
                }
            }
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    func promote(_ vm: VM, identity: String, details: VMDetails, parent: UUID?, note: String) throws -> GoldenCatalog {
        try withLock {
            var catalog = try load()
            let dir = vm.pcID.map(pcStorage.directory) ?? root.appendingPathComponent(vm.Name)
            guard vm.isLocal, !vm.Running, vm.State.lowercased() == "stopped",
                  LibraryDrop.importNameValidation(vm.Name, existing: []) == nil,
                  ToolCatalog.vm(dir) == identity, catalog.image(vm.key) == nil else {
                throw PCError("Choose an unchanged, stopped local VM.")
            }
            let files: [String]
            func requireStopped() throws {
                if let id = vm.pcID {
                    let pc = try pcStorage.read(id)
                    guard pcStorage.processID(pc) == nil, pc.iso == nil else { throw PCError("Stop the PC and eject its installer.") }
                } else {
                    guard try VMInventory.state(at: dir) == "stopped",
                          VMDiskLayout.inspect(name: vm.Name, root: root) == .standalone else {
                        throw PCError("Shut down a standalone VM first. A stacked disk depends on a separate registry image.")
                    }
                }
            }
            try requireStopped()
            if let id = vm.pcID {
                files = try pcStorage.read(id).firmware == .uefi ? Self.pcFiles + ["nvram.fd"] : Self.pcFiles
            } else { files = Self.tartFiles }
            let id = UUID()
            let family = parent ?? id
            let history = catalog.versions(family)
            if parent != nil {
                guard let prior = history.first, prior.os == details.OS, (prior.pcID == nil) == vm.isTart else {
                    throw PCError("Choose a compatible maintenance clone.")
                }
            }
            let stamp = try stamps(dir, files)
            let destination = vault.appendingPathComponent(id.uuidString)
            try copy(files, from: dir, to: destination)
            do {
                let digest = try LocalVMRevision.fingerprint(name: id.uuidString, root: vault, files: files)
                guard try LocalVMRevision.fingerprint(name: dir.lastPathComponent, root: dir.deletingLastPathComponent(), files: files) == digest,
                      ToolCatalog.vm(dir) == identity, try stamps(dir, files) == stamp else { throw LocalVMRevision.Error.changedDuringRead }
                try requireStopped()
                let image = GoldenImage(id: id, family: family, version: (history.first?.version ?? 0) + 1,
                    name: vm.Name, pcID: vm.pcID, identity: identity, created: Date(), os: details.OS,
                    cpu: details.CPU, memory: details.Memory, capacity: vm.Disk ?? details.Disk, note: note,
                    digest: digest, files: files, stamp: stamp)
                catalog.images.append(image)
                catalog.current[family] = id
                try save(catalog)
                return catalog
            } catch {
                try? fm.removeItem(at: destination)
                throw error
            }
        }
    }

    // Restore into private staging and verify before assigning a fresh machine
    // identity. RENAME_EXCL prevents overwriting a VM created concurrently.
    func restore(_ image: GoldenImage, as name: String) throws -> (key: String, pc: EmulatedPC?) {
        guard LibraryDrop.importNameValidation(name, existing: []) == nil, try load().images.contains(image) else {
            throw PCError("Select a saved version and a valid new name.")
        }
        let id = UUID()
        let temp = vault.appendingPathComponent("restore-" + id.uuidString)
        try copy(image.files, from: snapshot(image), to: temp)
        defer { try? fm.removeItem(at: temp) }
        guard try LocalVMRevision.fingerprint(name: temp.lastPathComponent, root: vault, files: image.files) == image.digest else {
            throw PCError("Recovery copy failed SHA-256 verification. No VM was replaced.")
        }
        var pc: EmulatedPC?
        let destination: URL
        if let old = image.pcID {
            let file = temp.appendingPathComponent("machine.json")
            var copy = try JSONDecoder().decode(EmulatedPC.self, from: Data(contentsOf: file))
            guard copy.id == old else { throw PCError("Unexpected PC identity.") }
            copy.id = id
            copy.name = name
            copy.forwards = nil
            copy.iso = nil
            try JSONEncoder().encode(copy).write(to: file, options: .atomic)
            destination = pcStorage.directory(id)
            pc = copy
        } else {
            let file = temp.appendingPathComponent("config.json")
            guard var config = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
                throw PCError("Invalid VM configuration.")
            }
            config["macAddress"] = "02:" + (0..<5).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined(separator: ":")
            try JSONSerialization.data(withJSONObject: config).write(to: file, options: .atomic)
            destination = root.appendingPathComponent(name)
        }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw PCError("Couldn’t create the restored VM. Check for a name conflict or insufficient space.")
        }
        return (pc?.key ?? name, pc)
    }

    struct Usage: Equatable {
        var total: Int64 = 0
        var exclusive: Int64? = 0
        var shared: Int64? { exclusive.map { total - $0 } }
    }

    // APFS private size excludes shared extents. Unknown is distinct from zero.
    func usage(_ image: GoldenImage) -> Usage? {
        let dir = snapshot(image)
        guard (try? stamps(dir, image.files)) != nil else { return nil }
        var result = Usage()
        for name in image.files {
            let file = dir.appendingPathComponent(name)
            var info = stat()
            guard lstat(file.path, &info) == 0 else { return nil }
            let allocated = Int64(info.st_blocks) * 512
            result.total += allocated
            var attrs = attrlist()
            attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
            attrs.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
            var buffer = [UInt8](repeating: 0, count: 12)
            let status = getattrlist(file.path, &attrs, &buffer, 12, UInt32(FSOPT_ATTR_CMN_EXTENDED))
            let size = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
            if status == 0, buffer[0] == 12, size >= 0, size <= allocated, let count = result.exclusive {
                result.exclusive = count + size
            } else { result.exclusive = nil }
        }
        return result
    }
}
