import XCTest
import SwiftUI
@testable import TartLibrary

final class GalleryPreviewTests: XCTestCase {
    @MainActor
    func testRenderGallery() async throws {
        guard let destination = ProcessInfo.processInfo.environment["TART_GALLERY_RENDER"] else {
            throw XCTSkip("Provide a preview output path to render")
        }
        _ = NSApplication.shared
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let store = LibraryStore(artworkLibrary: ArtworkLibrary(directory: temporary))
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let resources = LibraryResources(bundle: Bundle(url: project.appendingPathComponent("dist/Tart Library.app")) ?? .main)
        let names = ["Golden Gate", "Ubuntu 24.04", "Golden Gate • QA", "Harness Mac", "Linux CI", "Build Agent"]
        store.preferences = LibraryPreferences()
        let vms = names.enumerated().map { i, name in
            VM(Source: "local", Name: name, Disk: [80, 64, 80, 120, 40, 64][i], Size: 23,
               Accessed: "2026-12-12T18:30:00Z", Running: i == 1 || i == 3,
               State: i == 1 || i == 3 ? "Running" : i == 5 ? "Suspended" : "Stopped")
        }
        var snapshot = InventorySnapshot(machines: vms)
        let roles = ["macOS 27 base", "Development", "", "Coding workspace", "", "Release builds"]
        for (i, vm) in vms.enumerated() {
            let os = i == 1 || i == 4 ? "linux" : "darwin"
            snapshot.details[vm.Name] = VMDetails(OS: os, CPU: i == 4 ? 2 : 4, Memory: i == 3 ? 8192 : 4096,
                                                  Disk: vm.Disk, DiskFormat: "asif", Size: "23 GB", Display: "1920×1080",
                                                  Running: vm.Running, State: vm.State)
            snapshot.operatingSystems[vm.Name] = os
            snapshot.diskLayouts[vm.Name] = i == 2 ? .stacked : .standalone
            if vm.Running { snapshot.clipboardEnabled.insert(vm.Name) }
            store.preferences.machines[vm.Name] = VMPreferences(
                artwork: i == 5 ? GuestArtwork.harbor.rawValue : i == 4 ? GuestArtwork.aurora.rawValue : nil, favorite: i == 0 || i == 3,
                cloneSource: i == 2 ? names[0] : i == 4 ? names[1] : nil, purpose: roles[i])
        }
        store.apply(snapshot)
        store.selectedID = vms[3].id
        let suiteName = "TartPreview-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        for mode in ["gallery", "list", "details", "narrow", "dark", "compact"] {
            defaults.set((mode == "list" || mode == "compact") ? "list" : "gallery", forKey: "libraryLayout")
            let size = mode == "narrow" || mode == "compact" ? CGSize(width: 960, height: 640) : CGSize(width: 1280, height: 820)
            let root = LibraryView(showGallery: mode != "details" && mode != "narrow", resources: resources)
                .environmentObject(store).defaultAppStorage(defaults).tint(LibraryTheme.berry)
                .frame(width: size.width, height: size.height)
            let file = URL(fileURLWithPath: destination)
            let output = mode == "gallery" ? file : file.deletingPathExtension().appendingPathExtension(mode + ".png")
            try await render(root, size: size, dark: mode == "dark", output: output)
        }
        let file = URL(fileURLWithPath: destination).deletingPathExtension()
        let prepared = try ArtworkLibrary.prepare(project.appendingPathComponent("Resources/TartMascot.png"))
        store.preferences = try store.artworkLibrary.replacing(name: names[0], in: store.preferences,
            choice: .custom, image: prepared, fit: true, save: { _ in })
        for (name, dark) in [("artwork", false), ("artwork-dark", true)] {
            let picker = ArtworkPicker(vm: vms[0], preferences: store.preferences.machines[names[0]])
                .environmentObject(store).tint(LibraryTheme.berry).background(LibraryBackdrop())
            let size = NSHostingView(rootView: picker).fittingSize
            try await render(picker, size: size, dark: dark, output: file.appendingPathExtension(name + ".png"))
        }
        for layout in ["gallery", "list"] {
            defaults.set(layout, forKey: "libraryLayout")
            let root = LibraryView(resources: resources).environmentObject(store).defaultAppStorage(defaults)
                .tint(LibraryTheme.berry).frame(width: 1280, height: 820)
            try await render(root, size: CGSize(width: 1280, height: 820), dark: false,
                             output: file.appendingPathExtension("custom-\(layout).png"))
        }
        for emulate in [false, true] {
            let sheet = CreateVMSheet(emulate: emulate).environmentObject(store).tint(LibraryTheme.berry)
            try await render(sheet, size: CGSize(width: 680, height: 590), dark: emulate,
                             output: file.appendingPathExtension(emulate ? "modes.png" : "virtualize.png"))
        }
        let pc = EmulatedPC(name: "Fedora Workstation")
        let guest = VM(Source: "qemu", Name: pc.name, Disk: 64, Size: 1, Accessed: "", Running: false, State: "Stopped", pcID: pc.id)
        store.pcs[pc.key] = pc
        store.operatingSystems[pc.key] = "linux"
        let detail = PCDetailView(vm: guest, pc: pc, stop: {}) { Text("Rename…") }
            .environmentObject(store).tint(LibraryTheme.berry)
        try await render(detail, size: CGSize(width: 720, height: 590), dark: false,
                         output: file.appendingPathExtension("pc.png"))
        let clone = CloneVMSheet(sourceVM: vms[0], preferStacked: true)
            .environmentObject(store).tint(LibraryTheme.berry)
            .frame(width: 590, height: 500).background(LibraryBackdrop())
        try await render(clone, size: CGSize(width: 590, height: 500), dark: false,
                         output: URL(fileURLWithPath: destination).deletingPathExtension().appendingPathExtension("clone.png"))
    }

    @MainActor
    private func render(_ content: some View, size: CGSize, dark: Bool, output: URL) async throws {
        let view = NSHostingView(rootView: content)
        view.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 350_000_000)
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
        window.contentView = nil
    }
}
