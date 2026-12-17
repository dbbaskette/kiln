import AppKit
import SwiftUI

struct CIProject: Decodable, Identifiable {
    let id, name, path, text: String
    var pipelineFile: String?
    var revision: String?
    var generated: Bool?
    var hasLocalPlan: Bool?
    var kafkaEnvironment: [String: String]?
    var needsWriteConfirmation: Bool {
        pipelineFile == ".kiln-ci.yml" || (hasLocalPlan == true && generated == true)
    }
    var notes: [String]?
    var pipelineError: String?
    var source: String { pipelineError ?? pipelineFile ?? "Local only" }
    var settings: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }
    var steps: [[String: Any]] { settings["steps"] as? [[String: Any]] ?? [] }
    var scan: String { settings["security"] as? String ?? "off" }
    func supports(_ mode: String) -> Bool {
        if pipelineError != nil { return false }
        if mode == "scan" { return true }
        if mode == "full" { return steps.contains { ($0["when"] as? String ?? "quick") != "release" } }
        return steps.contains { ($0["when"] as? String ?? "quick") == mode }
    }
}

struct CIStep: Decodable {
    let name, platform, status: String
    var started, finished: Double?
    var cache, image, vm, base, container: String?
    var driver, cluster: String?
    var versions, serviceNames: [String]?
    var serviceImages, serviceContainers: [String: String]?
    var servicePorts: [String: Int]?
    var startingService, failedService: String?
    var trivy: Bool?
    struct Cluster: Decodable { let driver, version, namespace: String }
    var clusters: [Cluster]?
    var used, cpuMicros, networkBytes: UInt64?
    var paused, healthy: Bool?
    var imageFindings: Int?
    var mock: String?
    var ports: [StackPort]?
    var findings, memory, exit: Int?
    var changes: [String: Int]?
    var blocked: Int?
}

struct CIRun: Decodable, Identifiable {
    let id, project, name, mode, status, directory: String
    let started: Double
    var finished: Double?
    var cleaned: Bool?
    var commit, fingerprint, detail: String?
    var execution, client, patch: String?
    var path, branch: String?
    var oneOff, scanRequested, scanningImages, readiness: Bool?
    var sourceName, sourceID, jobName, queueStage: String?
    var admitted: Double?
    var imageFindings: Int?
    var packageCount, estimate: Int?
    var verification: Verification?
    var services: [String:String]?
    var endpoint, route, application, verifyID, verifyStatus: String?
    var sharedEndpoints: [String]?
    var guestPort: Int?
    var replay: Bool?
    var bisect, reproducing: String?
    var diagnosable: Bool {
        oneOff != true && status == "Failed" && bisect == nil && reproducing == nil && ["quick","full","release"].contains(mode)
    }
    var steps: [CIStep]
    var local: Bool { ["quick", "full", "release", "scan", "workspace", "verify", "environment", "stack", "build"].contains(mode) }
    var active: Bool { local && ["Queued", "Running", "Cleaning"].contains(status) }
    var title: String {
        if readiness == true { return "CI readiness" }
        if oneOff == true { return jobName ?? steps.first?.name ?? "One-off check" }
        if let execution { return (client == "claude" ? "Claude" : "Codex") + " · " + execution.capitalized }
        return ["build": "Image Build", "quick": "Quick Test", "full": "Full CI", "release": "Release Test", "scan": "Trivy scan", "verify": "Kiln Verify", "environment": "Environment", "stack": "Stack"][mode] ?? mode
    }
    var duration: String {
        guard let finished = finished ?? (active ? Date().timeIntervalSince1970 : nil) else { return "—" }
        let t = max(0, Int(finished - started))
        return t >= 60 ? "\(t / 60)m \(t % 60)s" : "\(t)s"
    }
    var inProgress: Bool { active || status == "Allocated" }
    var needsCleanup: Bool { local && !active && cleaned == false }
    var hasIssue: Bool {
        needsCleanup || ["Failed", "Runner error", "Interrupted", "Cleanup failed"].contains(status)
    }
    func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        var fields = [id, name, mode, title, status, commit ?? "", detail ?? "", fingerprint ?? ""]
        fields += [displayName, path ?? "", branch ?? "", scanLabel, progressLabel]
        if needsCleanup { fields.append("cleanup") }
        for step in steps {
            fields += [step.platform, step.name, step.status, step.location, step.container ?? ""]
            fields += step.serviceNames ?? []
            fields.append(step.serviceSummary)
        }
        let index = fields.joined(separator: " ")
        return terms.allSatisfy { index.localizedCaseInsensitiveContains(String($0)) }
    }
}

