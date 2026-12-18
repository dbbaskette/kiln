import AppKit
import SwiftUI
import XCTest
@testable import Kiln

final class RemoteDashboardTests: XCTestCase {
    func testWaitingRowsUseTicketOrderInsteadOfWallTime() {
        let later = CIRun(id: "a", project: "p", name: "p", mode: "full", status: "Queued",
                          directory: "", started: 2, queuePosition: 2, steps: [])
        let first = CIRun(id: "b", project: "p", name: "p", mode: "full", status: "Queued",
                          directory: "", started: 3, queuePosition: 1, steps: [])
        XCTAssertTrue(CIRun.activityOrder(first, later))
        XCTAssertFalse(CIRun.activityOrder(later, first))
    }

    @MainActor func testSettingsControlRealHelperOnLoopback() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("CI")
        var listener: Process?
        let controller = RemoteDashboard { arg in
            let process = Process()
            let code = """
            import sys,json
            sys.path.insert(0,sys.argv[1])
            import dashboard as d
            adapter=dict(name="test",ip="127.0.0.1",subnet="127.0.0.0/8")
            d.interfaces=lambda:[adapter]
            d.hostname=lambda:""
            server=d.Server
            d.Server=lambda *args:server(*args,port=0)
            if sys.argv[2]=="interfaces": print(json.dumps(d.interfaces()))
            else: d.serve(adapter)
            """
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", "-B", "-c", code, source.path, arg]
            process.environment = ["KILN_CI_HOME":root.path, "HOME":root.path, "PATH":"/usr/bin:/bin"]
            if arg != "interfaces" { listener = process }
            return process
        }
        defer { controller.stop() }
        XCTAssertNil(controller.sharing)
        await controller.refresh()
        XCTAssertEqual(controller.address, "127.0.0.1")
        controller.start()
        for _ in 0..<160 where controller.starting { try await Task.sleep(nanoseconds: 100_000_000) }
        let detail = try XCTUnwrap(controller.sharing, controller.issue)
        XCTAssertTrue(detail.address.hasPrefix("https://127.0.0.1:"))
        XCTAssertEqual(detail.code.count, 8)
        XCTAssertEqual(detail.fingerprint.split(separator: ":").count, 32)
        XCTAssertNotNil(RemoteDashboard.qr(detail.address))
        let host = NSHostingView(rootView: RemoteDashboardSettings(dashboard: controller))
        XCTAssertEqual(host.fittingSize, CGSize(width: 610, height: 600))
        controller.renew()
        for _ in 0..<40 where controller.sharing?.code == detail.code {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNotEqual(try XCTUnwrap(controller.sharing).code, detail.code)
        controller.stop()
        XCTAssertNil(controller.sharing)
        for _ in 0..<40 where listener?.isRunning == true {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(listener?.isRunning, false)
    }
}
