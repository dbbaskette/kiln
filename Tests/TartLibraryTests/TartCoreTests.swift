import XCTest
@testable import TartLibrary

final class TartCoreTests: XCTestCase {
    func testArgumentTokenizerPreservesSpacesWithoutShellExpansion() throws {
        XCTAssertEqual(
            try ArgumentTokenizer.parse("tart run --dir 'sources:/Users/me/My Project:ro' vm"),
            ["run", "--dir", "sources:/Users/me/My Project:ro", "vm"]
        )
        XCTAssertEqual(try ArgumentTokenizer.parse("exec vm echo \"$(whoami)\""), ["exec", "vm", "echo", "$(whoami)"])
    }

    func testArgumentTokenizerRejectsUnclosedQuotes() {
        XCTAssertThrowsError(try ArgumentTokenizer.parse("run 'broken"))
    }

    func testShareArguments() {
        let readOnly = SharedDirectory(name: "Sources", path: "/Users/me/My Project", readOnly: true)
        let writable = SharedDirectory(name: "Build", path: "/tmp/build", readOnly: false)
        XCTAssertEqual(readOnly.tartArgument, "Sources:/Users/me/My Project:ro")
        XCTAssertEqual(writable.tartArgument, "Build:/tmp/build")
    }

    func testDecodesTartListSchema() throws {
        let data = Data("""
        [{"Source":"local","Name":"test","Disk":50,"Size":5,"Accessed":"2026-09-23T00:00:00Z","Running":false,"State":"stopped"}]
        """.utf8)
        let machines = try JSONDecoder().decode([VM].self, from: data)
        XCTAssertEqual(machines.first?.id, "local:test")
        XCTAssertEqual(machines.first?.isLocal, true)
    }

    func testDecodesTartGetSchema() throws {
        let data = Data("""
        {"OS":"darwin","CPU":4,"Memory":4096,"Disk":80,"DiskFormat":"asif","Size":"35.146","Display":"1024x768","Running":false,"State":"stopped"}
        """.utf8)
        let details = try JSONDecoder().decode(VMDetails.self, from: data)
        XCTAssertEqual(details.CPU, 4)
        XCTAssertEqual(details.Disk, 80)
    }

    func testRunningDiskImageBusyIsTransientOnlyForMatchingTartError() {
        let busy = CommandResult(
            arguments: ["list", "--format", "json"],
            output: "\"image info --plist /tmp/test/disk.img\" failed with exit code 1: Error: Failed to retrieve info for disk image: The operation couldn’t be completed. Resource temporarily unavailable",
            status: 1
        )
        XCTAssertTrue(busy.isTransientDiskImageBusy)
        XCTAssertFalse(CommandResult(arguments: busy.arguments, output: busy.output, status: 0).isTransientDiskImageBusy)
        XCTAssertFalse(CommandResult(arguments: busy.arguments, output: "Resource temporarily unavailable", status: 1).isTransientDiskImageBusy)
        XCTAssertFalse(CommandResult(arguments: busy.arguments, output: "image info --plist /tmp/test/disk.img: corrupt", status: 1).isTransientDiskImageBusy)
    }

    func testCloneCommandOffersBothDiskLayouts() throws {
        XCTAssertEqual(
            try CloneRequest(source: "local-base", name: "test-vm", mode: .standalone).arguments(),
            ["clone", "local-base", "test-vm"]
        )
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 {
            XCTAssertEqual(
                try CloneRequest(source: "ghcr.io/example/base:latest", name: "test-vm", mode: .stacked).arguments(),
                ["clone", "--stacked", "ghcr.io/example/base:latest", "test-vm"]
            )
            XCTAssertEqual(
                try CloneRequest(source: "localhost:5000/golden-gate:base", name: "test-vm", mode: .stacked, allowHTTP: true).arguments(),
                ["clone", "--stacked", "--insecure", "localhost:5000/golden-gate:base", "test-vm"]
            )
            XCTAssertThrowsError(try CloneRequest(source: "local-base", name: "test-vm", mode: .stacked).arguments())
        }
    }

    func testLocalStackedClonePlanUsesStableSafeRepositoryAndTestedTransferOptions() {
        let plan = LocalStackedClonePlan(sourceName: "My Base VM")
        XCTAssertTrue(plan.imageReference.hasPrefix("localhost:5001/tart-library/my-base-vm-"))
        XCTAssertTrue(plan.imageReference.hasSuffix(":base"))
        XCTAssertEqual(plan.imageReference, LocalStackedClonePlan(sourceName: "My Base VM").imageReference)
        XCTAssertNotEqual(plan.imageReference, LocalStackedClonePlan(sourceName: "My_Base_VM").imageReference)
        XCTAssertEqual(plan.pushArguments, [
            "push", "--insecure", "--concurrency", "1", "--chunk-size", "4", "--populate-cache",
            "My Base VM", plan.imageReference
        ])
    }