struct CIRunner: Decodable {
    struct Repo: Decodable {
        let name: String
        let workflows, platforms: [String]
    }
    var installed = false, loaded = false, live = false
    var active = 0, capacity = 1
    var error = ""
    var updated: Double?
    var projects = [Repo]()
    var status: String {
        if !installed { return "Not installed" }
        if !loaded { return "Off" }
        if !live { return "No heartbeat" }
        if !error.isEmpty { return "Needs attention" }
        return active == 0 ? "Listening" : "\(active) active"
    }
}

struct CISnapshot: Decodable {
    var more: Bool?
    var projects = [CIProject]()
    var runs = [CIRun]()
    var agent = CIRunner()
}

enum CITool {
    static func cli(_ command: String, project: String? = nil) -> String {
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let path = Bundle.main.url(forResource: "kiln", withExtension: nil, subdirectory: "CI")?.path
            ?? "/Applications/Kiln.app/Contents/Resources/CI/kiln"
        return quote(path) + " --json " + command + (project.map { " --path " + quote($0) } ?? "")
    }

    static func invoke(_ args: [String], input: String? = nil, cli: Bool = false) async throws -> Data {
        try await Task.detached(priority: .utility) {
            guard let script = Bundle.main.url(forResource: cli ? "kiln" : "kiln_ci", withExtension: cli ? nil : "py", subdirectory: "CI")
            else { throw ContainerIssue("Build the application bundle to include Local CI.") }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", script.path] + (cli ? ["--json"] : []) + args
            let pipe = Pipe(), stdin = Pipe()
            process.standardInput = input == nil ? FileHandle.nullDevice as Any : stdin as Any
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            if let input {
                try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                try stdin.fileHandleForWriting.close()
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                if cli, let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let reason = report["error"] as? String ?? "Image build failed. Check All Runs for details and cleanup."
                    throw ContainerIssue(reason)
                }
                if ["run", "workspace", "scan-cache", "verify", "merge-check"].contains(args.first ?? ""), (try? JSONDecoder().decode(CIRunResult.self, from: data)) != nil {
                    return data
                }
                throw ContainerIssue(String(decoding: data.suffix(1200), as: UTF8.self))
            }
            return data
        }.value
    }
    struct CIRunResult: Decodable { let status: String }
    struct Output: Decodable { let log: String }
}

@MainActor
final class CIDesk: ObservableObject {
    var previewPods: PodInventory?
    @Published var snapshot = CISnapshot()
    var pendingKit: String?
    var pendingImage: String?
    @Published var studioID: String?
    @Published var reportID: String?
    @Published var artifactRunID: String?
    @Published var overviewScope = ""
    @Published var selection: String?
    @Published var selectedRun: String?
    @Published var log = ""
    @Published var logID: String?
    @Published var error: String?
    @Published var reviewing: CIRun?
    @Published var launchPlan: RunPreview?
    @Published var editing: CIProject?
    @Published var pipelineOpenError: String?
    @Published var editingError: String?
    @Published var saving = false
    @Published var managing = false
    @Published var labTab = "Observe"
    @Published var labFailure = ""
    var area: StudioArea { StudioTool.find(selection)?.area ?? .projects }
    func investigate(_ run: CIRun) {
        guard run.diagnosable else { return }
        visit("Detective", project: run.project)
        labFailure = run.id
    }
    @Published var filter = "All"
    @Published var securityProject: String?
    @Published var securityRun: String?
    @Published var scanning = false
    var previewSecurity: SecurityReport?
    var preview = false
    var previewCluster: (InfraMachine, ClusterReport)?
    var previewPackages: PackageInventory?
    private var refreshing = false
    @Published var historyLimit = 100
    @Published var unsaved: String?
    func releaseHistory() {
        guard !preview else { return }
        log = ""
        logID = nil
        historyLimit = 100
        snapshot.runs = []
        lastSnapshot = nil
    }
    private var lastSnapshot: Int?
    func refreshActivity() async {
        guard !refreshing, !preview else {return}
        refreshing = true
        defer {refreshing = false}
        struct Activity: Decodable {let runs:[CIRun]}
        do {
            let data = try await CITool.invoke(["status","activity"])
            let digest = data.hashValue
            guard digest != lastSnapshot else {return}
            snapshot.runs = try JSONDecoder().decode(Activity.self,from:data).runs
            lastSnapshot = digest
        } catch { self.error = error.localizedDescription }
    }
    var project: CIProject? { snapshot.projects.first { $0.id == selection } }
    var agentSelected: Bool { selection == "github" }
    var guideTopic: String {
        if selection == "lab" { return labTab }
        return StudioTool.find(selection)?.id ?? "runs"
    }

