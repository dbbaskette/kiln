import XCTest
import CryptoKit
@testable import Kiln

final class ContainerTests: XCTestCase {
    func testOCIReferences() {
        XCTAssertEqual(ContainerSpec.reference(" alpine "), "docker.io/library/alpine:latest")
        XCTAssertEqual(ContainerSpec.reference("org/tool:v2"), "docker.io/org/tool:v2")
        XCTAssertEqual(ContainerSpec.reference("docker.io/redis"), "docker.io/library/redis:latest")
        XCTAssertEqual(ContainerSpec.reference("localhost:5001/org/app"), "localhost:5001/org/app:latest")
        XCTAssertEqual(ContainerSpec.reference("ghcr.io/apple/tool@sha256:123"), "ghcr.io/apple/tool@sha256:123")
        XCTAssertEqual(ContainerSpec.reference(" "), "")
    }

    func testWorkloadSettings() throws {
        for recipe in [ContainerRecipe.web, .shell, .redis, .valkey] { XCTAssertNil(recipe.spec.problem) }
        var value = ContainerRecipe.web.spec
        value.network = false
        XCTAssertNotNil(value.problem)
        value.network = true
        for port in [0, -1, 65536, 8080, 5001] {
            value.ports = [.init(host: 8080, guest: 80), .init(host: port, guest: 81)]
            XCTAssertNotNil(value.problem)
        }
        value.ports = []
        value.environment = ["FOO=bar=baz", "EMPTY="]
        XCTAssertNil(value.problem)
        value.environment.append("FOO=other")
        XCTAssertNotNil(value.problem)
        value.environment = ["BAD-NAME=1"]
        XCTAssertNotNil(value.problem)
        value.environment = []
        for name in ["", "tart-registry", "../foo", "two words", "-flag"] {
            value.name = name
            XCTAssertNotNil(value.problem)
        }
        value.name = "app"
        value.mounts = [.init(host: "/private/tmp", guest: "/srv")]
        XCTAssertNil(value.problem)
        XCTAssertTrue(value.mounts[0].readOnly)
        for invalid in ["/", "/proc/mem", "/dev", "/sys/net", "relative", "/a/../b", "/a//b"] {
            value.mounts[0].guest = invalid
            XCTAssertNotNil(value.problem)
        }
    }

    func testScriptAndArguments() throws {
        var spec = ContainerRecipe.shell.spec
        spec.command = ["tart", "exec", "hello world", "", "\"", "a\\b", "a'b", "$HOME"]
        XCTAssertEqual(try ArgumentTokenizer.parse(spec.commandText, stripTart: false), spec.command)
        let helper = URL(fileURLWithPath: "/Applications/Pat's Apps/KilnContainers")
        XCTAssertTrue(ContainerRuntime.terminalScript(spec.id, helper: helper).contains("exec '/Applications/Pat'\\''s Apps/KilnContainers' shell '"))
    }

    func testDiskIdentityAndStaleState() throws {
        let paths = ContainerPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        var spec = ContainerRecipe.web.spec
        try paths.save(spec)
        let id = spec.id
        XCTAssertEqual(try paths.read(id), spec)
        XCTAssertEqual(paths.status(id).phase, .stopped)
        let lock = try ContainerLock(paths.lockFile(id))
        XCTAssertThrowsError(try paths.save(spec))
        try JSONEncoder().encode(ContainerStatus(phase: .running)).write(to: paths.statusFile(id))
        XCTAssertEqual(paths.status(id).phase, .running)
        lock.unlock()
        XCTAssertEqual(paths.status(id).phase, .failed)
        try Data().write(to: paths.disk(id))
        XCTAssertEqual(try paths.diskArchitecture(id), .arm64)
        spec.image = "other"
        XCTAssertThrowsError(try paths.save(spec))
        try Data("123456789".utf8).write(to: paths.logfile(id))
        XCTAssertEqual(paths.tail(id, bytes: 4), "6789")
    }

