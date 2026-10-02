import AppKit
import SwiftUI

enum LibraryTheme {
    // Berry frosting, violet sprinkles, and mint for live machines.
    static let berry = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.51, blue: 0.72, alpha: 1)
            : NSColor(srgbRed: 0.69, green: 0.13, blue: 0.40, alpha: 1)
    })
    static let violet = Color(red: 0.51, green: 0.42, blue: 0.85)
    static let mint = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.39, green: 0.85, blue: 0.70, alpha: 1)
            : NSColor(srgbRed: 0.08, green: 0.46, blue: 0.35, alpha: 1)
    })
}

struct PastryMascot: View {
    var size: CGFloat = 72
    var body: some View {
        Group {
            if let url = Bundle.main.url(forResource: "TartMascot", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "square.stack.3d.up.fill").resizable().scaledToFit().foregroundStyle(LibraryTheme.berry)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct LibraryBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        Color(nsColor: .windowBackgroundColor)
            .overlay(alignment: .topLeading) {
                if !reduceTransparency {
                    LinearGradient(colors: [LibraryTheme.berry.opacity(scheme == .dark ? 0.09 : 0.055),
                                            LibraryTheme.violet.opacity(0.025), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
    }
}

struct LibraryGlassSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        content.background {
            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
            shape.fill(.regularMaterial)
                .overlay {
                    shape.fill(Color(nsColor: .controlBackgroundColor).opacity(reduceTransparency ? 1 : 0.15))
                }
                .overlay {
                    shape.strokeBorder(.white.opacity(scheme == .dark ? 0.12 : 0.85), lineWidth: 1)
                }
                .shadow(color: .black.opacity(scheme == .dark ? 0.12 : 0.04), radius: 14, y: 5)
        }
    }
}

struct VMEmblem: View {
    let running: Bool
    let cloned: Bool
    var size: CGFloat = 72
    var body: some View {
        let tint = running ? LibraryTheme.mint : LibraryTheme.violet
        Image(systemName: cloned ? "square.on.square" : "desktopcomputer")
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.18), tint.opacity(0.055)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                            .strokeBorder(tint.opacity(0.2), lineWidth: 1)
                    }
            }
            .accessibilityHidden(true)
    }
}

struct VMStateBadge: View {
    let vm: VM
    var body: some View {
        let color = vm.Running ? LibraryTheme.mint : Color.secondary
        Label(vm.State.capitalized, systemImage: vm.Running ? "circle.fill" : "circle")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(color.opacity(0.10), in: Capsule())
            .fixedSize()
    }
}
