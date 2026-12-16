import SwiftUI
import Charts

private func space(_ bytes: Int64?) -> String { VMStorageUsage.format(bytes) }
private let gib: Int64 = 1_073_741_824

struct StorageDashboard: View {
    @EnvironmentObject private var store: LibraryStore
    @ObservedObject var center: StorageCenter
    var query: String
    var open: (String) -> Void
    var cacheTools: () -> Void
    @State private var section = "Overview"
    @State private var confirmation: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var machines: [VM] {
        store.machines.filter { $0.isLocal && (query.isEmpty || $0.Name.localizedCaseInsensitiveContains(query)) }
            .sorted { (center.disks[$0.key]?.allocated ?? 0) > (center.disks[$1.key]?.allocated ?? 0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    Text("Storage").font(.system(size:30,weight:.bold,design:.rounded))
                    Spacer()
                    if center.scanning { ProgressView().controlSize(.small) }
                    Button { center.scan(store) } label: {
                        Label("Scan storage",systemImage:"arrow.clockwise").font(.callout.bold()).foregroundStyle(.white)
                            .padding(.horizontal,15).padding(.vertical,9).background(LibraryTheme.action,in:Capsule())
                    }.buttonStyle(.plain).disabled(center.scanning || store.isBusy)
                }
                hero
                HStack(spacing:4) {
                    ForEach(["Overview","Dependencies","History","Policies"],id:\.self) { item in
                        Button {
                            section = item
                        } label: {
                            Text(item).font(.callout.weight(.semibold))
                                .padding(.horizontal,12).padding(.vertical,7)
                                .foregroundStyle(section == item ? Color.white : .primary)
                                .background(section == item ? LibraryTheme.action : .clear,in:Capsule())
                                .contentShape(Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(section == item ? .isSelected : [])
                    }
                }.padding(4).background(.quaternary.opacity(0.5),in:Capsule())
                if let problem = center.problem {
                    Label(problem,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
                }
                switch section {
                case "Policies": policies
                case "History": history
                case "Dependencies": dependencies
                default:
                    if let report = center.survey { recommendations(report) }
                    HStack {
                        Text("Virtual disks").font(.title2.bold())
                        Spacer()
                        Label("Exclusive",systemImage:"circle.fill").foregroundStyle(LibraryTheme.violet)
                        Label("Shared",systemImage:"circle.lefthalf.filled").foregroundStyle(.secondary)
                    }
                    VStack(spacing:14) {
                        ForEach(machines) { vm in diskRow(vm) }
                        if machines.isEmpty { Text("No matching local machines.").foregroundStyle(.secondary) }
                    }.padding(18).modifier(LibraryGlassSurface())
                    if let report = center.survey { other(report) }
                }
            }.padding(24).frame(maxWidth:1100)
        }
        .background(LibraryBackdrop())
        .onAppear { if center.survey == nil { center.scan(store) } }
        .onChange(of:store.machines.map(\.id)) { _ in center.refreshDisks(store) }
        .alert("Review cleanup",isPresented:Binding(get:{ confirmation != nil },set:{ if !$0 { confirmation = nil } }),presenting:confirmation) { action in
            Button("Cancel",role:.cancel) {}
            Button("Continue",role:.destructive) { confirm(action) }
        } message: { action in
            Text(action == "registry" ? "Delete \(center.registry?.count ?? 0) unreferenced blobs? Keep the registry stopped and disconnect any external writers. Published revisions and linked layers are retained." :
                 action == "ipsw" ? "Delete \(center.survey?.old ?? 0) older cached installers? Keep the newest \(center.policy.keep). You may need to download older versions again." :
                 "Recover interrupted job \(action.prefix(10))? Kiln checks its lease and removes owned temporary resources. Results and logs stay on disk.")
        }
    }

    private var hero: some View {
        let fraction = center.total > 0 ? max(0,min(1,1-Double(center.free)/Double(center.total))) : 0
        let owned = center.disks.values.compactMap(\.exclusive)
        return HStack(spacing:24) {
            ZStack {
                Circle().stroke(.white.opacity(0.15),lineWidth:13)
                Circle().trim(from:0,to:fraction)
                    .stroke(AngularGradient(colors:[.orange,.pink,.purple,.cyan],center:.center),style:StrokeStyle(lineWidth:13,lineCap:.round))
                    .rotationEffect(.degrees(-90)).animation(reduceMotion ? nil : .easeOut(duration:0.6),value:fraction)
                VStack(spacing:0) {
                    Text(fraction,format:.percent.precision(.fractionLength(0))).font(.system(size:26,weight:.bold,design:.rounded))
                    Text("used").font(.caption)
                }
            }.frame(width:108,height:108).accessibilityElement(children:.combine)
            VStack(alignment:.leading,spacing:9) {
                Text("MAC STORAGE").font(.caption.bold()).tracking(1.7).opacity(0.8)
                Text(space(center.free) + " free").font(.system(size:29,weight:.bold,design:.rounded))
                Text(space(center.total) + " total • Home volume").font(.callout).opacity(0.9)
                if owned.count == center.disks.count {
                    Label(space(owned.reduce(0,+)) + " exclusive to VM disks",systemImage:"internaldrive")
                        .font(.callout.weight(.medium))
                }
            }
            Spacer(minLength:0)
        }.padding(27).foregroundStyle(.white)
        .background {
            ZStack {
                LinearGradient(colors:[Color(red:0.13,green:0.11,blue:0.25),Color(red:0.37,green:0.16,blue:0.39)],startPoint:.leading,endPoint:.trailing)
                ForEach(0..<9,id:\.self) { n in
                    Ellipse().stroke(.white.opacity(0.11),lineWidth:1.2)
                        .frame(width:CGFloat(185+n*15),height:CGFloat(75+n*10))
                        .rotationEffect(.degrees(-34)).offset(x:CGFloat(n*9))
                }.frame(maxWidth:.infinity,alignment:.trailing)
            }.clipShape(RoundedRectangle(cornerRadius:23))
        }
    }

    @ViewBuilder private func recommendations(_ report: StorageSurvey) -> some View {
        let policy = center.policy
        if report.old > 0 || !report.interrupted.isEmpty || report.packages > Int64(policy.packageBudget)*gib ||
            report.oci > Int64(policy.imageBudget)*gib || center.free < Int64(policy.reserve)*gib {
            VStack(alignment:.leading,spacing:10) {
                Text("Worth reviewing").font(.headline)
                if center.free < Int64(policy.reserve)*gib { Label("Below CI reserve • New jobs paused",systemImage:"exclamationmark.triangle") }
                if report.old > 0 {
                    actionRow("archivebox","Older macOS installers","\(report.old) eligible • Keep newest \(policy.keep)","Review…") { confirmation = "ipsw" }
                }
                if report.packages > Int64(policy.packageBudget)*gib {
                    actionRow("shippingbox","Package cache over budget",space(report.packages),"Packages") { open("packages") }
                }
                if report.oci > Int64(policy.imageBudget)*gib {
                    actionRow("square.stack","Tart image cache over budget",space(report.oci),"Image tools",cacheTools)
                }
                ForEach(report.interrupted,id:\.self) { id in
                    actionRow("clock","Interrupted job • " + id.prefix(10),"Inactive for \(policy.hours)+ hours","Recover…") { confirmation = id }
                }
            }.padding(16).modifier(LibraryGlassSurface())
        }
    }

    private func actionRow(_ symbol:String,_ title:String,_ detail:String,_ action:String,_ perform:@escaping () -> Void) -> some View {
        HStack(spacing:12) {
            Image(systemName:symbol).foregroundStyle(LibraryTheme.berry).frame(width:22)
            VStack(alignment:.leading,spacing:3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(action,action:perform).disabled(store.isBusy || center.scanning)
        }
    }

    private func diskRow(_ vm:VM) -> some View {
        let disk = center.disks[vm.key]
        let golden = store.golden.image(vm.key)
        let format = store.diskLayouts[vm.key] == .stacked ? "Overlay" : store.detailsByName[vm.key]?.DiskFormat.uppercased() ?? "Disk"
        return HStack(spacing:13) {
            Image(systemName:golden != nil ? "lock.shield.fill" : vm.isEmulated ? "cpu" : store.operatingSystems[vm.key] == "linux" ? "terminal.fill" : "desktopcomputer")
                .font(.title2).foregroundStyle(golden != nil ? Color.orange : LibraryTheme.violet)
                .frame(width:39,height:39).background(.quaternary,in:RoundedRectangle(cornerRadius:11))
            VStack(alignment:.leading,spacing:5) {
                Text(vm.Name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text(format + "  ·  " + vm.diskCapacityLabel + " capacity  ·  " + vm.State.capitalized).font(.caption).foregroundStyle(.secondary)
                if let disk, let owned = disk.exclusive {
                    GeometryReader { proxy in
                        Capsule().fill(LibraryTheme.violet.opacity(0.3)).overlay(alignment:.leading) {
                            Capsule().fill(LibraryTheme.violet).frame(width:proxy.size.width * CGFloat(owned)/CGFloat(max(1,disk.allocated)))
                        }
                    }.frame(height:5).accessibilityHidden(true)
                }
            }
            VStack(alignment:.trailing,spacing:3) {
                Text(space(disk?.allocated)).fontWeight(.semibold)
                Text(space(disk?.shared) + " shared").font(.caption).foregroundStyle(.secondary)
            }.monospacedDigit()
            Button(golden != nil ? "Protected" : "Review…") { store.storageSelection = vm }.frame(width:88)
        }
    }

    private func other(_ report: StorageSurvey) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Images, caches & workloads").font(.title3.bold())
            Text("Allocated sizes include shared blocks. Adding them can overstate disk use.").font(.callout).foregroundStyle(.secondary)
            actionRow("cube","Containers",space(report.containers),"Library") { open("containers") }
            actionRow("shippingbox","Tart images & content",space(report.oci),"Image tools",cacheTools)
            actionRow("opticaldisc","macOS installers",space(report.installers),"Retention") { section = "Policies" }
            actionRow("lock.shield","Golden recovery copies",space(report.vault),"Dependencies") { section = "Dependencies" }
            actionRow("books.vertical","Packages & CI cache",space(report.packages),"Packages") { open("packages") }
            actionRow("clock.arrow.circlepath","CI & agent runs",space(report.runs),"Runs") { open("runs") }
            Divider()
            actionRow("externaldrive.connected.to.line.below","Local registry",space(report.registry),"Scan offline") {
                center.registry = nil
                center.job(store,title:"Registry dry run") {
                    let plan = try await StorageWorker.call(RegistryPlan.self,["action":"registry"])
                    center.registry = plan
                    return "\(plan.count) unreferenced blobs • \(space(plan.bytes))"
                }
            }
            if let plan = center.registry {
                Text("\(plan.retained) revisions without a current tag retained • \(plan.count) unreferenced blobs (\(space(plan.bytes)))")
                if plan.count > 0 && plan.token.isEmpty { Text("Start and stop the managed registry, then rescan to enable cleanup.") }
                if plan.count > 0 && !plan.token.isEmpty { Button("Review garbage collection…") { confirmation = "registry" }.disabled(store.isBusy) }
            }
            Button("Manage registry in Image Library") { open("images") }.buttonStyle(.link)
        }.padding(18).modifier(LibraryGlassSurface())
    }

    private func confirm(_ action:String) {
        let token = center.registry?.token ?? "", report = center.survey, keep = center.policy.keep
        center.job(store,title:"Storage cleanup") {
            if action == "registry" {
                let _:RegistryPlan = try await StorageWorker.call(RegistryPlan.self,["action":"collect","token":token])
                center.registry = nil
            } else if action == "ipsw" {
                let _: [String:Int] = try await StorageWorker.call([String:Int].self,["action":"installers","keep":keep,"token":report?.token ?? ""])
            } else { _ = try await CITool.invoke(["recover",action]) }
            return "Cleanup complete"
        }
    }

    private var dependencies: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Shared storage").font(.title2.bold())
            Text("Relationships show where a VM came from. APFS can report shared bytes without identifying every owner.").foregroundStyle(.secondary)
            ForEach(machines) { vm in
                VStack(alignment:.leading,spacing:9) {
                    diskRow(vm)
                    if let relation = store.relationship(for:vm) { Label(relation.label,systemImage:"arrow.turn.up.left") }
                    if let image = store.golden.image(vm.key) {
                        Label("Golden " + image.label + " · Verified recovery copy",systemImage:"lock.shield")
                    }
                    if store.diskLayouts[vm.key] == .stacked {
                        Label(store.preferences.machines[vm.key]?.cloneImageReference ?? "Immutable OCI parent → Private overlay",systemImage:"square.stack.3d.up")
                    }
                    ForEach(store.machines.filter { store.relationship(for:$0)?.sourceName == vm.Name }) { child in
                        Label(child.Name,systemImage:"arrow.turn.down.right").padding(.leading,26)
                    }
                }.padding(16).modifier(LibraryGlassSurface())
            }
        }
    }

