import SwiftUI

typealias StudioDestination = StudioArea
extension StudioArea {
    var key: KeyEquivalent { KeyEquivalent(shortcut) }
    var summary: String {
        switch self {
        case .machines: return "Open a desktop or clone a clean base."
        case .containers: return "Run Linux services and manage OCI images."
        case .stacks: return "Compose containers and disposable VMs together."
        case .projects: return "Run local CI and browse results by repository."
        case .agents: return "Connect Codex, Claude Code and MCP tools."
        case .develop: return "Launch apps, inspect traces and mock APIs."
        case .quality: return "Verify changes, scan and compare performance."
        case .manage: return "Check ports, set memory limits and manage secrets."
        }
    }
}

struct StudioGuide: View {
    let resources: LibraryResources
    let navigate: (StudioDestination) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                KilnMark(size: 80, artwork: resources.brandMark)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Kiln").font(.system(size: 29, weight: .heavy, design: .rounded))
                    Text("\(resources.version)  ·  Powered by Tart").font(.callout.monospacedDigit())
                }
                Spacer()
            }
            .foregroundStyle(.white).padding(.horizontal, 16).frame(height: 88)
            .background {
                GuestLandscape(artwork: .bridge)
                    .overlay(
                        LinearGradient(
                            colors: [
                                Color(red: 0.10, green: 0.07, blue: 0.23),
                                .black.opacity(0.55), .clear,
                            ],
                            startPoint: .leading, endPoint: .trailing))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            Label("Press ⌘K to find a machine, port, project, run or tool.", systemImage: "magnifyingglass")
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(StudioDestination.allCases) { destination in
                    if destination != .machines { Divider().padding(.leading, 54) }
                    Button {
                        navigate(destination)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: destination.icon).font(.title2)
                                .foregroundStyle(LibraryTheme.berry).frame(width: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(destination.rawValue).font(.headline)
                                Text(destination.summary).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("⌃⌘" + String(destination.key.character))
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(destination.key, modifiers: [.command, .control])
                }
            }.modifier(LibraryGlassSurface())
            HStack {
                Link(
                    "User guide",
                    destination: URL(string: "https://github.com/dbbaskette/kiln/blob/main/docs/workspace.md")!)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 544)
    }
}
