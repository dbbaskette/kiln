import Foundation

struct RegistryImage: Identifiable, Hashable {
    let repository: String
    let tag: String
    var digest: String? = nil
    var isContainer = false
    var layerBytes: Int64? = nil

    static let host = "localhost:5001"
    static let endpoint = URL(string: "http://127.0.0.1:5001")!

    var reference: String { "\(Self.host)/\(repository):\(tag)" }
    var id: String { reference }
}

enum RegistryCatalog {
    private struct CatalogResponse: Decodable {
        let repositories: [String]
    }

    private struct TagsResponse: Decodable {
        let tags: [String]?
    }

    enum Error: LocalizedError {
        case badResponse(Int)
        case invalidDigest

        var errorDescription: String? {
            switch self {
            case .badResponse(let status): return "Local registry returned HTTP \(status)."
            case .invalidDigest: return "Local registry did not return a valid image digest."
            }
        }
    }

    static func ping(session: URLSession = .shared) async throws {
        let url = URL(string: RegistryImage.endpoint.absoluteString + "/v2/")!
        let (_, response) = try await session.data(from: url)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw Error.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    static func manifestDigest(for image: RegistryImage, session: URLSession = .shared) async throws -> String {
        try await manifestDigest(repository: image.repository, reference: image.tag, session: session)
    }

    static func manifestDigest(repository: String, reference: String, session: URLSession = .shared) async throws -> String {
        let repository = repository.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        guard let encodedReference = reference.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: RegistryImage.endpoint.absoluteString + "/v2/\(repository)/manifests/\(encodedReference)") else {
            throw Error.invalidDigest
        }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.setValue("application/vnd.oci.image.manifest.v1+json", forHTTPHeaderField: "Accept")
        let (_, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw Error.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard let digest = response.value(forHTTPHeaderField: "Docker-Content-Digest"),
              digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
            throw Error.invalidDigest
        }
        return digest
    }

    private struct Manifest: Decodable {
        struct Layer: Decodable { let mediaType: String; let size: Int64? }
        let layers: [Layer]?
        let manifests: [Layer]?
    }

    static func list(session: URLSession = .shared) async throws -> [RegistryImage] {
        let catalog: CatalogResponse = try await get("/v2/_catalog", session: session)
        var images: [RegistryImage] = []
        for repository in catalog.repositories {
            let encoded = repository.split(separator: "/").map {
                String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
            }.joined(separator: "/")
            let response: TagsResponse = try await get("/v2/\(encoded)/tags/list", session: session)
            for tag in response.tags ?? [] {
                guard let name = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                      let url = URL(string: RegistryImage.endpoint.absoluteString + "/v2/\(encoded)/manifests/\(name)") else { continue }
                var request = URLRequest(url: url)
                request.setValue([
                    "application/vnd.oci.image.manifest.v1+json", "application/vnd.oci.image.index.v1+json",
                    "application/vnd.docker.distribution.manifest.v2+json", "application/vnd.docker.distribution.manifest.list.v2+json"
                ].joined(separator: ", "), forHTTPHeaderField: "Accept")
                guard let (data, response) = try? await session.data(for: request),
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else { continue }
                let digest = http.value(forHTTPHeaderField: "Docker-Content-Digest").flatMap {
                    $0.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) == nil ? nil : $0
                }
                let vm = manifest.layers?.contains { $0.mediaType.hasPrefix("application/vnd.cirruslabs.tart.") } == true
                guard vm || manifest.layers != nil || manifest.manifests != nil else { continue }
                var total: Int64? = 0
                for layer in manifest.layers ?? [] {
                    guard let bytes = layer.size, bytes >= 0, let previous = total, bytes <= Int64.max - previous else {
                        total = nil
                        break
                    }
                    total = previous + bytes
                }
                images.append(RegistryImage(repository: repository, tag: tag, digest: digest, isContainer: !vm, layerBytes: total))
            }
        }
        return images.sorted { $0.reference.localizedStandardCompare($1.reference) == .orderedAscending }
    }

    private static func get<T: Decodable>(_ path: String, session: URLSession) async throws -> T {
        let url = URL(string: RegistryImage.endpoint.absoluteString + path)!
        let (data, response) = try await session.data(from: url)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw Error.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
