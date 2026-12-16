import Foundation
import Darwin

/// Stored with the clone's identity. A display name or inferred relationship
/// alone must never be enough to authorize replacing a disk.
struct SnapshotOrigin: Codable, Equatable {
    let owner: UUID
    let baseID: UUID
    let title: String

    init(_ image: GoldenImage) {
        owner = UUID()
        baseID = image.id
        title = image.name + " · " + image.label
    }
}

struct Checkpoint: Codable, Identifiable, Equatable {
    let id: UUID
    let origin: SnapshotOrigin
    let name: String
    let created: Date
    let stamp: [String]
    let format: String
}

enum SnapshotAction {
    case save(String), reset, rollback(Checkpoint), delete(Checkpoint)

    var title: String {
        switch self {
        case .save: return "Save Checkpoint"
        case .reset: return "Reset to Golden"
        case .rollback: return "Roll Back"
        case .delete: return "Delete Checkpoint"
        }
    }
}

extension GoldenVault {
    func cloneFolder(_ vm: VM) -> URL {
        vm.pcID.map(pcStorage.directory) ?? root.appendingPathComponent(vm.Name)
    }

    func checkpointFolder(_ origin: SnapshotOrigin) -> URL {
        vault.appendingPathComponent("points-" + origin.owner.uuidString)
    }

    func checkpoints(_ origin: SnapshotOrigin) throws -> [Checkpoint] {
        let dir = checkpointFolder(origin)
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return [] }
        guard ToolCatalog.vm(vault) != nil, ToolCatalog.vm(dir) != nil else { throw PCError("Check the checkpoint folder.") }
        return try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).map { url in
            guard ToolCatalog.vm(url) != nil else { throw PCError("Unexpected file in checkpoint history.") }
            _ = try stamps(url, ["point.json"])
            let point = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: url.appendingPathComponent("point.json")))
            guard point.origin == origin, point.id.uuidString == url.lastPathComponent else {
                throw PCError("Checkpoint identity changed.")
            }
            return point
        }.sorted { $0.created > $1.created }
    }

    /// Keep the live folder and configuration in place. Kiln grants, port
    /// rules, machine identifiers and the NIC all belong to this clone.
    func applySnapshot(_ action: SnapshotAction, vm: VM, identity: String, origin: SnapshotOrigin) throws {
        try withLock {
            let catalog = try load()
            let live = cloneFolder(vm)
            guard vm.isLocal, !vm.Running, vm.State.lowercased() == "stopped",
                  LibraryDrop.importNameValidation(vm.Name, existing: []) == nil,
                  catalog.image(vm.key) == nil, ToolCatalog.vm(live) == identity,
                  let image = catalog.images.first(where: { $0.id == origin.baseID }),
                  (image.pcID == nil) == vm.isTart, image.identity != identity else {
                throw PCError("Check the clone identity, original Golden version and power state.")
            }
            let files = Array(image.files.dropFirst())
            let config = image.files[0]
            let before = try stamps(live, image.files)
            func format(at folder: URL) throws -> String {
                let data = try Data(contentsOf: folder.appendingPathComponent(config))
                if vm.isEmulated {
                    return try JSONDecoder().decode(EmulatedPC.self, from: data).firmware.rawValue
                }
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw PCError("Unreadable VM configuration.")
                }
                return json["diskFormat"] as? String ?? "raw"
            }
            let diskFormat = try format(at: live)
            func checkLive() throws {
                guard ToolCatalog.vm(live) == identity, try stamps(live, image.files) == before else {
                    throw LocalVMRevision.Error.changedDuringRead
                }
                if let id = vm.pcID {
                    let pc = try pcStorage.read(id)
                    guard pc.name == vm.Name, pcStorage.processID(pc) == nil,
                          (pc.firmware == .uefi) == files.contains("nvram.fd") else {
                        throw PCError("Stop this PC and check its firmware.")
                    }
                } else {
                    guard VMDiskLayout.inspect(name: vm.Name, root: root) == .standalone,
                          !FileManager.default.fileExists(atPath: live.appendingPathComponent("state.vzvmsave").path) else {
                        throw PCError("Shut down a standalone clone completely first.")
                    }
                }
            }
            // Tart holds a POSIX write lock while running. Keep our descriptor
            // open and avoid reopening config.json until the transaction ends.
            let fd = open(live.appendingPathComponent(config).path, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { throw PCError("Cannot open the clone configuration.") }
            defer { close(fd) }
            var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_WRLCK), l_whence: Int16(SEEK_SET))
            guard fcntl(fd, F_SETLK, &lock) == 0 else { throw PCError("The VM is in use. Shut it down first.") }
            try checkLive()
            let fm = FileManager.default
            let history = checkpointFolder(origin)
            let points = try checkpoints(origin)
            if !fm.fileExists(atPath: history.path) {
                try fm.createDirectory(at: history, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            }
            guard ToolCatalog.vm(history) != nil else { throw PCError("Invalid checkpoint location.") }

            func save(_ title: String) throws {
                let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= 80 else { throw PCError("Enter a checkpoint name up to 80 characters.") }
                let id = UUID()
                let pending = history.appendingPathComponent(".new-" + id.uuidString)
                try copy(files, from: live, to: pending)
                defer { try? fm.removeItem(at: pending) }
                let point = Checkpoint(id: id, origin: origin, name: name, created: Date(),
                                       stamp: try stamps(pending, files), format: diskFormat)
                try JSONEncoder().encode(point).write(to: pending.appendingPathComponent("point.json"), options: .atomic)
                try checkLive()
                try fm.moveItem(at: pending, to: history.appendingPathComponent(id.uuidString))
            }

            let stage = history.appendingPathComponent(".restore-" + UUID().uuidString)
            var staged = false
            defer { if staged { try? fm.removeItem(at: stage) } }
            switch action {
            case .save(let name):
                return try save(name)
            case .delete(let point), .rollback(let point):
                let source = history.appendingPathComponent(point.id.uuidString)
                guard points.contains(point), try stamps(source, files) == point.stamp,
                      Set(try fm.contentsOfDirectory(atPath: source.path)) == Set(files + ["point.json"]) else {
                    throw PCError("Checkpoint files changed. Nothing was replaced.")
                }
                if case .delete = action {
                    try fm.removeItem(at: source)
                    if points.count == 1 { _ = rmdir(history.path) }
                    return
                }
                guard diskFormat == point.format else { throw PCError("The disk format changed since this checkpoint.") }
                try copy(files, from: source, to: stage)
                staged = true
                guard try stamps(source, files) == point.stamp else { throw LocalVMRevision.Error.changedDuringRead }
                try save("Before rollback")
            case .reset:
                try copy(image.files, from: snapshot(image), to: stage)
                staged = true
                guard try LocalVMRevision.fingerprint(name: stage.lastPathComponent, root: history, files: image.files) == image.digest,
                      try format(at: stage) == diskFormat else {
                    throw PCError("Golden recovery verification failed or the disk format changed.")
                }
                try save("Before reset")
            }
            try checkLive()
            var swapped: [String] = []
            func swap(_ name: String) -> Bool {
                renamex_np(live.appendingPathComponent(name).path, stage.appendingPathComponent(name).path, UInt32(RENAME_SWAP)) == 0
            }
            for file in files {
                guard swap(file) else {
                    for prior in swapped.reversed() where !swap(prior) {
                        staged = false
                        throw PCError("Incomplete restore. Keep the VM stopped. Recover from the safety checkpoint in \(history.path).")
                    }
                    throw PCError("Couldn’t replace \(file). The original disk is in place.")
                }
                swapped.append(file)
            }
        }
    }
}

