import AppKit
import SwiftUI

struct ServiceCatalog: View {
  var preview = false
  private struct Service: Decodable, Identifiable {
    let name, image, endpoint, health, secret, storage: String
    let memory: Int
    var id: String { name }
  }
  @State private var items = [Service]()
  @State private var selected = "valkey"
  @State private var persist = false
  @State private var copied = ""
  @State private var reference = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("Service templates", systemImage: "cylinder.split.1x2.fill").font(.title3.bold())
          .foregroundStyle(LibraryTheme.violet)
        Spacer()
        if !items.isEmpty {
          Picker("Service", selection: $selected) {
            ForEach(items) { item in
              Text(item.name == "valkey" ? "Valkey · Recommended" : item.name).tag(item.name)
            }
          }.labelsHidden().fixedSize().onChange(of: selected) { _ in
            reference = ""
            copied = ""
            persist = false
          }
        }
      }
      if let row = items.first(where: { $0.name == selected }) {
        Text(row.image + "  ·  \(row.memory) MiB").font(.body.monospaced())
        ImagePlatformCheck(reference: row.image)
        HStack {
          Text(row.endpoint).font(.headline.monospaced()).textSelection(.enabled)
          Button("Copy") { copy(row.endpoint) }
          Spacer()
          Text(row.health.isEmpty ? "No probe" : "Health check included").foregroundStyle(
            .secondary)
        }
        if !row.storage.isEmpty {
          Toggle("Keep data in a named volume at " + row.storage, isOn: $persist)
        }
        if !row.secret.isEmpty {
          TextField("Keychain reference · dev/" + row.name, text: $reference)
          Text(
            "Grant the stack access in Kiln Secrets. Kiln supplies " + row.secret
              + " at launch. Enter a reference only."
          ).font(.callout).foregroundStyle(.secondary)
        }
        Text(
          "Use this address from another service in the same stack. Paste the recipe into the Stacks editor and review before starting. No port is published on your Mac."
        ).foregroundStyle(.secondary)
        HStack {
          Button("Copy Stack Recipe") {
            var args = ["service", "template", row.name]
            if persist { args.append("--persistent") }
            if !reference.isEmpty { args += ["--secret", reference] }
            Task {
              do {
                let data = try await CITool.invoke(args, cli: true)
                copy(String(decoding: data, as: UTF8.self))
              } catch { copied = error.localizedDescription }
            }
          }.buttonStyle(CIActionStyle())
          Text(copied).foregroundStyle(.secondary)
        }
      } else if copied.isEmpty {
        ProgressView("Loading service templates…")
      } else {
        Text(copied)
      }
    }.padding(18).modifier(LibraryGlassSurface()).task {
      if preview {
        items = [Service(name: "valkey", image: "valkey/valkey:9-alpine", endpoint: "redis://valkey:6379",
                         health: "valkey-cli ping", secret: "", storage: "/data", memory: 512)]
        return
      }
      do {
        items = try JSONDecoder().decode(
          [Service].self, from: await CITool.invoke(["service", "list"], cli: true))
        if items.isEmpty { copied = "No service templates available." }
        else if !items.contains(where: { $0.name == selected }) { selected = items[0].name }
      } catch { copied = error.localizedDescription }
    }
  }
  private func copy(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    copied = "Copied"
  }
}
