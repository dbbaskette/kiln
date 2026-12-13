import SwiftUI

enum StudioDestination: String, CaseIterable, Identifiable {
    case machines = "Virtual machines"
    case containers = "Containers"
    case checks = "Local CI"
    case agents = "Agent workspaces"

    var id: Self { self }

    var icon: String {
        switch self {
        case .machines: return "desktopcomputer"
        case .containers: return "cube.transparent"
        case .checks: return "point.3.connected.trianglepath.dotted"
        case .agents: return "sparkles"
        }
    }

    var key: KeyEquivalent {
        switch self {
        case .machines: return "1"
        case .containers: return "2"
        case .checks: return "3"
        case .agents: return "4"
        }
    }

    var summary: String {
        switch self {
        case .machines: return "Connect to a desktop or clone a clean base."
        case .containers: return "Run Linux tools and services on your Mac."
        case .checks: return "Test a project and inspect the results."
        case .agents: return "Connect Claude Code or Codex and review patches."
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
                PastryMascot(size: 74, artwork: resources.mascot)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tart Studio").font(.system(size: 29, weight: .heavy, design: .rounded))
                    Text(resources.version).font(.callout.monospacedDigit())
                }
                Spacer()
            }
            .foregroundStyle(.white).padding(.horizontal, 16).frame(height: 126)
            .background {
                GuestLandscape(artwork: .bridge)
                    .overlay(LinearGradient(colors: [Color(red: 0.10, green: 0.07, blue: 0.23),
                                                     .black.opacity(0.55), .clear],
                                            startPoint: .leading, endPoint: .trailing))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            VStack(spacing: 0) {
                ForEach(StudioDestination.allCases) { destination in
                    if destination != .machines { Divider().padding(.leading, 54) }
                    Button { navigate(destination) } label: {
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
                        .padding(12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(destination.key, modifiers: [.command, .control])
                }
            }.modifier(LibraryGlassSurface())
            HStack {
                Link("User guide", destination: URL(string: "https://github.com/dbbaskette/tart-studio/blob/main/docs/workspace.md")!)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 518)
    }
}
