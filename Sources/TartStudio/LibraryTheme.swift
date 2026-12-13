import AppKit
import ImageIO
import SwiftUI

enum LibraryTheme {
    // Berry frosting, violet sprinkles, and mint for live machines.
    static let berry = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.51, blue: 0.72, alpha: 1)
            : NSColor(srgbRed: 0.69, green: 0.13, blue: 0.40, alpha: 1)
    })
    static let violet = Color(red: 0.51, green: 0.42, blue: 0.85)
    // White text stays readable on this deeper berry in both appearances.
    static let action = Color(red: 0.69, green: 0.12, blue: 0.40)
    static let mint = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.39, green: 0.85, blue: 0.70, alpha: 1)
            : NSColor(srgbRed: 0.08, green: 0.46, blue: 0.35, alpha: 1)
    })
}

struct LibraryResources {
    static let app = LibraryResources(bundle: .main)
    let version: String
    let mascot: NSImage?

    init(bundle: Bundle) {
        let release = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        version = "v\(release ?? "dev") (\(build ?? "local"))"
        mascot = Self.loadMascot(from: bundle)
    }

    // Decoded once and downsampled: the source art is 1254 px square, and this
    // view is rebuilt whenever the sidebar is.
    private static func loadMascot(from bundle: Bundle) -> NSImage? {
        guard let url = bundle.url(forResource: "TartMascot", withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 288
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

struct PastryMascot: View {
    var size: CGFloat
    let artwork: NSImage?

    var body: some View {
        Group {
            if let image = artwork {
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
    var body: some View {
        Color(nsColor: .windowBackgroundColor)
    }
}

struct LibraryPrimaryButtonStyle: PrimitiveButtonStyle {
    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        if #available(macOS 26.0, *) {
            Button(configuration).buttonStyle(.glassProminent).tint(LibraryTheme.action)
        } else {
            Button(configuration).buttonStyle(.borderedProminent).tint(LibraryTheme.action)
        }
    }
}

struct LibraryNavigationGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            content.glassEffect(.regular, in: .rect(cornerRadius: 14))
        } else {
            content.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        }
    }
}

struct LibraryGlassSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        content.background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            shape.fill(.regularMaterial)
                .overlay {
                    shape.fill(Color(nsColor: .controlBackgroundColor).opacity(reduceTransparency ? 1 : 0.15))
                }
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.08), lineWidth: 1)
                }
        }
    }
}

struct LibraryOperationStrip: View {
    let operation: OperationStatus
    let showActivity: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if operation.finishedAt == nil { ProgressView().controlSize(.small) }
            else {
                Image(systemName: operation.succeeded == true ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(operation.succeeded == true ? LibraryTheme.mint : LibraryTheme.berry)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(operation.title).font(.callout.weight(.semibold))
                Text(operation.stage).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 12)
            if let progress = operation.progress, operation.finishedAt == nil {
                ProgressView(value: progress).frame(width: 120)
                    .accessibilityLabel(operation.progressSummary ?? "Operation progress")
            }
            Button("Show activity", action: showActivity)
            if operation.finishedAt != nil {
                Button(action: dismiss) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Dismiss status").accessibilityLabel("Dismiss status")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct VMEmblem: View {
    let running: Bool
    var size: CGFloat = 72
    var operatingSystem: String? = nil
    var body: some View {
        let tint = running ? LibraryTheme.mint : operatingSystem == "linux" ? Color.orange : LibraryTheme.violet
        Image(systemName: operatingSystem == "darwin" ? "apple.logo" : operatingSystem == "linux" ? "terminal.fill" : "desktopcomputer")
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let color = vm.Running ? LibraryTheme.mint : Color.secondary
        Label(vm.State.capitalized, systemImage: vm.Running ? "circle.fill" : "circle")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(color.opacity(0.10), in: Capsule())
            .fixedSize()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: vm.State)
    }
}
