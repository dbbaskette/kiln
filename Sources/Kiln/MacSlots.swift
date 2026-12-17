import Darwin
import Foundation

/// Only macOS guests use these two slots. Tart's config lock gives us an
/// owner even for CI clones started outside the app. The system process
/// count is a best-effort lower bound for other Virtualization clients.
struct MacOccupancy: Equatable {
    var names: [String] = []
    var systemCount = 0
    var count: Int { max(names.count, systemCount) }
    var full: Bool { count >= 2 }
    var summary: String { "\(count)/2 macOS VM slots used" }

    static func read(root: URL = CloneInference.vmRoot) -> Self {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var active = [String]()
        for dir in dirs {
            guard let pid = try? VMInventory.runningPID(at: dir),
                  VMIdentity.operatingSystem(name: dir.lastPathComponent, root: root) == "darwin" else { continue }
            if let args = VMRuntimeOptions.processArguments(pid), args.contains(where: { $0.hasSuffix("/CI/storage.py") }) { continue }
            active.append(dir.lastPathComponent)
        }
        return Self(names: active.sorted(), systemCount: identityServices())
    }

    private static func identityServices() -> Int {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0 else { return 0 }
        let stride = MemoryLayout<kinfo_proc>.stride
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 64)
        size = processes.count * stride
        let status = processes.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard status == 0 else { return 0 }
        var count = 0
        var path = [CChar](repeating: 0, count: 4096)
        for var process in processes.prefix(size / stride) {
            guard withUnsafeBytes(of: &process.kp_proc.p_comm, { $0.starts(with: "com.apple.Virt".utf8) }),
                  proc_pidpath(process.kp_proc.p_pid, &path, 4096) > 0 else { continue }
            let executable = String(cString: path)
            if executable.hasPrefix("/System/Library/"),
               executable.hasSuffix("/com.apple.Virtualization.AppleVirtualPlatformIdentity") { count += 1 }
        }
        return count
    }

    static func owner(_ name: String, runs: URL = ToolCatalog.root.appendingPathComponent("runs")) -> String {
        let suite = name.replacingOccurrences(of: #"-test-\d{14}-\d+-[a-f0-9]{8}$"#, with: "", options: .regularExpression)
        let components = suite.split(separator: "-")
        let prefix: String?
        if suite.range(of: #"^(?:kiln|tart)-ci-[0-9a-f]{10}$"#, options: .regularExpression) != nil {
            prefix = components.last.map(String.init)
        } else if suite.range(of: #"^kiln-[0-9a-f]{32}-[0-9a-f]{8}$"#, options: .regularExpression) != nil {
            prefix = String(components[1])
        } else { prefix = nil }
        if let prefix, let entries = try? FileManager.default.contentsOfDirectory(atPath: runs.path) {
            let matches = entries.filter { $0.count == 32 && $0.hasPrefix(prefix) }
            if matches.count == 1, let data = try? Data(contentsOf: runs.appendingPathComponent(matches[0] + "/run.json")),
               let job = try? JSONSerialization.jsonObject(with: data) as? [String:Any],
               job["id"] as? String == matches[0], let project = job["name"] as? String {
                return project + " · Kiln"
            }
        }
        if suite != name { return VMIdentity.displayName(suite, preference: nil) + " · CI" }
        if name.hasPrefix("kiln-quick-") { return "Disposable Clone" }
        return name
    }
}

/// Closures keep the exact reviewed options in memory, never in activity logs
/// or a file containing an administrator password.
struct MacRequest: Identifiable {
    let id = UUID()
    let name: String
    let action: String
    let identity: String?
    var retries = 0
    var earliest = Date.distantPast
    let perform: @MainActor (LibraryStore) -> Void
    var label: String { action + " · " + name }
}

extension LibraryStore {
    var macSlots: MacOccupancy {
        var result = macOccupancy
        if let activeMac, result.names.count < 2, !result.names.contains(activeMac.name) {
            result.names.append(activeMac.name)
        }
        return result
    }

