import SwiftUI

struct DockerBrowse: View {
  struct Page: Decodable {
    struct Row: Decodable, Identifiable {
      struct Variant: Decodable, Hashable {
        let arch: String
        let size: Int64
        let digest: String
      }
      let name, summary: String
      let variants: [Variant]
      var id: String { name }
    }
    let more: Bool
    let rows: [Row]
  }
  @Environment(\.dismiss) var dismiss
  @Binding var reference: String
  @State var query: String
  @State private var namespace = "library"
  @State private var repository = ""
  @State private var page = 1
  @State private var result: Page?
  @State private var busy = false
  @State private var error = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Docker Hub").font(.title2.bold())
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      HStack {
        if repository.isEmpty {
          TextField("Namespace", text: $namespace).onSubmit { load(1) }
          Button("Browse") { load(1) }
          TextField("Filter this page", text: $query)
        } else {
          Button("Repositories") {
            repository = ""
            query = ""
            load(1)
          }
          Text(namespace + "/" + repository).bold()
          TextField("Filter tags", text: $query)
        }
      }.disabled(busy).textFieldStyle(.roundedBorder)
      if !error.isEmpty { Text(error).foregroundStyle(.orange) }
      if let result {
        let matches = result.rows.filter { ($0.name + " " + $0.summary).containsSearchTerms(query) }
        if matches.isEmpty {
          Text("No matches on this page. Try another page or search Docker Hub.").foregroundStyle(
            .secondary)
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(matches) { row in
              HStack {
                VStack(alignment: .leading, spacing: 4) {
                  Text(row.name).font(.headline)
                  if repository.isEmpty {
                    Text(row.summary).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                  } else {
                    ForEach(row.variants, id: \.self) { v in
                      Text(
                        v.arch + " · "
                          + ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file)
                          + " · " + String(v.digest.prefix(18))
                      ).font(.caption.monospaced()).help(v.digest)
                    }
                    if row.variants.isEmpty {
                      Text("No supported Linux variant listed").foregroundStyle(.secondary)
                    }
                  }
                }
                Spacer()
                Button(repository.isEmpty ? "View tags" : "Use tag") {
                  if repository.isEmpty {
                    repository = row.name
                    query = ""
                    load(1)
                  } else {
                    reference = "docker.io/" + namespace + "/" + repository + ":" + row.name
                    dismiss()
                  }
                }.disabled(!repository.isEmpty && row.variants.isEmpty)
              }.padding(12).modifier(LibraryGlassSurface())
            }
          }.padding(3)
        }
      }
      Spacer(minLength: 0)
      HStack {
        Link("Search Docker Hub ↗", destination: RegistryChoice.hub(query))
        Spacer()
        Button("Previous") { load(page - 1) }.disabled(page <= 1 || busy)
        Text("Page \(page)")
        Button("Next") { load(page + 1) }.disabled(result?.more != true || busy)
      }
    }.padding(20).frame(width: 600, height: 510)
      .task { load(1) }
      .onChange(of: namespace) { _ in
        result = nil
        page = 1
      }
  }
  private func load(_ index: Int) {
    guard !busy else { return }
    busy = true
    error = ""
    result = nil
    Task {
      defer { busy = false }
      do {
        result = try await DiscoveryAPI.call(
          "docker", ["namespace": namespace, "repository": repository, "page": index], as: Page.self
        )
        page = index
      } catch { self.error = error.localizedDescription }
    }
  }
}
