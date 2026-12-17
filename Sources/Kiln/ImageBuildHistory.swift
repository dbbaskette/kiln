import AppKit
import SwiftUI

struct ImageBuildRecord: Decodable, Identifiable {
  let id, name, status, directory: String
  let started: Double
  let finished: Double?
  let path, tag, architecture, profile, method, base, phase, file, service: String?
  let image, manifest, commit, oci, published, cache: String?
  let sbomReports: Int?
  let builder, previous: String?
  let buildpacks: [String]?
  let imageBytes: Int64?
  let memory, cpus, disk, imageFindings: Int?
  let scan, cleaned, cacheHit: Bool?
  var active: Bool { ["Running", "Queued", "Cleaning"].contains(status) }
  func matches(_ query: String) -> Bool {
    [title, subtitle, status, id, commit ?? "", image ?? "", manifest ?? ""]
      .joined(separator: " ").containsSearchTerms(query)
  }
  var title: String { tag ?? image?.components(separatedBy: "/").last ?? name }
  var tint: Color {
    if active { return LibraryTheme.violet }
    if status != "Passed" { return .red }
    return (imageFindings ?? 0) > 0 ? .orange : LibraryTheme.mint
  }
  var elapsed: String {
    let seconds = max(0, Int((finished ?? Date().timeIntervalSince1970) - started))
    return seconds < 60 ? "\(seconds)s" : "\(seconds/60)m \(seconds%60)s"
  }
  var profileLabel: String {
    if let profile, !profile.isEmpty { return profile }
    return "Custom"
  }
  var subtitle: String {
    [name, profileLabel, architecture?.uppercased(), method].compactMap { $0 }.joined(
      separator: "  ·  ")
  }
}

