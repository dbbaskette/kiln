import SwiftUI
import XCTest
@testable import Kiln

final class AskKilnTests: XCTestCase {
    func testPipelineIncludesPlacementButOmitsEnvironmentAndCommands() {
        let project = CIProject(id: "demo", name: "Demo", path: "/private/demo", text: """
        {"services":{"db":{"image":"postgres","env":{"PASSWORD":"private"}}},"cache":false,"security":"report",
         "steps":[{"name":"Test","image":"python","run":"private","secrets":["private"]},
                  {"name":"Build","platform":"macos","services":false,"when":"full"}]}
        """)
        let snapshot = KilnQuestion.pipeline(project)
        XCTAssertTrue(snapshot.facts.contains("Service container db · postgres"))
        XCTAssertTrue(snapshot.facts.contains("arm64 python"))
        XCTAssertTrue(snapshot.facts.contains("macos"))
        XCTAssertTrue(snapshot.facts.contains("services enabled: false"))
        XCTAssertTrue(snapshot.facts.contains("Trivy policy: report"))
        XCTAssertTrue(snapshot.facts.contains("cache enabled: false"))
        XCTAssertFalse(snapshot.facts.contains("private"))
    }

    func testFindingOmitsRiskNotesAndTarget() {
        let finding = SecurityReport.Finding(id: "one", rule: "CVE-example", severity: "HIGH",
            target: "/private/foo", package: "test", installed: "1", fixed: "2", change: "new",
            risk: .init(reason: "private", expires: 10))
        let snapshot = KilnQuestion.finding(finding)
        XCTAssertTrue(snapshot.facts.contains("Fixed in: 2"))
        XCTAssertFalse(snapshot.facts.contains("private"))
    }

    func testPodEvidenceKeepsLogArgumentsLocal() {
        let row = PodContainer(uid: "uid", pod: "api", namespace: "default", name: "web", role: "app",
            node: "n", owner: "o", image: "image", digest: "digest", created: "", state: "Waiting",
            message: "Error", ports: [], ready: false, restarts: 4, reason: "OOMKilled", exitCode: 137)
        let event = PodInventory.Event(at: "now", reason: "BackOff", message: "Restarting")
        let snapshot = KilnQuestion.pod(row, events: [event], logArgs: ["private-id", "--previous"])
        XCTAssertTrue(snapshot.facts.contains("OOMKilled 137"))
        XCTAssertTrue(snapshot.facts.contains("BackOff"))
        XCTAssertFalse(snapshot.facts.contains("private-id"))
    }

    @MainActor
    func testAllActionsOpenAtReviewBeforeSending() async {
        for kind in [KilnQuestion.Kind.failure, .pipeline, .pod, .live, .finding] {
            let context = KilnQuestion(kind: kind, subject: "Example", facts: "Synthetic")
            let host = NSHostingView(rootView: AskKilnSheet(context: context))
            XCTAssertEqual(host.fittingSize, CGSize(width: 610, height: 485))
        }
    }
}
