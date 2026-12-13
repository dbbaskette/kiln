import XCTest
@testable import TartStudio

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
}
