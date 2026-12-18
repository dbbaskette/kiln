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

    func testAllScreensHaveInstructionsAndSafeDestinations() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/getting-started.md")
        let topics = GuideTopic.parse(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(Set(topics.map(\.id)).count, topics.count)
        XCTAssertEqual(Set(topics.compactMap { $0.tool?.id }), Set(StudioTool.all.map(\.id)))
        for topic in topics {
            XCTAssertFalse(topic.purpose.isEmpty, topic.title)
            XCTAssertGreaterThanOrEqual(topic.steps.count, 2, topic.title)
            XCTAssertFalse(topic.check.isEmpty, topic.title)
            if let route = topic.destination {
                XCTAssertTrue(route == "activity" || StudioTool.find(route) != nil, topic.title)
            }
        }
        XCTAssertTrue(try XCTUnwrap(topics.first { $0.id == "runs" }).matches("CI quick test"))
        XCTAssertTrue(try XCTUnwrap(topics.first { $0.id == "builds" }).matches("dockerfile profile"))
    }

    @MainActor
    func testHelpUsesTheActivePageAndContainerDeepLinksKeepTheSelection() {
        let desk = CIDesk()
        desk.snapshot.projects = [CIProject(id: "repo", name: "App", path: "/tmp/app", text: "{}")]
        for page in ["runs", "repo", "Detective", "Gateway", "Mock", "Observe", "github", "Dashboard", "Artifacts"] {
            desk.select(page)
            XCTAssertEqual(desk.guideTopic, page == "repo" ? "runs" : page)
        }
        let containers = ContainerDesk()
        XCTAssertEqual(containers.page.route, "containers")
        containers.requestBuild()
        XCTAssertEqual(containers.buildRequest, 0)
        containers.page = .builds
        containers.requestBuild()
        XCTAssertEqual(containers.buildRequest, 1)
        XCTAssertEqual(containers.revealImage(digest: "sha256:abc"), "sha256:abc")
        XCTAssertEqual(containers.page.route, "catalog")
        XCTAssertEqual(containers.consumeSearch(for: .images), "sha256:abc")
        XCTAssertEqual(containers.consumeSearch(for: .images), "")
        XCTAssertEqual(containers.revealImage(digest: "sha256:def"), "sha256:def")
        XCTAssertEqual(containers.consumeSearch(for: .workloads), "")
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
        desk.select("failures")
        desk.filter = "Issues"
        desk.investigate(run)
        XCTAssertEqual(desk.investigation?.id, "r")
        XCTAssertEqual(desk.investigation?.project, "a")
        XCTAssertEqual(desk.studioProject?.id, "b")
        XCTAssertEqual(desk.selection, "failures")
        XCTAssertEqual(desk.filter, "Issues")
        desk.select("runs")
        XCTAssertNil(desk.selection)
        XCTAssertNil(desk.investigation)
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
