import XCTest

@testable import Kiln

final class VerifyTests: XCTestCase {
    func testNavigationOnly() {
        XCTAssertEqual(StudioPalette.destination(URL(string: "kiln://open/verify")!), "verify")
        XCTAssertEqual(StudioPalette.destination(URL(string: "tart-studio://open/data-services")!), "Data services")
        for url in ["tart-studio://run/verify", "kiln://run/verify", "kiln://open/verify?command=run", "kiln://open/delete"] {
            XCTAssertNil(StudioPalette.destination(URL(string: url)!))
        }
    }

    func testMemoryBudgetAndFootprint() throws {
        var options = StudioLimits(memory: 0, reserve: 2048)
        XCTAssertEqual(StudioMemory.budget(options, total: 8192, battery: false), 6144)
        options.battery = true
        options.memory = 4096
        XCTAssertEqual(StudioMemory.budget(options, total: 8192, battery: true), 2048)
        XCTAssertEqual(StudioMemory.budget(options, total: 1024, battery: true), 0)
        XCTAssertGreaterThan(try XCTUnwrap(StudioMemory.footprintMiB), 0)
    }

    func testEveryToolHasOneReachableArea() throws {
        XCTAssertEqual(Set(StudioTool.all.map(\.id)).count, StudioTool.all.count)
        for area in StudioArea.allCases {
            XCTAssertFalse(area.tools.isEmpty)
            for item in area.tools { XCTAssertEqual(item.area, area) }
        }
        for item in StudioTool.all {
            let key = item.id.lowercased().replacingOccurrences(of: " ", with: "-")
            XCTAssertEqual(StudioPalette.destination(try XCTUnwrap(URL(string: "kiln://open/" + key))), item.id)
        }
        for (term, page) in ["ram": "Resources", "bisect": "Detective", "trace": "Observe",
                             "scan": "security", "claude": "skills", "profile": "mcp", "mock": "Mock"] {
            XCTAssertTrue(try XCTUnwrap(StudioTool.find(page)).matches(term))
        }
    }

    @MainActor
    func testNavigationPreservesRepositoryAndFailure() {
        let desk = CIDesk()
        desk.snapshot.projects = ["a", "b"].map { CIProject(id: $0, name: $0, path: "/tmp/" + $0, text: "{}") }
        desk.select("b")
        for tool in StudioTool.all where ![StudioArea.machines, .containers].contains(tool.area) {
            desk.select(tool.id)
            XCTAssertEqual(desk.area, tool.area)
            XCTAssertEqual(desk.studioProject?.id, "b")
            if tool.subpage { XCTAssertEqual(desk.labTab, tool.id) }
        }
        let run = CIRun(id: "r", project: "a", name: "app", mode: "quick", status: "Failed",
                        directory: "", started: 1, steps: [])
        desk.investigate(run)
        XCTAssertEqual(desk.labFailure, "r")
        XCTAssertEqual(desk.studioProject?.id, "a")
        XCTAssertEqual(desk.labTab, "Detective")
        desk.select("runs")
        XCTAssertNil(desk.selection)
        XCTAssertTrue(desk.labFailure.isEmpty)
    }

    func testChecksOnlyHistory() throws {
        let data = Data(
            #"""
            {"id":"a","project":"b","name":"site","mode":"verify","directory":"/tmp","status":"Passed","started":1,"finished":9,"steps":[],"verification":{
            "author":"human","base":"base","verdict":"checks-only","attempt":1,"proposal":false,"isolated":false,"summary":"","reviewOnly":false,"checks":["tests"],"files":[],"metrics":[{"name":"Test","seconds":0.5}],"visual":[],"findings":[],"omitted":[],"dependencies":[]}}
            """#.utf8)
        let run = try JSONDecoder().decode(CIRun.self, from: data)
        XCTAssertEqual(run.title, "Kiln Verify")
        XCTAssertNil(run.verification?.reviewer)
        XCTAssertEqual(run.verification?.metrics.first?.seconds, 0.5)
        XCTAssertFalse(run.active)
        XCTAssertTrue(run.local)
        XCTAssertEqual(ReviewPolicy().trigger, "manual")
        XCTAssertFalse(ReviewPolicy().screenshots)
    }
}
