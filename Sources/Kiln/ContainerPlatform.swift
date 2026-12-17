import SwiftUI
import Virtualization

struct PlatformBadge: View {
    let architecture: ContainerArchitecture
    var compact = false

    var body: some View {
        let intel = architecture == .amd64
        let color = intel ? LibraryTheme.berry : architecture == .arm64 ? LibraryTheme.mint : Color.secondary
        let suffix = compact || architecture == .automatic ? "" : intel ? " · Rosetta" : " · Native"
        Label(architecture.title + suffix, systemImage: intel ? "arrow.triangle.2.circlepath" : "cpu")
            .font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.11), in: Capsule())
            .fixedSize().help(architecture.detail)
    }
}

struct PlatformPicker: View {
    @Binding var choice: ContainerArchitecture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var selection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Architecture").font(.headline)
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    ForEach(ContainerArchitecture.allCases) { value in
                        let selected = value == choice
                        Button {
                            choice = value
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: value == .automatic ? "wand.and.stars" : value == .amd64 ? "arrow.triangle.2.circlepath" : "cpu")
                                Text(value == .amd64 ? "AMD64 (Intel)" : value.title)
                                    .lineLimit(1).font(.callout.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, 7)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background {
                                if selected {
                                    Capsule().fill(LibraryTheme.action)
                                        .matchedGeometryEffect(id: "platform", in: selection)
                                }
                            }
                            .contentShape(Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                            .help(value.detail)
                    }
                }.padding(3).background(.primary.opacity(0.055), in: Capsule())
                    .frame(maxWidth: 450)
            }
            Text(choice.detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if choice == .amd64 { RosettaSetup() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: choice)
    }
}

struct RosettaSetup: View {
    @State private var confirming = false
    @State private var busy = false
    @State private var problem: String?
    @State private var installed = false

    var body: some View {
        #if arch(arm64)
        if !installed {
            switch VZLinuxRosettaDirectoryShare.availability {
            case .installed:
                EmptyView()
            case .notInstalled:
                HStack {
                    Label(problem ?? "Rosetta is required to start Intel containers.", systemImage: "info.circle")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                    else { Button("Install Rosetta…") { confirming = true } }
                }
                .alert("Install Rosetta on this Mac?", isPresented: $confirming) {
                    Button("Continue") { install() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("macOS will request Rosetta from Apple. Review any system prompts to finish installation.")
                }
            default:
                Label("Rosetta is unavailable on this Mac. Use an ARM64 image.", systemImage: "exclamationmark.triangle")
            }
        }
        #endif
    }

    private func install() {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached { try ContainerRuntime.installRosetta() }.value
                installed = true
            } catch { problem = error.localizedDescription }
        }
    }
}

struct ImagePlatformCheck: View {
    var reference: String
    @State private var result = ""
    @State private var checking = false
    private struct Probe: Decodable {let platforms:[String]; let detail:String}
    var body: some View {
        HStack {
            Button(checking ? "Checking…" : "Check platforms") {
                let requested=reference
                checking=true
                Task {
                    defer { checking=false }
                    do {
                        let data=try await CITool.invoke(["image","platforms",requested],cli:true)
                        let probe=try JSONDecoder().decode(Probe.self,from:data)
                        if requested==reference {result=probe.platforms.joined(separator:" / ").uppercased()+"  "+probe.detail}
                    } catch { if requested==reference {result=error.localizedDescription} }
                }
            }.disabled(checking || reference.isEmpty).buttonStyle(.link)
            if !result.isEmpty { Text(result).font(.callout).foregroundStyle(.secondary) }
        }.onChange(of:reference) { _ in result="" }
    }
}
