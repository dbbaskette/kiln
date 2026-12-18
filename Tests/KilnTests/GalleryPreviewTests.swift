import XCTest
import SwiftUI
@testable import Kiln

final class GalleryPreviewTests: XCTestCase {
    @MainActor
    func testReopenProjectAcrossWorkspaceTools() async throws {
        guard let destination = ProcessInfo.processInfo.environment["KILN_QUICK_RENDER"] else {
            throw XCTSkip("Provide a temporary preview directory")
        }
        _ = NSApplication.shared
        let suite = "KilnNavigationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = URL(fileURLWithPath: destination)
        let vault = GoldenVault(root: directory.appendingPathComponent("vms"), pcStorage: PCStorage(root: directory))
        let store = LibraryStore(artworkLibrary: ArtworkLibrary(directory: directory), vault: vault, writePreferences: { _ in })
        store.apply(InventorySnapshot(machines: []))
        let projects = ["first", "second"].map { CIProject(id:$0, name:"Demo", path:"/tmp/" + $0, text:"{}") }
        for launch in 1...2 {
            let desk = CIDesk()
            desk.preview = true
            desk.snapshot.projects = projects
            let root = LibraryView(previewContainers: ContainerDesk(), previewCI: desk, activity: desk)
                .environmentObject(store).defaultAppStorage(defaults).frame(width: 960, height: 640)
            let view = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: NSRect(x:0,y:0,width:960,height:640),styleMask:.borderless,backing:.buffered,defer:false)
            window.contentView = view
            defer { window.contentView = nil }
            view.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 400_000_000)
            if launch == 1 {
                XCTAssertEqual(desk.selection, "live")
                NotificationCenter.default.post(name:.studioRoute, object:"Dashboard")
                try await Task.sleep(nanoseconds: 250_000_000)
                XCTAssertEqual(desk.projectTitle(projects[1]), "Demo · /tmp/second")
                desk.overviewScope = "second"
                for page in ["verify", "Environments", "skills"] {
                    NotificationCenter.default.post(name:.studioRoute, object: page)
                    try await Task.sleep(nanoseconds: 300_000_000)
                    XCTAssertEqual(desk.selection, page)
                    XCTAssertEqual(desk.studioProject?.path, "/tmp/second")
                }
            } else {
                XCTAssertEqual(desk.selection, "skills")
                XCTAssertEqual(desk.studioProject?.id, "second")
            }
        }
    }

    @MainActor
    func testQuickAndNavigation() async throws {
        guard let destination = ProcessInfo.processInfo.environment["KILN_QUICK_RENDER"] else {
            throw XCTSkip("Provide a temporary preview directory")
        }
        _ = NSApplication.shared
        let temp = URL(fileURLWithPath: destination)
        let vault = GoldenVault(root: temp.appendingPathComponent("vms"), pcStorage: PCStorage(root: temp))
        let store = LibraryStore(artworkLibrary: ArtworkLibrary(directory: temp), vault: vault, writePreferences: { _ in })
        store.preferences = LibraryPreferences()
        store.apply(InventorySnapshot(machines: []))
        await store.ubuntuDownloads.refresh()
        let quick = CreateVMSheet(preset: BaseChoice(source: .ubuntuDesktop, version: ""))
            .environmentObject(store).tint(LibraryTheme.berry)
        try await render(quick, size: CGSize(width:680,height:590), dark:false, output:temp.appendingPathComponent("quick.png"))
        let size = CGSize(width:960,height:640)
        let desk = CIDesk()
        desk.preview = true
        let machine = InfraMachine(name: "dev", state: "ready", token: "test", driver: "k3s",
                                   version: "1.37", memory: 6144, cpus: 4, idle: 30, bytes: 4194304000)
        let report = ClusterReport(nodes: [.init(name: "kiln", arch: "arm64", version: "v1.37.3+k3s1")],
            releases: [], namespaces: ["default"], objects: [
                .init(id: "1", name: "web", kind: "Deployment", state: "Ready", detail: "1/1 ready", parents: []),
                .init(id: "2", name: "web", kind: "Service", state: "ClusterIP", detail: "4174/TCP", parents: []),
                .init(id: "3", name: "web-7f9775fdbf-l5flp", kind: "Pod", state: "Running",
                      detail: "1/1 ready · 0 restarts", parents: ["2"])])
        desk.previewCluster = (machine, report)
        desk.previewPods = PodInventory(containers:["worker","web","coredns","metrics-server"].enumerated().map { index,name in
            PodContainer(uid:String(index),pod:name+"-768bcccd77-hf8c5",namespace:index<2 ? "default":"kube-system",
                         name:name,role:"App",node:"kiln",owner:"Deployment/"+name,image:name+":1.2",digest:"sha256:abcd",
                         created:"2026-12-17T10:12:33Z",state:index==0 ? "CrashLoopBackOff":"Running",
                         message:"",ports:[],ready:index>0,restarts:index==0 ? 4:0,reason:index==0 ? "OOMKilled":nil,
                         exitCode:index==0 ? 137:nil,cpu:index==0 ? nil:4,memory:index==0 ? nil:32,memoryLimit:128)
        },events:[:])
        desk.snapshot.projects = (1...16).map { CIProject(id: "repo\($0)", name: "Project \($0)", path: "/demo/\($0)", text: "{}") }
        let now = Date().timeIntervalSince1970
        desk.snapshot.runs = [
            CIRun(id:"live",project:"clone",name:"demo-ci-123",mode:"quick",status:"Running",
                  directory:"",started:now-65,commit:"088ef0a12",path:"/private/tmp/demo-ci-123",oneOff:true,sourceName:"Video Catalog",
                  steps:[CIStep(name:"Video integration",platform:"arm64",status:"Running",image:"maven:3.9-eclipse-temurin-21-noble")]),
            CIRun(id:"wait",project:"repo2",name:"Project 2",mode:"full",status:"Queued",directory:"",started:now-25,
                  commit:"780cf299a",branch:"feature/profile",steps:[
                    CIStep(name:"Trivy security scan",platform:"arm64",status:"Waiting",image:"aquasec/trivy:0.77.0",trivy:true),
                    CIStep(name:"App tests",platform:"macos",status:"Waiting",base:"Golden Gate")])
        ]
        for index in 1...20 {
            let failed = index % 5 == 1
            desk.snapshot.runs.append(CIRun(id:"old\(index)",project:"repo1",name:"Project 1",mode:"full",
              status:failed ? "Failed":"Passed",directory:"",started:now-Double(index*180+90),
              finished:now-Double(index*180),cleaned:true,commit:"00c31fdac",branch:"main",
              steps:[CIStep(name:"App tests",platform:"macos",status:failed ? "Failed":"Passed",base:"Golden Gate")]))
        }
        let library = LibraryView(previewContainers: ContainerDesk(), previewCI: desk)
            .environmentObject(store).frame(width: size.width,height: size.height)
        let view = NSHostingView(rootView: library)
        view.frame = NSRect(origin:.zero, size:size)
        let window = NSWindow(contentRect:view.frame,styleMask:[.titled,.closable,.resizable,.miniaturizable,.fullSizeContentView],backing:.buffered,defer:false)
        window.toolbar = NSToolbar(identifier:"QuickNavigation")
        window.toolbarStyle = .unified
        window.contentView = view
        defer { window.contentView = nil }
        // Let SwiftUI subscribe to routing before sending the first action.
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds:350_000_000)
        var first: NSRect?
        var railTop: Int?
        // Discover opens a sheet rather than replacing the current screen.
        let routes = StudioTool.all.filter { $0.id != "discover" }.map { ($0.id, $0.area) }
            + [("vms", StudioArea.machines)]
        window.appearance = NSAppearance(named: .aqua)
        for (route, area) in routes {
            NotificationCenter.default.post(name:.studioRoute,object:route)
            try await Task.sleep(nanoseconds:350_000_000)
            view.layoutSubtreeIfNeeded()
            let rect = view.convert(view.bounds,to:nil)
            if let first { XCTAssertEqual(rect, first) }
            else { first = rect }
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in:view.bounds))
            view.cacheDisplay(in:view.bounds,to:bitmap)
            // Compare the selected rail button with the actual titlebar on
            // every route, including the List -> empty-state transition.
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            let x = Int(24 * scale)
            let highlight = try XCTUnwrap((0..<bitmap.pixelsHigh).first { y in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.redComponent - color.greenComponent > 0.24 && color.alphaComponent > 0.9
            }, route)
            let index = try XCTUnwrap(StudioArea.allCases.firstIndex(of: area))
            let separators = (index >= 4 ? 10 : 0) + (area == .manage ? 10 : 0)
            let top = Int(round(CGFloat(highlight) / scale)) - Int(StudioRail.stride) * index - separators
            if let railTop { XCTAssertEqual(top, railTop, accuracy: 1, route) }
            else { railTop = top }
            let button = try XCTUnwrap(window.standardWindowButton(.closeButton))
            XCTAssertGreaterThan(CGFloat(top), window.frame.height - button.convert(button.bounds, to: nil).minY, route)
            try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:temp.appendingPathComponent(route+".png"))
        }
        desk.select("Dashboard")
        desk.overviewScope = "repo1"
        let failure = try XCTUnwrap(desk.snapshot.runs.first { $0.diagnosable })
        desk.openRun(failure.id)
        desk.investigate(failure)
        let detail = CIWorkspace(desk: desk, query: "Project 1").environmentObject(store)
        try await render(detail, size: CGSize(width: 640, height: 600), dark: false, output: temp.appendingPathComponent("investigation.png"))
        XCTAssertEqual(desk.selection, "Dashboard")
        XCTAssertEqual(desk.focusedRun?.id, failure.id)
        desk.investigation = nil
        desk.focusedRun = nil
        XCTAssertEqual(desk.overviewScope, "repo1")
        var review = try JSONDecoder().decode(RunPreview.self, from: Data(#"{"digest":"checksum","memory":8192,"security":"report","branch":"main","checks":[{"name":"Scan","platform":"arm64","image":"trivy","services":[],"secrets":[],"trivy":true},{"name":"Integration","platform":"macos","image":"Golden Gate","services":["postgres"],"serviceImages":{"postgres":"pgvector/pgvector:pg17"},"servicePorts":{"postgres":5432},"secrets":[],"command":"swift test"}]}"#.utf8))
        review.mode = "full"
        review.args = ["run","repo1","full","--expect",review.digest]
        try await render(RunPreviewSheet(plan: review, desk: desk), size: CGSize(width:590,height:580),
                         dark:false,output:temp.appendingPathComponent("review.png"))
        desk.overviewScope = ""
        let ciView = LibraryView(previewContainers: ContainerDesk(), previewCI: desk).environmentObject(store)
        try await render(ciView, size: CGSize(width:1280,height:820),dark:true,output:temp.appendingPathComponent("ci-dark.png"))
        desk.select("kubernetes")
        let wide = CGSize(width: 1280, height: 820)
        let dark = LibraryView(previewContainers: ContainerDesk(), previewCI: desk)
            .environmentObject(store).tint(LibraryTheme.berry).frame(width: wide.width, height: wide.height)
        try await render(dark, size: wide, dark: true, output: temp.appendingPathComponent("cluster-dark.png"))
        desk.select("k8s-containers")
        let pods = LibraryView(previewContainers: ContainerDesk(), previewCI: desk).environmentObject(store)
        try await render(pods, size: CGSize(width:960,height:640), dark:false,output:temp.appendingPathComponent("pods-light.png"))
        try await render(pods, size: CGSize(width:1360,height:880), dark:true,output:temp.appendingPathComponent("pods-dark.png"))
    }

    @MainActor
    func testRenderGallery() async throws {
        guard let destination = ProcessInfo.processInfo.environment["TART_GALLERY_RENDER"] else {
            throw XCTSkip("Provide a preview output path to render")
        }
        _ = NSApplication.shared
        // Measure AppKit's actual control frames instead of assuming a fixed traffic light inset.
        let chrome = NSWindow(contentRect: NSRect(x:0,y:0,width:960,height:640),
                              styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],
                              backing:.buffered,defer:false)
        chrome.toolbar = NSToolbar(identifier: "KilnGalleryTest")
        chrome.toolbarStyle = .unified
        chrome.contentView?.superview?.layoutSubtreeIfNeeded()
        let rightmost = try XCTUnwrap(chrome.standardWindowButton(.zoomButton))
        let edge = rightmost.convert(rightmost.bounds, to: nil).maxX
        XCTAssertGreaterThan(edge, 0)
        XCTAssertGreaterThanOrEqual(StudioRail.width - edge, 8)
        print("Native window controls right edge \(edge) pt, rail \(StudioRail.width) pt")
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let vault = GoldenVault(root: temporary.appendingPathComponent("vms"), pcStorage: PCStorage(root: temporary), projectDirectory: temporary.appendingPathComponent("projects"))
        let store = LibraryStore(artworkLibrary: ArtworkLibrary(directory: temporary), vault: vault, writePreferences: { _ in })
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = try XCTUnwrap(Bundle(url: project.appendingPathComponent("dist/Kiln.app")),
                                "Build Kiln with scripts/build-app.sh before rendering the gallery.")
        let resources = LibraryResources(bundle: app)
        XCTAssertNotNil(resources.brandMark, "Kiln icon missing from the built app")
        let names = ["Golden Gate", "Ubuntu 24.04", "Golden Gate • QA", "Harness Mac", "Linux CI", "Build Agent"]
        store.preferences = LibraryPreferences()
        let vms = names.enumerated().map { i, name in
            VM(Source: "local", Name: name, Disk: [80, 64, 80, 120, 40, 64][i], Size: 23,
               Accessed: "2026-12-12T18:30:00Z", Running: i == 1 || i == 3,
               State: i == 1 || i == 3 ? "Running" : i == 5 ? "Suspended" : "Stopped")
        }
        var snapshot = InventorySnapshot(machines: vms)
        let roles = ["macOS 27 base", "Development", "", "Coding workspace", "", "Release builds"]
        for (i, vm) in vms.enumerated() {
            let os = i == 1 || i == 4 ? "linux" : "darwin"
            snapshot.details[vm.Name] = VMDetails(OS: os, CPU: i == 4 ? 2 : 4, Memory: i == 3 ? 8192 : 4096,
                                                  Disk: vm.Disk, DiskFormat: "asif", Size: "23 GB", Display: "1920×1080",
                                                  Running: vm.Running, State: vm.State)
            snapshot.operatingSystems[vm.Name] = os
            snapshot.diskLayouts[vm.Name] = i == 2 ? .stacked : .standalone
            if vm.Running { snapshot.clipboardEnabled.insert(vm.Name) }
            store.preferences.machines[vm.Name] = VMPreferences(
                artwork: i == 5 ? GuestArtwork.harbor.rawValue : i == 4 ? GuestArtwork.aurora.rawValue : nil, favorite: i == 0 || i == 3,
                cloneSource: i == 2 ? names[0] : i == 4 ? names[1] : nil, purpose: roles[i])
        }
        store.apply(snapshot)
        store.selectedID = vms[3].id
        let suiteName = "TartPreview-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        for mode in ["gallery", "list", "details", "narrow", "dark", "compact"] {
            defaults.set((mode == "list" || mode == "compact") ? "list" : "gallery", forKey: "libraryLayout")
            let size = mode == "narrow" || mode == "compact" ? CGSize(width: 960, height: 640) : CGSize(width: 1280, height: 820)
            let root = LibraryView(showGallery: mode != "details" && mode != "narrow", resources: resources)
                .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
                .frame(width: size.width, height: size.height)
            let file = URL(fileURLWithPath: destination)
            let output = mode == "gallery" ? file : file.deletingPathExtension().appendingPathExtension(mode + ".png")
            try await render(root, size: size, dark: mode == "dark", output: output)
        }
        let file = URL(fileURLWithPath: destination).deletingPathExtension()
        let unit: Int64 = 1_073_741_824
        store.storage.total = 2048 * unit
        store.storage.free = 836 * unit
        store.storage.policy = SpacePolicy()
        store.storage.survey = StorageSurvey(packages:9*unit,runs:unit,containers:15*unit,registry:28*unit,
            installers:48*unit,oci:41*unit,vault:17*unit,old:1,token:"",interrupted:[])
        for (i,name) in names.enumerated() {
            let size = Int64([46,19,12,29,16,7][i]) * unit
            store.storage.disks[name] = DiskFootprint(allocated:size,exclusive:i == 2 ? 2*unit : size*Int64([82,46,25,61,90,35][i])/100,folder:1,inode:2)
        }
        for dark in [true,false] {
            let size = dark ? CGSize(width:1280,height:850) : CGSize(width:960,height:640)
            let root = LibraryView(showStorage:true,resources:resources).environmentObject(store)
                .defaultAppStorage(defaults).tint(LibraryTheme.berry).frame(width:size.width,height:size.height)
            try await render(root,size:size,dark:dark,output:file.appendingPathExtension(dark ? "storage.png" : "storage-small.png"))
        }
        if ProcessInfo.processInfo.environment["KILN_STORAGE_PREVIEW"] != nil { return }
        let old = store.golden
        store.preferences.machines[names[4]]?.cloneSource = nil
        store.preferences.machines[names[5]]?.cloneSource = nil
        for i in [0, 4] {
            let vm = vms[i], dir = vault.root.appendingPathComponent(vm.Name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for name in ["config.json", "disk.img", "nvram.bin"] {
                try Data("{}".utf8).write(to: dir.appendingPathComponent(name))
            }
            store.golden = try vault.promote(vm, identity: XCTUnwrap(ToolCatalog.vm(dir)), details: XCTUnwrap(snapshot.details[vm.key]),
                parent: nil, note: i == 0 ? "macOS 27 with Xcode and Swift" : "Ubuntu 24.04 with Node and Go")
        }
        store.allocatedStorage[names[0]] = 40_420_000_000
        store.allocatedStorage[names[4]] = 8_688_000_000
        let preparedImage = try XCTUnwrap(store.golden.image(names[0]))
        let linked = vault.cloneFolder(vms[2])
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2 * 1024 * 1024).write(to: linked.appendingPathComponent("overlay.asif"))
        let review = DiskReview(center: store.storage, vm: vms[2]).environmentObject(store)
            .tint(LibraryTheme.berry).frame(width: 560, height: 460).background(LibraryBackdrop())
        try await render(review, size: CGSize(width: 560, height: 460), dark: false,
                         output: file.appendingPathExtension("convert.png"))
        store.diskLayouts[preparedImage.key] = .standalone
        let cloneView = CloneVMSheet(sourceVM:vms[0]).environmentObject(store)
            .tint(LibraryTheme.berry).frame(width:590,height:480).background(LibraryBackdrop())
        try await render(cloneView,size:CGSize(width:590,height:480),dark:false,output:file.appendingPathExtension("clone.png"))
        for dark in [false, true] {
            let size = dark ? CGSize(width: 960, height: 640) : CGSize(width: 1190, height: 720)
            let root = LibraryView(showGolden: true, resources: resources).environmentObject(store)
                .defaultAppStorage(defaults).tint(LibraryTheme.berry).frame(width: size.width, height: size.height)
            try await render(root, size: size, dark: dark, output: file.appendingPathExtension(dark ? "golden-dark.png" : "golden.png"))
        }
        store.selectedID = vms[0].id
        let versionView = LibraryView(showGallery: false, resources: resources).environmentObject(store)
            .defaultAppStorage(defaults).tint(LibraryTheme.berry).frame(width: 1024, height: 730)
        try await render(versionView, size: CGSize(width: 1024, height: 730), dark: true,
                         output: file.appendingPathExtension("history.png"))
        store.golden = old
        store.selectedID = vms[3].id
        store.preferences.machines[names[4]]?.cloneSource = names[1]
        if ProcessInfo.processInfo.environment["KILN_GOLDEN_PREVIEW"] != nil { return }
        let walkthrough = StudioGuide(resources: resources, initial: "runs", navigate: { _ in })
            .background(LibraryBackdrop())
        try await render(walkthrough, size: CGSize(width: 808,height: 552), dark: false,
                         output: file.appendingPathExtension("guide-ci.png"))
        let guide = StudioGuide(resources: resources, navigate: { _ in }).background(LibraryBackdrop())
        try await render(guide, size: NSHostingView(rootView: guide).fittingSize, dark: true,
                         output: file.appendingPathExtension("studio.png"))
        let ci = CIDesk()
        ci.preview = true
        let ciConfig = #"{"base":"Golden Gate","linuxBase":"Ubuntu Server","security":"report","steps":[{"name":"Unit tests","image":"node:22","run":"npm ci && npm test"},{"name":"System service","when":"full","platform":"linux-vm","run":"bash scripts/test.sh"},{"name":"Package","when":"release","platform":"macos","run":"bash scripts/package.sh"}]}"#
        let projects = ["Kiln", "Atlas API", "Notes", "Beacon"].map {
            CIProject(id: $0, name: $0, path: "/Users/demo/Projects/" + $0, text: ciConfig)
        }
        ci.snapshot.projects = projects
        ci.select("runs")
        let firstCI = LibraryView(resources: resources, previewCI: ci).environmentObject(store)
            .defaultAppStorage(defaults).tint(LibraryTheme.berry).frame(width: 960,height: 640)
        try await render(firstCI, size: CGSize(width: 960,height: 640), dark: false,
                         output: file.appendingPathExtension("first-ci.png"))
        let checks = [CIStep(name: "Trivy security scan", platform: "arm64", status: "Passed", findings: 0),
                      CIStep(name: "Unit tests", platform: "arm64", status: "Passed", cache: "Reused"),
                      CIStep(name: "Redis integration", platform: "amd64", status: "Passed"),
                      CIStep(name: "Mac installer", platform: "macos", status: "Passed")]
        for i in 0..<12 {
            let time = 1797000000.0 - Double(i * 3100)
            let mode = ["full", "quick", "release", "scan"][i % 4]
            let failed = i == 2 || i == 5
            ci.snapshot.runs.append(CIRun(id: String(i), project: "Kiln", name: "Kiln", mode: mode,
                status: failed ? "Failed" : "Passed", directory: "", started: time, finished: time + Double([93,13,107,22][i%4]),
                cleaned: true, commit: "f1ab307c", fingerprint: "a28d3c7e91", steps: checks))
        }
        ci.select("Kiln")
        ci.logID = "0"
        ci.log = """
        ▶ Trivy security scan • arm64
        0 high or critical findings.

        ▶ Unit tests • arm64
        Dependency cache • Reused
        142 passed in 8.4s

        ▶ Redis integration • amd64
        Private service connections ready.
        18 passed in 2.1s

        ▶ Mac installer • macos
        Install, launch and uninstall passed.

        Cleanup verified.
        """
        for narrow in [false, true] {
            let size = narrow ? CGSize(width: 960, height: 640) : CGSize(width: 1280, height: 820)
            let root = LibraryView(resources: resources, previewCI: ci)
                .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
                .frame(width: size.width, height: size.height)
            try await render(root, size: size, dark: narrow, output: file.appendingPathExtension(narrow ? "ci-small.png" : "ci.png"))
        }
        ci.snapshot.runs.insert(CIRun(id: "example", project: "Kiln", name: "Kiln", mode: "workspace",
            status: "Passed", directory: "", started: 1797000001, finished: 1797000041, cleaned: true,
            detail: "Check the import dialog on a clean Mac", execution: "isolated", client: "claude",
            patch: "preview", steps: []), at: 0)
        let evidence = Verification(base:"7b24cda",reviewer:"claude",author:"codex",verdict:"revise",
            summary:"The new import flow preserves file names. A cancelled transfer can still leave a partial file.",
            findings:["Transfer.swift · 82   Delete the staging file on cancellation and cover the retry path."],
            checks:["Unit tests · Passed","Security · Passed"], files:["Transfer.swift","TransferTests.swift"],
            omitted:[], dependencies:[],attempt:1,proposal:false,reviewOnly:false,isolated:false,metrics:[],visual:[])
        ci.snapshot.runs.insert(CIRun(id:"3a5f39",project:"Kiln",name:"Kiln",mode:"verify",status:"Failed",
            directory:"",started:1797000010,finished:1797000088,cleaned:true,commit:"f1ab307c",
            fingerprint:"d8379f2a41667",verification:evidence,steps:checks),at:0)
        try await render(BaseGallery().padding().background(LibraryBackdrop()).environmentObject(store),size:CGSize(width:750,height:680),dark:false,
                         output:file.appendingPathExtension("discover.png"))
        let palette = StudioPalette(desk: ci, select: { _ in }).background(LibraryBackdrop())
        try await render(palette, size: CGSize(width:508,height:445),dark:false,output:file.appendingPathExtension("palette.png"))
        for page in ["skill-library","kits","templates","stacks","verify","Dashboard","secrets","mcp","lab","Environments","Resources","Mock","Detective","Gateway","Data services","Checkpoints","Dependencies","Performance","Artifacts","github"] {
            ci.visit(page,project:"Kiln")
            for narrow in [false,true] {
                let size = narrow ? CGSize(width:960,height:640) : CGSize(width:1280,height:820)
                let root = LibraryView(resources:resources,previewCI:ci).environmentObject(store)
                    .defaultAppStorage(defaults).tint(LibraryTheme.berry).frame(width:size.width,height:size.height)
                try await render(root,size:size,dark:narrow,output:file.appendingPathExtension(page.lowercased().replacingOccurrences(of:" ",with:"-")+(narrow ? "-dark.png" : ".png")))
            }
        }
        ci.snapshot.runs.removeFirst()
        ci.security(project: "Kiln")
        ci.previewSecurity = SecurityReport(latest: true, previous: "1", policy: "report", blocked: 0, rows: [
            .init(id: "a", rule: "DS-0002", severity: "HIGH", target: "console/Dockerfile",
                  package: "", installed: "", fixed: "", change: "new"),
            .init(id: "b", rule: "CVE-2021-44228", severity: "CRITICAL", target: "api/pom.xml",
                  package: "org.apache.logging.log4j:log4j-core", installed: "2.14.1", fixed: "", change: "existing"),
            .init(id: "c", rule: "CVE-2021-23337", severity: "HIGH", target: "package-lock.json",
                  package: "lodash", installed: "4.17.12", fixed: "4.17.21", change: "resolved"),
            .init(id: "d", rule: "DS-0002", severity: "HIGH", target: "test/fixture/Dockerfile",
                  package: "", installed: "", fixed: "", change: "accepted",
                  risk: .init(reason: "Disposable integration fixture", expires: 1799625600))
        ])
        for narrow in [false, true] {
            let size = narrow ? CGSize(width: 960, height: 640) : CGSize(width: 1280, height: 820)
            let root = LibraryView(resources: resources, previewCI: ci)
                .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
                .frame(width: size.width, height: size.height)
            try await render(root, size: size, dark: narrow, output: file.appendingPathExtension(narrow ? "security-small.png" : "security.png"))
        }
        ci.select("packages")
        let downloads: [(String, String, String, Int64)] = [
            ("pip", "numpy", "2.3.1", 14_592_813),
            ("Go", "golang.org/x/text", "v0.22.0", 9_236_442),
            ("Gradle", "org.jetbrains.kotlin:kotlin-stdlib", "2.2.0", 1_743_720),
            ("SwiftPM", "apple/swift-argument-parser", "56a2bc5f22e05cce8d3dfddda6112bd7aca01141", 2_400_000),
            ("Cargo", "serde", "1.0.221", 85_340),
            ("npm", "typescript", "5.9.3", 4_589_310),
            ("npm", "typescript", "5.8.2", 4_232_541),
            ("Maven", "org.springframework:spring-core", "6.2.7", 1_975_421),
            ("Maven", "org.springframework:spring-core", "6.1.19", 1_842_114),
            ("Maven", "com.fasterxml.jackson.core:jackson-databind", "2.18.3", 1_667_242),
            ("npm", "@types/node", "22.14.0", 434_241),
            ("Maven", "org.junit.jupiter:junit-jupiter-api", "5.12.0", 232_361),
            ("npm", "vite", "7.0.4", 630_152),
            ("npm", "zod", "4.0.0", 578_981),
            ("npm", "chalk", "5.6.2", 13_493)
        ]
        ci.previewPackages = PackageInventory(storage: ["pip": 14_592_813, "npm": 1_656_867, "Maven": 5_717_138, "SwiftPM": 2_400_000, "Cargo": 85_340],
            packages: downloads.enumerated().map { index, entry in
                .init(kind: entry.0, name: entry.1, version: entry.2, bytes: entry.3,
                      added: 1797000001 - Double(index * 3600), matches: [],
                      localBytes: [1, 2, 5, 6].contains(index) ? entry.3 : 0)
            }, enabled: true, stats: [
                "npm": .init(host: 84, hits: 15, downloads: 4, saved: 224_000_000),
                "Go": .init(host: 18, hits: 0, downloads: 0, saved: 166_255_956),
                "pip": .init(host: 0, hits: 59, downloads: 1, saved: 860_975_967),
                "Maven": .init(host: 0, hits: 14, downloads: 19, saved: 15_900_400)
            ])
        for narrow in [false, true] {
            let size = narrow ? CGSize(width: 960, height: 640) : CGSize(width: 1280, height: 820)
            let root = LibraryView(resources: resources, previewCI: ci)
                .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
                .frame(width: size.width, height: size.height)
            try await render(root, size: size, dark: narrow, output: file.appendingPathExtension(narrow ? "packages-small.png" : "packages.png"))
        }
        ci.select("skills")
        for narrow in [false, true] {
            let size = narrow ? CGSize(width: 960, height: 640) : CGSize(width: 1280, height: 820)
            let root = LibraryView(resources: resources, previewCI: ci)
                .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
                .frame(width: size.width, height: size.height)
            try await render(root, size: size, dark: narrow, output: file.appendingPathExtension(narrow ? "agents-small.png" : "agents.png"))
        }
        ci.visit("Artifacts", project: "Kiln")
        let outputs = LibraryView(resources: resources, previewCI: ci)
            .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
            .frame(width: 1160, height: 740)
        try await render(outputs, size: CGSize(width: 1160, height: 740), dark: false, output: file.appendingPathExtension("artifacts.png"))
        let ciEditor = PipelineEditor(desk: ci, project: projects[0]).environmentObject(store).tint(LibraryTheme.berry).background(LibraryBackdrop())
        try await render(ciEditor, size: CGSize(width: 700, height: 670), dark: false, output: file.appendingPathExtension("pipeline.png"))

        let desk = ContainerDesk()
        var web = ContainerRecipe.web.spec
        web.name = "studio-preview"
        web.architecture = .amd64
        web.mounts = [.init(host: "~/Projects/studio/public", guest: "/usr/share/nginx/html")]
        desk.items = [.init(spec: web, status: .init(phase: .running, ip: "192.168.64.12", started: Date().addingTimeInterval(-194), used: 24 * 1048576), disk: .amd64),
                      .init(spec: ContainerRecipe.redis.spec, status: .init(phase: .running), disk: .arm64),
                      .init(spec: ContainerRecipe.shell.spec, status: .init(phase: .stopped))]
        desk.selection = web.id
        let sampleLog = """
        Linux AMD64 · Rosetta
        /docker-entrypoint.sh: Configuration complete; ready for start up
        14:32:08  [notice] 1#1: using the "epoll" event method
        14:32:08  [notice] 1#1: start worker processes
        14:32:08  [notice] 1#1: start worker process 28
        14:32:08  [notice] 1#1: start worker process 29

        192.168.64.1  "GET / HTTP/1.1"                   200  1542
        192.168.64.1  "GET /assets/theme.css HTTP/1.1"   200  3820
        192.168.64.1  "GET /assets/hero.webp HTTP/1.1"   200  8182
        192.168.64.1  "GET /about HTTP/1.1"              200  2140
        """
        desk.images = [
            .init(reference: "docker.io/library/alpine:3.22", digest: "sha256:36185012b23f", bytes: 4180000, command: ["/bin/sh"]),
            .init(reference: "docker.io/library/nginx:alpine", digest: "sha256:2399f2cc0852", bytes: 24800000, command: ["/docker-entrypoint.sh", "nginx", "-g", "daemon off;"]),
            .init(reference: "docker.io/library/nginx:alpine", digest: "sha256:08ea3b45a035", bytes: 25600000,
                  command: ["/docker-entrypoint.sh", "nginx", "-g", "daemon off;"], architecture: .amd64),
            .init(reference: "docker.io/library/redis:7-alpine", digest: "sha256:e5279fcfc00b", bytes: 15400000, command: ["docker-entrypoint.sh", "redis-server"])
        ]
        store.registryContainers = [.init(repository: "studio/preview", tag: "dev", isContainer: true)]
        for catalog in [false, true] {
            desk.showImages = catalog
            let root = LibraryView(resources: resources, previewContainers: desk, sampleLog: sampleLog).environmentObject(store).defaultAppStorage(defaults)
                .tint(LibraryTheme.berry).frame(width: 1280, height: 820)
            try await render(root, size: CGSize(width: 1280, height: 820), dark: catalog,
                             output: file.appendingPathExtension(catalog ? "catalog.png" : "containers.png"))
        }
        let bindings = [PortBinding(address:"127.0.0.1",host:8080,guest:80),
                        PortBinding(address:"192.168.1.42",host:8080,guest:80)]
        desk.items[0] = ContainerItem(spec:web,status:.init(phase:.running,bindings:bindings))
        ci.visit("network",project:"Kiln")
        ci.snapshot.runs.insert(CIRun(id:"lan",project:"Kiln",name:"Storefront",mode:"environment",
            status:"Running",directory:"",started:1797000000,endpoint:"http://127.0.0.1:8180",
            sharedEndpoints:["http://192.168.1.42:8180"],guestPort:3000,steps:[]),at:0)
        for narrow in [false,true] {
            let size = narrow ? CGSize(width:960,height:640) : CGSize(width:1280,height:820)
            let panel = LibraryView(resources:resources,previewContainers:desk,previewCI:ci)
                .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
                .frame(width:size.width,height:size.height)
            try await render(panel,size:size,dark:narrow,output:file.appendingPathExtension(narrow ? "ports-dark.png":"ports.png"))
        }
        ci.select("live")
        let live = LibraryView(resources: resources, previewContainers: desk, previewCI: ci)
            .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry).frame(width: 960,height: 640)
        try await render(live, size: CGSize(width: 960,height: 640), dark: true, output: file.appendingPathExtension("live.png"))
        ci.snapshot.runs.removeFirst()
        desk.page = .builds
        let builds = LibraryView(resources: resources, previewContainers: desk)
            .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry).frame(width: 960,height: 640)
        try await render(builds, size: CGSize(width: 960,height: 640), dark: true, output: file.appendingPathExtension("builds.png"))
        for section in 0...3 {
            let builder = ImageBuilderSheet(desk: desk, previous: nil, previewSection: section)
                .background(LibraryBackdrop()).tint(LibraryTheme.berry)
            try await render(builder, size: CGSize(width: 640,height: 580), dark: section % 2 == 1,
                             output: file.appendingPathExtension("builder-\(section).png"))
        }
        var intel = ContainerRecipe.shell.spec
        intel.architecture = .amd64
        intel.name = "intel-shell"
        let editor = ContainerEditor(desk: desk, initial: intel).tint(LibraryTheme.berry)
        try await render(editor, size: CGSize(width: 630, height: 570), dark: false, output: file.appendingPathExtension("container-editor.png"))
        let prepared = try ArtworkLibrary.prepare(project.appendingPathComponent("Resources/KilnMascot.png"))
        store.preferences = try store.artworkLibrary.replacing(name: names[0], in: store.preferences,
            choice: .custom, image: prepared, fit: true, save: { _ in })
        for (name, dark) in [("artwork", false), ("artwork-dark", true)] {
            let picker = ArtworkPicker(vm: vms[0], preferences: store.preferences.machines[names[0]])
                .environmentObject(store).tint(LibraryTheme.berry).background(LibraryBackdrop())
            let size = NSHostingView(rootView: picker).fittingSize
            try await render(picker, size: size, dark: dark, output: file.appendingPathExtension(name + ".png"))
        }
        for layout in ["gallery", "list"] {
            defaults.set(layout, forKey: "libraryLayout")
            let root = LibraryView(resources: resources).environmentObject(store).defaultAppStorage(defaults)
                .tint(LibraryTheme.berry).frame(width: 1280, height: 820)
            try await render(root, size: CGSize(width: 1280, height: 820), dark: false,
                             output: file.appendingPathExtension("custom-\(layout).png"))
        }
        for emulate in [false, true] {
            let sheet = CreateVMSheet(emulate: emulate).environmentObject(store).tint(LibraryTheme.berry)
            try await render(sheet, size: CGSize(width: 680, height: 590), dark: emulate,
                             output: file.appendingPathExtension(emulate ? "modes.png" : "virtualize.png"))
        }
        let pc = EmulatedPC(name: "Fedora Workstation")
        let guest = VM(Source: "qemu", Name: pc.name, Disk: 64, Size: 1, Accessed: "", Running: false, State: "Stopped", pcID: pc.id)
        store.pcs[pc.key] = pc
        store.operatingSystems[pc.key] = "linux"
        let detail = PCDetailView(vm: guest, pc: pc, stop: {}) { Text("Rename…") }
            .environmentObject(store).tint(LibraryTheme.berry)
        try await render(detail, size: CGSize(width: 720, height: 590), dark: false,
                         output: file.appendingPathExtension("pc.png"))
        let clone = CloneVMSheet(sourceVM: vms[0])
            .environmentObject(store).tint(LibraryTheme.berry)
            .frame(width: 590, height: 500).background(LibraryBackdrop())
        try await render(clone, size: CGSize(width: 590, height: 500), dark: false,
                         output: URL(fileURLWithPath: destination).deletingPathExtension().appendingPathExtension("clone.png"))
    }

    @MainActor
    private func render(_ content: some View, size: CGSize, dark: Bool, output: URL) async throws {
        let view = NSHostingView(rootView: content)
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 350_000_000)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
        window.contentView = nil
    }
}

