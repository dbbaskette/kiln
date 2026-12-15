import SwiftUI

struct CIReadiness: Codable {
    let name, run, log: String
    let date: TimeInterval
    let stamp: [String]
    let ready: Bool

    static func read(_ image: GoldenImage, root: URL = ToolCatalog.root) -> Self? {
        let url = root.appendingPathComponent("readiness/\(image.id.uuidString).json")
        guard let data = try? Data(contentsOf: url), let check = try? JSONDecoder().decode(Self.self, from: data),
              check.stamp == image.stamp, check.name == image.name else { return nil }
        return check
    }
}

struct ReadinessControl: View {
    let image: GoldenImage
    let available: Bool
    @State private var result: CIReadiness?
    @State private var showing = false
    @State private var checking = false
    @State private var error: String?

    var body: some View {
        Button { showing = true } label: {
            if checking {
                HStack { ProgressView().controlSize(.small); Text("Checking CI…") }
            } else {
                Label(result.map { $0.ready ? "CI Ready" : "CI needs setup" } ?? "Check CI readiness",
                      systemImage: result?.ready == true ? "checkmark.seal.fill" : "terminal")
                    .foregroundStyle(result?.ready == true ? LibraryTheme.mint : LibraryTheme.berry)
            }
        }.buttonStyle(.plain).help("Inspect CI tools and test a disposable clone")
        .task(id: image.id) { result = CIReadiness.read(image) }
        .sheet(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 16) {
                Label(image.name, systemImage: "checkmark.seal").font(.title2.bold())
                Text("CI readiness · \(image.label)").foregroundStyle(.secondary)
                Text("Kiln boots a temporary copy-on-write clone, checks the guest agent and shared folders, then deletes the clone. Your project files and credentials stay out of the check.")
                Label(image.os == "darwin" ? "Xcode, Swift compiler and Git" : "Python 3, Git and systemd", systemImage: "hammer")
                Label("Non-root execution and a read-only source", systemImage: "lock.shield")
                if let result {
                    Text((result.ready ? "Passed · " : "Failed · ") + Date(timeIntervalSince1970: result.date).formatted()).bold()
                    ScrollView { Text(result.log).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 130).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
                if result?.ready != true {
                    Text("Use a clean image with no personal accounts. To add missing tools, create a maintenance clone, finish setup and promote a new version.").foregroundStyle(.secondary)
                    Link("Guest agent setup", destination: URL(string: "https://github.com/dbbaskette/kiln/blob/main/docs/ci-images.md")!)
                }
                if let error { Text(error).foregroundStyle(.red).lineLimit(3) }
                HStack {
                    Button("Close") { showing = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    if checking { ProgressView().controlSize(.small); Text("See Local CI for progress") }
                    Button(result == nil ? "Test clone" : "Check again") {
                        checking = true
                        error = nil
                        Task {
                            defer { checking = false }
                            do {
                                let data = try await CITool.invoke(["ci-ready", image.name])
                                result = try JSONDecoder().decode(CIReadiness.self, from: data)
                            } catch { self.error = error.localizedDescription }
                        }
                    }.buttonStyle(CIActionStyle()).disabled(!available || checking)
                }
            }.padding(24).frame(width: 530).fixedSize(horizontal: false, vertical: true)
        }
    }
}