extension LibraryStore {
    func checkpointRemovalIssue(_ vm: VM) -> String? {
        guard let origin = preferences.machines[vm.key]?.snapshot else { return nil }
        do {
            return try goldenVault.checkpoints(origin).isEmpty ? nil :
                "This VM has saved checkpoints. Delete them in \(CheckpointLabels.title) before deleting or promoting the VM."
        } catch { return error.localizedDescription }
    }

    func runSnapshot(_ action: SnapshotAction, vm: VM, origin: SnapshotOrigin) async throws {
        guard !isBusy, !storageBusy, goldenProblem == nil, !isQueued(vm.key), startingVMs.isEmpty,
              vm.pcID.map({ pcProcesses[$0] == nil }) ?? true,
              !pendingSkillChecks.contains(vm.key), temporaryGuests[vm.key] == nil,
              let live = machines.first(where: { $0.key == vm.key }), live.Name == vm.Name,
              preferences.machines[vm.key]?.snapshot == origin,
              let identity = preferences.machines[vm.key]?.machineIdentity else {
            throw PCError("Wait for other operations and check the clone identity.")
        }
        storageBusy = true
        busyCount += 1
        beginOperation(action.title + " · " + vm.Name, stage: "Verifying the disk and saved version…")
        defer {
            endStorageInspection()
            busyCount -= 1
            refresh()
        }
        do {
            try await waitForDiskReaders()
            let vault = goldenVault
            try await Task.detached(priority: .userInitiated) {
                try vault.applySnapshot(action, vm: live, identity: identity, origin: origin)
            }.value
            storage.results[vm.key] = nil
            finishOperation(true)
            logStorage(action.title + " · " + vm.Name, origin.title, true)
        } catch {
            finishOperation(false)
            throw error
        }
    }
}
