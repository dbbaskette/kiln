import Foundation
import ImageIO
import UniformTypeIdentifiers

struct ArtworkLibrary {
    static let shared = ArtworkLibrary(directory: PreferenceFile.url.deletingLastPathComponent()
        .appendingPathComponent("Artwork", isDirectory: true))
    let directory: URL

    enum ArtworkError: LocalizedError {
        case invalidImage, unavailableVM
        var errorDescription: String? {
            switch self {
            case .invalidImage: return "Choose a readable image such as a PNG, JPEG, HEIC or TIFF."
            case .unavailableVM: return "This VM is no longer in the library."
            }
        }
    }

    // Decode off the main thread. Only the upright, downsampled pixels go into
    // the library. The original path, EXIF fields and GPS metadata stay behind.
    struct Prepared {
        let image: CGImage
        let png: Data
    }

    static func prepare(_ url: URL) throws -> Prepared {
        guard url.isFileURL else { throw ArtworkError.invalidImage }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true,
              let image = thumbnail(url),
              let data = CFDataCreateMutable(nil, 0),
              let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ArtworkError.invalidImage }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw ArtworkError.invalidImage }
        return Prepared(image: image, png: data as Data)
    }

    static func thumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: .image) == true
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1440
        ] as CFDictionary)
    }

    func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("png")
    }

    func removeIfUnused(_ id: UUID?, in library: LibraryPreferences) {
        guard let id, !library.machines.values.contains(where: { $0.artworkID == id }) else { return }
        let url = file(id)
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // Commit the reference only after the new image is safe. Keep the old one
    // until the preferences write succeeds, including when just changing fit.
    func replacing(name: String, in original: LibraryPreferences, choice: ArtworkChoice,
                   image: Prepared?, fit: Bool, save: (LibraryPreferences) throws -> Void) throws -> LibraryPreferences {
        var library = original
        var preferences = library.machines[name] ?? VMPreferences()
        let oldID = preferences.artworkID
        var newID: UUID?
        preferences.artwork = nil
        preferences.artworkFit = nil
        preferences.artworkID = nil
        switch choice {
        case .automatic: break
        case .scene(let scene): preferences.artwork = scene.rawValue
        case .custom:
            if let image {
                let id = UUID()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try image.png.write(to: file(id), options: .atomic)
                newID = id
            }
            guard let id = newID ?? oldID else { throw ArtworkError.invalidImage }
            preferences.artworkID = id
            preferences.artworkFit = fit
        }
        library.machines[name] = preferences
        do { try save(library) }
        catch {
            removeIfUnused(newID, in: original)
            throw error
        }
        removeIfUnused(oldID, in: library)
        return library
    }
}

enum ArtworkChoice: Equatable {
    case automatic
    case scene(GuestArtwork)
    case custom

    init(_ preferences: VMPreferences?) {
        if preferences?.artworkID != nil { self = .custom }
        else if let raw = preferences?.artwork, let scene = GuestArtwork(rawValue: raw) { self = .scene(scene) }
        else { self = .automatic }
    }
}

actor ArtworkCache {
    static let shared = ArtworkCache()
    private let images = NSCache<NSURL, CGImage>()

    init() { images.totalCostLimit = 48 * 1024 * 1024 }

    func load(_ url: URL) -> CGImage? {
        if let image = images.object(forKey: url as NSURL) { return image }
        guard let image = ArtworkLibrary.thumbnail(url) else { return nil }
        images.setObject(image, forKey: url as NSURL, cost: image.bytesPerRow * image.height)
        return image
    }
}
