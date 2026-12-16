import AppKit
import Darwin
import UserNotifications

struct DiskFootprint: Equatable {
    let allocated: Int64
    let exclusive: Int64?
    let folder: UInt64
    let inode: UInt64
    var shared: Int64? { exclusive.map { allocated - $0 } }

    static func read(_ file: URL) -> Self? {
        var info = stat(), parent = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              lstat(file.deletingLastPathComponent().path, &parent) == 0, parent.st_mode & S_IFMT == S_IFDIR else { return nil }
        let allocated = Int64(info.st_blocks) * 512
        var attrs = attrlist()
        attrs.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrs.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 12)
        let status = getattrlist(file.path, &attrs, &buffer, 12, UInt32(FSOPT_ATTR_CMN_EXTENDED))
        let size = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        let valid = status == 0 && buffer[0] == 12 && size >= 0 && size <= allocated
        return Self(allocated: allocated, exclusive: valid ? size : nil, folder: parent.st_ino, inode: info.st_ino)
    }
}

struct StorageSurvey: Codable {
    var packages, runs, containers, registry, installers, oci, vault: Int64
    var old: Int
    var token: String
    var interrupted: [String]
}

struct RegistryPlan: Decodable {
    let count, retained: Int
    let bytes: Int64
    let token: String
}

struct DiskResult: Decodable {
    let before, allocated, after, saved: Int64
    var potential: Int64 { max(0, before - after) }
}

enum CareMode: String, Codable, CaseIterable {
    case manual = "Manual", shutdown = "Analyze on shutdown", growth = "Growth alert", scheduled = "Weekly reclaim"
}

struct CareRule: Codable {
    var mode: CareMode = .manual
    var threshold = 10
    var reference: Int64 = 0
    var last = Date()
}

struct SpacePolicy: Codable {
    var reserve = 0
    var packageBudget = 40
    var imageBudget = 80
    var hours = 24
    var keep = 1
    var rules: [String:CareRule] = [:]
    static let url = ToolCatalog.root.appendingPathComponent("storage-policy.json")
    static func load() -> Self {
        (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url))) ?? Self()
    }
    func save() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

struct StoragePoint: Codable {
    let date: Date
    let free: Int64
    let disks: [String:Int64]
    let cache: Int64
    let runs: Int64
    let recovered: Int64
    static let url = ToolCatalog.root.appendingPathComponent("storage-history.json")
    static func load() -> [Self] {
        (try? JSONDecoder().decode([Self].self, from: Data(contentsOf: url))) ?? []
    }
    static func forecast(_ samples: [Self], reserve: Int) -> Int? {
        guard let first = samples.first, let last = samples.last,
              last.date.timeIntervalSince(first.date) >= 86400, first.free > last.free else { return nil }
        let left = max(0, last.free - Int64(reserve) * 1_073_741_824)
        return Int(ceil(Double(left) / Double(first.free - last.free) * last.date.timeIntervalSince(first.date) / 86400))
    }
}

enum StorageWorker {
    static func call<T: Decodable>(_ type: T.Type, _ request: [String:Any],
                                    progress: @escaping (String) -> Void = { _ in }) async throws -> T {
        let input = try JSONSerialization.data(withJSONObject: request)
        return try await Task.detached(priority: .utility) {
            guard let script = Bundle.main.url(forResource:"storage",withExtension:"py",subdirectory:"CI") else {
                throw PCError("Build Kiln.app to include storage tools.")
            }
            let task = Process(), stdin = Pipe(), output = Pipe()
            task.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
            task.arguments = ["-I", script.path]
            task.standardInput = stdin
            task.standardOutput = output
            task.standardError = output
            try task.run()
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
            var pending = Data(), final = Data()
            while true {
                let next = output.fileHandleForReading.availableData
                if next.isEmpty { break }
                pending.append(next)
                while let end = pending.firstIndex(of: 10) {
                    final = Data(pending[..<end])
                    pending.removeSubrange(...end)
                    if let message = try? JSONDecoder().decode([String:String].self, from: final)["stage"] { progress(message) }
                }
            }
            task.waitUntilExit()
            guard task.terminationStatus == 0 else {
                let reason = try? JSONDecoder().decode([String:String].self,from:final)["error"]
                throw PCError(reason ?? String(decoding:final.suffix(400),as:UTF8.self))
            }
            return try JSONDecoder().decode(type, from:final)
        }.value
    }
}

