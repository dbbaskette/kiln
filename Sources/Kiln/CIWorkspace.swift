import AppKit
import SwiftUI

struct CIActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).foregroundStyle(.white)
            .padding(.horizontal, 15).padding(.vertical, 7)
            .background(LibraryTheme.action.gradient, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.45)
    }
}

func statusColor(_ status: String) -> Color {
    switch status {
    case "Passed": return LibraryTheme.mint
    case "Running", "Allocated": return .blue
    case "Cleanup failed", "Failed", "Runner error": return .red
    case "Interrupted", "Cleaning", "Queued": return .orange
    default: return .secondary
    }
}

struct RunMark: View {
    let status: String
    var body: some View {
        Image(systemName: symbol).symbolRenderingMode(.hierarchical)
            .foregroundStyle(statusColor(status)).accessibilityLabel(status)
    }
    var symbol: String {
        switch status {
        case "Passed": return "checkmark.circle.fill"
        case "Running", "Allocated": return "play.circle.fill"
        case "Failed", "Runner error", "Cleanup failed": return "xmark.circle.fill"
        case "Recycled", "Cleaning": return "arrow.triangle.2.circlepath.circle.fill"
        case "Skipped": return "minus.circle"
        case "Waiting": return "circle.dotted"
        default: return "clock.fill"
        }
    }
}

