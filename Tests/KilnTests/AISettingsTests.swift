import SwiftUI
import XCTest
@testable import Kiln

final class AISettingsTests: XCTestCase {
    private func settings() throws -> UserDefaults {
        let suite = "AISettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testMigrateExistingProviderOnlyOnce() throws {
        let defaults = try settings()
        defaults.set("claude", forKey: "workspaceChatClient")
        AISettingsKeys.migrate(in: defaults)
        XCTAssertEqual(AIRequestOptions(kind: .live, defaults: defaults).provider, .claude)
        defaults.set("codex", forKey: AISettingsKeys.provider)
        AISettingsKeys.migrate(in: defaults)
        XCTAssertEqual(AIRequestOptions(kind: .live, defaults: defaults).provider, .codex)
    }

    func testQuestionOverridesAndLogScopesDoNotLeak() throws {
        let defaults = try settings()
        AISettingsKeys.migrate(in: defaults)
        var question = AIRequestOptions(kind: .failure, defaults: defaults)
        XCTAssertFalse(question.includeLogs)
        XCTAssertFalse(AIRequestOptions(kind: .pod, defaults: defaults).includeLogs)
        question.provider = .claude
        question.includeLogs = true
        XCTAssertEqual(AIRequestOptions(kind: .pipeline, defaults: defaults).provider, .codex)
        XCTAssertFalse(AIRequestOptions(kind: .failure, defaults: defaults).includeLogs)
        defaults.set(true, forKey: AISettingsKeys.ciLogs)
        XCTAssertTrue(AIRequestOptions(kind: .failure, defaults: defaults).includeLogs)
        XCTAssertFalse(AIRequestOptions(kind: .pod, defaults: defaults).includeLogs)
        defaults.set(true, forKey: AISettingsKeys.podLogs)
        XCTAssertTrue(AIRequestOptions(kind: .pod, defaults: defaults).includeLogs)
        XCTAssertFalse(AIRequestOptions(kind: .finding, defaults: defaults).includeLogs)
    }

    func testDisableSendAfterReviewAndRetainReviewedClient() throws {
        let defaults = try settings()
        defaults.set("claude", forKey: AISettingsKeys.provider)
        let question = AIRequestOptions(kind: .live, defaults: defaults)
        defaults.set("codex", forKey: AISettingsKeys.provider)
        defaults.set(false, forKey: AISettingsKeys.send)
        XCTAssertThrowsError(try question.approvedPayload(prompt: "Reviewed", defaults: defaults))
        defaults.set(true, forKey: AISettingsKeys.send)
        let payload = try question.approvedPayload(prompt: "Reviewed", defaults: defaults)
        XCTAssertEqual(payload["client"] as? String, "claude")
        XCTAssertEqual(payload["prompt"] as? String, "Reviewed")
        XCTAssertEqual(payload["approved"] as? Bool, true)
    }

    func testSubscriptionAndChatSetupAreIndependent() {
        let connected = AIClientStatus.Connection(server: "connected", skills: true)
        XCTAssertTrue(connected.ready)
        XCTAssertFalse(connected.canConnect)
        XCTAssertTrue(AIClientStatus.Connection(server: "connected", skills: false).canConnect)
        XCTAssertFalse(AIClientStatus.Connection(server: "conflict", skills: false).canConnect)
    }

    @MainActor func testNativeSettingsPresentation() async throws {
        _ = NSApplication.shared
        let defaults = try settings()
        defaults.set("claude", forKey: AISettingsKeys.provider)
        let host = NSHostingView(rootView: AISettingsView(preview: true).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        XCTAssertEqual(host.fittingSize, CGSize(width: 610, height: 600))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)
    }
}