enum JobNotice {
    static let preference = "KilnJobNotifications"
    static func enable() {
        UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) { granted, _ in
            UserDefaults.standard.set(granted, forKey:preference)
        }
    }
    static func send(_ title:String, success:Bool) {
        guard Bundle.main.bundleIdentifier == "dev.local.tartlibrary",
              UserDefaults.standard.bool(forKey:preference), !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = success ? "Kiln • Completed" : "Kiln • Needs attention"
        content.body = title
        content.sound = .default
        UNUserNotificationCenter.current().add(.init(identifier: UUID().uuidString, content:content, trigger:nil))
    }
}

@MainActor
final class StorageCenter: ObservableObject {
    @Published var policy = SpacePolicy.load()
    @Published var history = StoragePoint.load()
    @Published var survey: StorageSurvey?
    @Published var disks: [String:DiskFootprint] = [:]
    @Published var results: [String:DiskResult] = [:]
    @Published var registry: RegistryPlan?
    @Published var scanning = false
    @Published var problem: String?
    @Published var total: Int64 = 0
    @Published var free: Int64 = 0
    var timer: Timer?
    private var pendingShutdown = Set<String>()
    private var recovered: Int64 = 0

    func save() {
        do { try policy.save() } catch { problem = error.localizedDescription }
    }

    func identity(_ vm: VM, _ store: LibraryStore) -> String? {
        ToolCatalog.vm(vm.pcID.map(store.pcStorage.directory) ?? store.goldenVault.root.appendingPathComponent(vm.Name))
    }

    func read(_ vm: VM, _ store: LibraryStore) -> DiskFootprint? {
        let dir = vm.pcID.map(store.pcStorage.directory) ?? store.goldenVault.root.appendingPathComponent(vm.Name)
        let file = vm.isEmulated ? "disk.qcow2" : store.diskLayouts[vm.key] == .stacked ? "overlay.asif" : "disk.img"
        return DiskFootprint.read(dir.appendingPathComponent(file))
    }

