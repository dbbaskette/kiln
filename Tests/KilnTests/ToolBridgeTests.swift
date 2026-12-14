import Foundation
import XCTest

@testable import Kiln

final class ToolBridgeTests: XCTestCase {
    func testBindingsAreExplicit() throws {
        let catalog = ToolCatalog(profiles: [
            ToolProfile(
                name: "Fixture", project: "fixture", targets: ["image:fixture", "container:123"],
                tools: ["studio_checks"])
        ])
        XCTAssertNil(catalog.binding(["container:999", "image:different"]))
        XCTAssertEqual(catalog.binding(["container:123", "image:fixture"]), "container:123")
        XCTAssertEqual(catalog.binding(["container:999", "image:fixture"]), "image:fixture")
    }
    func testLiveAdapter() throws {
        let fm = FileManager.default
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        guard fm.fileExists(atPath: resources.appendingPathComponent("CI/guest.py").path) else {
            throw XCTSkip("Requires the local CI source.")
        }
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ContainerPaths.makeFolder(root.appendingPathComponent("projects"))
        defer { try? fm.removeItem(at: root) }
        let project = String(repeating: "a", count: 32)
        let target = "container:" + UUID().uuidString
        try Data("{}".utf8).write(to: root.appendingPathComponent("projects/" + project + ".json"))
        var data = ToolCatalog(
            revision: "1",
            profiles: [ToolProfile(name: "Probe", project: project, targets: [target], tools: ["studio_checks"])])
        let url = root.appendingPathComponent("tools.json")
        try JSONEncoder().encode(data).write(to: url)
        XCTAssertNil(try ToolBridge.open(["container:other"], resources: resources, root: root))
        let bridge = try XCTUnwrap(ToolBridge.open([target], resources: resources, root: root))
        defer { bridge.close() }
        let folder = bridge.directory
        let request = #"{"id":1,"method":"tools/list"}"#
        func call(_ input: String) throws -> String {
            let proc = Process()
            let stdin = Pipe()
            let stdout = Pipe()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = ["-I", "-B", folder.appendingPathComponent("studio.py").path]
            proc.standardInput = stdin
            proc.standardOutput = stdout
            try proc.run()
            try stdin.fileHandleForWriting.write(contentsOf: Data((input + "\n").utf8))
            try stdin.fileHandleForWriting.close()
            let response = stdout.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return String(decoding: response, as: UTF8.self)
        }
        XCTAssertTrue(try call(request).contains("studio_checks"))
        XCTAssertTrue(try call(#"{"id":2,"method":"tools/call","params":{"name":"studio_checks"}}"#).contains("[]"))
        XCTAssertTrue(try call(#"{"id":3,"method":"tools/call","params":{"name":"studio_mock"}}"#).contains("isError"))
        data.revision = "2"
        try JSONEncoder().encode(data).write(to: url, options: .atomic)
        XCTAssertTrue(try call(request).contains("studio_checks"))
        data.profiles[0].tools = ["studio_mock"]
        try JSONEncoder().encode(data).write(to: url, options: .atomic)
        XCTAssertTrue(try call(request).contains("studio_mock"))
        data.profiles.removeAll()
        try JSONEncoder().encode(data).write(to: url, options: .atomic)
        XCTAssertTrue(try call(request).contains(#""tools": []"#))
    }
}
