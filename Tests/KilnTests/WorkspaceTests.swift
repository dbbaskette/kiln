import XCTest
@testable import Kiln

final class WorkspaceTests: XCTestCase {
    func testStudioUpgradeKeepsLibraryDataAndKeychainIdentity() {
        let support = BackgroundRegistry.supportDirectory
        XCTAssertTrue(support.path.hasSuffix("/Library/Application Support/Tart Library"))
        XCTAssertEqual(PreferenceFile.url, support.appendingPathComponent("library.json"))
        XCTAssertEqual(GuestCredentialStore.service, "dev.local.tartlibrary.guest-login")
        if ProcessInfo.processInfo.environment["TART_CONTAINER_HOME"] == nil {
            XCTAssertEqual(ContainerPaths.standard.root.path, support.appendingPathComponent("Containers").path)
        }
    }

    func testReplacementCannotReuseAccess() {
        var library = LibraryPreferences(machines: ["test": VMPreferences(machineIdentity: "one",
            shares: [SharedDirectory(name: "test", path: "/test", readOnly: false)], credentialID: "fixture")])
        XCTAssertFalse(library.reconcile("test", identity: "one"))
        XCTAssertTrue(library.reconcile("test", identity: "two"))
        XCTAssertNil(library.machines["test"]?.credentialID)
        XCTAssertEqual(library.machines["test"]?.shares.count, 0)
        XCTAssertEqual(library.pendingAccess?["test"]?.credentialID, "fixture")
    }

    func testPipelineReviewAndInvalidFile() throws {
        let payload = #"{"id":"repo","name":"Demo","path":"/tmp/Demo","text":"{}","pipelineFile":".kiln-ci.yml","revision":"123"}"#
        var project = try JSONDecoder().decode(CIProject.self, from: Data(payload.utf8))
        XCTAssertEqual(project.source, ".kiln-ci.yml")
        XCTAssertTrue(project.needsWriteConfirmation)
        project.pipelineFile = nil
        project.generated = true
        XCTAssertFalse(project.needsWriteConfirmation)
        project.hasLocalPlan = true
        XCTAssertTrue(project.needsWriteConfirmation)
        project.pipelineError = "Fix the file"
        XCTAssertFalse(project.supports("scan"))
        XCTAssertEqual(project.source, "Fix the file")
    }