    func testArchitectureSelectionAndDiskProtection() throws {
        typealias Arch = ContainerArchitecture
        XCTAssertEqual(try Arch.automatic.resolve(available: [.amd64, .arm64]), .arm64)
        XCTAssertEqual(try Arch.automatic.resolve(available: [.amd64]), .amd64)
        XCTAssertEqual(try Arch.amd64.resolve(available: [.arm64, .amd64]), .amd64)
        XCTAssertThrowsError(try Arch.arm64.resolve(available: [.amd64]))
        XCTAssertThrowsError(try Arch.amd64.resolve(available: [.arm64]))
        XCTAssertThrowsError(try Arch.automatic.resolve(available: []))
        let paths = ContainerPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        var spec = ContainerRecipe.shell.spec
        try paths.save(spec)
        XCTAssertNil(try paths.read(spec.id).architecture)
        XCTAssertEqual(try paths.read(spec.id).preference, .automatic)
        XCTAssertEqual(ContainerSpec.registry(at: paths.root).preference, .arm64)
        spec.architecture = .amd64
        try paths.save(spec)
        try Data("amd64".utf8).write(to: paths.platformFile(spec.id))
        try Data().write(to: paths.disk(spec.id))
        XCTAssertEqual(try paths.diskArchitecture(spec.id), .amd64)
        spec.memory = 1024
        try paths.save(spec)
        spec.architecture = .arm64
        XCTAssertThrowsError(try paths.save(spec))
        try Data("broken".utf8).write(to: paths.platformFile(spec.id))
        XCTAssertThrowsError(try paths.diskArchitecture(spec.id))
    }

    func testLiveIntelContainer() throws {
        try requireIntegration()
        let paths = ContainerPaths.standard
        var spec = ContainerRecipe.shell.spec
        spec.architecture = .amd64
        spec.network = false
        spec.memory = 512
        spec.command = ["/bin/sh", "-c", """
            set -e
            test "$(cat /etc/apk/arch)" = x86_64
            test "$(od -An -j18 -N2 -tu2 /bin/busybox | tr -d ' ')" = 62
            if [ -f /root/probe ]; then echo restored-intel; else touch /root/probe; echo first-intel; fi
            """]
        let ref = ContainerSpec.reference(spec.image)
        _ = try ContainerRuntime.images(["pull", ref, "automatic"])
        let images = try ContainerRuntime.images(["pull", ref, "amd64"]).filter { $0.reference == ref }
        XCTAssertEqual(Set(images.map(\.architecture)), [.arm64, .amd64])
        XCTAssertEqual(Set(images.map(\.id)).count, 2)
        XCTAssertEqual(Set(images.map(\.digest)).count, 2)
        let intel = try XCTUnwrap(images.first { $0.architecture == .amd64 })
        let pinned = "docker.io/library/alpine@" + intel.digest
        let single = try ContainerRuntime.images(["pull", pinned, "automatic"])
        XCTAssertTrue(single.contains { $0.reference == pinned && $0.architecture == .amd64 })
        _ = try ContainerRuntime.images(["forget", pinned, "amd64"])
        try paths.save(spec)
        defer { _ = try? ContainerRuntime.images(["remove", spec.id.uuidString]) }
        for marker in ["first-intel", "restored-intel"] {
            let process = try ContainerRuntime.start(spec)
            for _ in 0..<200 where process.isRunning { Thread.sleep(forTimeInterval: 0.1) }
            if process.isRunning {
                try ContainerRuntime.stop(spec.id)
                for _ in 0..<100 where process.isRunning { Thread.sleep(forTimeInterval: 0.1) }
                return XCTFail("Intel probe did not finish")
            }
            XCTAssertEqual(process.terminationStatus, 0, paths.tail(spec.id))
            XCTAssertEqual(paths.status(spec.id).exit, 0, paths.tail(spec.id))
            XCTAssertTrue(paths.tail(spec.id).contains(marker), paths.tail(spec.id))
            XCTAssertEqual(try paths.diskArchitecture(spec.id), .amd64)
            if marker == "first-intel" {
                let remaining = try ContainerRuntime.images(["forget", ref, "amd64"]).filter { $0.reference == ref }
                XCTAssertEqual(remaining.map(\.architecture), [.arm64])
            }
        }
    }

