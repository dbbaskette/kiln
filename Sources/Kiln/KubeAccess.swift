import AppKit
import SwiftUI

struct KubeAccess: Decodable {
  let path: String
  let connected: Bool
  var context, current, previous, endpoint, version, error: String?
  var isCurrent: Bool { context != nil && current == context }
  var restoreTitle: String? {
    guard isCurrent, let previous else { return nil }
    return previous.isEmpty ? "Clear Current" : "Restore \(previous)"
  }
  func command(_ args: String) -> String? {
    guard connected, let context else { return nil }
    let config = " --kubeconfig '" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    return "kubectl\(config) --context \(context) \(args)"
  }
}

@MainActor
struct KubeAccessBar: View {
  let machine: InfraMachine
  let refresh: Int
  let preview: Bool
  @Binding var access: KubeAccess?
  @State private var expanded = false
  @State private var working = false
  @State private var error = ""
  @State private var disconnect = false
  @State private var copied = false
  @Environment(\.scenePhase) private var phase

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 18) {
          status
          actions
        }.fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading) {
          status
          actions
        }
      }
      if let issue = access?.error ?? (error.isEmpty ? nil : error) {
        Text(issue).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      if expanded {
        VStack(alignment: .leading, spacing: 8) {
          if let access {
            LabeledContent("Configuration", value: access.path)
            if let endpoint = access.endpoint { LabeledContent("Local API", value: endpoint) }
            if let command = access.command("get pods -A") {
              HStack {
                Text(command).font(.callout.monospaced()).textSelection(.enabled)
                Spacer()
                Button(copied ? "Copied" : "Copy") {
                  NSPasteboard.general.clearContents()
                  NSPasteboard.general.setString(command, forType: .string)
                  copied = true
                }
              }
            }
          }
          Text(
            "Mac access is read-only. Make Current changes the default for clients using this file. A shell can override it with KUBECONFIG."
          )
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          HStack {
            if machine.ready {
              Button(access?.context == nil ? "Connect" : "Repair Connection") {
                request("connect")
              }
            }
            if access?.context != nil {
              Button("Disconnect…") { disconnect = true }
            } else if machine.ready {
              Button("Choose File…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = false
                if panel.runModal() == .OK, let url = panel.url {
                  request("connect", config: url.path)
                }
              }
            }
          }
        }.font(.callout).padding(12).modifier(LibraryGlassSurface())
      }
    }
    .disabled(working || preview)
    .task(id: "\(machine.id)-\(machine.ready)-\(refresh)") {
      guard !preview else { return }
      await load(machine.ready ? "ensure" : "status")
      while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 8_000_000_000) } catch { return }
        if phase == .active { await load("status") }
      }
    }
    .onChange(of: phase) { if $0 == .active && !preview { request("status") } }
    .confirmationDialog("Remove Kiln’s entries from this kubeconfig?", isPresented: $disconnect) {
      if let previous = access?.restoreTitle, previous != "Clear Current" {
        Button("Disconnect and \(previous)") { request("disconnect", restore: true) }
      }
      Button(
        access?.isCurrent == true ? "Disconnect and Clear Current" : "Disconnect",
        role: .destructive
      ) {
        request("disconnect")
      }
      Button("Cancel", role: .cancel) {}
    }
  }

  private var status: some View {
    HStack(spacing: 8) {
      Text("kubectl").foregroundStyle(.secondary)
      Button {
        expanded.toggle()
      } label: {
        Label(access?.context ?? "Access", systemImage: "terminal")
          .lineLimit(1).truncationMode(.middle)
        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
      }.help("kubectl access and configuration")
      if working {
        ProgressView().controlSize(.small)
      } else if let access {
        Text(access.connected ? "Connected" : machine.ready ? "Disconnected" : "Offline")
          .font(.callout).foregroundStyle(access.connected ? LibraryTheme.mint : .secondary)
      }
    }
  }

  @ViewBuilder private var actions: some View {
    if let access, access.context != nil {
      HStack {
        Text("Current on Mac").foregroundStyle(.secondary).fixedSize()
        Text((access.current ?? "").isEmpty ? "None" : (access.current ?? "")).lineLimit(1)
          .truncationMode(.middle).help(access.current ?? "")
        if let title = access.restoreTitle {
          Button(title) { request("restore") }.lineLimit(1).truncationMode(.middle).help(title)
        } else if !access.isCurrent && access.connected {
          Button("Make Current") { request("switch") }.fixedSize()
            .help("Change the default kubectl context in \(access.path)")
        }
      }.font(.callout)
    }
  }

  private func request(_ op: String, config: String? = nil, restore: Bool = false) {
    Task { await load(op, config: config, restore: restore) }
  }

  @State private var loading = false
  private func load(_ op: String, config: String? = nil, restore: Bool = false) async {
    guard !loading || op != "status", !working else { return }
    let changing = op != "status"
    if changing { working = true }
    loading = true
    defer {
      loading = false
      if changing { working = false }
    }
    var args = ["k8s", "access", machine.name, "--id", machine.id, "--action", op]
    if let version = access?.version { args += ["--expect", version] }
    if let config { args += ["--config", config] }
    if restore { args.append("--restore-previous") }
    do {
      let data = try await CITool.invoke(args, cli: true)
      guard !Task.isCancelled, changing || !working else { return }
      let result = try JSONDecoder().decode(KubeAccess.self, from: data)
      if access?.version != result.version { copied = false }
      access = result
      error = ""
    } catch {
      guard !Task.isCancelled else { return }
      self.error = error.localizedDescription
      expanded = true
      if op == "status" { access = nil }
    }
  }
}
