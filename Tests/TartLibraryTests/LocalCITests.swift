import XCTest
@testable import TartLibrary

final class LocalCITests: XCTestCase {
    func testRunnerRecyclingIsNotAWorkflowResult() throws {
        let data = Data(#"{"id":"github-vm","project":"a","name":"demo","mode":"GitHub","status":"Recycled","directory":"/tmp/example","started":1,"cleaned":true,"steps":[{"name":"worker","platform":"linux","status":"Recycled"}]}"#.utf8)
        let run = try JSONDecoder().decode(CIRun.self, from: data)
        XCTAssertFalse(run.local)
        XCTAssertFalse(run.active)
        XCTAssertTrue(run.matches("LINUX"))
        XCTAssertFalse(run.matches("Passed"))
    }

    func testPipelineActionsReflectAvailability() {
        let config = #"{"security":"block","steps":[{"name":"Installer","when":"full","platform":"macos","run":"./check"}]}"#
        let project = CIProject(id: "id", name: "Suite", path: "/tmp", text: config)
        XCTAssertFalse(project.supports("quick"))
        XCTAssertTrue(project.supports("full"))
        XCTAssertTrue(project.supports("scan"))
        XCTAssertFalse(project.supports("release"))
        XCTAssertEqual(project.scan, "block")
    }

    func testWorkspaceDefaultsAndRunDecoding() throws {
        let request = WorkspaceRequest()
        XCTAssertEqual(request.mode, .hybrid)
        XCTAssertEqual(request.check, "full")
        XCTAssertEqual(ExecutionMode.allCases.map(\.rawValue), ["local", "hybrid", "isolated"])
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceRequest.self, from: JSONEncoder().encode(request)).mode, .hybrid)
        let data = Data(#"{"id":"abc","project":"a","name":"demo","mode":"workspace","client":"claude","execution":"isolated","detail":"Test installer","status":"Running","directory":"/tmp/example","started":1,"steps":[]}"#.utf8)
        let run = try JSONDecoder().decode(CIRun.self, from: data)
        XCTAssertTrue(run.active)
        XCTAssertTrue(run.matches("installer"))
        XCTAssertEqual(run.title, "Claude · Isolated")
        XCTAssertTrue(AssistantSkill.url("codex").path.hasSuffix(".codex/skills/tart-library/SKILL.md"))
        XCTAssertTrue(AssistantSkill.url("claude").path.hasSuffix(".claude/skills/tart-library/SKILL.md"))
    }

    @MainActor
    func testNewWorkspaceKeepsProjectContext() {
        let desk = CIDesk()
        desk.snapshot.projects = [CIProject(id: "demo", name: "Demo", path: "/tmp", text: "{}")]
        desk.select("demo")
        desk.select("skills")
        XCTAssertEqual(desk.agentProject, "demo")
        XCTAssertNil(desk.project)
    }

    func testRunnerHeartbeatAndCapacity() {
        var agent = CIRunner()
        XCTAssertEqual(agent.status, "Not installed")
        agent.installed = true
        XCTAssertEqual(agent.status, "Off")
        agent.loaded = true
        XCTAssertEqual(agent.status, "No heartbeat")
        agent.live = true
        XCTAssertEqual(agent.status, "Listening")
        agent.active = 1
        XCTAssertEqual(agent.status, "1 active")
    }

    @MainActor
    func testViewsFilterSeparateSourcesAndFailures() {
        let desk = CIDesk()
        let local = CIRun(id: "id", project: "demo", name: "Example", mode: "quick", status: "Failed",
                          directory: "", started: 10, finished: 81, steps: [])
        let runner = CIRun(id: "vm", project: "approved", name: "Example", mode: "GitHub", status: "Recycled",
                           directory: "", started: 10, steps: [])
        desk.snapshot.runs = [local, runner]
        desk.filter = "Issues"
        XCTAssertEqual(desk.runs().map(\.id), ["id"])
        XCTAssertEqual(local.duration, "1m 11s")
        desk.select("github")
        XCTAssertEqual(desk.runs().map(\.id), ["vm"])
        desk.select("demo")
        XCTAssertEqual(desk.runs("quick").map(\.id), ["id"])
    }
}