    func isQueued(_ name: String) -> Bool {
        macQueue.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func macButtonTitle(_ vm: VM) -> String {
        guard vm.isTart, !vm.Running, operatingSystems[vm.Name] == "darwin" else { return vm.launchTitle }
        if isQueued(vm.Name) { return "Queued" }
        return macSlots.full || !macQueue.isEmpty ? "Queue" : vm.launchTitle
    }

    func submitMac(_ name: String, action: String, identity: String? = nil, first: Bool = false,
                   perform: @escaping @MainActor (LibraryStore) -> Void) {
        guard !isQueued(name), activeMac?.name != name else { return }
        let item = MacRequest(name: name, action: action, identity: identity, perform: perform)
        macQueue.insert(item, at: first ? 0 : macQueue.count)
        checkMacQueue()
        scheduleMacQueue()
    }

    func cancelMac(_ id: UUID) {
        guard let index = macQueue.firstIndex(where: { $0.id == id }) else { return }
        let item = macQueue.remove(at: index)
        logStorage(item.label, "Cancelled before launch", true)
        checkMacQueue()
    }

    // Independent of window visibility. Never wake a hidden app to poll an empty queue.
    func scheduleMacQueue() {
        guard macWaiter == nil, !macQueue.isEmpty else { return }
        macWaiter = Task { [weak self] in
            while self?.macQueue.isEmpty == false {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { break }
                self?.checkMacQueue()
            }
            self?.macWaiter = nil
        }
    }

    func updateMacOccupancy(_ value: MacOccupancy) {
        if value != macOccupancy { macOccupancy = value }
    }

    func checkMacQueue() {
        guard let next = macQueue.first, activeMac == nil, !isBusy, !storageBusy,
              next.earliest <= Date(), startingVMs.isEmpty, pendingSkillChecks.isEmpty else { return }
        let root = CloneInference.vmRoot
        let gate = root.deletingLastPathComponent().appendingPathComponent("kiln-mac-start.lock")
        let lock: ContainerLock
        do {
            try FileManager.default.createDirectory(at: gate.deletingLastPathComponent(), withIntermediateDirectories: true)
            lock = try ContainerLock(gate)
        } catch is ContainerIssue { return }
        catch {
            macQueue.removeFirst()
            errorMessage = "Cannot coordinate macOS startup. " + error.localizedDescription
            return
        }
        updateMacOccupancy(macProbe())
        let directory = root.appendingPathComponent(next.name)
        if let identity = next.identity {
            guard Self.identity(next.name) == identity, !macOccupancy.names.contains(next.name),
                  VMIdentity.operatingSystem(name: next.name) == "darwin" else {
                macQueue.removeFirst()
                logStorage(next.label, "Skipped because the VM changed or started elsewhere.", false)
                return
            }
        } else if FileManager.default.fileExists(atPath: directory.path) {
            macQueue.removeFirst()
            errorMessage = "\(next.name) already exists. Choose another name."
            return
        }
        guard !macOccupancy.full else { return }
        macGate = lock
        macQueue.removeFirst()
        activeMac = next
        next.perform(self)
        finishMacIfIdle(next.id)
    }

    func finishMacIfIdle(_ id: UUID) {
        guard let current = activeMac, current.id == id, creating == nil,
              startingVMs[current.name] == nil, !pendingSkillChecks.contains(current.name), !isBusy else { return }
        finishMac(current.name)
    }

    func finishMac(_ name: String) {
        guard activeMac?.name == name else { return }
        activeMac = nil
        macGate = nil
        updateMacOccupancy(macProbe())
        scheduleMacQueue()
    }

    /// Only retry a confirmed capacity race during startup. A generic disk or
    /// provisioning failure is never enough, and a partial install is never overwritten.
    func retryMacIfFull(_ result: CommandResult, name: String) -> Bool {
        guard !result.succeeded, var item = activeMac, item.name == name,
              item.retries < 3 else { return false }
        let text = result.output.lowercased()
        let explicit = text.contains("vzerrordomain code=6 ") || text.contains("number of vms exceeds")
            || text.contains("virtualmachinelimitexceeded") || text.contains("number of active virtual machines")
        guard explicit || text.contains("virtual machine failed to start") else { return false }
        let occupancy = macProbe()
        guard explicit || (occupancy.full && !occupancy.names.contains(name)) else { return false }
        if item.identity == nil {
            guard !FileManager.default.fileExists(atPath: CloneInference.vmRoot.appendingPathComponent(name).path) else { return false }
        }
        item.retries += 1
        item.earliest = Date().addingTimeInterval(5 * Double(item.retries))
        macQueue.insert(item, at: 0)
        logStorage(item.label, "A different VM took the slot. Waiting to retry.", true)
        scheduleMacQueue()
        return true
    }
}
