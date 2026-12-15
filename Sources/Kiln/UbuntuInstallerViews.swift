import SwiftUI

struct UbuntuInstallerPicker: View {
    @ObservedObject var downloads: UbuntuDownloads
    @Binding var edition: UbuntuEdition
    @Binding var installer: String
    @Binding var startAfterCreation: Bool
    @Binding var choosing: Bool
    @Binding var preferLTS: Bool
    @State private var visible = false

    private var selected: UbuntuRelease? {
        preferLTS ? downloads.releases.first(where: \.lts) ?? downloads.releases.first : downloads.releases.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Ubuntu", systemImage: "opticaldisc").font(.headline)
                Picker("Edition", selection: $edition) {
                    ForEach(UbuntuEdition.allCases, id: \.self) { Text($0.rawValue) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 178)
                Spacer()
                if let latest = downloads.releases.first {
                    Picker("Release", selection: $preferLTS) {
                        Text("Latest · \(latest.version)" + (latest.lts ? " LTS" : "")).tag(false)
                        if let lts = downloads.releases.dropFirst().first {
                            Text("LTS · \(lts.version)").tag(true)
                        }
                    }.labelsHidden().fixedSize()
                }
            }.disabled(downloads.stage != nil)
            if let selected {
                let image = UbuntuInstaller(release: selected, edition: edition)
                HStack {
                    Text(image.url.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    if installer == downloads.destination(image).path && downloads.ready?.path == installer {
                        Label("Verified", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    } else if downloads.stage == nil {
                        UbuntuDownloadButton(downloads: downloads, image: image, willStart: { choosing = true }) { file in
                            guard visible else { return }
                            choosing = false
                            guard let file else { return }
                            installer = file.path
                            startAfterCreation = true
                        }
                    }
                }
            } else if let error = downloads.catalogError {
                HStack {
                    Text(error).foregroundStyle(.secondary)
                    Button("Retry") { Task { await downloads.refresh() } }
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Checking Ubuntu releases…") }
            }
            if downloads.stage != nil || (downloads.problem != nil && downloads.current?.edition == edition && downloads.current?.release == selected) {
                UbuntuDownloadStatus(downloads: downloads)
            }
            HStack {
                Button { NSWorkspace.shared.open(downloads.folder) } label: {
                    Label("Show Downloads", systemImage: "folder")
                }.buttonStyle(.link).help(downloads.folder.path)
                Spacer()
                if let selected {
                    Link("Canonical ↗", destination: selected.directory)
                        .help("Browse Canonical’s release files and checksums")
                } else {
                    Link("Canonical ↗", destination: edition.website)
                }
            }.font(.caption)
        }.padding(12).modifier(LibraryGlassSurface())
        .onAppear { visible = true }
        .onDisappear { visible = false; choosing = false }
        .onChange(of: edition) { _ in clearVerifiedSelection() }
        .onChange(of: preferLTS) { _ in clearVerifiedSelection() }
        .task { await downloads.refresh() }
    }

    private func clearVerifiedSelection() {
        if installer == downloads.ready?.path {
            installer = ""
            startAfterCreation = false
        }
    }
}

struct UbuntuDownloadButton: View {
    @ObservedObject var downloads: UbuntuDownloads
    let image: UbuntuInstaller
    var willStart: () -> Void = {}
    var use: ((URL?) -> Void)?

    var body: some View {
        let file = downloads.destination(image)
        let local = FileManager.default.fileExists(atPath: file.path)
        Button {
            guard downloads.stage == nil else { return }
            if let use { willStart(); downloads.start(image, completion: use) }
            else if local { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            else { downloads.start(image) }
        } label: {
            Label(local ? (use == nil ? "Show ISO" : "Verify & use") : (use == nil ? "Download" : "Download & use"),
                  systemImage: local ? (use == nil ? "folder" : "checkmark.shield") : "arrow.down.circle")
        }.disabled(downloads.stage != nil)
            .contextMenu {
                Button("Copy ISO Download Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(image.url.absoluteString, forType: .string)
                }
                Link("Browse Release Files", destination: image.release.directory)
            }
            .help(local ? file.path : "Save \(image.url.absoluteString) to \(downloads.folder.path)")
    }
}

struct UbuntuDownloadStatus: View {
    @ObservedObject var downloads: UbuntuDownloads

    var body: some View {
        if let image = downloads.current {
            if let stage = downloads.stage {
                HStack {
                    if case .downloading(let percent) = stage, percent >= 0 {
                        ProgressView(value: Double(percent), total: 100).frame(width: 72)
                    } else { ProgressView().controlSize(.small) }
                    Text(image.title + " · " + stage.label).font(.callout).monospacedDigit()
                    Spacer()
                    Button("Cancel") { downloads.cancel() }.controlSize(.small)
                }
            } else if let issue = downloads.problem {
                Label(issue, systemImage: "exclamationmark.triangle").font(.callout)
                    .foregroundStyle(.secondary).textSelection(.enabled)
            } else if let url = downloads.ready {
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Label("Show \(url.lastPathComponent) in Finder", systemImage: "folder")
                }.buttonStyle(.link)
            }
        }
    }
}

struct UbuntuGalleryActions: View {
    @ObservedObject var downloads: UbuntuDownloads
    let edition: UbuntuEdition
    let configure: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let release = downloads.releases.first {
                let image = UbuntuInstaller(release: release, edition: edition)
                Text("Latest · \(release.version) · ~/Downloads").font(.caption)
                HStack {
                    UbuntuDownloadButton(downloads: downloads, image: image).controlSize(.small)
                    Spacer()
                    Button(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? "Quick Install…" : "Configure…", action: configure).buttonStyle(CIActionStyle())
                }
                if downloads.current == image, downloads.stage != nil || downloads.problem != nil {
                    UbuntuDownloadStatus(downloads: downloads)
                }
            } else {
                Text(downloads.catalogError ?? "Checking Ubuntu releases…").font(.caption)
                HStack {
                    Link("Canonical ↗", destination: edition.website)
                    Spacer()
                    Button(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26 ? "Quick Install…" : "Configure…", action: configure).buttonStyle(CIActionStyle())
                }
            }
        }.task { await downloads.refresh() }
    }
}