    func runs(_ search: String = "") -> [CIRun] {
        snapshot.runs.sorted(by: CIRun.activityOrder).filter { run in
            let scope = agentSelected ? run.mode == "GitHub" : selection == nil || run.project == selection
            let state = filter == "All" || (filter == "Active" && run.inProgress) ||
                (filter == "Issues" && run.hasIssue) || (filter == "Cleanup" && run.needsCleanup)
            return scope && state && run.matches(search)
        }
    }

    func openRun(_ id: String) {
        select("runs")
        selectedRun = id
    }

    func select(_ id: String?) {
        artifactRunID = nil
        if id == "Dashboard" { overviewScope = "" }
        if let id, snapshot.projects.contains(where: { $0.id == id }) { studioID = id }
        if let item = StudioTool.find(id), item.subpage {
            labTab = item.id
            selection = "lab"
        } else {
            if id == "lab" { labTab = "Observe" }
            selection = id == "runs" ? nil : id
        }
        labFailure = ""
        if selection != nil, project == nil && !agentSelected {
            log = ""
            logID = nil
        }
        selectedRun = nil
        filter = "All"
    }

    func refresh() async {
        guard !refreshing, !preview else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let data = try await CITool.invoke(["status", String(historyLimit)])
            guard !Task.isCancelled else { return }
            let digest = data.hashValue
            guard digest != lastSnapshot else { return }
            snapshot = try JSONDecoder().decode(CISnapshot.self, from: data)
            lastSnapshot = digest
        } catch { self.error = error.localizedDescription }
    }

    func loadLog(_ id: String, active: Bool) async {
        guard !preview else { return }
        logID = id
        log = ""
        repeat {
            do {
                let data = try await CITool.invoke(["inspect", id])
                guard !Task.isCancelled, logID == id else { return }
                let output = try JSONDecoder().decode(CITool.Output.self, from: data).log
                if log != output { log = output }
            } catch {
                if !Task.isCancelled && logID == id { log = error.localizedDescription }
            }
            if !active { break }
            try? await Task.sleep(nanoseconds: 1_300_000_000)
        } while !Task.isCancelled
    }

    func add() {
        let panel = NSOpenPanel()
        panel.title = "Choose a trusted Git repository"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Review checks"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        editPipeline(url.path)
    }

    func editPipeline(_ path: String, generate: Bool = false) {
        Task {
            do {
                let data = try await CITool.invoke([generate ? "generate-pipeline" : "edit-pipeline", path])
                editingError = nil
                editing = try JSONDecoder().decode(CIProject.self, from: data)
            } catch { pipelineOpenError = error.localizedDescription }
        }
    }

    func save(_ project: CIProject, config: [String: Any]) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                guard let revision = project.revision else { throw ContainerIssue("Reopen the pipeline editor.") }
                let request: [String: Any] = ["revision": revision, "config": config]
                let input = try JSONSerialization.data(withJSONObject: request)
                let data = try await CITool.invoke(["save-pipeline", project.path], input: String(decoding: input, as: UTF8.self))
                let saved = try JSONDecoder().decode(CIProject.self, from: data)
                editing = nil
                await refresh()
                select(saved.id)
            } catch { editingError = error.localizedDescription }
        }
    }

    func command(_ args: [String], confirmed: Bool = false) {
        if !confirmed, args.first == "run", args.count == 3 {
            Task {
                do {
                    let data = try await CITool.invoke(["preview",args[1],args[2]])
                    var plan = try JSONDecoder().decode(RunPreview.self, from: data)
                    plan.args = args + ["--expect", plan.digest]
                    launchPlan = plan
                } catch { self.error = error.localizedDescription }
            }
            return
        }
        if args.first == "run" {
            selectedRun = nil
            filter = "All"
        }
        if args.first == "agent" { managing = true }
        Task {
            defer { if args.first == "agent" { managing = false } }
            do {
                _ = try await CITool.invoke(args)
                if args.first == "forget" { select(nil) }
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}
