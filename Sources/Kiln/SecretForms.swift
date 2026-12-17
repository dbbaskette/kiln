import SwiftUI
import UniformTypeIdentifiers

struct SecretImportRow: Identifiable {
    let id = UUID()
    let name: String
    let value: String
    var selected: Bool
    var blocked = false
    static func parse(_ text: String, existing: Set<String>) throws -> [Self] {
        guard text.utf8.count <= 262144 else { throw ContainerIssue("Select a file up to 256 KB.") }
        var rows = [Self]()
        var seen = Set<String>()
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            var raw = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.isEmpty || raw.hasPrefix("#") { continue }
            if raw.hasPrefix("export ") { raw = String(raw.dropFirst(7)) }
            let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts.first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            guard parts.count == 2, SecretBinding.validKey(name), seen.insert(name).inserted, rows.count < 100 else {
                throw ContainerIssue("Check line \(index+1). Use up to 100 unique NAME=value entries.")
            }
            var value = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let quote = value.first, quote == "\"" || quote == "'" {
                guard value.count >= 2, value.last == quote else {
                    throw ContainerIssue("Use a single quoted line at line \(index+1).")
                }
                value = String(value.dropFirst().dropLast())
            } else if let i = value.range(of: " #") {
                value = String(value[..<i.lowerBound])
            }
            let blocked = existing.contains(name) || !SecretVault.valid(value)
            rows.append(
                Self(name: name, value: value, selected: !blocked && SecretBinding.sensitive(name), blocked: blocked))
        }
        guard !rows.isEmpty else { throw ContainerIssue("No variables found in this file.") }
        return rows
    }
}

struct SecretEditor: View {
    var original: SecretInfo?
    var suggested = ""
    var saved: (SecretInfo) -> Void
    @Environment(\.dismiss) var dismiss
    @State private var name = ""
    @State private var value = ""
    @State private var expiry = false
    @State private var date = Date().addingTimeInterval(90 * 86400)
    @State private var error = ""
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(original == nil ? "New secret" : "Rotate secret", systemImage: "key.fill").font(.title2.bold())
            TextField("Reference, such as shared/npm", text: $name).disabled(original != nil)
            HStack {
                SecureField("Secret value", text: $value)
                Button("Generate") {
                    do { value = try SecretVault.generate() } catch { self.error = error.localizedDescription }
                }
            }
            Toggle("Set an expiration", isOn: $expiry)
            if expiry { DatePicker("Expires", selection: $date, in: Date()...) }
            Text(
                original == nil
                    ? "Saved in this Mac’s Keychain. Grant access separately to the workloads you trust."
                    : "All grants stay in place. Restart workloads to pick up the new value. This changes the local copy only."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "Save in Keychain" : "Replace value") {
                    let info = original ?? SecretInfo(reference: name, expires: expiry ? date : nil)
                    let secret = value
                    let until = expiry ? date : nil
                    let rotate = original != nil
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            try await Task.detached {
                                if rotate {
                                    try SecretVault().update(info, value: secret, expires: until)
                                } else {
                                    try SecretVault().add(info, value: secret)
                                }
                            }.value
                            value = ""
                            saved(info)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(
                    !SecretBinding.validReference(name) || !SecretVault.valid(value) || (expiry && date <= Date())
                )
                .keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 455).textFieldStyle(.roundedBorder).disabled(busy)
            .onAppear {
                name = original?.reference ?? suggested
                if let prior = original?.expires {
                    expiry = true
                    if prior > Date() { date = prior }
                }
            }
            .onDisappear { value = "" }
    }
}

struct SecretImport: View {
    let existing: Set<String>
    let done: () -> Void
    @Environment(\.dismiss) var dismiss
    @State private var rows = [SecretImportRow]()
    @State private var error = ""
    @State private var busy = false
    private var selected: [SecretImportRow] { rows.filter { $0.selected && !$0.blocked } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Import .env", systemImage: "square.and.arrow.down").font(.title2.bold())
            Text(
                "Choose which names to save. Values stay hidden. Existing names and empty entries are skipped. Kiln leaves the original file untouched."
            ).fixedSize(horizontal: false, vertical: true)
            Button("Choose file…") { choose() }
            List($rows) { $row in
                HStack {
                    Toggle(row.name, isOn: $row.selected).disabled(row.blocked)
                    Spacer()
                    if row.blocked {
                        Text("Skipped").foregroundStyle(.secondary)
                    } else if SecretBinding.sensitive(row.name) {
                        Text("Likely secret").foregroundStyle(LibraryTheme.berry)
                    }
                }
            }
            Text("Single-line values only. Quotes are stripped. No expansion or shell evaluation.").font(.callout)
                .foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Import \(selected.count)") { save() }.disabled(selected.isEmpty).keyboardShortcut(
                    .defaultAction)
            }
        }.padding(22).frame(width: 490, height: 450).disabled(busy)
            .onDisappear { rows = [] }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        rows = []
        error = ""
        do {
            let props = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey])
            guard props.isRegularFile == true, props.isSymbolicLink != true, let size = props.fileSize, size <= 262144
            else { throw ContainerIssue("Choose a regular file up to 256 KB.") }
            rows = try SecretImportRow.parse(String(contentsOf: url, encoding: .utf8), existing: existing)
        } catch { self.error = error.localizedDescription }
    }
    private func save() {
        let items = selected
        busy = true
        Task {
            defer { busy = false }
            for row in items {
                do {
                    try await Task.detached { try SecretVault().add(SecretInfo(reference: row.name), value: row.value) }
                        .value
                    rows.removeAll { $0.id == row.id }
                } catch {
                    self.error = "Stopped at \(row.name). \(error.localizedDescription)"
                    done()
                    return
                }
            }
            done()
            dismiss()
        }
    }
}

