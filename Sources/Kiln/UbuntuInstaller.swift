import CryptoKit
import Foundation

enum UbuntuEdition: String, CaseIterable {
    case desktop = "Desktop"
    case server = "Server"

    var slug: String { self == .desktop ? "desktop" : "live-server" }
    var website: URL {
        URL(string: self == .desktop ? "https://ubuntu.com/download/desktop" : "https://ubuntu.com/download/server/arm")!
    }
}

struct UbuntuRelease: Equatable, Hashable {
    let version: String
    let lts: Bool

    var series: String { version.split(separator: ".").prefix(2).joined(separator: ".") }
    var directory: URL {
        URL(string: "https://cdimage.ubuntu.com/ubuntu/releases/\(series)/release/")!
    }

    // Use only supported production releases. Never follow URLs or filenames from the feed.
    static func choices(_ feed: String) throws -> [Self] {
        let releases = feed.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n").compactMap { entry -> Self? in
                let lines = entry.split(separator: "\n")
                guard lines.contains("Supported: 1"),
                      let line = lines.first(where: { $0.hasPrefix("Version: ") }) else { return nil }
                let value = String(line.dropFirst("Version: ".count))
                guard value.range(of: #"^[0-9]{2}\.(04|10)(\.[0-9]+)?( LTS)?$"#, options: .regularExpression) != nil else { return nil }
                return Self(version: String(value.prefix { $0 != " " }), lts: value.hasSuffix(" LTS"))
            }.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        guard let latest = releases.first else { throw ContainerIssue("Canonical did not list a supported Ubuntu release.") }
        if !latest.lts, let lts = releases.first(where: \.lts) { return [latest, lts] }
        return [latest]
    }

    func image(_ edition: UbuntuEdition) -> URL {
        directory.appendingPathComponent("ubuntu-\(version)-\(edition.slug)-arm64.iso")
    }

    func checksum(_ edition: UbuntuEdition, manifest: String) throws -> String {
        let name = image(edition).lastPathComponent
        for line in manifest.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[1] == name || parts[1] == "*" + name,
                  parts[0].count == 64, parts[0].allSatisfy(\.isHexDigit) else { continue }
            return parts[0].lowercased()
        }
        throw ContainerIssue("Canonical hasn’t published a checksum for \(name). Try another release.")
    }
}

struct UbuntuInstaller: Equatable {
    let release: UbuntuRelease
    let edition: UbuntuEdition
    var url: URL { release.image(edition) }
    var title: String { "Ubuntu \(edition.rawValue) \(release.version)" }
    static var downloads: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    }

    private static func text(_ url: URL, session: URLSession) async throws -> String {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await session.data(for: request)
        guard accepts(response, for: url), let text = String(data: data, encoding: .utf8) else {
            throw ContainerIssue("Couldn’t read Canonical’s release information. Try again or choose a local ISO.")
        }
        return text
    }

    static func accepts(_ response: URLResponse, for url: URL) -> Bool {
        (response as? HTTPURLResponse)?.statusCode == 200 && response.url == url
    }

    static func releases(session: URLSession = .shared) async throws -> [UbuntuRelease] {
        let feed = try await text(URL(string: "https://changelogs.ubuntu.com/meta-release")!, session: session)
        return try UbuntuRelease.choices(feed)
    }

    enum Stage: Equatable {
        case checking, downloading(Int), verifying
        var label: String {
            switch self {
            case .checking: return "Checking Canonical’s checksum…"
            case .downloading(let percent): return percent < 0 ? "Downloading…" : "Downloading \(percent)%"
            case .verifying: return "Verifying SHA-256…"
            }
        }
    }

    func fetch(to folder: URL, session: URLSession = .shared,
               progress: @escaping @Sendable (Stage) -> Void) async throws -> URL {
        try await verified(to: folder, session: session, progress: progress).file
    }

    func verified(to folder: URL, session: URLSession = .shared,
                  progress: @escaping @Sendable (Stage) -> Void) async throws -> (file: URL, checksum: String) {
        let manifest = try await Self.text(release.directory.appendingPathComponent("SHA256SUMS"), session: session)
        let expected = try release.checksum(edition, manifest: manifest)
        let result = try await obtain(in: folder, checksum: expected, progress: progress) {
            progress(.downloading(-1))
            let (file, response) = try await session.download(from: url, delegate: TransferProgress(progress))
            guard Self.accepts(response, for: url) else {
                try? FileManager.default.removeItem(at: file)
                throw ContainerIssue("Canonical didn’t return the requested ISO. Refresh the release list and retry.")
            }
            return file
        }
        return (result, expected)
    }

    // URLSession supplies a private temporary file. Only publish a complete verified ISO.
    func obtain(in folder: URL, checksum: String, progress: (Stage) -> Void,
                download: () async throws -> URL) async throws -> URL {
        let fm = FileManager.default
        let target = folder.appendingPathComponent(url.lastPathComponent)
        try Task.checkCancellation()
        let existing = fm.fileExists(atPath: target.path)
        let file = existing ? target : try await download()
        defer { if !existing { try? fm.removeItem(at: file) } }
        progress(.verifying)
        let attrs = try fm.attributesOfItem(atPath: file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else {
            throw ContainerIssue("Expected a regular ISO file. Check \(target.path).")
        }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let data = try input.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let final = try fm.attributesOfItem(atPath: file.path)
        guard digest == checksum, attrs[.systemFileNumber] as? NSNumber == final[.systemFileNumber] as? NSNumber,
              attrs[.modificationDate] as? Date == final[.modificationDate] as? Date else {
            throw ContainerIssue(existing
                ? "\(target.lastPathComponent) failed verification. Move it out of Downloads to retry. Kiln left it unchanged."
                : "The ISO failed SHA-256 verification. The temporary download was discarded.")
        }
        try Task.checkCancellation()
        if !existing { try fm.moveItem(at: file, to: target) }
        return target
    }
}

