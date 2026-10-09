import XCTest
@testable import TartLibrary

final class LibraryInteractionTests: XCTestCase {
    private func vm(_ name: String) -> VM {
        VM(Source: "local", Name: name, Disk: 20, Size: 1, Accessed: "", Running: false, State: "stopped")
    }

    func testFamilyOrderAndNestedIndentationSurviveUnsortedInventory() {
        let rows = VMFamilies.rows([vm("grandchild"), vm("base"), vm("child"), vm("other")],
                                   parents: ["child": "base", "grandchild": "child"], collapsed: [])
        XCTAssertEqual(rows.map { $0.vm.Name }, ["base", "child", "grandchild", "other"])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 2, 0])
        XCTAssertEqual(rows.map(\.hasChildren), [true, true, false, false])
    }

    func testCollapsedFamilyHidesAllDescendantsWithoutHidingOtherVMs() {
        let rows = VMFamilies.rows([vm("base"), vm("child"), vm("grandchild"), vm("other")],
                                   parents: ["child": "base", "grandchild": "child"], collapsed: ["base"])
        XCTAssertEqual(rows.map { $0.vm.Name }, ["base", "other"])
        XCTAssertTrue(rows[0].hasChildren)
    }

    func testFilteredOutBaseAndMalformedProvenanceKeepVMsVisible() {
        let machines = [vm("orphan"), vm("self"), vm("a"), vm("b")]
        let rows = VMFamilies.rows(machines, parents: ["orphan": "missing", "self": "self", "a": "b", "b": "a"], collapsed: [])
        XCTAssertEqual(Set(rows.map(\.id)), Set(machines.map(\.id)))
        XCTAssertEqual(rows.count, machines.count)
        XCTAssertEqual(rows.first?.depth, 0)
    }

    func testDropValidationRequiresOneExistingFileOrFolderOfTheRightKind() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("My VM.tvm")
        let text = root.appendingPathComponent("notes.txt")
        try Data().write(to: archive); try Data().write(to: text)
        XCTAssertEqual(LibraryDrop.importFile([archive]), archive)
        XCTAssertNil(LibraryDrop.importFile([archive, archive]))
        XCTAssertNil(LibraryDrop.importFile([text]))
        XCTAssertNil(LibraryDrop.importFile([root]))
        XCTAssertEqual(LibraryDrop.folder([root]), root)
        XCTAssertNil(LibraryDrop.folder([archive]))
        XCTAssertNil(LibraryDrop.importFile([root.appendingPathComponent("missing.tvm")]))
        XCTAssertNil(LibraryDrop.folder([URL(string: "https://example.com/folder")!]))
        XCTAssertNil(LibraryDrop.shareValidation(name: "Documents", path: root.path, existing: []))
        XCTAssertNotNil(LibraryDrop.shareValidation(name: "Documents", path: root.path,
                            existing: [SharedDirectory(name: "Documents", path: root.path, readOnly: false)]))
        XCTAssertNotNil(LibraryDrop.shareValidation(name: "Documents", path: archive.path, existing: []))
        XCTAssertNotNil(LibraryDrop.shareValidation(name: "a:b", path: root.path, existing: []))
        XCTAssertNotNil(LibraryDrop.shareValidation(name: "Documents", path: "", existing: []))
    }

    func testImportNamesCannotOverwriteVMsOrEscapeTheLibrary() {
        for name in ["", " ", "..", ".", "../base", "host:tag", "-option", "line\nbreak", "a\\b"] {
            XCTAssertNotNil(LibraryDrop.importNameValidation(name, existing: []), name)
        }
        XCTAssertNotNil(LibraryDrop.importNameValidation(" base ", existing: ["base"]))
        XCTAssertNotNil(LibraryDrop.importNameValidation("BASE", existing: ["base"]))
        XCTAssertNil(LibraryDrop.importNameValidation("My Linux VM", existing: ["base"]))
    }

    func testFriendlyNameHonorsUserPreference() {
        XCTAssertEqual(VMIdentity.displayName("linux-test_vm", preference: nil), "Linux Test Vm")
        XCTAssertEqual(VMIdentity.displayName("linux-test_vm", preference: "Linux CI"), "Linux CI")
        XCTAssertEqual(VMIdentity.displayName("linux-test_vm", preference: "  "), "Linux Test Vm")
    }
    func testIndependentDraftsPreserveLatestSavedNetworkAndDevices() {
        var networkDraft = VMRunOptions()
        networkDraft.network = .softnet
        networkDraft.exposedPorts = "2222:22"
        networkDraft.softnetAllow = "192.168.0.0/24"
        var savedDevices = VMRunOptions()
        savedDevices.noClipboard = true
        savedDevices.disks = [VMDiskAttachment(path: "/tmp/test.iso", readOnly: true, isInstaller: true)]
        let networkSave = savedDevices.replacingNetwork(with: networkDraft)
        XCTAssertEqual(networkSave.network, .softnet)
        XCTAssertTrue(networkSave.noClipboard)
        XCTAssertEqual(networkSave.disks, savedDevices.disks)
        var deviceDraft = VMRunOptions()
        deviceDraft.noAudio = true
        let deviceSave = deviceDraft.replacingNetwork(with: networkSave)
        XCTAssertTrue(deviceSave.noAudio)
        XCTAssertEqual(deviceSave.exposedPorts, "2222:22")
        XCTAssertEqual(deviceSave.softnetAllow, "192.168.0.0/24")
    }

}