struct SecretBindingsEditor: View {
    @Binding var bindings: [SecretBinding]
    let grant: SecretGrant
    @State private var secrets = [SecretInfo]()
    @State private var error = ""
    @State private var creating = false
    @State private var pending: SecretInfo?
    @State private var loaded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Keychain secrets", systemImage: "key.fill").font(.headline)
                Spacer()
                Button("New…") { creating = true }
                Menu("Attach") {
                    ForEach(secrets) { info in
                        Button(info.reference) { attach(info) }.disabled(
                            info.expired || bindings.contains(where: { $0.reference == info.reference }))
                    }
                }.fixedSize().disabled(secrets.isEmpty)
            }
            ForEach(rows) { entry in
                row(entry.index, entry.binding)
            }
            Text(
                grant.scope == "build" ? "The clone receives files in /dev/shm/kiln-secrets/NAME. For Dockerfiles use RUN --mount=type=secret,id=NAME. Recipes can read these files." :
                "File creates /run/secrets/NAME and sets NAME_FILE. Requires /bin/sh, base64 and chmod. Variable sets NAME directly."
            ).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .task { await reload() }
        .sheet(isPresented: $creating) {
            SecretEditor { info in
                attach(info)
                Task { await reload() }
            }
        }
        .alert(item: $pending) { item in
            Alert(
                title: Text("Grant \(grant.title) access?"),
                message: Text(
                    "Allow \(grant.label) to use \(item.reference) on future launches. Its code can read and send the value. This grant takes effect immediately, even if you cancel editing."
                ),
                primaryButton: .default(Text("Grant access")) {
                    Task {
                        do {
                            let grants = item.grants + [grant]
                            try await Task.detached { try SecretVault().update(item, grants: grants) }.value
                        } catch { self.error = error.localizedDescription }
                        await reload()
                    }
                }, secondaryButton: .cancel())
        }
    }
    private struct Row: Identifiable {
        let index: Int
        let binding: SecretBinding
        let id: String
    }
    private var rows: [Row] {
        var seen = [String: Int]()
        return bindings.enumerated().map { i, b in
            seen[b.reference, default: 0] += 1
            return Row(index: i, binding: b, id: b.reference + ":" + String(seen[b.reference]!))
        }
    }
    @ViewBuilder private func row(_ i: Int, _ binding: SecretBinding) -> some View {
        let info = secrets.first { $0.reference == binding.reference }
        HStack {
            TextField(
                "NAME",
                text: Binding(
                    get: { binding.key },
                    set: { newKey in
                        guard bindings.indices.contains(i), bindings[i].reference == binding.reference else { return }
                        bindings[i].key = newKey
                    })
            )
            .font(.body.monospaced()).frame(minWidth: 75)
            Text(binding.reference).lineLimit(1).truncationMode(.middle).help(binding.reference)
            if grant.scope != "build" {
            Picker(
                "Delivery",
                selection: Binding(
                    get: { binding.file }, set: { if bindings.indices.contains(i) { bindings[i].file = $0 } })
            ) {
                Text("File").tag(true)
                Text("Variable").tag(false)
            }.labelsHidden().frame(width: 95)
            }
            Button {
                if bindings.indices.contains(i), bindings[i].reference == binding.reference { bindings.remove(at: i) }
            } label: {
                Image(systemName: "minus.circle")
            }.buttonStyle(.plain).help("Detach reference")
        }
        if let info, !info.expired {
            if !info.grants.contains(where: { $0.id == grant.id }) {
                Button("Grant \(grant.title) access…") { pending = info }.controlSize(.small)
            } else {
                Label("Authorized for \(grant.label)", systemImage: "checkmark.circle").font(.caption).foregroundStyle(
                    LibraryTheme.mint)
            }
        } else if loaded {
            Text("Unavailable or expired. Check Kiln Secrets.").foregroundStyle(.orange)
        }
    }
    private func attach(_ item: SecretInfo) {
        let name = String(item.reference.split(separator: "/").last ?? "").uppercased().replacingOccurrences(
            of: "-", with: "_"
        ).replacingOccurrences(of: ".", with: "_")
        bindings.append(SecretBinding(key: SecretBinding.validKey(name) ? name : "SECRET", reference: item.reference))
    }
    private func reload() async {
        do {
            secrets = try await Task.detached { try SecretVault().list() }.value
            loaded = true
        } catch { self.error = error.localizedDescription }
    }
}
