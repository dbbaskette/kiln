import SwiftUI

struct ImportVMSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let url: URL
    @State private var name = ""

    private var validation: String? {
        LibraryDrop.importNameValidation(name, existing: Set(store.machines.filter(\.isLocal).map(\.Name)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Import virtual machine", systemImage: "square.and.arrow.down")
                .font(.title2.weight(.semibold))
            Text(url.lastPathComponent).font(.headline)
            Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            TextField("Name in Tart", text: $name).textFieldStyle(.roundedBorder)
            if let validation { Text(validation).font(.callout).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import") {
                    guard validation == nil, LibraryDrop.importFile([url]) != nil else {
                        store.errorMessage = "The import file is no longer available."
                        return
                    }
                    let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.run(["import", url.path, target]) { if $0 { store.revealName = target } }
                    dismiss()
                }
                .buttonStyle(LibraryPrimaryButtonStyle())
                .keyboardShortcut(.defaultAction).disabled(validation != nil || store.isBusy)
            }
        }
        .padding(24).frame(width: 460)
        .onAppear { name = url.deletingPathExtension().lastPathComponent }
    }
}
