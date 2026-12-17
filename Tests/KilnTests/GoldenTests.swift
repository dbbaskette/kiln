import XCTest
@testable import Kiln

final class GoldenTests: XCTestCase {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var vault: GoldenVault { GoldenVault(root: home.appendingPathComponent("vms"), pcStorage: PCStorage(root: home.appendingPathComponent("pc"))) }
    let details = VMDetails(OS: "linux", CPU: 4, Memory: 4096, Disk: 50, DiskFormat: "raw", Size: "1 MB", Display: "1024x768", Running: false, State: "stopped")

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: home.path) { try FileManager.default.removeItem(at: home) }
    }

    private func fixture(_ name: String) throws -> VM {
        let dir = vault.root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"os":"linux","cpuCount":4,"memorySize":4294967296,"macAddress":"00:00:00:00:00:00","display":{"width":1024,"height":768}}"#.utf8)
            .write(to: dir.appendingPathComponent("config.json"))
        try Data("firmware".utf8).write(to: dir.appendingPathComponent("nvram.bin"))
        try Data(repeating: 38, count: 1_048_576).write(to: dir.appendingPathComponent("disk.img"))
        return VM(Source: "local", Name: name, Disk: 50, Size: 1, Accessed: "", Running: false, State: "stopped")
    }

    private func promote(_ vm: VM, parent: UUID? = nil, note: String = "Release") throws -> GoldenCatalog {
        try vault.promote(vm, identity: XCTUnwrap(ToolCatalog.vm(vault.root.appendingPathComponent(vm.Name))),
                          details: details, parent: parent, note: note)
    }

    func testInfrastructureDefaultsOnlyToAvailablePreparedBases() throws {
        XCTAssertNil(try InfrastructureBases(vault: vault).suggested)
        _ = try promote(fixture("Ubuntu Server"))
        let manual = try InfrastructureBases(vault: vault)
        XCTAssertNil(manual.suggested)
        XCTAssertEqual(manual.other, ["Ubuntu Server"])

        _ = try promote(fixture("Alternate"), note: GoldenImage.builderNote)
        _ = try promote(fixture("Docker Buildx"), note: GoldenImage.builderNote)
        XCTAssertEqual(try InfrastructureBases(vault: vault).suggested, "Docker Buildx")

        try Data().write(to: vault.root.appendingPathComponent("Docker Buildx/state.vzvmsave"))
        XCTAssertEqual(try InfrastructureBases(vault: vault).suggested, "Alternate")
        try Data("changed".utf8).write(to: vault.root.appendingPathComponent("Alternate/disk.img"))
        XCTAssertNil(try InfrastructureBases(vault: vault).suggested)
    }

    func testPreparedTemplateRejectsReplacementsAndUsesExclusiveNames() throws {
        let vm = try fixture("Bench Golden")
        let details = VMDetails(OS:"darwin", CPU:4, Memory:4096, Disk:50, DiskFormat:"asif", Size:"1 MB", Display:"1024x768", Running:false, State:"stopped")
        let image = try XCTUnwrap(vault.promote(vm,identity:XCTUnwrap(ToolCatalog.vm(vault.root.appendingPathComponent(vm.Name))),
                                                details:details,parent:nil,note:"").image(vm.key))
        let seed = try vault.prepareFixture(image)
        XCTAssertEqual(vault.readySeed(image,base:seed.base),seed)
        if image.supportsLinked {
            try vault.instantiate(image,seed:seed,target:"new vm")
            XCTAssertThrowsError(try vault.instantiate(image,seed:seed,target:"new vm"))
            XCTAssertThrowsError(try vault.instantiate(image,seed:seed,target:"../outside"))
            XCTAssertEqual(VMDiskLayout.inspect(name:"new vm",root:vault.root),.stacked)
            let prefs = LibraryPreferences(machines:[image.key:VMPreferences(machineIdentity:image.identity,linkedBase:seed.base)])
            XCTAssertThrowsError(try vault.retireTemplate(image,base:seed.base,preferences:prefs) { _ in XCTFail("Dependent clone") })
            try FileManager.default.removeItem(at:vault.root.appendingPathComponent("new vm"))
            var moved: URL?
            try vault.retireTemplate(image,base:seed.base,preferences:prefs) { moved = $0 }
            XCTAssertEqual(moved,vault.seedFolder(image))
        }
        try Data("changed".utf8).write(to:vault.tartCache.appendingPathComponent("content/sha256/" + seed.content))
        XCTAssertNil(vault.readySeed(image,base:seed.base))
        try Data("changed".utf8).write(to:vault.seedFolder(image).appendingPathComponent("overlay.asif"))
        XCTAssertThrowsError(try vault.instantiate(image,seed:seed,target:"other"))
    }

    func testRecoveryAndConflictingDestination() throws {
        let machine = try fixture("base")
        let image = try XCTUnwrap(promote(machine).image("BASE"))
        XCTAssertTrue(vault.isIntact(image))
        let usage = try XCTUnwrap(vault.usage(image))
        XCTAssertGreaterThan(usage.total, 0)
        if let shared = usage.shared { XCTAssertEqual(shared + (usage.exclusive ?? -1), usage.total) }
        let disk = vault.folder(image).appendingPathComponent("disk.img")
        try Data("changed".utf8).write(to: disk)
        XCTAssertFalse(vault.isIntact(image))
        XCTAssertThrowsError(try vault.restore(image, as: "base"))
        XCTAssertThrowsError(try vault.restore(image, as: ".."))
        XCTAssertEqual(try vault.restore(image, as: "recovered").key, "recovered")
        XCTAssertEqual(try Data(contentsOf: disk), Data("changed".utf8))
        XCTAssertEqual(try Data(contentsOf: vault.root.appendingPathComponent("recovered/disk.img")).count, 1_048_576)
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: vault.root.appendingPathComponent("recovered/config.json"))) as? [String: Any]
        XCTAssertNotEqual(config?["macAddress"] as? String, "00:00:00:00:00:00")
        try Data("bad".utf8).write(to: vault.snapshot(image).appendingPathComponent("disk.img"))
        XCTAssertThrowsError(try vault.restore(image, as: "corrupt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.root.appendingPathComponent("corrupt").path))
    }

    func testHistoryRollbackAndCommandProtection() throws {
        let vm = try fixture("clean")
        let v1 = try XCTUnwrap(promote(vm).images.first)
        let second = try promote(fixture("update"), parent: v1.family)
        let v2 = try XCTUnwrap(second.image("update"))
        XCTAssertEqual(v2.version, 2)
        XCTAssertTrue(second.preferred(v2))
        let rolled = try vault.select(v1)
        XCTAssertEqual(rolled, try vault.load())
        XCTAssertTrue(rolled.preferred(v1))
        XCTAssertEqual(rolled.versions(v1.family), [v2, v1])
        for args in [["run","CLEAN"], ["set","clean","--cpu","2"], ["delete","update"], ["rename","clean","old"],
                     ["prune","--entries=vms"], ["clone","x","clean"], ["clone","--overwrite","x","clean"]] {
            XCTAssertNotNil(rolled.commandProblem(args))
        }
        XCTAssertNil(rolled.commandProblem(["clone","clean","new"]))
        XCTAssertNil(rolled.commandProblem(["prune","--entries","caches"]))
        XCTAssertNil(rolled.commandProblem(["push","clean","localhost:5001/base:latest"]))
        let share = SharedDirectory(name: "root", path: home.path, readOnly: false)
        XCTAssertNotNil(vault.attachmentProblem(VMRunOptions(), shares: [share], catalog: rolled))
        let other = SharedDirectory(name: "other", path: home.appendingPathComponent("other").path, readOnly: false)
        XCTAssertNil(vault.attachmentProblem(VMRunOptions(), shares: [other], catalog: rolled))
        XCTAssertThrowsError(try promote(vm))
        let project = home.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        try Data(#"{"name":"demo","config":{"base":"clean","steps":[{"platform":"macos"}]}}"#.utf8)
            .write(to: project.appendingPathComponent("a.json"))
        XCTAssertEqual(vault.projects(using: v1, at: project), ["demo"])
        XCTAssertEqual(vault.projects(using: v2, at: project), [])
    }

    func testRejectsLinkedIncompleteSuspendedAndChangedSources() throws {
        let vm = try fixture("temporary")
        let dir = vault.root.appendingPathComponent(vm.Name)
        XCTAssertThrowsError(try vault.promote(vm, identity: "stale", details: details, parent: nil, note: ""))
        let suspended = dir.appendingPathComponent("state.vzvmsave")
        try Data().write(to: suspended)
        XCTAssertThrowsError(try promote(vm))
        try FileManager.default.removeItem(at: suspended)
        let disk = dir.appendingPathComponent("disk.img")
        try FileManager.default.removeItem(at: disk)
        XCTAssertThrowsError(try promote(vm))
        try FileManager.default.createSymbolicLink(at: disk, withDestinationURL: dir.appendingPathComponent("nvram.bin"))
        XCTAssertThrowsError(try promote(vm))
        XCTAssertTrue(try vault.load().images.isEmpty)
    }

    func testPCRecoveryChangesIDAndDropsPorts() throws {
        let pc = EmulatedPC(name: "Legacy")
        let dir = vault.pcStorage.directory(pc.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(pc).write(to: dir.appendingPathComponent("machine.json"))
        for file in ["disk.qcow2", "nvram.fd"] { try Data("pc".utf8).write(to: dir.appendingPathComponent(file)) }
        let vm = VM(Source: "qemu", Name: pc.name, Disk: 64, Size: 1, Accessed: "", Running: false, State: "stopped", pcID: pc.id)
        let image = try XCTUnwrap(vault.promote(vm, identity: XCTUnwrap(ToolCatalog.vm(dir)), details: details, parent: nil, note: "").images.first)
        let result = try vault.restore(image, as: "Legacy copy")
        let copy = try XCTUnwrap(result.pc)
        XCTAssertEqual(try vault.pcStorage.read(copy.id), copy)
        XCTAssertNil(copy.forwards)
        XCTAssertNotEqual(copy.id, pc.id)
        let child = VM(Source: "qemu", Name: copy.name, Disk: 64, Size: 1, Accessed: "", Running: false, State: "stopped", pcID: copy.id)
        let origin = SnapshotOrigin(image)
        let folder = vault.cloneFolder(child)
        let identity = try XCTUnwrap(ToolCatalog.vm(folder))
        try vault.applySnapshot(.save("UEFI"), vm: child, identity: identity, origin: origin)
        try Data("updated".utf8).write(to: folder.appendingPathComponent("nvram.fd"))
        try vault.applySnapshot(.reset, vm: child, identity: identity, origin: origin)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("nvram.fd")), Data("pc".utf8))
        XCTAssertEqual(try vault.pcStorage.read(copy.id), copy)
        XCTAssertEqual(try vault.pcStorage.read(pc.id), pc)
    }

    func testRealTartRoundTrip() throws {
        guard ProcessInfo.processInfo.environment["KILN_REAL_GOLDEN"] == "1" else { throw XCTSkip("Opt in on a host with Tart") }
        let old = getenv("TART_HOME").map { String(cString: $0) }
        defer { if let old { setenv("TART_HOME",old,1) } else { unsetenv("TART_HOME") } }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        setenv("TART_HOME", home.path, 1)
        let name = "kiln-test-" + UUID().uuidString
        let result = TartProcess.run(["create", name, "--linux", "--disk-size", "1"])
        guard result.succeeded else { XCTFail(result.output); return }
        let local = VMInventory.loadLocal(root: vault.root)
        let vm = try XCTUnwrap(local.machines.first)
        let image = try XCTUnwrap(promote(vm).image(vm.key))
        XCTAssertTrue(TartProcess.run(["clone", name, "child"]).succeeded)
        XCTAssertTrue(vault.isIntact(image))
        _ = try vault.restore(image, as: "recovered")
        let clone = TartProcess.run(["clone", "recovered", "grandchild"])
        XCTAssertTrue(clone.succeeded, clone.output)
        XCTAssertEqual(VMInventory.loadLocal(root: vault.root).machines.count, 4)
    }
}