struct ImageBuildHistory: View {
  @ObservedObject var desk: ContainerDesk
  let query: String
  var preview = false
  let deploy: (ContainerImage) -> Void
  let create: (ImageBuildRecord?) -> Void
  @Environment(\.scenePhase) private var scenePhase
  @State private var records: [ImageBuildRecord] = []
  @State private var selected: String?
  @State private var filter = 0
  @State private var limit = 50
  @State private var error: String?
  @State private var log = ""
  @State private var refresh = 0
  @State private var clearing: ImageBuildRecord?
  @State private var cancelling: ImageBuildRecord?
  private var visible: [ImageBuildRecord] {
    records.filter { row in
      (filter == 0 || (filter == 1 && row.active)
        || (filter == 2 && !row.active && (row.status != "Passed" || (row.imageFindings ?? 0) > 0)))
        && (query.isEmpty
          || row.matches(query))
    }
  }
  private var focus: ImageBuildRecord? { visible.first { $0.id == selected } ?? visible.first }
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      ZStack(alignment: .bottomLeading) {
        GuestLandscape(artwork: .balloons).frame(height: 154).clipped()
        LinearGradient(
          colors: [.black.opacity(0.05), .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
        HStack(alignment: .bottom) {
          VStack(alignment: .leading, spacing: 6) {
            Text(
              records.isEmpty
                ? "Build on your Mac"
                : "Image builds · \(records.filter(\.active).count) active"
            )
            .font(.system(size: 24, weight: .bold, design: .rounded))
            Text(
              desk.buildMessage
                ?? "Buildpacks, Dockerfile, Compose or Bash in a disposable Linux VM."
            )
            .lineLimit(2)
          }.foregroundStyle(.white)
          Spacer()
          Button {
            create(nil)
          } label: {
            Label("Build Image…", systemImage: "plus")
          }.buttonStyle(CIActionStyle()).disabled(desk.building)
        }.padding(20)
      }.frame(height: 154).clipShape(RoundedRectangle(cornerRadius: 20))
      HStack {
        Text("Build history · \(visible.count)").font(.title3.bold())
        Spacer()
        Picker("Show", selection: $filter) {
          Text("All").tag(0)
          Text("Active").tag(1)
          Text("Needs attention").tag(2)
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
        Button {
          refresh += 1
        } label: {
          Image(systemName: "arrow.clockwise")
        }.help("Refresh builds")
      }
      if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
      if let item = focus {
        details(item).id(item.id)
        LazyVStack(alignment: .leading, spacing: 6) {
          ForEach(visible) { row in
            Button {
              selected = row.id
            } label: {
              HStack(spacing: 12) {
                Image(
                  systemName: row.active
                    ? "clock"
                    : row.status == "Passed" ? "shippingbox.fill" : "exclamationmark.circle"
                )
                .foregroundStyle(row.tint).font(.title3)
                VStack(alignment: .leading, spacing: 4) {
                  Text(row.title).font(.headline).lineLimit(1).truncationMode(.middle)
                  Text(row.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let count = row.imageFindings, count > 0 {
                  Label("\(count)", systemImage: "shield.lefthalf.filled").foregroundStyle(.orange)
                }
                VStack(alignment: .trailing, spacing: 4) {
                  Text(row.status + " · " + row.elapsed).foregroundStyle(row.tint)
                  Text(Date(timeIntervalSince1970: row.started), style: .relative).font(.caption)
                    .foregroundStyle(.secondary)
                }
              }.padding(12).background(
                row.id == item.id ? LibraryTheme.berry.opacity(0.1) : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 13))
            }.buttonStyle(.plain).accessibilityAddTraits(row.id == item.id ? .isSelected : [])
          }
        }
      } else {
        Label(
          records.isEmpty
            ? "Your first build will appear here with its progress, logs and image."
            : "No builds match this filter.", systemImage: "clock.arrow.circlepath"
        )
        .padding(18).modifier(LibraryGlassSurface())
      }
      if records.count == limit && limit < 500 {
        Button("Load older builds") {
          limit += 50
          refresh += 1
        }
      }
    }
    .task(id: "\(refresh)-\(desk.historyRevision)-\(desk.building)-\(scenePhase == .active)") {
      guard !preview else { return }
      repeat {
        if scenePhase == .active {
          do {
            let data = try await CITool.invoke(
              ["image", "history", "--limit", String(limit)], cli: true)
            try Task.checkCancellation()
            records = try JSONDecoder().decode([ImageBuildRecord].self, from: data)
            if let item = focus, item.active { try await loadLogs(item.id) }
            error = nil
          } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
        try? await Task.sleep(
          nanoseconds: records.contains(where: \.active) || desk.building
            ? 2_000_000_000 : 15_000_000_000)
      } while !Task.isCancelled
    }
    .task(id: focus.map { $0.id + $0.status }) {
      log = ""
      if let item = focus {
        do { try await loadLogs(item.id) } catch {
          if !Task.isCancelled { self.error = error.localizedDescription }
        }
      }
    }
    .alert(item: $cancelling) { item in
      Alert(
        title: Text("Cancel \(item.title)?"),
        message: Text(
          "Kiln will shut down the disposable clone. An image already imported stays in your library."
        ),
        primaryButton: .destructive(Text("Cancel Build")) {
          action(["run", "cancel", item.id, "--yes"])
        }, secondaryButton: .cancel(Text("Keep Building")))
    }
  }

  private func loadLogs(_ id: String) async throws {
    let data = try await CITool.invoke(["run", "logs", id, "--lines", "100"], cli: true)
    if !Task.isCancelled, focus?.id == id {
      log = try JSONDecoder().decode(CITool.Output.self, from: data).log
    }
  }
  private func action(_ args: [String]) {
    Task {
      do {
        _ = try await CITool.invoke(args, cli: true)
        if args.starts(with: ["image", "clear-cache"]) {
          desk.buildMessage = "Project layers cleared. Finished images are unchanged."
        }
        refresh += 1
      } catch { desk.error = error.localizedDescription }
    }
  }
  private func details(_ item: ImageBuildRecord) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(item.title).font(.headline).lineLimit(1).truncationMode(.middle).textSelection(
          .enabled)
        Spacer()
        Text(item.status).bold().foregroundStyle(item.tint)
        if item.active {
          Button("Cancel…", role: .destructive) { cancelling = item }
        } else {
          Button("Rebuild…") { create(item) }.disabled(desk.building || item.path == nil)
        }
      }
      if item.active {
        ProgressView().progressViewStyle(.linear)
        Text(item.phase ?? "Waiting for a builder…").font(.callout)
      }
      Text(item.subtitle).foregroundStyle(.secondary)
      HStack(spacing: 14) {
        Label(item.elapsed, systemImage: "timer")
        Text(item.id.prefix(8)).textSelection(.enabled).help(item.id)
        if let bytes = item.imageBytes {
          Label(
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file),
            systemImage: "internaldrive")
        }
        if let commit = item.commit {
          Label(String(commit.prefix(8)), systemImage: "point.3.connected.trianglepath.dotted")
        }
        if !item.active {
          Label(
            item.cleaned == true ? "Cleaned" : "Check cleanup",
            systemImage: item.cleaned == true ? "checkmark.circle" : "exclamationmark.triangle")
        }
      }.font(.caption).foregroundStyle(.secondary)
      if let count = item.sbomReports, count > 0 {
        Button {
          NSWorkspace.shared.open(
            URL(fileURLWithPath: item.directory).appendingPathComponent("results/01/sbom"))
        } label: {
          Label("Software inventory · \(count) reports", systemImage: "list.bullet.rectangle")
        }
      }
      if let count = item.imageFindings {
        Button {
          NSWorkspace.shared.open(
            URL(fileURLWithPath: item.directory).appendingPathComponent("results/01/findings.json"))
        } label: {
          Label("Trivy · \(count) high or critical findings", systemImage: "shield")
        }.foregroundStyle(count > 0 ? Color.orange : LibraryTheme.mint).buttonStyle(.plain)
      }
      if let published = item.published { Text("Published · " + published).textSelection(.enabled) }
      if item.cache == "reuse" {
        HStack {
          Text(
            item.cacheHit == true ? "Previous project layers supplied" : "Project caching enabled"
          )
          .font(.caption)
          if item.path != nil {
            Button("Clear Layers…") { clearing = item }
              .disabled(item.active)
              .alert(item: $clearing) { record in
                Alert(
                  title: Text("Clear cached layers for this project?"),
                  message: Text(
                    "All profiles in \(record.path ?? "") will rebuild their layers. Images, archives and history stay in place."
                  ),
                  primaryButton: .destructive(Text("Clear Project Layers")) {
                    if let path = record.path {
                      action(["image", "clear-cache", "--path", path, "--yes"])
                    }
                  }, secondaryButton: .cancel())
              }
          }
        }
      }
      if let ref = item.image {
        HStack {
          Text(ref).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(
            .enabled)
          Spacer()
          Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ref, forType: .string)
          } label: {
            Image(systemName: "doc.on.doc")
          }.help("Copy image reference")
          if let image = desk.images.first(where: { $0.reference == ref }) {
            if item.status == "Passed", item.manifest == image.digest, (item.imageFindings ?? 0) == 0 {
              Button("Deploy…") { deploy(image) }.help("Deploy to Kubernetes")
            }
            Button("Run…") {
              do { try desk.useBuild(ref, arch: item.architecture ?? "arm64", start: false) } catch
              { desk.error = error.localizedDescription }
            }
            Button("Remove…") { desk.forget = desk.images.first { $0.reference == ref } }
          }
        }
      }
      DisclosureGroup("Build log") {
        ScrollView {
          Text(
            log.isEmpty
              ? (item.active ? "Waiting for output…" : "No retained log for this build.") : log
          ).font(.caption.monospaced()).textSelection(
            .enabled
          )
          .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 190)
      }
      HStack {
        Button("Show Run Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: item.directory)) }
        if let path = item.oci {
          Button("Show OCI") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
          }
        }
        Spacer()
        Text(
          Date(timeIntervalSince1970: item.started), format: .dateTime.month().day().hour().minute()
        ).font(.caption).foregroundStyle(.secondary)
      }.controlSize(.small)
    }.padding(16).modifier(LibraryGlassSurface())
  }
}