    private var history: some View {
        let points = center.history
        return VStack(alignment:.leading,spacing:14) {
            Text("Free space over time").font(.title2.bold())
            if points.count > 1 {
                Chart(points,id:\.date) { point in
                    LineMark(x:.value("Time",point.date),y:.value("Free GiB",Double(point.free)/Double(gib)))
                        .foregroundStyle(LibraryTheme.violet)
                    PointMark(x:.value("Time",point.date),y:.value("Free GiB",Double(point.free)/Double(gib)))
                }.chartYAxisLabel("GiB").frame(height:145)
            }
            if let days = StoragePoint.forecast(points,reserve:center.policy.reserve) {
                Text("At this pace, about \(days) days to the CI reserve.")
            } else { Text("A forecast needs a day of declining free space. Kiln samples daily while open.") }
            Text("Recovered by disk maintenance • " + space(points.map(\.recovered).reduce(0,+))).font(.headline)
            if let first = points.first, let last = points.last {
                Divider()
                Text("Growth since " + first.date.formatted()).font(.headline)
                delta("Image & package caches",last.cache-first.cache)
                delta("CI & agent files",last.runs-first.runs)
                ForEach(last.disks.keys.sorted { growth($0,first,last) > growth($1,first,last) },id:\.self) { key in
                    delta(store.machines.first(where:{$0.key==key})?.Name ?? key,growth(key,first,last))
                }
            }
        }.padding(18).modifier(LibraryGlassSurface())
    }