    private func requireIntegration() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["TART_TEST_CONTAINERS"] == "1",
              let home = env["TART_CONTAINER_HOME"], home.hasPrefix("/private/tmp/tart-"),
              let resolved = realpath(home, nil) else {
            throw XCTSkip("Needs a signed helper and a disposable TART_CONTAINER_HOME under /private/tmp/tart-")
        }
        defer { free(resolved) }
        guard String(cString: resolved).hasPrefix("/private/tmp/tart-") else { throw ContainerIssue("Unexpected test root") }
        if let problem = ContainerRuntime.problem { throw ContainerIssue(problem) }
    }

    func testLiveNetworkAccess() throws {
        guard ProcessInfo.processInfo.environment["KILN_TEST_LAN"] == "1" else {
            throw XCTSkip("Requires explicit permission to publish a disposable fixture on the LAN")
        }
        try requireIntegration()
        let paths = ContainerPaths.standard
        let iface = try XCTUnwrap(MacInterface.current().first(where: \.lan))
        let base = Int.random(in: 24000...30000)
        var server = ContainerSpec(name: "network-probe", image: "python:3.13-bookworm")
        server.command = ["python", "-u", "-c", """
            from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
            class Handler(BaseHTTPRequestHandler):
                def do_GET(self):
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(b'kiln-probe')
            ThreadingHTTPServer(('0.0.0.0', 8080), Handler).serve_forever()
            """]
        server.ports = [
            .init(host: base, guest: 8080),
            .init(host: base + 1, guest: 8080, access: .lan),
            .init(host: base + 2, guest: 8080, access: .interface(iface.name)),
        ]
        func run(_ spec: ContainerSpec, check: (Process) throws -> Void) throws {
            try paths.save(spec)
            defer { _ = try? ContainerRuntime.images(["remove", spec.id.uuidString]) }
            let process = try ContainerRuntime.start(spec)
            defer {
                if process.isRunning { try? ContainerRuntime.stop(spec.id) }
                for _ in 0..<200 where process.isRunning { Thread.sleep(forTimeInterval: 0.1) }
                XCTAssertFalse(process.isRunning)
            }
            try check(process)
        }
        func probe(_ ip: String, _ port: Int) throws -> Bool {
            let curl = Process()
            curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            curl.arguments = ["--noproxy", "*", "--max-time", "2", "-fs", "http://\(ip):\(port)/"]
            let pipe = Pipe()
            curl.standardOutput = pipe
            try curl.run()
            let body = pipe.fileHandleForReading.readDataToEndOfFile()
            curl.waitUntilExit()
            return curl.terminationStatus == 0 && body == Data("kiln-probe".utf8)
        }
        try run(server) { process in
            for _ in 0..<300 where process.isRunning {
                if paths.status(server.id).phase == .running, try probe("127.0.0.1", base) { break }
                Thread.sleep(forTimeInterval: 0.1)
            }
            let bound = try XCTUnwrap(paths.status(server.id).bindings, paths.tail(server.id))
            XCTAssertEqual(bound, try PortBinding.plan(server.ports))
            for offset in 0...2 {
                XCTAssertTrue(try probe("127.0.0.1", base + offset), paths.tail(server.id))
                XCTAssertEqual(try probe(iface.address, base + offset), offset != 0)
            }
            XCTAssertThrowsError(try PortBinding.checkAvailable(PortBinding.plan(server.ports)))
            var client = ContainerSpec(name: "network-client", image: server.image)
            client.command = ["python", "-u", "-c", """
                import http.client, socket
                host = '\(iface.address)'
                for port in [\(base + 1), \(base + 2)]:
                    conn = http.client.HTTPConnection(host, port, timeout=4)
                    conn.request("GET", "/")
                    assert conn.getresponse().read() == b'kiln-probe'
                    conn.close()
                try:
                    socket.create_connection((host, \(base)), timeout=3).close()
                    raise AssertionError('private port accepted guest connection')
                except OSError:
                    print("network-probe-passed")
                """]
            try run(client) { clientProcess in
                for _ in 0..<300 where clientProcess.isRunning { Thread.sleep(forTimeInterval: 0.1) }
                XCTAssertTrue(paths.tail(client.id).contains("network-probe-passed"), paths.tail(client.id))
            }
        }
        try PortBinding.checkAvailable(PortBinding.plan(server.ports))
    }


    func testLiveWebAndStorage() throws {
        try requireIntegration()
        let paths = ContainerPaths.standard
        var spec = ContainerRecipe.web.spec
        spec.ports = [.init(host: 18327, guest: 80)]
        let site = paths.root.appendingPathComponent(UUID().uuidString)
        try ContainerPaths.makeFolder(site)
        defer { try? FileManager.default.removeItem(at: site) }
        let payload = Data("hello \(spec.id)".utf8)
        let index = site.appendingPathComponent("index.html")
        try payload.write(to: index)
        spec.mounts = [.init(host: site.path, guest: "/usr/share/nginx/html")]
        let tags = try ContainerRuntime.tags("alpine")
        XCTAssertTrue(tags.contains("docker.io/library/alpine:3.22"))
        let list = try ContainerRuntime.images(["pull", spec.image])
        let ref = ContainerSpec.reference(spec.image)
        XCTAssertTrue(list.contains { $0.reference == ref && $0.bytes > 0 })
        try paths.save(spec)
        defer {
            if FileManager.default.fileExists(atPath: paths.config(spec.id).path) {
                _ = try? ContainerRuntime.images(["remove", spec.id.uuidString])
            }
        }
        for turn in 0..<2 {
            if turn == 1 {
                let updated = try ContainerRuntime.images(["forget", ref])
                XCTAssertFalse(updated.contains { $0.reference == ref })
            }
            let process = try ContainerRuntime.start(spec)
            defer {
                try? ContainerRuntime.stop(spec.id)
                for _ in 0..<150 where process.isRunning { Thread.sleep(forTimeInterval: 0.1) }
                XCTAssertFalse(process.isRunning)
            }
            var loaded: Data?
            for _ in 0..<300 where process.isRunning {
                if paths.status(spec.id).phase == .running,
                   let data = try? Data(contentsOf: URL(string: "http://127.0.0.1:18327/")!) {
                    loaded = data
                    break
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            XCTAssertEqual(loaded, payload, paths.tail(spec.id))
        }
        XCTAssertTrue(paths.tail(spec.id).contains("GET /"))
        _ = try ContainerRuntime.images(["remove", spec.id.uuidString])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.folder(spec.id).path))
        XCTAssertEqual(try Data(contentsOf: index), payload)
    }

    func testLiveRegistryRoundTrip() async throws {
        try requireIntegration()
        let proxy = RegistryProxy()
        try proxy.start(socketPath: NativeRegistry.socketPath)
        defer { proxy.stop(); _ = NativeRegistry.stop() }
        let status = NativeRegistry.start()
        guard status.state == .running else { throw ContainerIssue(status.message ?? "Registry did not start") }
        let base = URL(string: "http://127.0.0.1:5001/v2/")!
        var ready = false
        for _ in 0..<50 {
            if let response = try? await URLSession.shared.data(from: base).1 as? HTTPURLResponse, response.statusCode == 200 {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(ready)
        let bytes = Data(#"{"architecture":"arm64","os":"linux","config":{"Cmd":["/bin/true"]},"rootfs":{"type":"layers","diff_ids":[]}}"#.utf8)
        let digest = "sha256:" + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        var post = URLRequest(url: base.appendingPathComponent("probe/blobs/uploads/"))
        post.httpMethod = "POST"
        let response = try await URLSession.shared.data(for: post).1 as? HTTPURLResponse
        XCTAssertEqual(response?.statusCode, 202)
        let location = try XCTUnwrap(response?.value(forHTTPHeaderField: "Location"))
        var upload = try XCTUnwrap(URLComponents(string: location))
        XCTAssertEqual(upload.host, "localhost")
        guard upload.host == "localhost", upload.port == 5001 else { throw ContainerIssue("Unexpected upload URL") }
        upload.host = "127.0.0.1"
        upload.queryItems = (upload.queryItems ?? []) + [URLQueryItem(name: "digest", value: digest)]
        var put = URLRequest(url: try XCTUnwrap(upload.url))
        put.httpMethod = "PUT"
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let saved = try await URLSession.shared.upload(for: put, from: bytes).1 as? HTTPURLResponse
        XCTAssertEqual(saved?.statusCode, 201)
        let downloaded = try await URLSession.shared.data(from: base.appendingPathComponent("probe/blobs/" + digest)).0
        XCTAssertEqual(downloaded, bytes)
        let type = "application/vnd.oci.image.manifest.v1+json"
        var manifest = URLRequest(url: base.appendingPathComponent("probe/manifests/test"))
        manifest.httpMethod = "PUT"
        manifest.setValue(type, forHTTPHeaderField: "Content-Type")
        manifest.httpBody = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 2, "mediaType": type, "layers": [],
            "config": ["mediaType": "application/vnd.oci.image.config.v1+json", "digest": digest, "size": bytes.count]
        ])
        let published = try await URLSession.shared.data(for: manifest).1 as? HTTPURLResponse
        XCTAssertEqual(published?.statusCode, 201)
        let images = try await RegistryCatalog.list()
        let ref = "localhost:5001/probe:test"
        XCTAssertTrue(images.contains { $0.isContainer && $0.reference == ref })
        let local = try ContainerRuntime.images(["pull", ref])
        XCTAssertTrue(local.contains { $0.reference == ref })
        _ = try ContainerRuntime.images(["forget", ref])
        XCTAssertEqual(NativeRegistry.stop().state, .stopped)
    }
}

