import SwiftUI

struct RunnerSetup: View {
    @ObservedObject var desk: CIDesk
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var workflow = ""
    @State private var base = ""
    @State private var label = "kiln-macos"
    @State private var python = "/usr/bin/python3"
    @State private var error = ""
    var body: some View {
        Form {
            Text("On-demand GitHub runner").font(.title.bold())
            Text("Create a local allowlist for one private repository and a manually dispatched workflow. This does not install or enable monitoring.")
            TextField("Owner/repository", text: $repository)
            TextField("Workflow filename", text: $workflow)
            TextField("Stopped macOS base", text: $base)
            TextField("Runner label", text: $label)
            TextField("Guest Python", text: $python)
            Text("Use a clean, unsigned-in base with Tart Guest Agent. Review the workflow before enabling. One disposable VM at a time.").foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { dismiss() }
                Button("Save allowlist") {
                    Task {
                        do {
                            let data = try JSONEncoder().encode(["repository":repository, "workflow":workflow, "base":base, "label":label, "python":python])
                            _ = try await CITool.invoke(["agent","configure"], input:String(decoding:data,as:UTF8.self))
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(CIActionStyle())
            }
        }.padding(26).frame(width: 480)
    }
}
