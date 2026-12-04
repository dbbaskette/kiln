import AppKit
import CoreGraphics
import ApplicationServices
import SwiftUI

struct GuestLoginSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let vm: VM
    @State private var username = ""
    @State private var password = ""
    @State private var message: String?
    @State private var busy = false
    @State private var bootLogin: String?
    @State private var guestAccounts: [String]?

    private var credentials: GuestCredentials { GuestCredentials(username: username, password: password) }
    private var missingAccount: String? { GuestAccounts.missingAccountMessage(username: username, accounts: guestAccounts) }
    private var saved: Bool { store.preferences.machines[vm.Name]?.credentialID != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Guest login").font(.system(size: 25, weight: .bold, design: .rounded))
                    Text(vm.Name).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Image(systemName: "key.fill").font(.title).foregroundStyle(LibraryTheme.berry)
            }
            VStack(alignment: .leading, spacing: 12) {
                TextField("Guest username", text: $username).textFieldStyle(.roundedBorder)
                if let missingAccount, let accounts = guestAccounts {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(missingAccount, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            ForEach(accounts.prefix(4), id: \.self) { account in
                                Button("Use \(account)") { username = account }.controlSize(.small)
                            }
                        }
                    }
                }
                HStack {
                    SecureField("Guest password", text: $password).textFieldStyle(.roundedBorder)
                    Button {
                        PasswordPasteboard.copy(password)
                        message = "Password copied. " + PasswordPasteboard.copiedMessage
                    } label: { Label("Copy", systemImage: "doc.on.doc") }
                        .disabled(password.isEmpty)
                        .help("Copy the password. It stays on this Mac and the clipboard clears after \(Int(PasswordPasteboard.clearAfter)) seconds.")
                }
                HStack {
                    Button("Import password file…", action: importPassword)
                    Menu("Use saved login from") {
                        ForEach(store.machines.filter { $0.isLocal && $0.Name != vm.Name && store.preferences.machines[$0.Name]?.credentialID != nil }) { source in
                            Button(source.Name) {
                                do { try store.useGuestLogin(from: source.Name, for: vm); loadLogin() }
                                catch { message = error.localizedDescription }
                            }
                        }
                    }
                }
                Label(saved ? "Login saved in this Mac's Keychain" : "Passwords are stored in this Mac's Keychain", systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary)
                Text("New clones made in Tart Library inherit the saved login. You can give a clone its own login without changing its base.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Sign in with saved password on start or connect", isOn: Binding(
                    get: { store.preferences.machines[vm.Name]?.signInOnConnect != false },
                    set: { store.setSignInOnConnect($0, for: vm) }
                ))
                Text("Unlocks the matching macOS guest account through its Tart window. Requires the guest agent, a U.S. guest keyboard, and macOS Accessibility permission for Tart Library.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Enable keyboard access…") {
                        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                        _ = CGRequestPostEventAccess()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                    Button("Sign in now") {
                        do { try store.saveGuestLogin(credentials, for: vm); store.signIn(vm) }
                        catch { message = error.localizedDescription }
                    }
                    .disabled(!vm.Running || !credentials.isValid || missingAccount != nil || store.signingIn.contains(vm.Name))
                }
                if let status = store.signInMessages[vm.Name] {
                    Text(status).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    if saved {
                        Button("Forget login") {
                            do { try store.forgetGuestLogin(for: vm); password = ""; message = "Saved login removed from this VM." }
                            catch { message = error.localizedDescription }
                        }
                    }
                    Spacer()
                    Button("Save login") {
                        do { try store.saveGuestLogin(credentials, for: vm); message = "Login saved in Keychain." }
                        catch { message = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent).disabled(!credentials.isValid || missingAccount != nil)
                }
            }
            .padding(20).modifier(LibraryGlassSurface())
            VStack(alignment: .leading, spacing: 10) {
                Text("Local macOS test sessions").font(.headline)
                if let bootLogin { Text(bootLogin).font(.callout).foregroundStyle(.secondary) }
                Text("Automatic boot login and the screen-lock password are separate settings. For disposable test VMs, keep the session unlocked to avoid later password prompts.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Keep session unlocked") { applyScreenLock(unlocked: true) }
                    Button("Require password again") { applyScreenLock(unlocked: false) }
                }
                .disabled(!vm.Running || !credentials.isValid || missingAccount != nil || store.details?.OS.lowercased() != "darwin")
                Text("Requires a running macOS VM and Tart guest agent. Applies inside this guest only. A new macOS 27 VM can use automatic login during First boot provisioning.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Applying guest setting…").font(.caption) }
                Spacer()
                Button("Done") { password = ""; dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(28).frame(width: 530).background(LibraryBackdrop())
        .disabled(busy)
        .onAppear { loadLogin(); inspectBootLogin() }
    }

    private func loadLogin() {
        guard let id = store.preferences.machines[vm.Name]?.credentialID else { return }
        do {
            if let value = try GuestCredentialStore.load(id: id) { username = value.username; password = value.password }
        } catch { message = error.localizedDescription }
    }

    private func importPassword() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a local text file containing this guest account's password."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            password = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .newlines)
            message = "Password loaded. Choose Save login to keep it in Keychain."
        } catch { message = "Could not read the password file." }
    }

    private func inspectBootLogin() {
        guard vm.Running else { return }
        let name = vm.Name
        DispatchQueue.global(qos: .utility).async {
            let accounts = GuestAccounts.list(vmName: name)
            DispatchQueue.main.async { guestAccounts = accounts }
        }
        DispatchQueue.global(qos: .utility).async {
            let result = TartProcess.run(["exec", vm.Name, "/usr/sbin/sysadminctl", "-autologin", "status"], timeout: 8)
            DispatchQueue.main.async {
                if result.succeeded, let range = result.output.range(of: "Automatic login user:") {
                    bootLogin = String(result.output[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                } else { bootLogin = "Boot login status unavailable. You can check it in the guest's Users & Groups settings." }
            }
        }
    }

    private func applyScreenLock(unlocked: Bool) {
        do { try store.saveGuestLogin(credentials, for: vm) }
        catch { message = error.localizedDescription; return }
        busy = true
        let value = credentials
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try GuestLogin.setScreenLock(vmName: vm.Name, credentials: value, unlocked: unlocked) }
            DispatchQueue.main.async {
                busy = false
                switch result {
                case .success(let summary): message = summary
                case .failure(let error): message = error.localizedDescription
                }
            }
        }
    }
}
