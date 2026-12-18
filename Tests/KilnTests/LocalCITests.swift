import XCTest
@testable import Kiln

final class LocalCITests: XCTestCase {
    func testAffectedRunAndSourceHints() throws {
        let json = #"""
        {"id":"run","project":"p","name":"Demo","mode":"affected","status":"Running",
         "directory":"/tmp/run","started":100,"steps":[],"initiator":"Codex","sessionTag":"abcdef1234",
         "branch":"topic","trigger":"Pipeline · affected",
         "impact":{"changed":1,"base":"abcdef","reason":"","omitted":["Server"]}}
        """#
        let run = try JSONDecoder().decode(CIRun.self, from: Data(json.utf8))
        XCTAssertTrue(run.matches("Codex abcdef1234 topic"))
        XCTAssertTrue(run.active)
        XCTAssertEqual(run.title, "Affected checks")
        XCTAssertEqual(run.impact?.omitted, ["Server"])
        XCTAssertFalse(run.diagnosable)
        XCTAssertEqual(StudioTool.find("insights")?.area, .projects)
        let preview = #"""
        {"memory":512,"digest":"abc","checks":[{"name":"App","platform":"arm64","image":"alpine",
         "services":[],"secrets":[],"reason":"app"}],
         "impact":{"changed":1,"base":"abcdef","reason":"","omitted":["Server"]}}
        """#
        let plan = try JSONDecoder().decode(RunPreview.self, from: Data(preview.utf8))
        XCTAssertEqual(plan.checks.first?.reason, "app")
        XCTAssertEqual(plan.impact?.changed, 1)
    }

    func testInsightsUsesRecordedWaitCount() throws {
        let json = #"""
        {"totals":{"count":4,"passed":3,"failed":1,"seconds":3630,"wait":60,"timed":2,"omitted":3},
         "projects":[{"id":"p","name":"App","count":4,"passed":3,"failed":1,"seconds":3630,
                      "wait":60,"timed":2,"omitted":3}],
         "agents":[],"daily":[],"hits":4,"downloads":5,"saved":12345}
        """#
        let report = try JSONDecoder().decode(CIInsightsReport.self, from: Data(json.utf8))
        XCTAssertEqual(report.totals.averageWait, "30s")
        XCTAssertEqual(report.projects.first?.metrics.elapsed, "1h 0m")
    }

    func testDisposableServicesAppearInLiveJobsAndSearch() throws {
        let data = #"""
        {"id":"a","name":"Demo","mode":"quick","oneOff":true,"project":"p","started":1,
         "directory":"/tmp/run","status":"Running","steps":[{"name":"Integration",
         "platform":"arm64","status":"Running","serviceNames":["postgres"],
         "serviceImages":{"postgres":"pgvector/pgvector:pg16"},"startingService":"postgres"}]}
        """#
        var run = try JSONDecoder().decode(CIRun.self, from: Data(data.utf8))
        XCTAssertEqual(run.progressLabel, "Starting postgres")
        XCTAssertEqual(run.networkIndex, 0)
        XCTAssertEqual(run.serviceStatus("postgres",index:0), "Starting")
        XCTAssertTrue(run.matches("pgvector pg16"))
        run.steps[0].startingService = nil
        run.steps[0].serviceContainers = ["postgres":"12345678-abcd"]
        XCTAssertEqual(run.steps[0].serviceSummary, "postgres · pgvector/pgvector:pg16 · 12345678")
        XCTAssertTrue(run.matches("12345678"))
        XCTAssertEqual(run.serviceStatus("postgres",index:0), "Ready")
        run.cleaned = true
        XCTAssertEqual(run.serviceStatus("postgres",index:0), "Removed")
        run.steps[0].failedService = "postgres"
        XCTAssertEqual(run.serviceStatus("postgres",index:0), "Failed")
        XCTAssertEqual(ciServiceSummary(["db"], images:nil), "db")
    }

    func testFailureReviewReopensOnAnyNewOccurrence() throws {
        let data = #"""
        {"id":"key","category":"Setup","title":"Source snapshot rejected","items":[
        {"id":"new","project":"Video","checkout":"temp","job":"Integration","status":"Failed",
        "revision":"abc","platform":"arm64","guest":"maven:3","started":123},
        {"id":"old","project":"Video","checkout":"temp","job":"Integration","status":"Failed",
        "revision":"def","platform":"arm64","guest":"maven:3","started":100,"wait":301}]}
        """#
        let group = try JSONDecoder().decode(CIFailureGroup.self, from: Data(data.utf8))
        XCTAssertFalse(group.reviewed(["key":["new"]]))
        XCTAssertTrue(group.reviewed(["key":["old","new"]]))
        XCTAssertTrue(group.matches("video snapshot def"))
        XCTAssertFalse(group.matches("abc def"))
        XCTAssertTrue(group.summary.contains("301s before start"))
    }

    func testStandaloneScanCanStillDecodeItsReport() throws {
        let json = #"""
        {"id":"scan","project":"app","name":"App","status":"Passed","mode":"scan","started":1,
         "directory":"/tmp/results","scan":{"blocked":0},"steps":[{"name":"Trivy security scan",
         "platform":"arm64","status":"Passed","trivy":true,"findings":0}]}
        """#
        let value = try JSONDecoder().decode(CIRun.self, from: Data(json.utf8))
        XCTAssertTrue(value.scanAttempt)
        XCTAssertTrue(value.hasScan)
        XCTAssertEqual(value.scanLabel, "Trivy · 0 high/critical")
    }

    func testCIActivityOrderAndOneOffIdentity() throws {
        let data = #"""
        {"id":"q","project":"copy","name":"temp-42","path":"/tmp/temp-42","branch":"feature/video",
         "mode":"quick","oneOff":true,"sourceName":"Video Catalog","sourceID":"source",
         "directory":"/tmp/run","started":100,"status":"Queued","queueStage":"Preparing source",
         "steps":[{"name":"Video integration","platform":"arm64","status":"Waiting","image":"maven:3.9"}]}
        """#
        let clone = try JSONDecoder().decode(CIRun.self, from: Data(data.utf8))
        XCTAssertEqual(clone.title, "Video integration")
        XCTAssertEqual(clone.scanLabel, "No Kiln scan")
        XCTAssertEqual(clone.project, "copy")
        XCTAssertEqual(clone.scopeID, "source")
        XCTAssertEqual(clone.progressLabel, "Preparing source")
        XCTAssertTrue(clone.matches("catalog feature/video temp-42 maven"))
        XCTAssertEqual(clone.location, "Linux ARM64 container · maven:3.9")
        let running = CIRun(id:"live",project:"app",name:"App",mode:"full",status:"Running",directory:"",started:90,steps:[
            CIStep(name:"Trivy security scan",platform:"arm64",status:"Passed",trivy:true,findings:0),
            CIStep(name:"Xcode",platform:"macos",status:"Running",base:"Golden Gate")])
        XCTAssertEqual(running.scanLabel, "Trivy · 0 high/critical")
        XCTAssertEqual(running.progressLabel, "2/2 · Xcode")
        XCTAssertEqual(running.location, "macOS VM · Golden Gate")
        let wait = CIRun(id:"next",project:"app",name:"App",mode:"full",status:"Queued",directory:"",started:101,steps:[
            CIStep(name:"Trivy security scan",platform:"arm64",status:"Waiting",trivy:true)])
        XCTAssertEqual(wait.scanLabel, "Trivy planned")
        let failed = CIRun(id:"last",project:"app",name:"App",mode:"full",status:"Failed",directory:"",started:102,cleaned:true,steps:[])
        XCTAssertTrue(failed.retryable)
        XCTAssertEqual([failed,wait,running,clone].sorted(by:CIRun.activityOrder).map(\.id),["live","q","next","last"])
        let custom = CIRun(id:"custom",project:"app",name:"App",mode:"quick",status:"Failed",directory:"",started:123,cleaned:true,
                           oneOff:true,steps:[CIStep(name:"Trivy security scan",platform:"arm64",status:"Failed")])
        XCTAssertFalse(custom.retryable)
        XCTAssertFalse(custom.scanAttempt)
        XCTAssertFalse(custom.diagnosable)
    }

    @MainActor
    func testProjectScopeFollowsWorkspaceWithoutImplicitFirstProject() {
        let desk = CIDesk()
        desk.snapshot.projects = [CIProject(id:"x",name:"Kiln",path:"/tmp/x",text:"{}")]
        desk.select("x")
        desk.select("Dashboard")
        XCTAssertEqual(desk.overviewScope, "x")
        desk.snapshot.projects.append(CIProject(id:"y",name:"Other",path:"/tmp/y",text:"{}"))
        desk.overviewScope = "y"
        for target in ["verify", "Environments", "skills", "Dashboard"] {
            desk.select(target)
            XCTAssertEqual(desk.studioProject?.id, "y")
        }
        desk.snapshot.projects.removeLast()
        XCTAssertNil(desk.studioProject)
        desk.overviewScope = ""
        XCTAssertNil(desk.studioProject)
        desk.visit("Dashboard",project:"x")
        XCTAssertEqual(desk.overviewScope, "x")
        desk.openRun("job")
        XCTAssertEqual(desk.selectedRun,"job")
        XCTAssertNil(desk.project)
    }

    @MainActor
    func testRunReviewAndCumulativeStages() throws {
        let data = Data(#"{"digest":"abc","memory":1024,"checks":[]}"#.utf8)
        var review = try JSONDecoder().decode(RunPreview.self, from: data)
        for (mode, title) in ["quick":"Quick Test", "full":"Full CI", "release":"Release Test"] {
            review.mode = mode
            review.args = ["run","demo",mode,"--expect",review.digest]
            XCTAssertEqual(review.modeName, title)
        }
        let steps: [[String: Any]] = [["name":"Test"], ["name":"Ship","when":"release"]]
        XCTAssertEqual(PipelineEditor.stageSummary("quick", steps: steps, security: "report"), "1")
        XCTAssertEqual(PipelineEditor.stageSummary("full", steps: steps, security: "report"), "1 + Trivy")
        XCTAssertEqual(PipelineEditor.stageSummary("release", steps: steps, security: "off"), "2")
        XCTAssertEqual(PipelineEditor.stageSummary("release", steps: [[:]], security: "off"), "Unavailable")
        XCTAssertEqual(WorkspaceRoute.restore("k8s-network", project: ""), "k8s-network")
        XCTAssertEqual(WorkspaceRoute.restore("repository", project: ""), "Dashboard")
        XCTAssertEqual(WorkspaceRoute.restore("job:old", project: "demo"), "live")
    }

    func testPodContainerTargetAndContext() throws {
        let json = #"""
        {"containers":[{"uid":"pod-id","pod":"web-1","namespace":"team","name":"worker",
        "role":"App","node":"one","owner":"Deployment/web","image":"web:dev","digest":"",
        "created":"today","state":"CrashLoopBackOff","message":"","ready":false,"restarts":3,
        "reason":"Error","exitCode":17,"ports":[]}],"events":{}}
        """#
        let row = try XCTUnwrap(JSONDecoder().decode(PodInventory.self, from: Data(json.utf8)).containers.first)
        XCTAssertTrue(row.issue)
        XCTAssertEqual(row.dimensions(false), "—")
        let machine = try JSONDecoder().decode(InfraMachine.self, from: Data(#"{"id":"a","name":"dev","state":"ready"}"#.utf8))
        XCTAssertEqual(row.args("logs", machine: machine), ["k8s","logs","--id","a","-n","team","-c","worker","--pod-uid","pod-id","dev","web-1"])
        var access = KubeAccess(path: "/tmp/test file", connected: true, context: "kiln-dev", current: "kiln-dev", previous: "")
        XCTAssertEqual(access.restoreTitle, "Clear Current")
        XCTAssertEqual(access.command("get pods"), "kubectl --kubeconfig '/tmp/test file' --context kiln-dev get pods")
        access.current = "other"
        XCTAssertNil(access.restoreTitle)
    }

    func testInfrastructureInventoryAndTopology() throws {
        let json = #"[{"id":"test","name":"demo","driver":"kind","state":"ready","trustedProjects":["abc"]},{"name":"orphan","state":"Needs attention"}]"#
        let machines = try JSONDecoder().decode([InfraMachine].self, from: Data(json.utf8))
        XCTAssertTrue(machines[0].ready)
        XCTAssertTrue(machines[0].isLive)
        XCTAssertTrue(machines[0].isCluster)
        XCTAssertFalse(machines[1].isLive)
        var image = ContainerImage(reference: "localhost/kiln-build/test/web:dev", digest: "demo", bytes: 100, command: [])
        XCTAssertTrue(image.canDeploy(to: machines[0]))
        XCTAssertFalse(image.canDeploy(to: machines[1]))
        image.architecture = .amd64
        XCTAssertFalse(image.canDeploy(to: machines[0]))
        var intel = machines[0]
        intel.intel = true
        XCTAssertTrue(image.canDeploy(to: intel))
        intel.run = "ci"
        XCTAssertFalse(image.canDeploy(to: intel))
        XCTAssertEqual(machines[0].trustedProjects, ["abc"])
        XCTAssertFalse(machines[1].ready)
        XCTAssertNil(machines[1].token)
        let report = #"""
        {"nodes":[],"releases":[],"namespaces":["default"],"objects":[
          {"id":"a","name":"web","kind":"Service","state":"ClusterIP","detail":"8080/TCP","parents":[]},
          {"id":"b","name":"web-1","kind":"Pod","state":"Running","detail":"1/1 ready","parents":["a"]},
          {"id":"c","name":"gw","kind":"Ingress","state":"Ingress","detail":"","parents":[]}]}
        """#
        let data = try JSONDecoder().decode(ClusterReport.self, from: Data(report.utf8))
        XCTAssertEqual(data.related(data.objects[0]).map(\.id), ["b"])
        XCTAssertEqual(data.related(data.objects[1]).map(\.id), ["a"])
        XCTAssertEqual(data.objects[2].resource, "ingresses")
        XCTAssertEqual(data.resources(for: "kubernetes", matching: "").map(\.id), ["b"])
        XCTAssertEqual(data.resources(for: "k8s-network", matching: "TCP 8080").map(\.id), ["a"])
        XCTAssertEqual(data.resources(for: "k8s-network", matching: "").map(\.id), ["a", "c"])
        XCTAssertEqual(data.resources(for: "k8s-topology", matching: "web").map(\.id), ["a", "b"])
        XCTAssertTrue(data.resources(for: "k8s-events", matching: "").isEmpty)
    }

    func testServiceMapMatchesIngressPortAndDistinguishesPodReadiness() throws {
        let report = #"""
        {"nodes":[],"releases":[],"namespaces":["demos"],"objects":[
          {"id":"s","name":"web","kind":"Service","state":"ClusterIP","detail":"","parents":["i"],
           "ports":[{"name":"http","port":80,"target":"8080","protocol":"TCP"},
           {"name":"metrics","port":8888,"target":"metrics","protocol":"TCP"}],"endpoints":{"a":false,"b":true}},
          {"id":"a","name":"web-1","kind":"Pod","state":"Running","detail":"","parents":["s"],"podReady":false},
          {"id":"b","name":"web-2","kind":"Pod","state":"Running","detail":"","parents":["s"],"podReady":true},
          {"id":"c","name":"web-3","kind":"Pod","state":"Running","detail":"","parents":["s"],"podReady":true},
          {"id":"i","name":"gw","kind":"Ingress","state":"Ingress","detail":"","parents":[],
           "routes":[{"host":"demo.local","path":"/","service":"web","port":"http"}]}]}
        """#
        let data = try JSONDecoder().decode(ClusterReport.self, from: Data(report.utf8))
        XCTAssertEqual(data.serviceLinks.count, 2)
        let first = try XCTUnwrap(data.serviceLinks.first)
        XCTAssertEqual(first.ingress?.name,"gw")
        XCTAssertEqual(first.port?.label,"TCP 80 → 8080")
        XCTAssertNil(data.serviceLinks.last?.ingress)
        let pods = data.pods(first.service)
        XCTAssertEqual(pods.map(first.state), ["Excluded","In service","No endpoint"])
        XCTAssertEqual(pods.map(first.endpoint), [false, true, false])
        XCTAssertFalse(pods[0].healthy)
    }

    func testPrivateImageRequestAndRun() throws {
        var request = ImageBuildRequest(project: "/tmp/my project")
        let file = URL(fileURLWithPath: "/tmp/my project/files/selected.rpm")
        try request.add(file)
        try request.add(file)
        XCTAssertEqual(request.settings.inputs, ["files/selected.rpm"])
        XCTAssertThrowsError(try request.add(URL(fileURLWithPath: "/tmp/my project-other/files/secret")))
        XCTAssertTrue(request.arguments.contains("/tmp/my project"))
        XCTAssertFalse(request.arguments.contains("selected.rpm"))
        XCTAssertTrue(request.arguments.contains("--spec-stdin"))
        let build = CIRun(id: "fixture", project: "example", name: "App", mode: "build",
                          status: "Running", directory: "", started: 1, steps: [])
        XCTAssertEqual(build.title, "Image Build")
        XCTAssertTrue(build.active)
        XCTAssertFalse(build.diagnosable)
    }

    func testBuildProfilesDoNotAuthorizeSideEffects() throws {
        var request = ImageBuildRequest(project: "/tmp/demo")
        request.profile = "test"
        request.settings.tag = "demo:dev"
        request.settings.cache = "reuse"
        try request.add(URL(fileURLWithPath: "/tmp/demo/files/private"))
        XCTAssertEqual(request.settings.cache, "isolated")
        request.registry = "localhost:5001/demo:test"
        request.run = true
        request.archive = "/tmp/output.tar"
        XCTAssertFalse(request.arguments.contains("--push"))
        request.publish = true
        XCTAssertTrue(request.arguments.contains(request.registry))
        XCTAssertFalse(request.arguments.contains("--yes"))
        let profile = try request.settings.json
        XCTAssertFalse(profile.contains(request.archive))
        XCTAssertFalse(profile.contains(request.registry))
        XCTAssertFalse(profile.contains("run\""))
        XCTAssertEqual(try JSONDecoder().decode(ImageBuildSettings.self, from: Data(profile.utf8)), request.settings)
        request.settings.select("compose")
        XCTAssertEqual(request.settings.file, "compose.yaml")
        request.settings.arguments = ["VERSION=1"]
        request.settings.select("bash")
        XCTAssertTrue(request.settings.arguments.isEmpty)
    }

    func testBuildpackProfilesAndRebaseUseCompatibleSettings() throws {
        var settings = ImageBuildSettings()
        settings.arguments = ["VERSION=2"]
        settings.select("buildpacks")
        settings.arch = "both"
        settings.cache = "reuse"
        settings.builder = "paketo-node"
        settings.environment = ["BP_NODE_VERSION=22.*"]
        XCTAssertEqual(settings.file, "")
        XCTAssertTrue(settings.arguments.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(ImageBuildSettings.self, from: Data(settings.json.utf8)), settings)
        settings.select("rebase")
        XCTAssertEqual(settings.arch, "arm64")
        XCTAssertTrue(settings.environment.isEmpty)
        XCTAssertEqual(settings.cache, "isolated")
        settings.previous = "demo"
        settings.select("dockerfile")
        XCTAssertEqual(settings.previous, "")
        XCTAssertEqual(settings.builder, "paketo")
    }

    func testHistoryHandlesLegacyAndActiveBuilds() throws {
        let text = #"{"id":"fixture","name":"Demo","directory":"/tmp/run","status":"Passed","started":1,"finished":66,"image":"localhost/kiln-build/id/name:v1"}"#
        let record = try JSONDecoder().decode(ImageBuildRecord.self, from: Data(text.utf8))
        XCTAssertEqual(record.title, "name:v1")
        XCTAssertEqual(record.elapsed, "1m 5s")
        XCTAssertFalse(record.active)
        XCTAssertEqual(record.profileLabel, "Custom")
    }

    func testCopiedCommandQuotesProjectAndKeepsCheckpointNameConsistent() {
        let command = CITool.cli("ci plan --mode full", project: "/tmp/Kit's App $(id)")
        XCTAssertTrue(command.hasSuffix(#" --json ci plan --mode full --path '/tmp/Kit'\''s App $(id)'"#))
        XCTAssertEqual(CheckpointLabels.title, "Checkpoints & Reset")
        XCTAssertEqual(CheckpointLabels.action, CheckpointLabels.title + "…")
    }

    @MainActor
    func testCleanupAndActiveJobsStayDistinct() {
        let desk = CIDesk()
        let local = CIRun(id: "123abc", project: "demo", name: "Example", mode: "quick", status: "Interrupted",
                          directory: "", started: 10, cleaned: false, steps: [])
        let runner = CIRun(id: "vm", project: "approved", name: "Example", mode: "GitHub", status: "Allocated",
                           directory: "", started: 10, cleaned: false, steps: [])
        desk.snapshot.runs = [local, runner]
        desk.filter = "Cleanup"
        XCTAssertEqual(desk.runs("123 EXAMPLE cleanup").map(\.id), ["123abc"])
        desk.filter = "Active"
        XCTAssertEqual(desk.runs().map(\.id), ["vm"])
        XCTAssertFalse(runner.needsCleanup)
        desk.select("github")
        desk.openRun(local.id)
        XCTAssertEqual(desk.selectedRun, local.id)
        XCTAssertEqual(desk.runs().count, 2)
        XCTAssertTrue(AgentExample.bug.prompt("codex").hasPrefix("$kiln-hybrid "))
        XCTAssertTrue(AgentExample.upgrade.prompt("claude").hasPrefix("/kiln-isolated "))
    }

    @MainActor
    func testSelectionFollowsVisibleContainers() {
        let desk = ContainerDesk()
        let web = ContainerItem(spec: ContainerRecipe.web.spec, status: .init(phase: .running, ip:"192.0.2.42"))
        let redis = ContainerItem(spec: ContainerRecipe.redis.spec, status: .init(phase: .stopped))
        desk.items = [redis, web]
        desk.selection = redis.id
        desk.reconcileSelection("nginx 8080 192.0.2 running")
        XCTAssertEqual(desk.selection, web.id)
        desk.reconcileSelection("6379 RUNNING")
        XCTAssertNil(desk.selected)
        desk.reconcileSelection("6379 stopped")
        XCTAssertEqual(desk.selection, redis.id)
    }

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
        XCTAssertEqual(ExecutionMode.defaultMode, .hybrid)
        XCTAssertEqual(ExecutionMode.hybrid.shortcut("claude"), "/kiln-hybrid")
        XCTAssertEqual(ExecutionMode.isolated.shortcut("codex"), "$kiln-isolated")
        XCTAssertEqual(ExecutionMode.local.shortcut("claude"), "/kiln-local")
        let data = Data(#"{"id":"abc","project":"a","name":"demo","mode":"workspace","client":"claude","execution":"isolated","detail":"Test installer","status":"Running","directory":"/tmp/example","started":1,"steps":[]}"#.utf8)
        let run = try JSONDecoder().decode(CIRun.self, from: data)
        XCTAssertTrue(run.active)
        XCTAssertTrue(run.matches("installer"))
        XCTAssertEqual(run.title, "Claude · Isolated")
    }

    @MainActor
    func testNewWorkspaceKeepsProjectContext() {
        let desk = CIDesk()
        desk.snapshot.projects = [CIProject(id: "demo", name: "Demo", path: "/tmp", text: "{}")]
        desk.select("demo")
        desk.select("skills")
        XCTAssertEqual(desk.studioID, "demo")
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