    private func growth(_ key:String,_ first:StoragePoint,_ last:StoragePoint) -> Int64 {
        (last.disks[key] ?? 0) - (first.disks[key] ?? 0)
    }
    private func delta(_ name:String,_ change:Int64) -> some View {
        HStack { Text(name); Spacer(); Text((change > 0 ? "+" : "") + space(change)).monospacedDigit() }
    }

    private var policies: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("Guardrails").font(.title2.bold())
            Text("The reserve blocks new local jobs. Cache budgets prompt a review. Your Mac’s package directories stay untouched.")
            Stepper("CI free-space reserve • \(center.policy.reserve) GiB",value:$center.policy.reserve,in:0...1000,step:5)
            Stepper("Package & CI cache alert • \(center.policy.packageBudget) GiB",value:$center.policy.packageBudget,in:5...1000,step:5)
            Stepper("Tart image cache alert • \(center.policy.imageBudget) GiB",value:$center.policy.imageBudget,in:5...1000,step:5)
            Stepper("Keep newest installers • \(center.policy.keep)",value:$center.policy.keep,in:0...20)
            Stepper("Review interrupted jobs after \(center.policy.hours) hours",value:$center.policy.hours,in:1...720)
            Button("Save & rescan") { center.save(); center.scan(store) }.buttonStyle(LibraryPrimaryButtonStyle()).disabled(center.scanning)
            Divider()
            Text("Use Review on a disk for individual maintenance rules. Disposable Clone and CI already remove their disposable machines after use.")
            Text("Registry retention • All published versions, including untagged revisions, are protected. Only orphaned blobs qualify.").foregroundStyle(.secondary)
        }.padding(18).modifier(LibraryGlassSurface())
    }
}