extension GoldenTests {
    func testGuardedVersionDeletionAndRollback() throws {
        var isolated = vault
        isolated.projectDirectory = home.appendingPathComponent("projects")
        let first = try XCTUnwrap(promote(fixture("first")).images.first)
        let second = try XCTUnwrap(promote(fixture("next"), parent: first.family).image("next"))
        let unrelated = try XCTUnwrap(promote(fixture("other")).image("other"))
        let catalog = try isolated.load()
        let prefs = LibraryPreferences()
        let trash = home.appendingPathComponent("trash")
        func remove(_ name: String, _ options: LibraryPreferences = LibraryPreferences()) throws -> GoldenCatalog {
            try isolated.deleteVersion(second, typed: name, preferences: { options }, trash: {
                try FileManager.default.moveItem(at: $0, to: trash)
            })
        }
        XCTAssertThrowsError(try remove("NEXT"))
        XCTAssertThrowsError(try remove("next", LibraryPreferences(machines: ["other":VMPreferences(cloneSource: "next")])))
        var count = 0
        XCTAssertThrowsError(try isolated.deleteVersion(second, typed: "next", preferences: {
            count += 1
            if count == 2 { return LibraryPreferences(machines: ["other":VMPreferences(cloneSource: "next")]) }
            return prefs
        }, trash: { _ in XCTFail("Late dependency should block Trash") }))
        let suspended = isolated.folder(second).appendingPathComponent("state.vzvmsave")
        try Data().write(to: suspended)
        XCTAssertThrowsError(try remove("next"))
        try FileManager.default.removeItem(at: suspended)
        XCTAssertThrowsError(try isolated.deleteVersion(second, typed: "next", preferences: { prefs }, trash: { _ in throw PCError("Trash failed") }))
        XCTAssertEqual(try isolated.load(), catalog)
        XCTAssertTrue(isolated.isIntact(second))
        let projects = isolated.projectDirectory
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let record = projects.appendingPathComponent("project.json")
        try Data(#"{"name":"Demo","config":{"base":"Next","steps":[{"platform":"macos"}]}}"#.utf8).write(to: record)
        XCTAssertThrowsError(try remove("next"))
        try FileManager.default.removeItem(at: record)
        let after = try remove("next")
        XCTAssertTrue(after.preferred(first))
        XCTAssertTrue(after.preferred(unrelated))
        XCTAssertTrue(isolated.isIntact(first))
        XCTAssertEqual(after, try isolated.load())
        XCTAssertNil(after.image("next"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("Recovery/disk.img").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.appendingPathComponent("Source/disk.img").path))
        XCTAssertThrowsError(try remove("next"))
    }
}

extension GoldenTests {
    func testSnapshotPinsVersionPreservesIdentityAndCanUndo() throws {
        let base = try fixture("original")
        let first = try XCTUnwrap(promote(base).images.first)
        let origin = SnapshotOrigin(first)
        let clone = try fixture("work")
        let folder = vault.cloneFolder(clone)
        let config = folder.appendingPathComponent("config.json")
        let disk = folder.appendingPathComponent("disk.img")
        let nvram = folder.appendingPathComponent("nvram.bin")
        let identity = try XCTUnwrap(ToolCatalog.vm(folder))
        let local = Data(#"{"os":"linux","cpuCount":6,"macAddress":"02:aa:bb:cc:dd:ee"}"#.utf8)
        try local.write(to: config)
        let next = try fixture("next")
        try Data("new version".utf8).write(to: vault.cloneFolder(next).appendingPathComponent("disk.img"))
        let second = try XCTUnwrap(promote(next, parent: first.family).image(next.key))
        _ = try vault.select(second)
        func run(_ action: SnapshotAction) throws {
            try vault.applySnapshot(action, vm: clone, identity: identity, origin: origin)
        }
        try Data("one".utf8).write(to: disk)
        try Data("custom firmware".utf8).write(to: nvram)
        try run(.save("Work"))
        let point = try XCTUnwrap(vault.checkpoints(origin).first)
        try Data("two".utf8).write(to: disk)
        try run(.rollback(point))
        XCTAssertEqual(try Data(contentsOf: disk), Data("one".utf8))
        let undo = try XCTUnwrap(vault.checkpoints(origin).first)
        try run(.rollback(undo))
        XCTAssertEqual(try Data(contentsOf: disk), Data("two".utf8))
        try run(.reset)
        XCTAssertEqual(try Data(contentsOf: disk), Data(repeating: 38, count: 1_048_576))
        XCTAssertEqual(try Data(contentsOf: nvram), Data("firmware".utf8))
        try run(.rollback(point))
        XCTAssertEqual(try Data(contentsOf: nvram), Data("custom firmware".utf8))
        XCTAssertEqual(try Data(contentsOf: config), local)
        XCTAssertEqual(ToolCatalog.vm(folder), identity)
        XCTAssertTrue(vault.isIntact(first) && vault.isIntact(second))
        let settings = VMPreferences(machineIdentity: identity, snapshot: origin)
        XCTAssertEqual(try JSONDecoder().decode(VMPreferences.self, from: JSONEncoder().encode(settings)).snapshot, origin)
        XCTAssertNil(settings.cloneSettings(source: clone.Name, pinnedImage: nil, includeShares: false).snapshot)
        let prefs = LibraryPreferences(machines: [clone.key: settings])
        var isolated = vault
        isolated.projectDirectory = home.appendingPathComponent("projects")
        XCTAssertTrue(try isolated.deletionBlockers(first, preferences: prefs).contains("Clone · work"))
        for item in try vault.checkpoints(origin) { try run(.delete(item)) }
        XCTAssertTrue(try vault.checkpoints(origin).isEmpty)
    }

    func testSnapshotRejectsSubstitutionAndDamagedFiles() throws {
        let image = try XCTUnwrap(promote(fixture("source")).images.first)
        let origin = SnapshotOrigin(image)
        let child = try fixture("lab")
        let dir = vault.cloneFolder(child)
        let id = try XCTUnwrap(ToolCatalog.vm(dir))
        func run(_ action: SnapshotAction) throws {
            try vault.applySnapshot(action, vm: child, identity: id, origin: origin)
        }
        try run(.save("First"))
        let point = try XCTUnwrap(vault.checkpoints(origin).first)
        let disk = dir.appendingPathComponent("disk.img")
        let data = Data("changes".utf8)
        try data.write(to: disk)
        XCTAssertThrowsError(try vault.applySnapshot(.reset, vm: child, identity: "old", origin: origin))
        XCTAssertThrowsError(try vault.applySnapshot(.rollback(point), vm: child, identity: id, origin: SnapshotOrigin(image)))
        let suspended = dir.appendingPathComponent("state.vzvmsave")
        try Data().write(to: suspended)
        XCTAssertThrowsError(try run(.reset))
        try FileManager.default.removeItem(at: suspended)
        let saved = vault.checkpointFolder(origin).appendingPathComponent(point.id.uuidString).appendingPathComponent("disk.img")
        try Data("damaged".utf8).write(to: saved)
        XCTAssertThrowsError(try run(.rollback(point)))
        try Data("tamper".utf8).write(to: vault.snapshot(image).appendingPathComponent("disk.img"))
        XCTAssertThrowsError(try run(.reset))
        XCTAssertEqual(try Data(contentsOf: disk), data)
        let link = dir.appendingPathComponent("nvram.bin")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: disk)
        XCTAssertThrowsError(try run(.save("Unsafe")))
        XCTAssertEqual(try vault.checkpoints(origin), [point])
    }
}

extension GoldenTests {
    func testLinuxCIDependencyAndReadinessIdentity() throws {
        let vm = try fixture("Ubuntu Server")
        let image = try XCTUnwrap(promote(vm).image(vm.Name))
        let directory = home.appendingPathComponent("projects")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("pipeline.json")
        try Data(#"{"name":"API","config":{"linuxBase":"Ubuntu Server","steps":[{"platform":"linux-vm"}]}}"#.utf8).write(to: file)
        XCTAssertEqual(try vault.checkedProjects(using: image, at: directory), ["API"])
        try Data(#"{"name":"API","config":{"linuxBase":"Ubuntu Server","steps":[{"platform":"arm64"}]}}"#.utf8).write(to: file)
        XCTAssertEqual(try vault.checkedProjects(using: image, at: directory), [])
        let status = home.appendingPathComponent("readiness/\(image.id.uuidString).json")
        try FileManager.default.createDirectory(at: status.deletingLastPathComponent(), withIntermediateDirectories: true)
        for stamp in [image.stamp, ["wrong"]] {
            let result = CIReadiness(name: image.name, run: "test", log: "", date: 1, stamp: stamp, ready: true)
            try JSONEncoder().encode(result).write(to: status)
            XCTAssertEqual(CIReadiness.read(image, root: home)?.ready == true, stamp == image.stamp)
        }
    }

    func testRunnerProvenanceBoundToDirectory() throws {
        let vm = try fixture("job")
        let url = vault.root.appendingPathComponent(vm.Name)
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        for inode in [info.st_ino, info.st_ino + 1] {
            let bytes = Array("\(inode):Golden Gate".utf8)
            XCTAssertEqual(setxattr(url.path, "dev.kiln.clone-source", bytes, bytes.count, 0, 0), 0)
            let inventory = VMInventory.loadLocal(root: vault.root)
            XCTAssertEqual(inventory.recordedParents[vm.Name], inode == info.st_ino ? "Golden Gate" : nil)
        }
    }

    func testArtifactSearch() {
        let artifact = BuildArtifact(name: "report.json", path: "/demo/report.json", run: "run42", project: "API",
                                     commit: "abdef", status: "Passed", size: 14, relative: "01/artifacts/unit/report.json")
        XCTAssertTrue(artifact.matches("unit abd"))
        XCTAssertTrue(artifact.matches("run42"))
        XCTAssertFalse(artifact.matches("failed"))
    }
}