    func testLocalVMRevisionFingerprintChangesWithDiskContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vm = root.appendingPathComponent("base")
        try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("config".utf8).write(to: vm.appendingPathComponent("config.json"))
        try Data("nvram".utf8).write(to: vm.appendingPathComponent("nvram.bin"))
        let disk = vm.appendingPathComponent("disk.img")
        try Data("disk-one".utf8).write(to: disk)
        let first = try LocalVMRevision.fingerprint(name: "base", root: root)
        try Data("disk-two".utf8).write(to: disk)
        XCTAssertNotEqual(first, try LocalVMRevision.fingerprint(name: "base", root: root))
    }

    func testRunOptionsBuildSafeInstallerAndNetworkArguments() throws {
        var options = VMRunOptions()
        options.network = .bridged
        options.bridgedInterface = "en0"
        options.disks = [VMDiskAttachment(path: "/tmp/ubuntu arm64.iso", isInstaller: true)]
        options.noClipboard = true
        let args = try options.arguments(vmName: "linux-test", shares: [
            SharedDirectory(name: "build", path: "/tmp/build output", readOnly: true)
        ])
        XCTAssertEqual(args, ["run", "--no-clipboard", "--net-bridged", "en0",
                              "--dir", "build:/tmp/build output:ro",
                              "--disk", "/tmp/ubuntu arm64.iso:ro", "linux-test"])
        options.network = .softnet
        options.exposedPorts = "bad"
        XCTAssertThrowsError(try options.arguments(vmName: "linux-test", shares: []))
    }

    func testOldPreferencesDecodeWithNewOptionalFields() throws {
        let data = Data(#"{"machines":{"base":{"shares":[],"cloneSource":null}}}"#.utf8)
        let prefs = try JSONDecoder().decode(LibraryPreferences.self, from: data)
        XCTAssertNil(prefs.keepRegistryRunning)
        XCTAssertNil(prefs.machines["base"]?.runOptions)
        XCTAssertNil(prefs.machines["base"]?.displayName)
    }

    func testEarlierRunOptionsDecodeWithAdvancedDefaults() throws {
        let data = Data(#"{"network":"Shared","disks":[],"noAudio":true}"#.utf8)
        let options = try JSONDecoder().decode(VMRunOptions.self, from: data)
        XCTAssertTrue(options.noAudio)
        XCTAssertFalse(options.experimentalVNC)
        XCTAssertFalse(options.captureSystemKeys)
        XCTAssertEqual(try options.arguments(vmName: "base", shares: []), ["run", "--no-audio", "base"])
    }

    func testProvisioningRequiresSafeValues() {
        let valid = GuestProvisioning(fullName: "Test User", username: "test-user", password: "secret",
                                      automaticLogin: false, remoteLogin: true)
        XCTAssertTrue(valid.isValid)
        XCTAssertTrue(valid.tartValue.contains("enablesRemoteLogin=true"))
        let invalid = GuestProvisioning(fullName: "Test, User", username: "test", password: "secret",
                                        automaticLogin: false, remoteLogin: false)
        XCTAssertFalse(invalid.isValid)
    }

    func testNewAdministratorAccountSaysWhatToFixAndBecomesTheSavedLogin() {
        func account(_ fullName: String, _ username: String, _ password: String) -> GuestProvisioning {
            GuestProvisioning(fullName: fullName, username: username, password: password, automaticLogin: true, remoteLogin: true)
        }
        let valid = account("Test Admin", "admin", "fixture pass")
        XCTAssertNil(valid.problem)
        XCTAssertTrue(valid.isValid)
        XCTAssertEqual(valid.credentials, GuestCredentials(username: "admin", password: "fixture pass"))

        XCTAssertEqual(account("", "admin", "x").problem, "Enter the administrator's full name.")
        XCTAssertEqual(account("Test", "Admin", "x").problem, "Use a lowercase username that starts with a letter, such as admin.")
        XCTAssertEqual(account("Test", "admin", "").problem, "Enter a password for the administrator.")
        XCTAssertEqual(account("Test", "admin", "a,b").problem, "Remove commas from the name and password. Tart's first-boot options can't contain them.")
        XCTAssertEqual(account("Test", "admin", "a\nb").problem, "The password can't contain line breaks.")
        XCTAssertFalse(account("Test", "admin", "a\nb").isValid)
    }
}