extension ContainerTests {
    @MainActor
    func testLiveGoldenPublication() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["KILN_LIVE_PUBLICATION"] == "1", let path = env["TART_HOME"],
              path.range(of: #"^/private/tmp/kiln-snapshots-[A-Za-z0-9]+/pubvm$"#, options: .regularExpression) != nil,
              let resolved = realpath(path, nil) else { throw XCTSkip("Requires a disposable publication lab") }
        defer { free(resolved) }
        guard String(cString: resolved) == path else { throw XCTSkip("Expected a private test directory") }
        try requireIntegration()
        let name = "Golden Lab " + UUID().uuidString.prefix(6)
        let result = TartProcess.run(["create", name, "--linux", "--disk-size", "1"])
        guard result.succeeded else { XCTFail(result.output); return }
        defer {
            _ = NativeRegistry.stop()
            XCTAssertTrue(TartProcess.run(["delete", name]).succeeded)
        }
        let vm = try XCTUnwrap(VMInventory.loadLocal().machines.first { $0.Name == name })
        let store = LibraryStore(writePreferences: { _ in })
        store.preferences = LibraryPreferences()
        store.machines = [vm]
        let vault = store.goldenVault
        store.golden = try vault.promote(vm, identity: XCTUnwrap(LibraryStore.identity(name)),
                                          details: VMInventory.details(name: name), parent: nil, note: "")
        let version = try XCTUnwrap(store.golden.image(name))
        let plan = try LocalPublication(LocalPublication.suggested(name, version: version.version))
        let pin = try await store.publish(vm, plan: plan)
        print("Published " + pin)
        XCTAssertTrue(vault.isIntact(version))
        for _ in 0..<100 {
            if !store.refreshingRegistry && store.libraryImages.contains(where: { $0.id == pin }) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let shelf = VMImageShelf(catalog: store.golden, preferences: store.preferences, images: store.libraryImages)
        XCTAssertEqual(shelf.copies[version.id]?.first?.id, pin)
        XCTAssertTrue(shelf.separate.isEmpty)
        XCTAssertFalse(store.libraryImages.contains(where: \.isCached))
        do {
            _ = try await store.publish(vm, plan: plan)
            XCTFail("An existing tag must be preserved.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("already exists"), error.localizedDescription) }
    }
}
