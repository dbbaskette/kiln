import Foundation
import XCTest
@testable import TartLibrary

final class RegistryCatalogTests: XCTestCase {
    private final class StubProtocol: URLProtocol {
        static var responses: [String: String] = [:]
        static var headers: [String: [String: String]] = [:]

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let path = request.url?.path ?? ""
            guard let body = Self.responses[path], let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: Self.headers[path]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    func testListsTaggedRegistryImages() async throws {
        StubProtocol.responses = [
            "/v2/_catalog": #"{"repositories":["golden-gate","team/other"]}"#,
            "/v2/golden-gate/tags/list": #"{"name":"golden-gate","tags":["base","v2"]}"#,
            "/v2/golden-gate/manifests/base": #"{"layers":[{"mediaType":"application/vnd.cirruslabs.tart.disk.v2"}]}"#,
            "/v2/golden-gate/manifests/v2": #"{"layers":[{"mediaType":"application/vnd.oci.image.layer.v1.tar+gzip"}]}"#,
            "/v2/team/other/tags/list": #"{"name":"team/other","tags":null}"#
        ]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let images = try await RegistryCatalog.list(session: session)
        XCTAssertEqual(images.map(\.isContainer), [false, true])
        XCTAssertEqual(ImageLibrary.group(cachedVMs: [], registryImages: images).first?.registryTags, ["base"])
        XCTAssertEqual(images.map(\.reference), [
            "localhost:5001/golden-gate:base",
            "localhost:5001/golden-gate:v2"
        ])
    }

    func testReadsImmutableManifestDigestFromHeader() async throws {
        let path = "/v2/tart-library/base/manifests/base"
        let digest = "sha256:" + String(repeating: "a", count: 64)
        StubProtocol.responses = [path: ""]
        StubProtocol.headers = [path: ["Docker-Content-Digest": digest]]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        let image = RegistryImage(repository: "tart-library/base", tag: "base")
        let resolved = try await RegistryCatalog.manifestDigest(for: image, session: session)
        XCTAssertEqual(resolved, digest)
    }
}