// The async URLSession download API owns the download delegate. Observe its
// task counters at a bounded rate instead of updating SwiftUI for every packet.
private final class TransferProgress: NSObject, URLSessionTaskDelegate {
    private let report: @Sendable (UbuntuInstaller.Stage) -> Void
    init(_ report: @escaping @Sendable (UbuntuInstaller.Stage) -> Void) { self.report = report }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        Task { [report] in
            var last = -1
            while task.state != .completed && task.state != .canceling {
                try? await Task.sleep(nanoseconds: 300_000_000)
                let total = task.countOfBytesExpectedToReceive
                guard total > 0, task.state == .running else { continue }
                let percent = min(100, Int(100 * Double(task.countOfBytesReceived) / Double(total)))
                if percent != last { last = percent; report(.downloading(percent)) }
            }
        }
    }
}

@MainActor
final class UbuntuDownloads: ObservableObject {
    @Published private(set) var releases: [UbuntuRelease] = []
    @Published private(set) var catalogError: String?
    @Published private(set) var current: UbuntuInstaller?
    @Published private(set) var stage: UbuntuInstaller.Stage?
    @Published private(set) var problem: String?
    @Published private(set) var ready: URL?
    private var refreshed: Date?
    private var loading = false
    private var transfer: Task<Void, Never>?
    private var requestID = UUID()
    let folder: URL

    init(folder: URL = UbuntuInstaller.downloads) { self.folder = folder }

    func refresh() async {
        guard !loading, refreshed.map({ Date().timeIntervalSince($0) > 3600 }) ?? true else { return }
        loading = true
        defer { loading = false }
        catalogError = nil
        do {
            releases = try await UbuntuInstaller.releases()
            refreshed = Date()
        } catch {
            catalogError = "Couldn’t check Ubuntu releases."
        }
    }

    func destination(_ installer: UbuntuInstaller) -> URL {
        folder.appendingPathComponent(installer.url.lastPathComponent)
    }

    func start(_ installer: UbuntuInstaller, completion: @escaping (URL?) -> Void = { _ in }) {
        guard transfer == nil else { return }
        let id = UUID()
        requestID = id
        current = installer
        ready = nil
        problem = nil
        stage = .checking
        transfer = Task { [self] in
            defer {
                transfer = nil
                stage = nil
                completion(ready)
            }
            do {
                let file = try await installer.fetch(to: folder) { status in
                    Task { @MainActor [weak self] in
                        guard let self, self.requestID == id, self.stage != nil, self.stage != .verifying else { return }
                        self.stage = status
                    }
                }
                ready = file
                JobNotice.send(installer.title, success: true)
            } catch {
                if Task.isCancelled { current = nil; return }
                problem = error.localizedDescription
                JobNotice.send(installer.title, success: false)
            }
        }
    }

    func cancel() { transfer?.cancel() }
}
