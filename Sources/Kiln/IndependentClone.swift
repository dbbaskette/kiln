import Foundation

struct IndependentDisk: Decodable {
    let before, after: Int64
    let inode: UInt64
}

extension VMPreferences {
    // Preserve this VM's grants and identity. Only a verified version, never an
    // inferred name, can authorize a future reset to a Golden Image.
    mutating func detachBacking(identity: String, golden: GoldenCatalog) throws {
        guard machineIdentity == nil || machineIdentity == identity else {
            throw PCError("The VM identity changed. Review its settings again.")
        }
        machineIdentity = identity
        if let id = stackedGoldenID, let base = golden.images.first(where: { $0.id == id && $0.pcID == nil }) {
            cloneSource = base.key
            snapshot = SnapshotOrigin(base)
        }
        stackedGoldenID = nil
        cloneImageReference = nil
    }
}

extension LibraryStore {
    func convertToIndependent(_ vm: VM, reviewed: DiskFootprint) {
        let folder = goldenVault.cloneFolder(vm)
        guard !isBusy, !storageBusy, preparingLinks.isEmpty, !isQueued(vm.key),
              temporaryGuests[vm.key] == nil, vm.isTart, !vm.Running, vm.State.lowercased() == "stopped",
              goldenVault.root == CloneInference.vmRoot, canModify(vm.key), checkIdentity(vm.Name),
              let identity = ToolCatalog.vm(folder), (try? VMInventory.state(at: folder)) == "stopped",
              VMDiskLayout.inspect(name: vm.Name) == .stacked,
              storage.read(vm, self) == reviewed, let budget = reviewed.exclusive, budget > 0 else {
            errorMessage = "Shut down the Linked Clone and review its current storage before converting."
            return
        }
        storage.job(self, title: "Convert • " + vm.Name) {
            do {
                let result = try await StorageWorker.call(IndependentDisk.self, [
                    "action": "independent", "key": vm.key, "folder": reviewed.folder,
                    "inode": reviewed.inode, "limit": budget
                ]) { message in
                    DispatchQueue.main.async { self.operation?.stage = message }
                }
                let disk = DiskFootprint.read(folder.appendingPathComponent("disk.img"))
                guard ToolCatalog.vm(folder) == identity, disk?.inode == result.inode,
                      VMDiskLayout.inspect(name: vm.Name) == .standalone else {
                    throw PCError("The disk changed after conversion. Check the VM before starting.")
                }
                var updated = self.preferences.machines[vm.key] ?? VMPreferences()
                try updated.detachBacking(identity: identity, golden: self.golden)
                self.preferences.machines[vm.key] = updated
                self.diskLayouts[vm.key] = .standalone
                self.storage.results[vm.key] = nil
                guard self.savePreferences() else {
                    throw PCError("Disk converted. Library metadata could not be saved. Check library permissions.")
                }
                return "Independent disk · " + GoldenSpace.size(result.after) + " private, previously " + GoldenSpace.size(result.before)
            } catch {
                self.errorMessage = error.localizedDescription
                throw error
            }
        }
    }
}
