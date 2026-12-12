import SwiftUI
import UniformTypeIdentifiers

struct MachineArtwork: View {
    @EnvironmentObject private var store: LibraryStore
    let name: String
    @State private var loaded: (UUID, CGImage)?

    var body: some View {
        let settings = store.preferences.machines[name]
        let id = settings?.artworkID
        return Group {
            if let id, let loaded, loaded.0 == id {
                ArtworkPhoto(image: loaded.1, fit: settings?.artworkFit == true)
            } else {
                GuestLandscape(artwork: .resolve(name: name, os: store.operatingSystems[name], preferences: settings))
            }
        }
        .task(id: id) {
            loaded = nil
            guard let id, let image = await ArtworkCache.shared.load(store.artworkLibrary.file(id)),
                  !Task.isCancelled else { return }
            loaded = (id, image)
        }
    }
}

private struct ArtworkPhoto: View {
    let image: CGImage
    let fit: Bool
    var body: some View {
        Color(red: 0.09, green: 0.12, blue: 0.18)
            .overlay {
                Image(decorative: image, scale: 1).resizable().interpolation(.high)
                    .aspectRatio(contentMode: fit ? .fit : .fill)
            }.clipped().accessibilityHidden(true)
    }
}

struct ArtworkPicker: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let vm: VM
    @State private var choice: ArtworkChoice
    @State private var fit: Bool
    @State private var imported: ArtworkLibrary.Prepared?
    @State private var existing: CGImage?
    @State private var reading = false
    @State private var targeted = false
    @State private var problem: String?
    @State private var missing = false

    init(vm: VM, preferences: VMPreferences?) {
        self.vm = vm
        _choice = State(initialValue: ArtworkChoice(preferences))
        _fit = State(initialValue: preferences?.artworkFit == true)
    }

    private var previewImage: CGImage? { imported?.image ?? existing }

    private var automatic: GuestArtwork {
        var prefs = store.preferences.machines[vm.Name]
        prefs?.artwork = nil
        return .resolve(name: vm.Name, os: store.operatingSystems[vm.Name], preferences: prefs)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("VM artwork").font(.system(size: 22, weight: .bold, design: .rounded))
                Spacer()
                Text(vm.Name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: 20) {
                preview.frame(width: 276, height: 115)
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Button { choose() } label: { Label("Choose Image…", systemImage: "photo.badge.plus") }
                        if reading { ProgressView().controlSize(.small) }
                    }
                    if choice == .custom && previewImage != nil {
                        Picker("Sizing", selection: $fit) {
                            Text("Fill").tag(false)
                            Text("Fit").tag(true)
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 154)
                        Text(fit ? "Show the entire image." : "Crop the center to fill the frame.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Or drop an image here. A resized copy stays on this Mac.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 17))
            .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(targeted ? LibraryTheme.berry : .clear, lineWidth: 2) }
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                guard !reading else { return false }
                guard urls.count == 1, let url = urls.first, url.isFileURL else {
                    problem = "Drop one image file from Finder."
                    return false
                }
                read(url)
                return true
            } isTargeted: { targeted = $0 }
            .disabled(reading)

            HStack {
                Text("Built-in artwork").font(.headline)
                Spacer()
                if previewImage != nil {
                    if choice != .custom { Button("My image") { select(.custom) } }
                }
                Button("Automatic") { select(.automatic) }.disabled(choice == .automatic)
            }.disabled(reading)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach(GuestArtwork.allCases) { scene in
                    let selected = choice == .scene(scene)
                    Button { select(.scene(scene)) } label: {
                        VStack(spacing: 6) {
                            GuestLandscape(artwork: scene).aspectRatio(2.4, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 9))
                                .overlay {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 11).stroke(LibraryTheme.berry, lineWidth: 2)
                                            .padding(-3)
                                    }
                                }
                            Text(scene.rawValue).font(.system(size: 12, weight: selected ? .bold : .regular))
                                .foregroundStyle(selected ? LibraryTheme.berry : .primary)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.padding(.horizontal, 3).disabled(reading)
            Divider()
            HStack {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.red).lineLimit(3)
                } else if missing && choice == .custom && imported == nil {
                    Text("Image unavailable. Choose a replacement.").foregroundStyle(.secondary)
                } else if store.preferences.machines[vm.Name]?.artworkID != nil && choice != .custom {
                    Text("Saving removes the library’s copy.").foregroundStyle(.secondary)
                } else if choice == .automatic {
                    Text("Automatic · \(automatic.rawValue)").foregroundStyle(.secondary)
                } else if choice == .custom {
                    Label("Custom image", systemImage: "photo").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(reading || (choice == .custom && previewImage == nil))
            }
        }
        .padding(22).frame(width: 650)
        .task {
            guard let id = store.preferences.machines[vm.Name]?.artworkID else { return }
            existing = await ArtworkCache.shared.load(store.artworkLibrary.file(id))
            missing = existing == nil
        }
    }

    @ViewBuilder private var preview: some View {
        switch choice {
        case .custom:
            if let previewImage { ArtworkPhoto(image: previewImage, fit: fit) }
            else { GuestLandscape(artwork: automatic) }
        case .automatic: GuestLandscape(artwork: automatic)
        case .scene(let scene): GuestLandscape(artwork: scene)
        }
    }

    private func select(_ next: ArtworkChoice) {
        choice = next
        problem = nil
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Image"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        read(url)
    }

    private func read(_ url: URL) {
        reading = true
        problem = nil
        Task {
            defer { reading = false }
            do {
                imported = try await Task.detached(priority: .userInitiated) {
                    try ArtworkLibrary.prepare(url)
                }.value
                select(.custom)
            } catch { problem = error.localizedDescription }
        }
    }

    private func save() {
        do {
            try store.setArtwork(choice, image: imported, fit: fit, for: vm)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
