import XCTest
@testable import Kiln

final class PackageLibraryTests: XCTestCase {
    func testSearchSortAndFindingsUseOnlyDisplayedVersions() throws {
        let data = Data(#"""
        {"storage":{"npm":3300,"Maven":2000},"packages":[
        {"kind":"npm","name":"@org/demo","version":"1.0","bytes":1200,"added":10,"matches":["HIGH · CVE-test"]},
        {"kind":"npm","name":"@org/demo","version":"2.0","bytes":1800,"added":20,"matches":[]},
        {"kind":"Maven","name":"org:demo","version":"1.0","bytes":2000,"added":30,"matches":[]}]}
        """#.utf8)
        let inventory = try JSONDecoder().decode(PackageInventory.self, from: data)
        let groups = inventory.groups(query: "Demo", scope: "All", order: "Largest")
        XCTAssertEqual(groups.map(\.bytes), [3000, 2000])
        XCTAssertEqual(groups.first?.versions.map(\.coordinate), ["@org/demo@2.0", "@org/demo@1.0"])
        XCTAssertEqual(inventory.groups(query: "", scope: "All", order: "Recent").first?.kind, "Maven")
        XCTAssertEqual(inventory.groups(query: "org:demo:1.0", scope: "Maven", order: "Name").count, 1)
        XCTAssertEqual(inventory.groups(query: "cve", scope: "Findings", order: "Name").first?.bytes, 1200)
        XCTAssertTrue(inventory.groups(query: "2.0", scope: "Findings", order: "Recent").isEmpty)
    }

    func testSevenSourcesAndMacStorageAreIndependent() throws {
        let data = Data(#"""
        {"storage":{"pip":0},"enabled":true,"stats":{"pip":{"host":2,"hits":0,"downloads":0,"saved":400}},
        "packages":[{"kind":"pip","name":"wheel","version":"1","bytes":200,"localBytes":200,"added":0,"matches":[]}]}
        """#.utf8)
        let inventory = try JSONDecoder().decode(PackageInventory.self, from: data)
        XCTAssertEqual(inventory.enabled, true)
        XCTAssertEqual(inventory.stats?["pip"]?.saved, 400)
        XCTAssertEqual(inventory.storage["pip"], 0)
        XCTAssertEqual(inventory.groups(query: "wheel==1", scope: "pip", order: "Name").first?.bytes, 200)
        XCTAssertEqual(inventory.packages.first?.localBytes, 200)
        XCTAssertEqual(inventory.groups(query: "pip wheel Mac", scope: "All", order: "Name").count, 1)
        XCTAssertTrue(inventory.groups(query: "pip Kiln", scope: "All", order: "Name").isEmpty)
        XCTAssertEqual(PackageInventory.sources.count, 7)
    }

    func testManagedStorageExcludesTrivyAndTotalsOnlyEligibleBytes() throws {
        let data = Data(#"""
        {"policy":{"days":30,"limitMiB":2048},"scanner":999999,"duplicateNpm":30,"groups":[
        {"id":"shared","bytes":50,"lastUsed":1,"count":2,"eligible":10},
        {"id":"project","bytes":80,"lastUsed":2,"count":3,"eligible":30}]}
        """#.utf8)
        let report = try JSONDecoder().decode(PackageStorageReport.self, from: data)
        XCTAssertEqual(report.total, 130)
        XCTAssertEqual(report.eligible, 40)
        XCTAssertEqual(report.policy.limitMiB, 2048)
    }

    func testSharingIsOptInAndCloneResetsNetworkChoice() throws {
        let original = try JSONDecoder().decode(VMRunOptions.self, from: Data("{}".utf8))
        XCTAssertFalse(original.sharedPackages)
        var network = original
        network.sharedPackages = true
        let base = VMPreferences(runOptions: original.replacingNetwork(with: network))
        XCTAssertEqual(base.cloneSettings(source: "mac", pinnedImage: nil, includeShares: false).runOptions?.sharedPackages, false)
        var spec = ContainerSpec(name: "example", image: "python:3")
        XCTAssertNil(spec.sharedPackages)
        spec.sharedPackages = true
        XCTAssertNil(spec.problem)
        spec.network = false
        XCTAssertNotNil(spec.problem)
        spec.network = true
        spec.mounts = [.init(host: "/tmp", guest: "/kiln-packages/config")]
        XCTAssertNotNil(spec.problem)
    }
}