    func testReleaseOnlyPlan() {
        let project = CIProject(id: "fixture", name: "fixture", path: "", text: #"{"steps":[{"when":"release"}]}"#)
        XCTAssertFalse(project.supports("full"))
        XCTAssertTrue(project.supports("release"))
    }

    func testStackWorkspaceAndLiveCounters() throws {
        XCTAssertEqual(StudioArea.stacks.first, "stacks")
        XCTAssertEqual(StudioArea.projects.first, "Dashboard")
        XCTAssertEqual(StudioArea.kubernetes.first, "kubernetes")
        XCTAssertEqual(StudioArea.kubernetes.tools.map(\.id), ["kubernetes", "k8s-containers", "k8s-network", "k8s-volumes", "k8s-helm", "k8s-events", "k8s-topology"])
        XCTAssertEqual(StudioTool.find("migration")?.area, .stacks)
        XCTAssertEqual(StudioArea.stacks.shortcut, "8")
        XCTAssertEqual(StudioArea.kubernetes.shortcut, "9")
        XCTAssertEqual(StudioArea.allCases.prefix(4).map(\.shortcut), Array("1289"))
        for area in StudioArea.allCases {
            XCTAssertFalse(area.related.contains(where: { $0.area == area }))
        }
        for (query, page) in ["k8s pods": "kubernetes", "Kubernetes port": "k8s-network",
                              "valkey": "Data services", "buildpacks": "builds", "testcontainers": "infrastructure"] {
            XCTAssertTrue(try XCTUnwrap(StudioTool.find(page)).matches(query), query)
        }
        XCTAssertTrue(try XCTUnwrap(StudioTool.find("kubernetes")).isExactMatch("K8s"))
        XCTAssertEqual(StudioTool.find("templates")?.area, .stacks)
        XCTAssertTrue(StackTemplate.test.yaml.contains("exitFrom: check"))
        let raw = #"{"id":"abc","project":"pid","mode":"stack","status":"Running","started":1,"name":"demo","directory":"/tmp","steps":[{"platform":"arm64","status":"Running","name":"web","networkBytes":5000000000,"ports":[{"host":8090,"guest":80}]}]}"#
        let run = try JSONDecoder().decode(CIRun.self, from: Data(raw.utf8))
        XCTAssertTrue(run.active)
        XCTAssertEqual(run.steps.first?.networkBytes, 5000000000)
        XCTAssertEqual(run.steps.first?.ports?.first?.title, "8090 → 80")
        XCTAssertEqual(run.steps.first?.ports?.first?.loopback, "127.0.0.1:8090")
    }

    func testStudioMenuShortcutsAreDistinct() {
        XCTAssertEqual(Set(StudioDestination.allCases.map { $0.key.character }), Set("123456789"))
    }

    private func vm(_ name: String, running: Bool = false, source: String = "local") -> VM {
        VM(Source: source, Name: name, Disk: 50, Size: 12, Accessed: "", Running: running, State: running ? "running" : "stopped")
    }

    func testCloneNamesSkipLocalCollisionsWithoutCountingRegistryEntries() {
        let machines = [vm("Base-Clone"), vm("base-clone-2"), vm("base-clone-4"), vm("base-clone-3", source: "oci")]
        XCTAssertEqual(VMIdentity.availableCloneName("base-clone", machines: machines), "base-clone-3")
        XCTAssertEqual(VMIdentity.availableCloneName("other-clone", machines: machines), "other-clone")
    }

    func testArtworkOverridesAreLocalAndBackwardCompatible() throws {
        var settings = try JSONDecoder().decode(VMPreferences.self, from: Data(#"{"shares":[]}"#.utf8))
        XCTAssertEqual(GuestArtwork.resolve(name: "Golden Gate", os: "darwin", preferences: settings), .bridge)
        settings.artwork = GuestArtwork.coast.rawValue
        let copy = try JSONDecoder().decode(VMPreferences.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(GuestArtwork.resolve(name: "Golden Gate", os: "darwin", preferences: copy), .coast)
        let clone = copy.cloneSettings(source: "Golden Gate", pinnedImage: nil, includeShares: false)
        XCTAssertEqual(GuestArtwork.resolve(name: "Golden Gate QA", os: "darwin", preferences: clone), .alpine)
        settings.artwork = "unknown"
        XCTAssertEqual(GuestArtwork.resolve(name: "Ubuntu", os: "linux", preferences: settings), .desert)
    }

    func testLaunchActionReflectsGuestState() {
        XCTAssertEqual(vm("Stopped").launchTitle, "Start")
        XCTAssertEqual(vm("Running", running: true).launchTitle, "Connect")
        let suspended = VM(Source: "local", Name: "Sleeping", Disk: nil, Size: 0, Accessed: "", Running: false, State: "suspended")
        XCTAssertEqual(suspended.launchTitle, "Resume")
    }

    func testGalleryOrderAndAllocatedMemory() {
        let machines = [vm("Zulu", running: true), vm("Alpha"), vm("Bravo")]
        let preferences = ["Bravo": VMPreferences(favorite: true), "Zulu": VMPreferences(displayName: "Beta")]
        XCTAssertEqual(GalleryOrder.favorites.sorted(machines, preferences: preferences).map(\.Name), ["Bravo", "Alpha", "Zulu"])
        XCTAssertEqual(GalleryOrder.running.sorted(machines, preferences: preferences).map(\.Name), ["Zulu", "Alpha", "Bravo"])
        XCTAssertEqual(GalleryOrder.name.sorted(machines, preferences: preferences).map(\.Name), ["Alpha", "Zulu", "Bravo"])
        let details = VMDetails(OS: "darwin", CPU: 4, Memory: 4096, Disk: 50, DiskFormat: "raw",
                                Size: "", Display: "", Running: true, State: "running")
        let total = VMAllocation(machines: machines + [vm("Other", running: true), vm("remote", running: true, source: "oci")],
                                 details: ["Zulu": details, "Alpha": details])
        XCTAssertEqual(total.running, 2)
        XCTAssertEqual(total.unknown, 1)
        XCTAssertEqual(total.cpu, 4)
        XCTAssertEqual(total.memoryMB, 4096)
    }

    func testCloneSettingsSeparateIdentitySharesAndWritableDrives() {
        var source = VMPreferences(shares: [SharedDirectory(name: "Work", path: "/tmp", readOnly: false)],
                                   favorite: true, publishedImageDigest: "source", displayName: "Master",
                                   note: "private", purpose: "base", credentialID: "key")
        var options = VMRunOptions()
        options.exposedPorts = "8080:80"
        options.disks = [VMDiskAttachment(path: "/writable", readOnly: false)]
        source.runOptions = options
        let clone = source.cloneSettings(source: "mac", pinnedImage: "digest", includeShares: false)
        XCTAssertEqual(clone.cloneSource, "mac")
        XCTAssertEqual(clone.cloneImageReference, "digest")
        XCTAssertNil(clone.credentialID)
        XCTAssertNil(clone.displayName)
        XCTAssertNil(clone.note)
        XCTAssertNil(clone.purpose)
        XCTAssertNil(clone.favorite)
        XCTAssertNil(clone.publishedImageDigest)
        XCTAssertEqual(clone.shares, [])
        XCTAssertEqual(clone.runOptions?.disks, [])
        XCTAssertEqual(clone.runOptions?.exposedPorts, "")
        XCTAssertEqual(source.cloneSettings(source: "mac", pinnedImage: nil, includeShares: true).shares, source.shares)
        XCTAssertNotNil(source.unavailableAttachment)
        XCTAssertNil(clone.unavailableAttachment)
    }

    func testSocketAndAccessorySettingsRoundTrip() throws {
        var options = try JSONDecoder().decode(VMRunOptions.self, from: Data("{}".utf8))
        XCTAssertEqual(try options.arguments(vmName: "test", shares: []), ["run", "test"])
        options.noUSB = true
        options.vsockPorts = "1234, 80000"
        let decoded = try JSONDecoder().decode(VMRunOptions.self, from: JSONEncoder().encode(options))
        XCTAssertEqual(try decoded.arguments(vmName: "test", shares: []),
                       ["run", "--no-usb-accessories", "--vsock-socket", "1234", "--vsock-socket", "80000", "test"])
        XCTAssertTrue(decoded.replacingNetwork(with: VMRunOptions()).noUSB)
        XCTAssertEqual(VMRunOptions().replacingNetwork(with: decoded).vsockPorts, options.vsockPorts)
        for bad in ["1,1", "1,", "0", "-1", "4294967295", "foo"] {
            options.vsockPorts = bad
            XCTAssertThrowsError(try options.arguments(vmName: "test", shares: []))
        }
    }

    func testCloneRejectsOptionsAndUnsafeDestination() {
        XCTAssertThrowsError(try CloneRequest(source: "--help", name: "target", mode: .standalone, allowHTTP: false).arguments())
        XCTAssertThrowsError(try CloneRequest(source: "base", name: "../target", mode: .standalone, allowHTTP: false).arguments())
    }

    func testInlineProvisioningRedaction() {
        let fixture = UUID().uuidString
        let safe = CommandResult(arguments: ["run", "--provisioning-opts=username=user,password=\(fixture)", "vm"],
                                 output: "failed \(fixture)", status: 1).redactedForActivity
        XCTAssertEqual(safe.arguments, ["run", "--provisioning-opts=<redacted>", "vm"])
        XCTAssertEqual(safe.output, "failed <redacted>")
    }

    func testGuestReceiver() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let name = "space '$() &.bin"
        let file = dir.appendingPathComponent("Tart Inbox").appendingPathComponent(name)
        func receive(_ data: Data, size: Int) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.environment = ["HOME": dir.path, "PATH": "/usr/bin:/bin"]
            process.arguments = ["-c", GuestTransfer.receiver, "receive", name, String(size)]
            let pipe = Pipe()
            process.standardInput = pipe
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            try pipe.fileHandleForWriting.write(contentsOf: data)
            try pipe.fileHandleForWriting.close()
            process.waitUntilExit()
            return process.terminationStatus
        }
        let data = Data([0, 0xff, 0x02, 0x80])
        XCTAssertNotEqual(try receive(data, size: 5), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try receive(data, size: data.count), 0)
        XCTAssertNotEqual(try receive(Data(), size: 0), 0)
        XCTAssertEqual(try Data(contentsOf: file), data)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try receive(Data(), size: 0), 0)
        XCTAssertEqual(try Data(contentsOf: file), Data())
    }

    func testLiveTransferToDisposableVM() throws {
        guard let name = ProcessInfo.processInfo.environment["TART_TEST_TRANSFER_VM"],
              name.hasPrefix("tart-workspace-test-") else { throw XCTSkip("Needs a disposable workspace guest") }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Tart ' $() \(UUID().uuidString).bin")
        let data = Data((0..<131_072).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let sent = GuestTransfer.send(file, to: name)
        XCTAssertTrue(sent.succeeded, sent.output)
        guard sent.succeeded else { return }
        let check = TartProcess.run(["exec", name, "/bin/sh", "-c", #"base64 < "$HOME/Tart Inbox/$1""#, "check", file.lastPathComponent], timeout: 15)
        XCTAssertTrue(check.succeeded)
        XCTAssertTrue(Data(base64Encoded: check.output, options: .ignoreUnknownCharacters) == data)
        XCTAssertFalse(GuestTransfer.send(file, to: name).succeeded)
    }
}
