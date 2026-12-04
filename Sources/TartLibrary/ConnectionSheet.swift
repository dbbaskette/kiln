import AppKit
import SwiftUI

struct ConnectionSheet: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let vm: VM
    @State private var address = ""
    @State private var username = ""
    @State private var resolver = "dhcp"
    @State private var resolving = false
    @State private var message: String?
    @State private var showLogin = false
    @State private var checkingScreenSharing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                VMEmblem(running: true, cloned: false, size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect to VM").font(.system(size: 25, weight: .bold, design: .rounded))
                    Text(vm.Name).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
                }
                Spacer()
            }
            Button { openDisplay() } label: {
                Label("Open Tart display", systemImage: "macwindow")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            Text("Opens the existing desktop window. For a VM started without a display, use a network connection below.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 14) {
                Text("Network connection").font(.headline)
                HStack {
                    TextField("Guest IP address", text: $address).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Guest IP address")
                    Button("Find IP", action: findAddress).disabled(resolving)
                    if resolving { ProgressView().controlSize(.small) }
                }
                Picker("Find using", selection: $resolver) {
                    Text("Shared network (DHCP)").tag("dhcp")
                    Text("Bridged network (ARP)").tag("arp")
                    Text("Tart guest agent").tag("agent")
                }
                .disabled(resolving)
                HStack {
                    Button { openScreenSharing() } label: { Label("Open Screen Sharing", systemImage: "display.2") }
                        .disabled(checkingScreenSharing || !VMConnection.isIPAddress(address.trimmingCharacters(in: .whitespacesAndNewlines)))
                    if checkingScreenSharing { ProgressView().controlSize(.small) }
                }
                Text("Screen Sharing (or a VNC server on Linux) must be turned on inside the guest, in its own System Settings → General → Sharing.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                HStack {
                    TextField("Guest username", text: $username).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Guest username")
                    Button { openNetwork(ssh: true) } label: { Label("Open SSH", systemImage: "terminal") }
                        .disabled((try? VMConnection.url(address: address, username: username)) == nil)
                    if let id = store.preferences.machines[vm.Name]?.credentialID {
                        Button { copySavedPassword(id: id) } label: { Label("Copy password", systemImage: "key") }
                            .help("Copy the saved guest password for your SSH app. The clipboard clears after \(Int(PasswordPasteboard.clearAfter)) seconds.")
                    }
                }
                Text("Requires Remote Login (SSH) in the guest. Authentication happens in your SSH app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20).modifier(LibraryGlassSurface())
            if let message {
                Label(message, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Guest login…") { showLogin = true }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(28).frame(width: 500)
        .background(LibraryBackdrop())
        .onAppear {
            findAddress()
            if let id = store.preferences.machines[vm.Name]?.credentialID,
               let login = try? GuestCredentialStore.load(id: id) { username = login.username }
        }
        .sheet(isPresented: $showLogin) { GuestLoginSheet(vm: vm).environmentObject(store) }
    }

    private func findAddress() {
        guard !resolving else { return }
        resolving = true
        message = nil
        let strategy = resolver
        let originalAddress = address
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try VMConnection.address(name: vm.Name, resolver: strategy) }
            DispatchQueue.main.async {
                resolving = false
                switch result {
                case .success(let value): if address == originalAddress { address = value }
                case .failure(let error): message = error.localizedDescription
                }
            }
        }
    }

    private func openDisplay() {
        do {
            if try VMConnection.openDisplay(name: vm.Name) {
                if store.preferences.machines[vm.Name]?.credentialID != nil,
                   store.preferences.machines[vm.Name]?.signInOnConnect != false { store.signIn(vm) }
                dismiss()
            }
            else { message = "No desktop window is available. Connect through Screen Sharing or SSH, or start with a display on the next run." }
        } catch { message = error.localizedDescription }
    }

    /// Check the guest first so a disabled service gets an explanation here
    /// rather than the Screen Sharing app's generic connection error.
    private func openScreenSharing() {
        guard !checkingScreenSharing else { return }
        checkingScreenSharing = true
        message = nil
        let name = vm.Name
        DispatchQueue.global(qos: .userInitiated).async {
            let status = VMConnection.guestScreenSharing(name: name)
            DispatchQueue.main.async {
                checkingScreenSharing = false
                if status == .off { message = VMConnection.ConnectionError.screenSharingOff.localizedDescription }
                else { openNetwork(ssh: false) }
            }
        }
    }

    private func copySavedPassword(id: String) {
        do { message = "Password for \(try PasswordPasteboard.copySavedLogin(id: id)) copied. " + PasswordPasteboard.copiedMessage }
        catch { message = error.localizedDescription }
    }

    private func openNetwork(ssh: Bool) {
        do {
            let url = try VMConnection.url(address: address, username: ssh ? username : nil)
            guard NSWorkspace.shared.open(url) else { throw VMConnection.ConnectionError.noApplication }
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
