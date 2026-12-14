import SwiftUI

struct ImageToolsSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var reference = ""
    @State private var plainHTTP = false
    @State private var olderThan = "30"
    @State private var spaceBudget = ""
    @State private var logoutHost = ""
    @State private var confirmPrune = false

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("Image tools").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
            }
            Text("Pull an OCI image into Tart's cache without creating a VM.")
                .font(.subheadline).foregroundStyle(.secondary)
            TextField("Registry image, such as ghcr.io/org/base:tag", text: $reference)
                .textFieldStyle(.roundedBorder)
            Toggle("Registry uses plain HTTP", isOn: $plainHTTP)
            Button("Pull image") {
                let name = reference.trimmingCharacters(in: .whitespacesAndNewlines)
                store.run(["pull", name] + (plainHTTP || name.hasPrefix("localhost:5001/") ? ["--insecure"] : []))
            }
            .buttonStyle(.borderedProminent)
            .disabled(reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isBusy)
            Divider()
            Text("Cache cleanup").font(.headline)
            let knownSize = store.libraryImages.compactMap(\.cacheSizeBytes).reduce(Int64(0), +)
            Text("\(store.libraryImages.filter(\.isCached).count) cached OCI images · \(VMStorageUsage.format(knownSize)) known image storage")
                .font(.caption).foregroundStyle(.secondary)
            Text("Tart may re-download pruned images when a later clone needs them. Local VMs and published registry data are not selected by this action.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                TextField("Older than days", text: $olderThan).frame(width: 150).textFieldStyle(.roundedBorder)
                TextField("Space budget GB (optional)", text: $spaceBudget).frame(width: 190).textFieldStyle(.roundedBorder)
                Button("Review cleanup…") { confirmPrune = true }
                    .disabled(!validPrune || store.isBusy)
            }
            Divider()
            HStack {
                TextField("Registry host to log out", text: $logoutHost).textFieldStyle(.roundedBorder)
                Button("Log out") {
                    store.run(["logout", logoutHost.trimmingCharacters(in: .whitespacesAndNewlines)], refreshAfter: false)
                }.disabled(logoutHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isBusy)
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 650, height: 430)
        .alert("Prune Tart cache?", isPresented: $confirmPrune) {
            Button("Prune cache", role: .destructive) { store.run(pruneArguments()) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tart will remove cached OCI/IPSW entries according to the limits shown. It will not delete local VMs or the registry's published images.")
        }
    }

    private var validPrune: Bool {
        Int(olderThan).map { $0 >= 0 } == true &&
            (spaceBudget.isEmpty || Int(spaceBudget).map { $0 > 0 } == true)
    }

    private func pruneArguments() -> [String] {
        var args = ["prune", "--entries", "caches", "--older-than", olderThan]
        if !spaceBudget.isEmpty { args += ["--space-budget", spaceBudget] }
        return args
    }
}

struct VMExecSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let vm: VM
    @State private var command = ""
    @State private var output: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Run command in \(vm.Name)").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
            }
            Text("Requires the Tart Guest Agent inside the running VM. Arguments are passed directly, without a shell.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                TextField("Command and arguments", text: $command)
                    .font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder)
                    .onSubmit(execute)
                Button("Run", action: execute).buttonStyle(.borderedProminent)
                    .disabled(command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isBusy)
            }
            if store.isBusy { ProgressView().controlSize(.small) }
            if let output {
                ScrollView {
                    Text(output).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(10).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            } else { Spacer(minLength: 0) }
        }
        .padding(24)
        .frame(width: 650, height: 350)
    }

    private func execute() {
        do {
            let args = try ArgumentTokenizer.parse(command)
            store.run(["exec", vm.Name] + args, refreshAfter: false) { success in
                output = store.activity.first?.output ?? (success ? "Command completed." : "Command failed.")
            }
        } catch { store.errorMessage = error.localizedDescription }
    }
}

struct VMProvisioningSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let vm: VM
    @State private var fullName = ""
    @State private var username = ""
    @State private var password = ""
    @State private var automaticLogin = true
    @State private var remoteLogin = false
    @State private var rememberLogin = true
    @State private var loginError: String?

    private func loadSavedLogin() {
        guard store.checkIdentity(vm.Name), let id = store.preferences.machines[vm.key]?.credentialID else { return }
        do {
            guard let login = try GuestCredentialStore.load(id: id) else {
                loginError = "The saved login is no longer in Keychain."
                return
            }
            if fullName.trimmingCharacters(in: .whitespaces).isEmpty { fullName = login.username }
            username = login.username
            password = login.password
            rememberLogin = false
            loginError = nil
        } catch { loginError = error.localizedDescription }
    }

    private var provisioning: GuestProvisioning {
        GuestProvisioning(fullName: fullName, username: username, password: password,
                          automaticLogin: automaticLogin, remoteLogin: remoteLogin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("First boot provisioning").font(.title2.weight(.semibold))
                Spacer()
                Button("Cancel") { dismiss() }
            }
            Text("Creates the first macOS account, an administrator, when a new macOS 27 VM boots for the first time. It has no effect after setup has begun.")
                .font(.subheadline).foregroundStyle(.secondary)
            if store.preferences.machines[vm.key]?.credentialID != nil {
                Button("Use saved login", action: loadSavedLogin)
                if let loginError { Text(loginError).foregroundStyle(.red).font(.caption) }
            }
            TextField("Full name", text: $fullName).textFieldStyle(.roundedBorder)
            TextField("Username", text: $username).textFieldStyle(.roundedBorder)
            SecureField("Password", text: $password).textFieldStyle(.roundedBorder)
            Toggle("Log in automatically", isOn: $automaticLogin)
            Toggle("Enable Remote Login (SSH)", isOn: $remoteLogin)
            Toggle(store.preferences.machines[vm.key]?.credentialID == nil
                   ? "Remember guest login in Keychain" : "Update saved login in Keychain", isOn: $rememberLogin)
            Text("Remembered logins stay in this Mac's Keychain and can be inherited by clones. Tart's first-boot API requires the password as a launch argument; it is hidden from Activity.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Start and provision") {
                    if rememberLogin {
                        do { try store.saveGuestLogin(GuestCredentials(username: username, password: password), for: vm) }
                        catch { store.errorMessage = error.localizedDescription; return }
                    }
                    store.start(vm, provisioning: provisioning)
                    password = ""
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!provisioning.isValid)
            }
        }
        .padding(24)
        .frame(width: 550)
    }
}