extension GalleryPreviewTests {
    @MainActor
    func testSnapshotPreview() async throws {
        guard let destination = ProcessInfo.processInfo.environment["KILN_SNAPSHOT_RENDER"] else {
            throw XCTSkip("Provide a temporary preview directory")
        }
        _ = NSApplication.shared
        let out = URL(fileURLWithPath: destination)
        let root = out.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let vault = GoldenVault(root: root.appendingPathComponent("vms"), pcStorage: PCStorage(root: root))
        func fixture(_ name: String) throws -> VM {
            let folder = vault.root.appendingPathComponent(name)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(#"{"diskFormat":"raw","os":"linux"}"#.utf8).write(to: folder.appendingPathComponent("config.json"))
            try Data("boot".utf8).write(to: folder.appendingPathComponent("nvram.bin"))
            try Data(repeating: 23, count: 8 * 1024 * 1024).write(to: folder.appendingPathComponent("disk.img"))
            return VM(Source: "local", Name: name, Disk: 64, Size: 1, Accessed: "", Running: false, State: "stopped")
        }
        let base = try fixture("Ubuntu Desktop")
        let details = VMDetails(OS: "linux", CPU: 4, Memory: 8192, Disk: 64, DiskFormat: "raw", Size: "8 MB", Display: "1440x900", Running: false, State: "stopped")
        let image = try XCTUnwrap(vault.promote(base, identity: XCTUnwrap(ToolCatalog.vm(vault.cloneFolder(base))),
                                                details: details, parent: nil, note: "Clean install").images.first)
        let store = LibraryStore(vault: vault, writePreferences: { _ in })
        store.preferences = LibraryPreferences()
        let clones = try ["Build Lab", "Release Candidate"].map(fixture)
        store.machines = [base] + clones
        for child in clones {
            let identity = try XCTUnwrap(ToolCatalog.vm(vault.cloneFolder(child)))
            let origin = SnapshotOrigin(image)
            store.preferences.machines[child.key] = VMPreferences(machineIdentity: identity, cloneSource: base.key, snapshot: origin)
            for title in ["Clean install", "Developer tools installed", "Before package upgrades"] {
                try vault.applySnapshot(.save(title), vm: child, identity: identity, origin: origin)
            }
            let handle = try FileHandle(forWritingTo: vault.cloneFolder(child).appendingPathComponent("disk.img"))
            try handle.write(contentsOf: Data(repeating: 42, count: 2 * 1024 * 1024))
            try handle.close()
        }
        let origin = try XCTUnwrap(store.preferences.machines[clones[0].key]?.snapshot)
        let sheet = SnapshotSheet(vm: clones[0], origin: origin).environmentObject(store).tint(LibraryTheme.berry)
        let tree = CloneTree(machines: clones, select: { _ in }, create: { _ in }) { _ in Text("Open") }.environmentObject(store)
        let create = CloneVMSheet(sourceVM: base).environmentObject(store).tint(LibraryTheme.berry).frame(width: 590, height: 420).background(LibraryBackdrop())
        store.allocatedStorage[base.key] = 13_100_000_000
        let copy = LibraryImage(id: "example", host: RegistryImage.host, repository: "ubuntu-desktop",
                                digest: "sha256:" + String(repeating: "b", count: 64),
                                registryTags: ["v1"], cachedReferences: ["localhost:5001/ubuntu-desktop:v1"],
                                cacheSizeBytes: 13_100_000_000, layerBytes: 9_200_000_000)
        store.preferences.machines[base.key] = VMPreferences(machineIdentity: image.identity, goldenPublications: [try XCTUnwrap(copy.pinnedReference): image.id])
        let library = GoldenLibrary(selected: nil, search: "", images: [copy], create: { _ in }, publish: { _ in }, open: { _ in })
            .environmentObject(store).tint(LibraryTheme.berry)
        for dark in [false, true] {
            let suffix = dark ? "-dark.png" : ".png"
            try await render(library, size: CGSize(width: 630,height: 405), dark: dark, output: out.appendingPathComponent("library" + suffix))
            try await render(sheet, size: CGSize(width: 620,height: 620), dark: dark, output: out.appendingPathComponent("snapshots" + suffix))
            try await render(tree, size: CGSize(width: 625,height: 360), dark: dark, output: out.appendingPathComponent("tree" + suffix))
            try await render(create, size: CGSize(width: 590,height: 420), dark: dark, output: out.appendingPathComponent("create" + suffix))
        }
    }
}

extension GalleryPreviewTests {
    @MainActor
    func testKubernetesLayout() async throws {
        guard let destination = ProcessInfo.processInfo.environment["KILN_KUBE_RENDER"] else {
            throw XCTSkip("Provide a temporary Kubernetes preview directory")
        }
        _ = NSApplication.shared
        let machine = InfraMachine(name: "dev", state: "ready", token: "fixture", driver: "k3s", version: "1.37")
        for system in [true, false] {
            let name = system ? "kube-dns" : "catalog-api"
            let container = system ? "coredns" : "catalog"
            let port = system ? 53 : 8080
            let pods: [ClusterReport.Object] = (0..<(system ? 1 : 4)).map { index in
                let ready = index != 1
                let member = ClusterReport.Member(name: container, image: "example/\(container):1.15.0",
                    state: "Running", ready: ready, restarts: index)
                return .init(id: "pod-\(index)", name: "\(container)-b665f9f77-rsll\(index)", kind: "Pod",
                    state: "Running", detail: ready ? "1/1 ready" : "0/1 ready", parents: ["service"],
                    containers: [container], members: [member], podReady: ready)
            }
            let service = ClusterReport.Object(id: "service", name: name, kind: "Service", state: "ClusterIP",
                detail: "\(port)/TCP, 9153/TCP", parents: [],
                ports: [.init(name: "app", target: String(port), transport: "TCP", port: port),
                        .init(name: "metrics", target: "9153", transport: "TCP", port: 9153)],
                endpoints: Dictionary(uniqueKeysWithValues: pods.map { ($0.id, $0.healthy) }), clusterIP: "10.43.0.10")
            let ingress = ClusterReport.Object(id: "ingress", name: "gateway", kind: "Ingress", state: "Ready",
                detail: "", parents: [], routes: [.init(host: "demo.local", path: "/", service: name, port: "app")])
            let report = ClusterReport(nodes: [], releases: [],
                namespaces: system ? ["kube-system", "default"] : ["default", "kube-system"],
                objects: (system ? [service] : [ingress, service]) + pods)
            XCTAssertEqual(report.resources(for: "kubernetes", matching: "").first?.healthy, system)
            XCTAssertEqual(report.traces[pods[0].id]?.service.id, service.id)
            for route in ["kubernetes","k8s-topology"] {
                for width in [640, 1394] {
                    let size = CGSize(width: width, height: 860)
                    let view = CloudDesk(manage: false, search: "", route: route, refreshRequest: 0,
                        createRequest: 0, pendingBuild: .constant(nil), selected: .constant(machine.name),
                        preview: true, sample: (machine, report), open: { _ in })
                        .frame(width: size.width, height: size.height)
                        .background(Color(nsColor: .windowBackgroundColor)).tint(LibraryTheme.berry)
                    try await render(view, size: size, dark: !system,
                                     output: URL(fileURLWithPath: destination).appendingPathComponent("\(name)-\(route)-\(width).png"))
                }
            }
        }
    }
}
