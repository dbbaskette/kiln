import SwiftUI

struct GoldenDeleteSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let image: GoldenImage
    @State private var blockers: [String]?
    @State private var confirming = false
    @State private var typed = ""
    @State private var final = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(confirming ? "Confirm the image name" : "Review this version", systemImage: "trash")
                .font(.title2.bold())
            HStack { Text(image.name).font(.headline); GoldenBadge(image: image) }
            Text("The source VM, recovery copy and any prepared template will move to Trash together. Emptying Trash removes them permanently.")
            Group {
                Text(store.goldenVault.folder(image).path)
                Text(store.goldenVault.snapshot(image).path)
            }.font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
            if store.golden.preferred(image), let next = store.golden.versions(image.family).first(where: { $0.id != image.id }) {
                Text("\(next.name) · \(next.label) will become current.")
            }
            if let problem { Text(problem).foregroundStyle(.red) }
            else if let blockers {
                if blockers.isEmpty {
                    Label("No linked clones or CI projects found", systemImage: "checkmark.circle").foregroundStyle(LibraryTheme.mint)
                } else {
                    Text("Resolve these dependencies first").bold()
                    ScrollView { Text(blockers.joined(separator: "\n")) }.frame(maxHeight: 96)
                }
            } else { ProgressView("Checking dependencies…") }
            if confirming { TextField("Type \(image.name) exactly", text: $typed).textFieldStyle(.roundedBorder) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if confirming {
                    Button("Review deletion…") { final = true }
                        .disabled(!typed.utf8.elementsEqual(image.name.utf8) || store.isBusy)
                } else {
                    Button("Continue") { confirming = true }.disabled(blockers != [] || store.isBusy)
                }
            }
        }.padding(24).frame(width: 520).fixedSize(horizontal: false, vertical: true)
        .task {
            if store.disposableOrigins.values.contains(image) {
                blockers = ["Shut down this version’s disposable clone first."]
                return
            }
            let vault = store.goldenVault, prefs = store.preferences
            do { blockers = try await Task.detached { try vault.deletionBlockers(image, preferences: prefs) }.value }
            catch { problem = error.localizedDescription }
        }
        .alert("Delete \(image.name) · \(image.label)?", isPresented: $final) {
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            Button("Move both to Trash", role: .destructive) {
                store.deleteGolden(image, typed: typed)
                dismiss()
            }
        } message: { Text("Only this version’s source VM and recovery copy will be moved.") }
    }
}

extension LibraryStore {
    func deleteGolden(_ image: GoldenImage, typed: String) {
        guard preparingLinks[image.id] == nil, !checkingCI.contains(image.id), !isBusy, !storageBusy, goldenProblem == nil, !disposableOrigins.values.contains(image),
              golden.images.contains(image), machines.contains(where: { $0.key == image.key && $0.isLocal && !$0.Running }) else {
            errorMessage = "Refresh and choose a stopped, protected VM."
            return
        }
        if let id = image.pcID, pcProcesses[id] != nil {
            errorMessage = "Stop the emulated PC first."
            return
        }
        let vault = goldenVault
        busyCount += 1
        promoting = image.key
        beginOperation("Delete \(image.name) · \(image.label)", stage: "Verifying recovery copy and dependencies…")
        Task {
            defer { busyCount -= 1; promoting = nil; refresh() }
            do {
                golden = try await Task.detached {
                    try vault.deleteVersion(image, typed: typed) {
                        guard FileManager.default.fileExists(atPath: PreferenceFile.url.path) else { return LibraryPreferences() }
                        return try PreferenceFile.read(PreferenceFile.url)
                    }
                }.value
                let old = preferences.machines.removeValue(forKey: image.key)
                preferences.pendingAccess?[image.key] = nil
                if savePreferences() { artworkLibrary.removeIfUnused(old?.artworkID, in: preferences) }
                finishOperation(true)
            } catch {
                finishOperation(false)
                errorMessage = error.localizedDescription
            }
        }
    }
}