    func monitor(_ store: LibraryStore) {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self, weak store] _ in
            Task { @MainActor in
                guard let store, let self, !store.isBusy else { return }
                store.refreshLocalState()
                self.maintain(store)
                if !store.isBusy, self.history.last.map({ Date().timeIntervalSince($0.date) > 86400 }) ?? true {
                    self.scan(store)
                }
            }
        }
    }

    func stopped(_ names: Set<String>, _ store: LibraryStore) {
        for vm in store.machines where names.contains(vm.key) {
            if let id = identity(vm,store), policy.rules[id]?.mode == .shutdown { pendingShutdown.insert(id) }
        }
        if !pendingShutdown.isEmpty {
            Task { try? await Task.sleep(for:.seconds(5)); maintain(store, automatic:false) }
        }
    }

    func maintain(_ store: LibraryStore, automatic: Bool = true) {
        guard !store.isBusy, store.macQueue.isEmpty, store.activeMac == nil, store.startingVMs.isEmpty, store.pendingSkillChecks.isEmpty else { return }
        for vm in store.machines where vm.isLocal && vm.State.lowercased() == "stopped" {
            guard let id = identity(vm,store), var rule = policy.rules[id],
                  store.promotionIssue(vm) == nil, let usage = read(vm,store), let owned = usage.exclusive, owned > 0 else { continue }
            if rule.mode == .shutdown, pendingShutdown.remove(id) != nil {
                optimize(vm, store, apply:false)
                return
            }
            if rule.mode == .growth, owned - rule.reference >= Int64(rule.threshold) * 1_073_741_824 {
                rule.reference = owned
                policy.rules[id] = rule
                save()
                store.beginOperation("Review storage • " + vm.Name,stage:"Growth alert")
                store.finishOperation(true)
                store.operation?.stage = "Exclusive storage grew by at least \(rule.threshold) GiB."
                JobNotice.send("Review storage for " + vm.Name,success:true)
            }
            if automatic, rule.mode == .scheduled, Date().timeIntervalSince(rule.last) > 604800,
               !NSApp.isActive, !ContainerLock.held(ToolCatalog.root.appendingPathComponent("queue.lock")) {
                rule.last = Date()
                policy.rules[id] = rule
                save()
                optimize(vm, store, apply:true)
                return
            }
        }
    }

    func refreshDisks(_ store: LibraryStore) {
        disks = Dictionary( store.machines.filter(\.isLocal).compactMap { vm in
            read(vm,store).map { (vm.key,$0) }
        }, uniquingKeysWith:{ first,_ in first })
    }

    func scan(_ store: LibraryStore) {
        guard !scanning else { return }
        scanning = true
        problem = nil
        refreshDisks(store)
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: FileManager.default.homeDirectoryForCurrentUser.path)
        free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        total = (attrs?[.systemSize] as? NSNumber)?.int64Value ?? 0
        Task {
            defer { scanning = false }
            do {
                let report = try await StorageWorker.call(StorageSurvey.self,["action":"survey","hours":policy.hours,"keep":policy.keep])
                survey = report
                let point = StoragePoint(date:Date(),free:free,disks:disks.mapValues(\.allocated),
                                         cache:report.oci + report.packages + report.installers,runs:report.runs,recovered:recovered)
                if let last = history.last, point.date.timeIntervalSince(last.date) < 3600, recovered == 0, last.recovered == 0 {
                    history.removeLast()
                }
                history = Array((history + [point]).suffix(180))
                recovered = 0
                try FileManager.default.createDirectory(at: ToolCatalog.root, withIntermediateDirectories:true)
                try JSONEncoder().encode(history).write(to: StoragePoint.url,options:.atomic)
            } catch { problem = error.localizedDescription }
        }
    }

    func job(_ store: LibraryStore, title:String, execute: @escaping @MainActor () async throws -> String) {
        guard !store.isBusy, store.creating == nil, store.preparingLinks.isEmpty else { return }
        store.busyCount += 1
        store.storageBusy = true
        store.beginOperation(title,stage:"Checking storage…")
        problem = nil
        Task {
            defer {
                store.endStorageInspection()
                store.busyCount -= 1
                store.refresh()
                if problem == nil { scan(store) }
            }
            do {
                try await store.waitForDiskReaders()
                let summary = try await execute()
                store.finishOperation(true)
                store.operation?.stage = summary
                store.operation?.detail = summary
                store.logStorage(title,summary,true)
                JobNotice.send(title + " • " + summary,success:true)
            } catch {
                store.finishOperation(false)
                store.operation?.detail = error.localizedDescription
                problem = error.localizedDescription
                store.logStorage(title,error.localizedDescription,false)
                JobNotice.send(title,success:false)
            }
        }
    }

    func optimize(_ vm:VM,_ store:LibraryStore, apply:Bool, compress:Bool = false) {
        guard let live = store.machines.first(where: { $0.id == vm.id }), live.State.lowercased() == "stopped", !live.Running,
              let usage = read(vm,store), store.canModify(vm.key),
              store.promotionIssue(live) == nil, store.goldenVault.root == CloneInference.vmRoot else {
            problem = store.promotionIssue(vm) ?? "Machine changed or unavailable. Refresh and retry."
            return
        }
        if let pc = store.pcs[vm.key] {
            do { try store.requireStopped(pc) } catch { problem = error.localizedDescription; return }
        }
        results[vm.key] = nil
        job(store,title:(apply ? "Reclaim • " : "Analyze • ") + vm.Name) {
            let report = try await StorageWorker.call(DiskResult.self,
                ["action":apply ? "compact" : "analyze", "key":vm.key, "inode":usage.inode,
                 "folder":usage.folder, "pc":vm.isEmulated, "compress":compress]) { message in
                    DispatchQueue.main.async { store.operation?.stage = message }
                }
            self.results[vm.key] = report
            self.recovered += report.saved
            if report.saved > 0 { return VMStorageUsage.format(report.saved) + " less exclusive storage" }
            return report.potential == 0 ? "Original kept • No net savings" : VMStorageUsage.format(report.potential) + " could be reclaimed"
        }
    }
}

extension LibraryStore {
    func logStorage(_ title:String,_ message:String,_ success:Bool) {
        activity.insert(ActivityEntry(arguments:[title],output:message,status:success ? 0 : 1, storage:true),at:0)
        activity = Array(activity.prefix(100))
    }
}
