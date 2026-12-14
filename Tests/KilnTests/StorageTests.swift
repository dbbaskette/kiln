import XCTest
@testable import Kiln

final class StorageTests: XCTestCase {
    func testForecastRejectsNoise() {
        func point(_ day:Int, _ bytes:Int64) -> StoragePoint {
            .init(date:Date(timeIntervalSince1970: Double(day)*86400),free:bytes,disks:[:],cache:0,runs:0,recovered:0)
        }
        XCTAssertNil(StoragePoint.forecast([point(0,8),point(0,4)],reserve:0))
        XCTAssertNil(StoragePoint.forecast([point(0,8),point(1,9)],reserve:0))
        XCTAssertEqual(StoragePoint.forecast([point(0,8),point(2,4)],reserve:0),2)
        XCTAssertEqual(StoragePoint.forecast([point(0,8),point(2,4)],reserve:1),0)
    }

    func testUseExclusiveAllocationForSavings() {
        XCTAssertEqual(DiskResult(before:0,allocated:4096,after:10,saved:0).potential,0)
        XCTAssertEqual(DiskResult(before:200,allocated:4096,after:10,saved:0).potential,190)
        XCTAssertEqual(DiskFootprint(allocated:4096,exclusive:400,folder:1,inode:2).shared,3696)
        XCTAssertNil(DiskFootprint(allocated:4096,exclusive:nil,folder:1,inode:2).shared)
    }

    @MainActor func testBackgroundCreationDoesNotChangeSelection() async {
        let store = LibraryStore()
        store.selectedID = "local:selected"
        store.beginCreation("new")
        XCTAssertNil(store.operation?.finishedAt)
        store.endCreation(true)
        XCTAssertEqual(store.completedVM,"new")
        XCTAssertNil(store.revealName)
        XCTAssertEqual(store.selectedID,"local:selected")
        XCTAssertEqual(store.operation?.succeeded,true)
        store.beginCreation("failed")
        store.endCreation(false)
        XCTAssertNil(store.completedVM)
        XCTAssertEqual(store.operation?.succeeded,false)
    }
}
