import SwiftUI

struct UbuntuQuickForm: View {
    @ObservedObject var downloads: UbuntuDownloads
    @Binding var plan: UbuntuPlan
    @Binding var release: UbuntuRelease?
    @Binding var saveLogin: Bool
    @Binding var share: Bool
    @Binding var golden: Bool
    @AppStorage("ubuntu.quick.custom") private var stored = Data()
    @State private var advanced = false
    private var preset: UbuntuPreset? { try? JSONDecoder().decode(UbuntuPreset.self, from: stored) }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 14) {
                Image(systemName: plan.desktop ? "display" : "server.rack")
                    .font(.system(size: 23, weight: .medium)).frame(width: 48, height: 48)
                    .foregroundStyle(.white).background(LinearGradient(colors: [.orange, LibraryTheme.action],
                        startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ubuntu").font(.title2.bold())
                    Text("ARM64  ·  SHA-256").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Edition", selection: Binding(get: { plan.edition }, set: { plan.choose($0) })) {
                    Text("Desktop").tag(UbuntuEdition.desktop)
                    Text("Server").tag(UbuntuEdition.server)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 170)
                if !downloads.releases.isEmpty {
                    Picker("Release", selection: $release) {
                        ForEach(downloads.releases, id: \.self) { item in
                            Text(item.version + (item.lts ? " LTS" : " · Latest")).tag(Optional(item))
                        }
                    }.labelsHidden().frame(width: 130)
                } else if downloads.catalogError != nil {
                    Button("Retry") { Task { await refresh() } }
                } else { ProgressView().controlSize(.small) }
            }
            if let problem = downloads.catalogError { Text(problem).foregroundStyle(.secondary) }
            HStack(spacing: 7) {
                ForEach(UbuntuProfile.allCases, id: \.self) { item in
                    let selected = plan.profile == item
                    Button {
                        if item == .ci && plan.desktop { plan.choose(.server) }
                        plan.profile = item
                    } label: {
                        VStack(spacing: 7) {
                            Image(systemName: item.icon).font(.title3.weight(.medium)).frame(height: 23)
                            Text(item.title).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85)
                        }.frame(maxWidth: .infinity).padding(.vertical, 10)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 13).fill(LinearGradient(colors: [LibraryTheme.violet, LibraryTheme.action],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                                } else { RoundedRectangle(cornerRadius: 13).fill(.regularMaterial) }
                            }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(item.description).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(plan.profile.description).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if plan.profile == .custom {
                HStack {
                    TextField("Extra packages, e.g. curl jq tmux", text: $plan.packages)
                    if let preset { Button("Load preset") { preset.apply(to: &plan) } }
                    Button("Save preset") { stored = (try? JSONEncoder().encode(UbuntuPreset(plan))) ?? Data() }
                        .disabled(preset == UbuntuPreset(plan))
                }
                Text("Preset saves packages, resources, updates and SSH. The script runs as root inside this guest only. Keep secrets out of it.")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $plan.script).font(.body.monospaced()).frame(height: 64).accessibilityLabel("Optional Bash script")
            }
            HStack(spacing: 12) {
                field("VM name") { TextField("Ubuntu \(plan.edition.rawValue)", text: $plan.name) }
                field("Linux user") { TextField("Username", text: $plan.user) }
                field("Password") { SecureField("8+ characters", text: $plan.password) }
            }.controlSize(.large)
            HStack(spacing: 20) {
                Toggle("Save in Keychain", isOn: $saveLogin)
                if plan.desktop { Toggle("Automatic login", isOn: $plan.autologin) }
                Toggle("Enable SSH", isOn: $plan.ssh)
            }
            Divider()
            DisclosureGroup(isExpanded: $advanced) {
                HStack {
                    Stepper("\(plan.cpu) CPUs", value: $plan.cpu, in: 2...max(2, ProcessInfo.processInfo.processorCount))
                    Stepper("\(plan.memory) GB RAM", value: $plan.memory, in: (plan.desktop ? 8 : 4)...128, step: 2)
                    Stepper("\(plan.disk) GB disk", value: $plan.disk, in: 40...2048, step: 10)
                }.padding(.vertical, 8)
                Toggle("Share this Mac’s public package caches on startup", isOn: $share)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                HStack {
                    Text("Resources & sharing").fontWeight(.medium)
                    Spacer()
                    Text("\(plan.cpu) CPU · \(plan.memory) GB RAM · \(plan.disk) GB disk" + (share ? " · Shared caches" : ""))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 24) {
                Toggle("Update packages and snaps", isOn: $plan.updates)
                Toggle("Protect as a Golden Image", isOn: $golden)
            }
        }.textFieldStyle(.roundedBorder).task { await refresh() }
            .onChange(of: downloads.releases) { items in
                if release == nil { release = items.first(where: \.lts) ?? items.first }
            }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    private func refresh() async {
        await downloads.refresh()
        if release == nil { release = downloads.releases.first(where: \.lts) ?? downloads.releases.first }
    }
}
