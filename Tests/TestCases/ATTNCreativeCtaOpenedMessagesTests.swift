//
//  ATTNCreativeCtaOpenedMessagesTests.swift
//  attentive-ios-sdk Tests
//

import XCTest
import WebKit
@testable import ATTNSDKFramework

/// A navigation action whose request can be set, since `WKNavigationAction` can't be built directly.
private final class StubNavigationAction: WKNavigationAction {
    private let stubRequest: URLRequest
    init(url: URL) {
        stubRequest = URLRequest(url: url)
        super.init()
    }
    override var request: URLRequest { stubRequest }
    override var targetFrame: WKFrameInfo? { nil }
}

final class ATTNCreativeCtaOpenedMessagesTests: XCTestCase {
    private var provider: MockWebViewProvider!
    private var handler: TestWebViewHandler!
    private var statuses: [String] = []

    override func setUp() {
        super.setUp()
        provider = MockWebViewProvider()
        handler = TestWebViewHandler(
            webViewProvider: provider,
            creativeUrlBuilder: MockCreativeUrlProvider(),
            stateManager: ATTNCreativeStateManager(),
            launchTimeoutInterval: 3600
        )
        statuses = []
    }

    override func tearDown() {
        handler = nil
        provider = nil
        super.tearDown()
    }

    private func launch() {
        let setUpExpectation = expectation(description: "web view set up")
        provider.webViewSetupExpectation = setUpExpectation
        handler.launchCreative(parentView: UIView(), creativeId: nil) { [weak self] status in
            self?.statuses.append(status)
        }
        wait(for: [setUpExpectation], timeout: 10)
    }

    private func decidePolicy(for urlString: String) -> WKNavigationActionPolicy? {
        var decision: WKNavigationActionPolicy?
        handler.webView(WKWebView(), decidePolicyFor: StubNavigationAction(url: URL(string: urlString)!)) {
            decision = $0
        }
        return decision
    }

    func testSmsNavigation_reportsCtaOpenedMessagesAndCancelsNavigation() {
        launch()

        let decision = decidePolicy(for: "sms:+15551234567&body=Send%20this%20text")

        XCTAssertEqual(decision, .cancel)
        XCTAssertEqual(statuses, [ATTNCreativeTriggerStatus.ctaOpenedMessages])
    }

    func testRepeatedSmsNavigation_reportsOncePerLaunch() {
        launch()

        _ = decidePolicy(for: "sms:+15551234567")
        _ = decidePolicy(for: "sms:+15551234567")

        XCTAssertEqual(statuses, [ATTNCreativeTriggerStatus.ctaOpenedMessages])
    }

    func testNonSmsNavigation_doesNotReportCtaOpenedMessages() {
        launch()

        _ = decidePolicy(for: "https://creatives.attn.tv/creatives-dynamic/multiPage/index.html")

        XCTAssertFalse(statuses.contains(ATTNCreativeTriggerStatus.ctaOpenedMessages))
    }

    func testCtaOpenedMessages_isReportedBeforeClosed() {
        launch()

        _ = decidePolicy(for: "sms:+15551234567")
        let closed = expectation(description: "closed reported")
        let previousHandler = provider.triggerHandler
        provider.triggerHandler = { status in
            previousHandler?(status)
            if status == ATTNCreativeTriggerStatus.closed { closed.fulfill() }
        }
        handler.closeCreative()
        wait(for: [closed], timeout: 10)

        XCTAssertEqual(statuses, [ATTNCreativeTriggerStatus.ctaOpenedMessages, ATTNCreativeTriggerStatus.closed])
    }

    func testRelaunch_reportsCtaOpenedMessagesAgain() {
        launch()
        _ = decidePolicy(for: "sms:+15551234567")

        let closed = expectation(description: "closed")
        provider.webViewRemovalExpectation = closed
        handler.closeCreative()
        wait(for: [closed], timeout: 10)
        provider.resetExpectations()

        launch()
        _ = decidePolicy(for: "sms:+15551234567")

        XCTAssertEqual(statuses.filter { $0 == ATTNCreativeTriggerStatus.ctaOpenedMessages }.count, 2)
    }
}