struct DiskReview: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var center: StorageCenter
    let vm: VM
    @State private var conversion: DiskFootprint?
    @State private var compress = false
    @State private var rule = CareRule()
    @State private var confirm = false
    @State private var guestArea = GuestArea.derived
    @State private var guestReport: GuestReport?
    @State private var guestBusy = false
    @State private var guestError: String?
    @State private var guestConfirm = false
    private var disk: DiskFootprint? { center.read(vm,store) }
    private var image: GoldenImage? { store.golden.image(vm.key) }
    private var issue: String? {
        if let problem = store.promotionIssue(vm) { return problem }
        guard let owned = disk?.exclusive else { return "APFS private allocation is unavailable." }
        return owned == 0 ? "Every allocated block is shared. Rebuilding would use extra space." : nil
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Image(systemName:"internaldrive.fill").font(.largeTitle).foregroundStyle(LibraryTheme.violet)
                VStack(alignment:.leading) {
                    Text(vm.Name).font(.title2.bold()).lineLimit(1)
                    Text(vm.diskCapacityLabel + " guest capacity • " + vm.State.capitalized).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                metric("Allocated",disk?.allocated)
                metric("Shared",disk?.shared)
                metric("Exclusive",disk?.exclusive)
            }.padding().modifier(LibraryGlassSurface())
            if let image {
                Label("Golden Image • " + image.label,systemImage:"lock.shield.fill").font(.headline)
                Text("Keep the original and recovery copy intact. Update a maintenance clone, review its disk, then promote a new version.")
                Button("Create maintenance clone…") {
                    dismiss()
                    DispatchQueue.main.async { store.goldenSheet = GoldenRequest(action:.maintenance,image:image) }
                }.disabled(store.isBusy)
            } else if vm.isTart && store.diskLayouts[vm.key] == .stacked {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Make this VM independent", systemImage: "square.on.square")
                        .font(.headline).foregroundStyle(LibraryTheme.mint)
                    Text("Merge this VM’s changes with its local backing disk. Your apps, files, shares and network identity stay with this VM. The new disk boots independently.")
                    Text("Kiln checks every guest byte and switches only if the new disk uses no more private space than this overlay. Registry cleanup is separate.")
                        .foregroundStyle(.secondary)
                    if vm.Running || vm.State.lowercased() != "stopped" {
                        Label("Shut down this VM fully before converting.", systemImage: "power")
                    } else if (disk?.exclusive ?? 0) <= 0 {
                        Text("Conversion needs a measurable private storage budget. Check the overlay on APFS.")
                    } else {
                        Text("Allow up to three times the guest capacity plus 1 GiB for temporary verification files.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Convert to Independent Clone…") { conversion = disk }
                            .buttonStyle(LibraryPrimaryButtonStyle())
                            .disabled(store.isBusy || center.scanning || store.temporaryGuests[vm.key] != nil)
                    }
                }.fixedSize(horizontal: false, vertical: true).padding(16).modifier(LibraryGlassSurface())
            } else if vm.Running && vm.isTart && store.diskLayouts[vm.key] == .standalone {
                guestTools
            } else {
                if let issue { Label(issue,systemImage:"info.circle").fixedSize(horizontal:false,vertical:true) }
                else {
                    Text("Verified reclaim").font(.headline)
                    Text("Rebuild a separate disk and compare the guest data. Replace the original only if the new allocation is smaller than its exclusive storage. Guest capacity stays the same. Keep an independent backup.")
                    if vm.isEmulated {
                        Toggle("Compress existing QCOW2 clusters",isOn:$compress)
                            .onChange(of:compress) { _ in center.results[vm.key] = nil }
                    }
                    if let result = center.results[vm.key] {
                        Label(result.saved > 0 ? space(result.saved) + " recovered" :
                              "Last analysis • " + space(result.potential) + " potential savings",systemImage:"checkmark.seal")
                            .foregroundStyle(LibraryTheme.mint).font(.headline)
                    }
                    HStack {
                        Text("Allow up to " + (vm.Disk.map { "\($0 * 3 + 2) GB" } ?? "3× capacity") + " for temporary files.").font(.caption)
                        Spacer()
                        Button("Analyze") { execute(false) }
                        Button("Reclaim Space…") { confirm = true }.buttonStyle(LibraryPrimaryButtonStyle())
                    }.disabled(store.isBusy || center.scanning)
                }
            }
            if image == nil && store.diskLayouts[vm.key] != .stacked && store.temporaryGuests[vm.key] == nil {
                Divider()
                Picker("Maintenance",selection:$rule.mode) {
                    ForEach(CareMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                if rule.mode == .growth {
                    Stepper("Alert after \(rule.threshold) GiB exclusive growth",value:$rule.threshold,in:1...1000)
                }
                HStack {
                    Text("Automatic work requires Kiln to stay open. Weekly reclaim waits for a stopped machine and an inactive app.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save rule") {
                        guard let id = center.identity(vm,store) else { return }
                        rule.reference = disk?.exclusive ?? 0
                        rule.last = Date()
                        center.policy.rules[id] = rule
                        center.save()
                        dismiss()
                    }.disabled(store.isBusy)
                }
            }
        }.padding(24).frame(width:560)
        .onAppear {
            if let id = center.identity(vm,store) { rule = center.policy.rules[id] ?? CareRule() }
        }
        .alert("Convert “\(vm.Name)” to an independent clone?",
               isPresented: Binding(get: { conversion != nil }, set: { if !$0 { conversion = nil } }),
               presenting: conversion) { reviewed in
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Convert") {
                store.convertToIndependent(vm, reviewed: reviewed)
                dismiss()
            }
        } message: { reviewed in
            Text("Kiln will replace the overlay only after verifying the standalone disk uses at most \(GoldenSpace.size(reviewed.exclusive)) of private space. Keep Kiln open until conversion finishes. Keep an independent backup.")
        }
        .alert("Optimize this disk?",isPresented:$confirm) {
            Button("Cancel",role:.cancel) {}
            Button("Reclaim Space") { execute(true) }
        } message: { Text("The verified disk replaces the original atomically. This can take several minutes. Leave Kiln open.") }
        .alert("Remove selected guest files?",isPresented:$guestConfirm) {
            Button("Cancel",role:.cancel) {}
            Button("Remove",role:.destructive) { inspectGuest(remove:true) }
        } message: { Text("Remove only \(guestArea.rawValue) in this guest. This cannot be undone.") }
    }

    private func metric(_ title:String,_ bytes:Int64?) -> some View {
        VStack(alignment:.leading) { Text(title).foregroundStyle(.secondary); Text(space(bytes)).font(.title2.bold()) }
            .frame(maxWidth:.infinity,alignment:.leading)
    }

    private func execute(_ apply:Bool) {
        center.optimize(vm,store,apply:apply,compress:compress)
        dismiss()
    }

    @ViewBuilder private var guestTools: some View {
        Text("Prepare the guest").font(.headline)
        if store.operatingSystems[vm.key] == "linux" {
            Text("Ask the guest agent to discard unused blocks on the root filesystem. Requires TRIM and guest privileges. Shut down the VM before rebuilding.")
            Button("Trim Linux root filesystem") {
                guard store.canModify(vm.key), store.checkIdentity(vm.key) else { return }
                store.run(["exec",vm.Name,"/usr/sbin/fstrim","-v","/"],refreshAfter:true)
                dismiss()
            }.disabled(store.isBusy)
        } else {
            Text("Review files in the guest agent’s home before removal. Quit developer tools first. Then shut down the guest and analyze its disk.")
            Picker("Guest folder",selection:$guestArea) {
                ForEach(GuestArea.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.onChange(of:guestArea) { _ in guestReport = nil; guestError = nil }.disabled(guestBusy)
            HStack {
                Button("Inspect") { inspectGuest(remove:false) }
                if guestBusy { ProgressView().controlSize(.small) }
                if let report = guestReport {
                    if guestArea != .simulators { Text("\(report.count) entries • \(space(report.bytes))") }
                    Spacer()
                    Button("Remove…",role:.destructive) { guestConfirm = true }.disabled(report.count == 0)
                }
            }.disabled(store.isBusy || guestBusy)
            if let report = guestReport { Text(report.path).font(.caption).lineLimit(6).textSelection(.enabled) }
            if let guestError { Text(guestError).foregroundStyle(.secondary).lineLimit(4) }
        }
    }

    private func inspectGuest(remove:Bool) {
        guard !guestBusy,store.canModify(vm.key),store.checkIdentity(vm.key),
              store.machines.contains(where:{ $0.id == vm.id && $0.Running }),
              store.preferences.machines[vm.key]?.shares.isEmpty != false,
              let pid = try? VMInventory.runningPID(at:store.goldenVault.root.appendingPathComponent(vm.Name)),
              let args = VMRuntimeOptions.processArguments(pid),
              !args.contains(where:{ $0 == "--dir" || $0.hasPrefix("--dir=") }),
              let script = Bundle.main.url(forResource:"guest_storage",withExtension:"py",subdirectory:"CI"),
              let content = try? String(contentsOf:script,encoding:.utf8)
        else { guestError = "Use a running VM without shared folders and refresh before retrying."; return }
        let name = vm.Name, area = guestArea.path, token = remove ? guestReport?.token ?? "" : ""
        guard !remove || !token.isEmpty else { return }
        guestBusy = true
        guestError = nil
        Task {
            defer { guestBusy = false }
            let result = await Task.detached {
                TartProcess.run(["exec",name,"/usr/bin/python3","-I","-c",content,area,token.isEmpty ? "preview" : token],timeout:120)
            }.value
            if result.succeeded, let report = try? JSONDecoder().decode(GuestReport.self,from:Data(result.output.utf8)) {
                guestReport = report
            } else {
                guestReport = nil
                guestError = "Check the Tart Guest Agent and guest Python 3. " + String(result.output.suffix(180))
            }
        }
    }
}

private struct GuestReport: Decodable {
    let count:Int
    let bytes:Int64
    let path,token:String
}
private enum GuestArea:String,CaseIterable {
    case simulators = "Outdated simulator runtimes", derived = "Xcode DerivedData", logs = "Diagnostic reports", npm = "npm cache", trash = "Trash"
    var path:String {
        switch self {
        case .simulators: return "simulators"
        case .derived: return "Library/Developer/Xcode/DerivedData"
        case .logs: return "Library/Logs/DiagnosticReports"
        case .npm: return ".npm/_cacache"
        case .trash: return ".Trash"
        }
    }
}
