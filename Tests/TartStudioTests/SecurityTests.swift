import XCTest
@testable import TartStudio

final class SecurityTests: XCTestCase {
    func testFilteringAndExpiration() throws {
        let data = Data(#"""
        {"latest":true,"previous":"a","policy":"block-new","blocked":1,"rows":[
          {"id":"x","rule":"DS-0002","severity":"HIGH","target":"console/Dockerfile","package":"","installed":"","fixed":"","change":"accepted","risk":{"reason":"test fixture","expires":1000}},
          {"id":"y","rule":"CVE-test","severity":"HIGH","target":"Java","package":"org.demo:lib","installed":"1","fixed":"2","change":"new"}
        ]}
        """#.utf8)
        let report = try JSONDecoder().decode(SecurityReport.self, from: data)
        let before = Date(timeIntervalSince1970: 900)
        let after = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(report.filtered("accepted", query: "fixture", at: before).first?.id, "x")
        XCTAssertEqual(report.filtered("existing", query: "dockerfile", at: after).first?.id, "x")
        XCTAssertEqual(report.filtered("new", query: "DEMO", at: before).first?.id, "y")
        XCTAssertTrue(report.filtered("accepted", query: "", at: after).isEmpty)
    }

    @MainActor
    func testNavigationToExactReportFromProject() {
        let desk = CIDesk()
        desk.snapshot.projects = [CIProject(id: "project", name: "Demo", path: "/demo", text: "{}")]
        desk.select("project")
        desk.security(project: "project", run: "old")
        XCTAssertEqual(desk.securityRun, "old")
        XCTAssertEqual(desk.selection, "security")
        desk.security(project: CIDesk.cacheProject)
        XCTAssertNil(desk.securityRun)
        XCTAssertEqual(desk.securityProject, CIDesk.cacheProject)
    }
}
