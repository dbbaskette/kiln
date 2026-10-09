import Foundation
import XCTest
@testable import TartLibrary

@MainActor
final class RefreshCoalescerTests: XCTestCase {
    func testRequestsDuringAPassCollapseIntoOneFollowUpPass() {
        var started = 0
        var finish: [() -> Void] = []
        let coalescer = RefreshCoalescer { done in
            started += 1
            finish.append(done)
        }

        coalescer.request()
        coalescer.request()
        coalescer.request()
        XCTAssertEqual(started, 1, "A pass in flight must not start a second one.")

        finish.popLast()?()
        XCTAssertEqual(started, 2, "A request made mid-pass must not be dropped.")
        XCTAssertFalse(coalescer.isIdle)

        finish.popLast()?()
        XCTAssertEqual(started, 2, "Several mid-pass requests need only one follow-up.")
        XCTAssertTrue(coalescer.isIdle)
    }

    func testEachRequestRunsWhenNoPassIsInFlight() {
        var started = 0
        let coalescer = RefreshCoalescer { done in
            started += 1
            done()
        }

        coalescer.request()
        coalescer.request()
        XCTAssertEqual(started, 2)
        XCTAssertTrue(coalescer.isIdle)
    }
}

final class OperationOutputTests: XCTestCase {
    func testAppendingOutputReportsTheLatestPercentage() {
        var status = OperationStatus(title: "tart push", stage: "Running…")
        status.append(output: "pushing disk… 12%\npushing disk… 47%\n")
        XCTAssertEqual(status.progress, 0.47)
        XCTAssertEqual(status.progressSummary, "47%")
        XCTAssertEqual(status.detail, "pushing disk… 12%\npushing disk… 47%\n")
    }

    func testPercentageSplitAcrossTwoChunksIsReadWhole() {
        var status = OperationStatus(title: "tart pull", stage: "Running…")
        status.append(output: "pulling disk… 4")
        XCTAssertNil(status.progress)
        status.append(output: "5%\n")
        XCTAssertEqual(status.progress, 0.45)
    }

    func testOutputWithoutAPercentageKeepsEarlierProgress() {
        var status = OperationStatus(title: "tart pull", stage: "Running…")
        status.append(output: "pulling disk… 45%\n")
        status.append(output: "verifying layers\n")
        XCTAssertEqual(status.progress, 0.45)
        XCTAssertEqual(status.progressSummary, "45%")
    }

    func testImpossiblePercentageIsIgnored() {
        var status = OperationStatus(title: "tart pull", stage: "Running…")
        status.append(output: "retry budget 250%\n")
        XCTAssertNil(status.progress)
    }

    func testDetailKeepsOnlyTheMostRecentOutput() {
        var status = OperationStatus(title: "tart pull", stage: "Running…")
        status.append(output: String(repeating: "a", count: 9_000))
        status.append(output: "tail")
        XCTAssertEqual(status.detail.count, 8_000)
        XCTAssertTrue(status.detail.hasSuffix("tail"))
    }
}
