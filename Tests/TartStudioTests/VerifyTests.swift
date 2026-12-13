import XCTest

@testable import TartStudio

final class VerifyTests: XCTestCase {
    func testNavigationOnly() {
        XCTAssertEqual(StudioPalette.destination(URL(string: "tart-studio://open/verify")!), "verify")
        XCTAssertEqual(StudioPalette.destination(URL(string: "tart-studio://open/data-services")!), "Data services")
        for url in ["tart-studio://run/verify", "tart-studio://open/verify?command=run", "tart-studio://open/delete"] {
            XCTAssertNil(StudioPalette.destination(URL(string: url)!))
        }
    }

    func testChecksOnlyHistory() throws {
        let data = Data(
            #"""
            {"id":"a","project":"b","name":"site","mode":"verify","directory":"/tmp","status":"Passed","started":1,"finished":9,"steps":[],"verification":{
            "author":"human","base":"base","verdict":"checks-only","attempt":1,"proposal":false,"isolated":false,"summary":"","reviewOnly":false,"checks":["tests"],"files":[],"metrics":[{"name":"Test","seconds":0.5}],"visual":[],"findings":[],"omitted":[],"dependencies":[]}}
            """#.utf8)
        let run = try JSONDecoder().decode(CIRun.self, from: data)
        XCTAssertEqual(run.title, "Studio Verify")
        XCTAssertNil(run.verification?.reviewer)
        XCTAssertEqual(run.verification?.metrics.first?.seconds, 0.5)
        XCTAssertFalse(run.active)
        XCTAssertTrue(run.local)
        XCTAssertEqual(ReviewPolicy().trigger, "manual")
        XCTAssertFalse(ReviewPolicy().screenshots)
    }
}