struct CIWorkspace: View {
    @ObservedObject var desk: CIDesk
    let query: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var control = ""
    @State private var confirm = false
    @State private var configure = false
    @State private var remove = false
    @State private var clearCache = false
    @State private var showConnections = false
    @State private var logSearch = ""
    @State private var follow = true
    private var agent: CIRunner { desk.snapshot.agent }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if desk.needsProject && desk.studioProject == nil {
                VStack(spacing: 14) {
                    Image(systemName: "folder.badge.questionmark").font(.largeTitle)
                    Text("Choose a project for " + (StudioTool.find(desk.guideTopic)?.title ?? "this tool")).font(.title2.bold())
                    if let error = desk.error { Text(error).foregroundStyle(.red) }
                    ForEach(desk.recentProjects.prefix(4)) { project in
                        Button { desk.studioID = project.id } label: {
                            VStack { Text(project.name).bold(); Text(project.path).foregroundStyle(.secondary) }
                        }.buttonStyle(.borderless)
                    }
                    StudioProjectPicker(desk: desk)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if desk.selection == "skill-library" { SkillDesk(desk: desk, query: query) }
            else if desk.selection == "kits" { KitDesk(desk:desk) }
            else if desk.area == .stacks { StackDesk(desk: desk) } else if desk.selection == "lab" { DeveloperLab(desk:desk) } else if desk.selection == "mcp" {
                ToolProfiles(desk:desk,query:query)
            } else if desk.selection == "secrets" {
                StudioSecrets(desk:desk,query:query)
            } else if desk.selection == "verify" {
                StudioVerify(desk:desk,query:query)
            } else if desk.selection == "insights" {
                CIInsights(desk: desk, query: query)
            } else if desk.selection == "failures" {
                CIFailures(desk:desk,query:query)
            } else if desk.selection == "Dashboard" || desk.selection == "pipelines" {
                CIOverview(desk:desk,query:query,pipelines:desk.selection == "pipelines")
            } else if ["Environments","Checkpoints","Data services","Performance","Dependencies","Artifacts","Resources"].contains(desk.selection ?? "") {
                // Draft SQL, DB results and launch options belong to one repository.
                ProjectHub(desk: desk, query: query).id(desk.studioProject?.id)
            } else if desk.selection == "security" {
                SecurityCenter(desk: desk, query: query)
            } else if desk.selection == "packages" {
                PackageLibrary(desk: desk, query: query)
            } else if desk.selection == "skills" {
                AgentWorkspace(desk: desk, query: query)
            } else {
                header
                if let message = desk.error {
                    HStack {
                        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red).lineLimit(3)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Dismiss") { desk.error = nil }
                    }
                }
                if desk.agentSelected { runner }
                if let project = desk.project { actions(project) }
                let runs = desk.runs(query)
                let remaining = desk.snapshot.runs.filter { $0.needsCleanup && (desk.studioID == nil || $0.scopeID == desk.studioID) }
                if !remaining.isEmpty && !desk.agentSelected {
                    HStack {
                        Label("\(remaining.count) awaiting cleanup", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button(desk.filter == "Cleanup" ? "Show all" : "Review cleanup") {
                            desk.filter = desk.filter == "Cleanup" ? "All" : "Cleanup"
                            desk.selectedRun = nil
                        }.disabled(!query.isEmpty).help("Clear the run search to review all cleanup issues")
                    }.controlSize(.small)
                }
                if desk.snapshot.more == true {
                    HStack {
                        Text("Showing recent runs and each project’s latest result").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Load older runs") {
                            desk.historyLimit *= 2
                            Task { await desk.refresh() }
                        }.controlSize(.small)
                    }
                }
                if runs.isEmpty && query.isEmpty && desk.filter == "All" {
                    empty
                } else {
                    history(runs)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(desk.focusedRun != nil || desk.investigation != nil)
        .accessibilityHidden(desk.focusedRun != nil || desk.investigation != nil)
        .overlay {
            if let run = desk.investigation {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Button("Back") { desk.investigation = nil }
                        Text(run.displayName + " · " + run.title).font(.headline)
                        Spacer()
                        Button("View log") { desk.focusedRun = run; desk.investigation = nil }
                    }
                    if let project = desk.snapshot.projects.first(where: { $0.id == run.project }) {
                        LabPage(desk: desk, project: project, pinnedRun: run).id(run.id)
                    } else { Text("Reopen the original repository to investigate.") }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(LibraryBackdrop())
            } else if let focus = desk.focusedRun {
                VStack(alignment: .leading, spacing: 12) {
                    Button("Back to " + (desk.filter == "Issues" ? "failed runs" : (StudioTool.find(desk.guideTopic)?.title ?? "runs"))) {
                        desk.focusedRun = nil
                    }
                    runPanel(desk.snapshot.runs.first { $0.id == focus.id } ?? focus)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(LibraryBackdrop())
            }
        }
        .padding(20)
        .background(LibraryBackdrop())
        .onDisappear { desk.releaseHistory() }
        .task(id: scenePhase) {
            guard !desk.preview else { return }
            while !Task.isCancelled {
                await desk.refresh()
                let active = desk.snapshot.runs.contains { $0.active }
                let delay: UInt64 = scenePhase == .active ? (active ? 1_500_000_000 : 6_000_000_000) : 20_000_000_000
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        .alert("Cannot open pipeline", isPresented: Binding(
            get: { desk.pipelineOpenError != nil },
            set: { if !$0 { desk.pipelineOpenError = nil } }
        )) { Button("OK") { desk.pipelineOpenError = nil } }
        message: { Text(desk.pipelineOpenError ?? "") }
        .sheet(isPresented: $configure) { RunnerSetup(desk: desk) }
        .sheet(item: $desk.launchPlan) { RunPreviewSheet(plan: $0, desk: desk) }
        .sheet(item: $desk.reviewing) { PatchReview(desk: desk, run: $0) }
        .sheet(item: $desk.editing) { project in PipelineEditor(desk: desk, project: project) }
        .alert("Clear this project’s dependency cache?", isPresented: $clearCache) {
            Button("Clear cache", role: .destructive) {
                if let project = desk.project { desk.command(["clear-cache", project.id]) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The next Linux checks download dependencies again. Images, scans and artifacts stay on disk.") }
        .alert("Remove this project from Local CI?", isPresented: $remove) {
            Button("Remove", role: .destructive) {
                if let project = desk.project { desk.command(["forget", project.id]) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Your repository, run history and GitHub settings are kept.") }
        .alert("\(control.capitalized) GitHub runner service?", isPresented: $confirm) {
            Button(control.capitalized) { desk.command(["agent", control]) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(control == "start" ?
                 "Enable monitoring at login. The controller can use your existing GitHub CLI login to register disposable runners for the listed repositories, even after Kiln quits." :
                    control == "stop" ? "Disable monitoring at login and shut down the controller. A job arriving during shutdown can be interrupted." :
                    "Install the bundled controller as a disabled user LaunchAgent using your reviewed local allowlist. Monitoring stays off.")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                Text(desk.agentSelected ? "GitHub Runners" : desk.project?.name ?? "CI Runs")
                    .font(.system(size: 26, weight: .bold, design: .rounded)).lineLimit(1)
                Text(subtitle).lineLimit(2).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let project = desk.project {
                if project.pipelineError != nil {
                    Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) }
                } else {
                    Button(project.pipelineAction) { desk.editPipeline(project.path, generate: !project.configured) }.fixedSize()
                }
            } else if !desk.agentSelected, !desk.snapshot.projects.isEmpty {
                Picker("Project", selection: $desk.overviewScope) {
                    Text("All projects").tag("")
                    ForEach(desk.snapshot.projects) { Text(desk.projectTitle($0)).tag($0.id) }
                    if desk.studioID != nil && desk.studioProject == nil {
                        Text("History only").tag(desk.overviewScope)
                    }
                }.labelsHidden().frame(maxWidth: 200)
            }
        }
    }

    private var subtitle: String {
        if desk.agentSelected { return "GitHub queues the job. Your Mac runs it in a one-job VM." }
        if let project = desk.project {
            let n = project.steps.count
            if let error = project.pipelineError { return error }
            return "\(project.path) · \(n) checks · Trivy \(project.scan)"
        }
        let active = desk.snapshot.runs.filter { $0.inProgress && (desk.studioID == nil || $0.scopeID == desk.studioID) }.count
        return active > 0 ? "\(active) in progress" :
            "Test your working copy here. No commit or push required."
    }

    private func actions(_ project: CIProject) -> some View {
        HStack(spacing: 9) {
            Button { desk.command(["run", project.id, "quick"]) } label: {
                Label("Quick Test", systemImage: "bolt.fill")
            }.buttonStyle(CIActionStyle()).disabled(!project.supports("quick"))
                .help("Run the fast steps against a disposable copy of your changes.")
            Button { desk.command(["run", project.id, "full"]) } label: {
                Label("Full CI", systemImage: "play.fill")
            }.disabled(!project.supports("full")).help("Run quick and full steps, including any configured Mac checks.")
            Button("Release Test") { desk.command(["run", project.id, "release"]) }
                .disabled(!project.supports("release")).help("Add a release step in Pipeline to enable packaging tests.")
            Button { desk.startScan(project.id) } label: {
                Label("Scan", systemImage: "shield.lefthalf.filled")
            }.disabled(desk.scanning || project.pipelineError != nil).help("Run Trivy and review changes in Security.")
            Spacer()
            Button("Verify…") { desk.visit("verify",project:project.id) }
            Menu {
                Button("Affected checks…") { desk.command(["run", project.id, "affected"]) }
                    .disabled(!project.supports("full"))
                Button("Agent workspaces") { desk.select("skills") }
                Button("Regenerate from project…") { desk.editPipeline(project.path, generate: true) }
                Button("CI Overview") { desk.visit("Dashboard",project:project.id) }
                Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) }
                Button("Show pipeline in Finder") {
                    if let file = project.pipelineFile {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path).appendingPathComponent(file)])
                    }
                }.disabled(project.pipelineFile == nil)
                Button("Clear dependency cache…") { clearCache = true }
                Menu("Copy CLI Command") {
                    Button("Preview Full CI") { copy(CITool.cli("ci plan --mode full", project: project.path)) }
                    Button("Quick Test") { copy(CITool.cli("ci run --mode quick", project: project.path)) }
                        .disabled(!project.supports("quick"))
                    Button("Full CI in Background") { copy(CITool.cli("ci run --mode full --detach", project: project.path)) }
                        .disabled(!project.supports("full"))
                    Button("Scan Project") { copy(CITool.cli("scan project", project: project.path)) }
                    Divider()
                    Button("List CLI Commands") { copy(CITool.cli("schema")) }
                }
                Button("Copy pipeline JSON") { copy(project.text) }
                Divider()
                Button("Remove from Local CI…", role: .destructive) { remove = true }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Project actions").help("Project settings, CLI commands and cache")
        }.controlSize(.regular)
    }

    private func history(_ runs: [CIRun]) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text("Runs").font(.headline)
                Text("\(runs.count)").foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Picker("Filter", selection: $desk.filter) {
                    if desk.filter == "Cleanup" { Text("Cleanup").tag("Cleanup") }
                    ForEach(["All", "Active", "Issues"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: desk.filter == "Cleanup" ? 270 : 195)
            }
            if let selected = runs.first(where: { $0.id == desk.selectedRun }) ?? runs.first {
                GeometryReader { size in
                    let compact = size.size.width < 720
                    HStack(spacing: 12) {
                        if !compact || !runs.contains(where: { $0.id == desk.selectedRun }) {
                            ScrollView {
                                LazyVStack(spacing: 4) {
                                    ForEach(runs) { run in
                                        Button {
                                            if compact { desk.focusedRun = run } else { desk.selectedRun = run.id }
                                        } label: {
                                            HStack(alignment: .top, spacing: 9) {
                                                RunMark(status: run.status).font(.title3)
                                                VStack(alignment: .leading, spacing: 4) {
                                                    HStack {
                                                        Text(desk.project == nil ? run.displayName : run.title).fontWeight(.semibold)
                                                        Spacer()
                                                        TimelineView(.periodic(from:.now, by:run.inProgress ? 1 : 3600)) { _ in
                                                            Text(run.duration).monospacedDigit().foregroundStyle(.secondary)
                                                        }
                                                    }
                                                    Text((desk.project == nil ? run.title + "  •  " : "") + Date(timeIntervalSince1970: run.started).formatted(date: .abbreviated, time: .shortened))
                                                        .font(.caption).foregroundStyle(.secondary)
                                                    if !run.sourceLabel.isEmpty { Text(run.sourceLabel).font(.caption).foregroundStyle(.secondary).truncationMode(.middle) }
                                                    Text(run.patch == nil ? run.status : "Review changes").font(.caption.weight(.semibold)).foregroundStyle(statusColor(run.status))
                                                }
                                            }.lineLimit(1).padding(10).contentShape(Rectangle())
                                                .background(!compact && selected.id == run.id ? LibraryTheme.berry.opacity(0.10) : .clear,
                                                            in: RoundedRectangle(cornerRadius: 11))
                                        }.buttonStyle(.plain)
                                            .accessibilityAddTraits(!compact && selected.id == run.id ? .isSelected : [])
                                    }
                                }.padding(.trailing, 9)
                            }.frame(width: compact ? nil : min(320, size.size.width * 0.35))
                        }
                        if !compact {
                            Divider()
                            runPanel(selected)
                        } else if selected.id == desk.selectedRun {
                            VStack(alignment: .leading) {
                                Button("Back to runs") { desk.selectedRun = nil }
                                runPanel(selected)
                            }
                        }
                    }
                }
            } else {
                Text("No runs match this filter.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func runPanel(_ run: CIRun) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                RunMark(status: run.status).font(.title2)
                Text(run.displayName + " · " + run.title).font(.title3.bold()).lineLimit(2)
                    .help(run.displayName + " · " + run.title)
                Text(run.status).foregroundStyle(statusColor(run.status))
                Spacer()
                if run.active {
                    Button("Cancel", role: .destructive) { desk.command(["cancel", run.id]) }
                } else if run.local && run.cleaned == false {
                    Button("Retry cleanup") { desk.command(["recover", run.id]) }
                }
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: run.directory)) } label: {
                    Label("Results", systemImage: "folder")
                }.fixedSize().help("Open logs and artifacts in Finder")
            }
            if !run.attribution.isEmpty {
                Label(run.attribution, systemImage: "person.crop.circle").foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let impact = run.impact { ImpactSummary(impact: impact) }
            if run.local && !run.active && desk.snapshot.projects.contains(where: { $0.id == run.project }) {
                Button { desk.visit("Artifacts", project: run.project, run: run.id) } label: {
                    Label("Browse artifacts", systemImage: "archivebox")
                }
            }
            if run.mode == "verify" || run.verifyID != nil {
                Button("Verification report") { desk.visit("verify",project:run.project,run:run.verifyID ?? run.id) }
            }
            if run.status == "Failed" && run.local {
                AskKilnButton(kind: .failure) { .failure(run.id, run.displayName + " · " + run.title) }
            }
            if run.diagnosable, desk.snapshot.projects.contains(where: { $0.id == run.project }) {
                HStack {
                    Button { desk.investigate(run) } label: {
                        Label("Investigate failure", systemImage:"magnifyingglass")
                    }.help("Compare, replay or bisect this failure")
                    if let project = desk.snapshot.projects.first(where: { $0.id == run.project }),
                       run.retryable && project.supports(run.mode) {
                        Button("Retry current checkout…") { desk.command(["run", run.project, run.mode]) }
                    }
                }
            } else if run.replay == true && run.cleaned == true {
                Button("Reproduce failure") { desk.studio("replay",["project":run.project,"run":run.id]) }
            }
            if run.hasScan {
                Button { desk.security(project: run.project, run: run.id) } label: {
                    Label("Review findings", systemImage: "shield.lefthalf.filled")
                }
            }
            if run.patch != nil && run.cleaned == true {
                Button { desk.reviewing = run } label: {
                    Label("Review changes…", systemImage: "doc.text.magnifyingglass")
                }.buttonStyle(LibraryPrimaryButtonStyle())
            }
            if let detail = run.detail, run.oneOff != true {
                Text(detail).foregroundStyle(.secondary).font(.callout).lineLimit(2)
            }
            if run.networkIndex != nil {
                Button { showConnections = true } label: {
                    Label("Service connections", systemImage: "point.3.connected.trianglepath.dotted")
                }.sheet(isPresented: $showConnections) {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Service connections").font(.title2.bold())
                            Spacer()
                            Button("Done") { showConnections = false }.keyboardShortcut(.cancelAction)
                        }
                        ScrollView { CIConnections(run: run, openRun: nil).id(run.id).padding(2) }
                    }.padding(18).frame(width: 700, height: 580)
                }
            }
            CIRunPlan(run: run)
            HStack {
                Text("Console").font(.headline)
                Spacer()
                TextField("Filter log", text: $logSearch).textFieldStyle(.roundedBorder).frame(maxWidth: 145)
                if run.active { Toggle("Follow", isOn: $follow).controlSize(.small) }
                Button { copy(visibleLog) } label: { Image(systemName: "doc.on.doc") }
                    .help("Copy visible log").disabled(desk.logID != run.id || visibleLog.isEmpty)
                Menu {
                    Button("Copy run ID") { copy(run.id) }
                    if let sha = run.commit { Button("Copy commit") { copy(sha) } }
                    if let fingerprint = run.fingerprint { Button("Copy source fingerprint") { copy(fingerprint) } }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
            }
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    Text(desk.logID == run.id ? (visibleLog.isEmpty && !logSearch.isEmpty ? "No matching lines" : visibleLog) : "Loading…")
                        .font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(13).id("log")
                }.onChange(of: desk.log) { _ in
                    if run.active && follow { proxy.scrollTo("log", anchor: .bottomLeading) }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .foregroundStyle(Color(red: 0.86, green: 0.90, blue: 0.99))
                .background(Color(red: 0.093, green: 0.081, blue: 0.155), in: RoundedRectangle(cornerRadius: 13))
        }.onChange(of: run.id) { _ in logSearch = ""; follow = true }
        .task(id: run.id + run.status + (desk.focusedRun?.id ?? "")) {
            if desk.focusedRun == nil || desk.focusedRun?.id == run.id { await desk.loadLog(run.id, active: run.active) }
        }
    }

    private var visibleLog: String {
        guard !logSearch.isEmpty else { return desk.log }
        return desk.log.components(separatedBy: .newlines)
            .filter { $0.localizedCaseInsensitiveContains(logSearch) }.joined(separator: "\n")
    }

    private var empty: some View {
        VStack(spacing: 13) {
            Image(systemName: "play.rectangle.on.rectangle").font(.system(size: 39)).foregroundStyle(LibraryTheme.berry)
            Text(desk.agentSelected ? "No runner jobs yet" : desk.project != nil ? "Ready for a first run" :
                    desk.snapshot.projects.isEmpty ? "Test your working copy" : "Choose a repository to run checks")
                .font(.title2.bold())
            if desk.agentSelected {
                Text("Only jobs dispatched by GitHub appear here. For local checks, select a repository in CI.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 390)
            } else if desk.project == nil, let project = desk.studioProject {
                Text("Open a repository for Quick Test, Full CI and pipeline settings.")
                    .foregroundStyle(.secondary)
                Button("Open \(project.name)") { desk.select(project.id) }
                    .buttonStyle(CIActionStyle()).help(project.path)
            } else if desk.project == nil {
                Text("Choose a trusted Git folder, review the detected steps and save your pipeline. You can run checks without pushing to GitHub.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 390)
                Button("Choose a Git folder…") { desk.add() }.buttonStyle(CIActionStyle())
            } else if let project = desk.project {
                Text("Choose a test above to review its plan before starting.")
                    .foregroundStyle(.secondary)
                ScrollView {
                    ForEach(Array(project.steps.enumerated()), id: \.offset) { _, step in
                        Text("\(step["name"] as? String ?? "")  •  \(step["platform"] as? String ?? "arm64")")
                    }
                }.frame(maxHeight: 116)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var runner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(agent.status, systemImage: "antenna.radiowaves.left.and.right").font(.headline)
                Text(agent.loaded && !agent.live ? "Job count unknown" : "\(agent.active) / \(agent.capacity) jobs").foregroundStyle(.secondary)
                Spacer()
                if !agent.loaded {
                    Button(agent.installed ? "Update service…" : "Install…") { control = "install"; confirm = true }
                }
                Button(agent.loaded ? "Stop…" : "Start…") { control = agent.loaded ? "stop" : "start"; confirm = true }
                    .disabled(!agent.installed || (agent.loaded && (!agent.live || !agent.error.isEmpty || agent.active > 0)))
            }.disabled(desk.managing)
            Text("Only matching GitHub jobs start a VM. Local tests work with this service off.")
                .font(.callout).foregroundStyle(.secondary)
            if !agent.error.isEmpty { Text(agent.error).foregroundStyle(.red).lineLimit(2) }
            if agent.projects.isEmpty {
                HStack {
                    Button("Set up a private repository…") { configure = true }.disabled(agent.installed)
                    Button("Show configuration") {
                        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/local-ci-service"))
                    }
                }
            }
            ScrollView { LazyVStack { ForEach(agent.projects, id: \.name) { repo in
                HStack {
                    Text(repo.name).fontWeight(.medium)
                    Spacer()
                    Text(repo.workflows.joined(separator: ", ")).foregroundStyle(.secondary)
                }.font(.callout).lineLimit(1)
            } } }.frame(maxHeight: agent.projects.isEmpty ? 0 : 90)
        }.padding(12).modifier(LibraryGlassSurface())
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
