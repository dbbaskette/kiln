import XCTest

@testable import Kiln

final class NetworkTests: XCTestCase {
    let interfaces = [
        MacInterface(name: "en0", address: "192.168.1.8"),
        MacInterface(name: "en5", address: "172.19.5.4"),
        MacInterface(name: "utun4", address: "10.3.2.1"),
        MacInterface(name: "bridge100", address: "192.168.64.1"),
        MacInterface(name: "en2", address: "203.0.113.1"),
        MacInterface(name: "en3", address: "169.254.1.2"),
    ]

    func testLegacyPortsDefaultToMacAndNoInterfaceFallback() throws {
        let old = #"{"id":"21472855-4135-4044-A5FC-CCD18FEE56AD","host":8060,"guest":80}"#
        var port = try JSONDecoder().decode(ContainerPort.self, from: Data(old.utf8))
        XCTAssertEqual(port.scope, .mac)
        XCTAssertEqual(try PortBinding.plan([port], on: interfaces).map(\.id), ["127.0.0.1:8060"])
        port.scope = .lan
        XCTAssertEqual(
            try PortBinding.plan([port], on: interfaces).map(\.address), ["127.0.0.1", "192.168.1.8", "172.19.5.4"])
        XCTAssertThrowsError(try PortBinding.plan([port], on: []))
        port.scope = .interface("utun4")
        XCTAssertEqual(try PortBinding.plan([port], on: interfaces).map(\.address), ["127.0.0.1", "10.3.2.1"])
        XCTAssertThrowsError(try PortBinding.plan([port], on: Array(interfaces.prefix(1))))
        XCTAssertEqual(try JSONDecoder().decode(ContainerPort.self, from: JSONEncoder().encode(port)), port)
        XCTAssertThrowsError(try PortBinding.plan([port, port]))
        XCTAssertThrowsError(try PortBinding.plan([.init(host: 5001, guest: 80)]))
        XCTAssertThrowsError(try PortBinding(address: "0.0.0.0", host: 8000, guest: 80).bindSocket())
    }

    func testTartRulesKeepIndependentSoftnetAndCloneDoesNotPublish() throws {
        var options = try JSONDecoder().decode(VMRunOptions.self, from: Data("{}".utf8))
        XCTAssertEqual(options.forwards, [])
        options.network = .softnet
        options.exposedPorts = "24000:22"
        options.forwards = [.init(host: 24000, guest: 80)]
        XCTAssertThrowsError(try options.arguments(vmName: "demo", shares: []))
        options.forwards = [.init(host: 8080, guest: 80, access: .lan)]
        let args = try options.arguments(vmName: "demo", shares: [])
        XCTAssertEqual(PortBinding.softnetRules(args), "24000:22")
        XCTAssertEqual(PortBinding.softnetRules(["run", "--net-softnet-expose=9000:80"]), "9000:80")
        XCTAssertEqual(VMRunOptions().replacingNetwork(with: options).forwards, options.forwards)
        let clone = VMPreferences(runOptions: options).cloneSettings(
            source: "demo", pinnedImage: nil, includeShares: false)
        XCTAssertEqual(clone.runOptions?.forwards, [])
        XCTAssertEqual(clone.runOptions?.exposedPorts, "")
    }

    func testActiveBindingsWinOverSavedRules() throws {
        var spec = ContainerRecipe.web.spec
        spec.ports[0].scope = .lan
        let bindings = try PortBinding.plan(spec.ports, on: interfaces)
        XCTAssertEqual(ContainerItem(spec: spec, status: .init(phase: .stopped)).published.count, 0)
        XCTAssertEqual(
            ContainerItem(spec: spec, status: .init(phase: .running)).published.map(\.text), ["http://127.0.0.1:8080"])
        let item = ContainerItem(spec: spec, status: .init(phase: .running, bindings: bindings))
        XCTAssertEqual(
            item.published.map(\.text), ["http://127.0.0.1:8080", "http://192.168.1.8:8080", "http://172.19.5.4:8080"])
        XCTAssertEqual(ServiceEndpoint(bindings[1], link: .https).text, "https://192.168.1.8:8080")
        XCTAssertNil(ServiceEndpoint(web: "file:///tmp/no"))
        XCTAssertEqual(ServiceEndpoint(.init(address: "127.0.0.1", host: 1234, guest: 6379)).text, "127.0.0.1:1234")
        XCTAssertEqual(ServiceEndpoint(web: "https://192.168.1.8:8080", guest: 3000)?.binding.guest, 3000)
    }

    func testConflictingPortAndPartialStartupRelease() throws {
        let a = PortBinding(address: "127.0.0.1", host: Int.random(in: 26000...32000), guest: 8080)
        let b = PortBinding(address: "127.0.0.1", host: Int.random(in: 33000...39000), guest: 8080)
        let existing = try b.bindSocket()
        defer { close(existing) }
        XCTAssertThrowsError(try PortBinding.checkAvailable([b]))
        XCTAssertThrowsError(try PortRelay.start([a, b], ip: "192.0.2.77"))
        for _ in 0..<50 {
            if (try? PortBinding.checkAvailable([a])) != nil { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        try PortBinding.checkAvailable([a])
        XCTAssertThrowsError(try PortBinding.checkAvailable([b]))
        XCTAssertThrowsError(try PortRelay.start([a], ip: "127.0.0.1"))
        XCTAssertThrowsError(try PortRelay.start([a], ip: nil))
    }

    func testQEMUForwardParsingAndOffline() throws {
        let parsed = PortBinding.qemuBindings([
            "-nic", "user,model=e1000,hostfwd=tcp:127.0.0.1:3010-:80,hostfwd=tcp:192.168.1.8:3010-:80",
        ])
        XCTAssertEqual(parsed.map(\.id), ["127.0.0.1:3010", "192.168.1.8:3010"])
        var pc = EmulatedPC(name: "demo", network: false)
        pc.forwards = [.init(host: 3010, guest: 80)]
        XCTAssertNotNil(pc.problem)
        pc.network = true
        XCTAssertNil(pc.problem)
    }

    @MainActor func testLiveTartForward() async throws {
        guard let name = ProcessInfo.processInfo.environment["KILN_TEST_TART_CLONE"],
            name.hasPrefix("kiln-network-test-"), !name.contains("/")
        else { throw XCTSkip("Requires a disposable macos-test-suite clone with a test HTTP fixture") }
        let pid = try XCTUnwrap(try VMInventory.runningPID(at: CloneInference.vmRoot.appendingPathComponent(name)))
        let session = VMPortSession()
        defer { session.stop() }
        let binding = PortBinding(address: "127.0.0.1", host: Int.random(in: 32000...35000), guest: 38081)
        session.start(name: name, pid: pid, bridged: false, bindings: [binding]) { error in
            if let error { XCTFail(error) }
        }
        for _ in 0..<150 where session.bindings.isEmpty {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(session.bindings, [binding], session.message)
        let url = try XCTUnwrap(URL(string: "http://" + binding.id))
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "kiln-probe")
    }


    @MainActor func testQRCode() throws {
        XCTAssertNotNil(EndpointActions.qr("http://192.168.1.8:8080"))
    }
}
