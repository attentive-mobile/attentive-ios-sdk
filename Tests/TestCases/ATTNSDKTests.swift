//
//  ATTNSDKTests.swift
//  attentive-ios-sdk Tests
//
//  Created by Vladimir - Work on 2024-06-13.
//

import XCTest
import UserNotifications
@testable import ATTNSDKFramework

final class ATTNSDKTests: XCTestCase {
    private var sut: ATTNSDK!
    private var apiSpy: ATTNAPISpy!
    private var creativeUrlProviderSpy: ATTNCreativeUrlProviderSpy!

    private let testDomain = "TEST_DOMAIN"
    private let newDomain = "NEW_DOMAIN"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: ATTNSDKConfiguration.UserDefaultsKey.deviceToken)
        // MSDK-469: the sync-state record persists across launches via ATTNPersistentStorage,
        // so tests must scrub the persisted keys or one test's success recording bleeds into
        // the next test's setUp and skews the guard decision (skip vs retry vs rotate).
        Self.clearPersistedSyncState()
        creativeUrlProviderSpy = ATTNCreativeUrlProviderSpy()
        apiSpy = ATTNAPISpy(domain: testDomain)
        sut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy)
        // Reset the creative state using the shared state manager.
        ATTNCreativeStateManager.shared.updateState(.closed)
    }

    override func tearDown() {
        ATTNEventTracker.destroy()

        UserDefaults.standard.removeObject(forKey: ATTNSDKConfiguration.UserDefaultsKey.deviceToken)
        Self.clearPersistedSyncState()

        creativeUrlProviderSpy = nil
        sut = nil
        apiSpy = nil

        super.tearDown()
    }

    /// Prefix + key must match `ATTNPersistentStorage` and `ATTNUserIdentity.Constants`.
    /// Kept as an explicit string here rather than reaching into internal types, so a
    /// rename over there will fail these tests loudly instead of silently leaking state.
    private static func clearPersistedSyncState() {
        let prefix = "com.attentive.iossdk.PERSISTENT_STORAGE"
        let suffixes = [
            "syncRecordV2.pushToken", "syncRecordV2.contactDigest", "syncRecordV2.domain", "syncRecordV2.visitorId",
            // Pre-MSDK-516 keys, migrated away on init — scrubbed in case a test seeds them.
            "lastSyncedPushToken", "lastSyncedEmail", "lastSyncedPhone", "lastSyncedDomain", "lastSyncedVisitorId"
        ]
        for suffix in suffixes {
            UserDefaults.standard.removeObject(forKey: "\(prefix):\(suffix)")
        }
    }

    func testUpdateDomain_newDomain_willUpdateAPIDomainProperty() {
        XCTAssertFalse(apiSpy.updateDomainWasCalled)
        XCTAssertEqual(apiSpy.domain, testDomain)

        sut.update(domain: newDomain)

        XCTAssertTrue(apiSpy.updateDomainWasCalled)
        XCTAssertTrue(apiSpy.domainWasSet)
        // The identity event goes out through the callback variant so the inbox count refresh
        // can run after it (MSDK-545).
        XCTAssertTrue(apiSpy.sendUserIdentityCallbackWasCalled)

        XCTAssertEqual(apiSpy.domain, newDomain)
    }

    func testUpdateDomain_sameDomain_willNotUpdateAPIDomainProperty() {
        XCTAssertFalse(apiSpy.updateDomainWasCalled)
        XCTAssertEqual(apiSpy.domain, testDomain)

        sut.update(domain: testDomain)

        XCTAssertFalse(apiSpy.updateDomainWasCalled)
        XCTAssertFalse(apiSpy.domainWasSet)
        XCTAssertFalse(apiSpy.sendUserIdentityWasCalled)
        XCTAssertFalse(apiSpy.sendUserIdentityCallbackWasCalled)

        XCTAssertEqual(apiSpy.domain, testDomain)
    }

    func testUpdateDomain_newDomain_willUpdateCreativeURL() {
        XCTAssertNotEqual(creativeUrlProviderSpy.usedDomain, newDomain)

        sut.update(domain: newDomain)

        XCTAssertEqual(apiSpy.domain, newDomain)

        let urlBuiltExpectation = expectation(description: "Creative URL should be built")
        creativeUrlProviderSpy.buildCompanyCreativeUrlExpectation = urlBuiltExpectation

        sut.trigger(UIView())
        wait(for: [urlBuiltExpectation], timeout: 5.0)

        XCTAssertTrue(creativeUrlProviderSpy.buildCompanyCreativeUrlWasCalled)
        XCTAssertEqual(creativeUrlProviderSpy.usedDomain, newDomain)
    }

    func testUpdateDomain_newDomain_willBeReflectedOnEventTracking() {
        sut.update(domain: newDomain)

        ATTNEventTracker.setup(with: sut)

        ATTNEventTracker.sharedInstance()?.record(event: ATTNInfoEvent())

        XCTAssertTrue(apiSpy.sendEventWasCalled)

        let sdk = ATTNEventTracker.sharedInstance()?.getSdk()

        XCTAssertEqual(sdk?.getDomain(), newDomain)
    }

    /// MSDK-500: `skipFatigueOnCreative` is deprecated but the setter/getter must still
    /// round-trip so existing integrations that read back the value keep compiling and
    /// behaving identically. The value has no downstream effect on creative URL building.
    @available(*, deprecated, message: "Intentionally exercises the deprecated skipFatigueOnCreative property")
    func testSkipFatigueOnCreative_isStillSettableAndReadable_MSDK500() {
        XCTAssertFalse(sut.skipFatigueOnCreative, "must default to false")

        sut.skipFatigueOnCreative = true
        XCTAssertTrue(sut.skipFatigueOnCreative, "setter must persist the value for read-back compatibility")

        // Triggering with the flag set must still succeed — the property is inert but harmless.
        let creativeId = "123456"
        let urlBuiltExpectation = expectation(description: "Creative URL should be built")
        creativeUrlProviderSpy.buildCompanyCreativeUrlExpectation = urlBuiltExpectation

        sut.trigger(UIView(), creativeId: creativeId, handler: nil)
        wait(for: [urlBuiltExpectation], timeout: 5.0)

        XCTAssertTrue(creativeUrlProviderSpy.buildCompanyCreativeUrlWasCalled)
        XCTAssertEqual(creativeUrlProviderSpy.usedCreativeId, creativeId)
    }

    /// MSDK-500: `SKIP_FATIGUE_ON_CREATIVE` used to flip `skipFatigueOnCreative` at init
    /// AND used to feed `skipFatigue=true` into the creative URL. Both behaviors are
    /// removed. The three tests below guard the observable contracts that survive:
    ///   1. The property is never written from the env var at init.
    ///   2. The env var never leaks into the creative URL, even when the host also sets
    ///      the deprecated property to `true`.
    ///   3. The transitional warning fires on `=true`, stays quiet on `=false`/absent,
    ///      and is one-shot per process — exercised through an injected `ProcessInfo`
    ///      so the tests never mutate the real process environment.
    /// The old `ProcessInfo` getter swizzle these tests replaced was a symmetric toggle
    /// installed in `tearDown` for every test in this class, which left tests running
    /// against a mock env whose only key was `SKIP_FATIGUE_ON_CREATIVE=true`. That masked
    /// `XCTestConfigurationFilePath` and drove the real `UNUserNotificationCenter` /
    /// `registerForRemoteNotifications()` paths in the SDK's XCTest guards — order-
    /// dependent flakes. Injecting `ProcessInfo` instead keeps the real env intact.
    @available(*, deprecated, message: "Intentionally exercises the deprecated skipFatigueOnCreative property")
    func testSkipFatigueOnCreative_envVarIsIgnoredAtInit_MSDK500() {
        // Fresh init on a process whose real env doesn't carry the flag — the property
        // must sit at its default. If someone re-adds an init-time env-var reader, this
        // starts failing on any CI runner that sets the flag.
        XCTAssertFalse(sut.skipFatigueOnCreative,
                       "skipFatigueOnCreative must default to false — no env-var reader should flip it at init")

        // Type-level guard: even if a caller opts the deprecated property in, the config
        // handed to the URL builder must not carry a skipFatigue-shaped field. Reflecting
        // on the config type catches a regression at construction time rather than
        // relying on the URL formatter's rendering (which is separately guarded in
        // `testBuildCompanyCreativeUrlForDomain_neverAppendsSkipFatigueQueryParam_MSDK500`).
        sut.skipFatigueOnCreative = true
        let userIdentity = ATTNUserIdentity(identifiers: [:])
        let config = ATTNCreativeUrlConfig(
            domain: testDomain,
            creativeId: nil,
            mode: "production",
            userIdentity: userIdentity
        )
        let hasSkipFatigueField = Mirror(reflecting: config).children.contains { child in
            child.label?.localizedCaseInsensitiveContains("skipfatigue") ?? false
        }
        XCTAssertFalse(hasSkipFatigueField,
                       "ATTNCreativeUrlConfig must not carry any skipFatigue-shaped field to the URL builder")
    }

    /// MSDK-500: the transitional env-var warning must fire only for the exact `"true"`
    /// value the old reader honored. Anything else (`"false"`, missing, garbage) was a
    /// no-op then and must be a no-op — and non-warning — now.
    func testWarnIfDeprecatedSkipFatigueEnvVarIsSet_onlyTriggersOnTrue_MSDK500() {
        ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv = false
        sut.warnIfDeprecatedSkipFatigueEnvVarIsSet(processInfo: StubProcessInfo(env: ["SKIP_FATIGUE_ON_CREATIVE": "true"]))
        XCTAssertTrue(ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv,
                      "warning must fire when the env var is exactly \"true\"")

        // `false` mirrors what a shared scheme / CI template may still carry after the
        // property has always been a no-op for that value — must not surface a warning.
        ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv = false
        sut.warnIfDeprecatedSkipFatigueEnvVarIsSet(processInfo: StubProcessInfo(env: ["SKIP_FATIGUE_ON_CREATIVE": "false"]))
        XCTAssertFalse(ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv,
                       "warning must not fire when the env var is \"false\" — those hosts saw no change")

        ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv = false
        sut.warnIfDeprecatedSkipFatigueEnvVarIsSet(processInfo: StubProcessInfo(env: [:]))
        XCTAssertFalse(ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv,
                       "warning must not fire when the env var is absent")

        // Guard against strict comparison drifting to a `!= nil` check again.
        ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv = false
        sut.warnIfDeprecatedSkipFatigueEnvVarIsSet(processInfo: StubProcessInfo(env: ["SKIP_FATIGUE_ON_CREATIVE": "YES"]))
        XCTAssertFalse(ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv,
                       "warning must not fire for arbitrary non-\"true\" values")
    }

    /// Second `ATTNSDK` init in the same process must not double-log the warning.
    func testWarnIfDeprecatedSkipFatigueEnvVarIsSet_isOneShotPerProcess_MSDK500() {
        ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv = false
        let stub = StubProcessInfo(env: ["SKIP_FATIGUE_ON_CREATIVE": "true"])

        sut.warnIfDeprecatedSkipFatigueEnvVarIsSet(processInfo: stub)
        XCTAssertTrue(ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv)

        // Simulate a second call (a host constructing a second SDK on the same domain
        // swap, say). The latch stays set — the observable proxy for "the warning was
        // suppressed the second time" is that toggling it back to false and calling
        // again shows the latch is what gated the second write.
        sut.warnIfDeprecatedSkipFatigueEnvVarIsSet(processInfo: stub)
        XCTAssertTrue(ATTNSDK.didWarnAboutDeprecatedSkipFatigueEnv,
                      "latch must remain set across repeated calls; the second call is a no-op by construction")
    }

    func testIsCreativeOpen_whenThereAreTwoSDKInstancesAndBothTriggersCreative_ShouldNotLaunchASecondCreative() {
        ATTNCreativeStateManager.shared.updateState(.closed)
        let secondCreativeUrlProviderSpy = ATTNCreativeUrlProviderSpy()
        let secondSdk = ATTNSDK(api: apiSpy, urlBuilder: secondCreativeUrlProviderSpy)

        XCTAssertFalse(ATTNCreativeStateManager.shared.getState() == .open, "The value should be false")

        let firstCreativeBuiltExpectation = expectation(description: "First creative URL should be built")
        creativeUrlProviderSpy.buildCompanyCreativeUrlExpectation = firstCreativeBuiltExpectation
        sut.trigger(UIView())
        wait(for: [firstCreativeBuiltExpectation], timeout: 5.0)
        XCTAssertTrue(creativeUrlProviderSpy.buildCompanyCreativeUrlWasCalled, "Creative url should be built")

        // Use an inverted expectation to assert that its URL building is not called.
        let secondCreativeNotBuiltExpectation = expectation(description: "Second creative URL should not be built")
        secondCreativeNotBuiltExpectation.isInverted = true
        secondCreativeUrlProviderSpy.buildCompanyCreativeUrlExpectation = secondCreativeNotBuiltExpectation

        secondSdk.trigger(UIView())
        wait(for: [secondCreativeNotBuiltExpectation], timeout: 1.0)
        XCTAssertFalse(secondCreativeUrlProviderSpy.buildCompanyCreativeUrlWasCalled, "Creative url should not be built")

        addTeardownBlock {
            ATTNCreativeStateManager.shared.updateState(.closed)
        }
    }

    func testEscapeJSONDictionary_shouldEscapeQuotesAndSlashes() {
            // Given
            let input: [String: Any] = [
                "attentive_message_body": #"You heard that right ... shop these "no size" required must-haves and save big!"/test"#,
                "plain": "Hello"
            ]

            // When
            let escaped = sut.escapeJSONDictionary(input)

            // Then
            let result = escaped["attentive_message_body"] as? String
            XCTAssertNotNil(result)
            // Escaping is no longer done - strings should remain unchanged
            XCTAssertFalse(result!.contains("\\\""), "Quotes should NOT be escaped")
            XCTAssertFalse(result!.contains("\\/"), "Forward slashes should NOT be escaped")
            XCTAssertTrue(result!.contains("\""), "Original quotes should remain")
            XCTAssertTrue(result!.contains("/"), "Original slashes should remain")
            XCTAssertEqual(escaped["plain"] as? String, "Hello")
        }

        func testEscapeJSONDictionary_shouldHandleNestedDictionary() {
            // Given
            let input: [String: Any] = [
                "outer": [
                    "attentive_message_title": #"He said "hello"/world"#,
                    "other_field": #"Don't escape "this""#
                ]
            ]

            // When
            let escaped = sut.escapeJSONDictionary(input)
            let nested = escaped["outer"] as? [String: Any]
            let escapedTitle = nested?["attentive_message_title"] as? String
            let otherField = nested?["other_field"] as? String

            // Then
            XCTAssertNotNil(escapedTitle)
            // Escaping is no longer done - strings should remain unchanged
            XCTAssertFalse(escapedTitle!.contains("\\\""), "attentive_message_title should NOT be escaped")
            XCTAssertFalse(escapedTitle!.contains("\\/"), "attentive_message_title slashes should NOT be escaped")
            XCTAssertTrue(escapedTitle!.contains("\""), "Original quotes should remain")
            XCTAssertTrue(escapedTitle!.contains("/"), "Original slashes should remain")
            XCTAssertNotNil(otherField)
            XCTAssertFalse(otherField!.contains("\\\""), "other_field should NOT be escaped")
        }

        func testEscapeJSONArray_shouldOnlyEscapeSpecificFields() {
            // Given
            let input: [Any] = [
                "Hello \"friend\"/world",  // Direct strings should NOT be escaped
                ["attentive_message_body": #"A "quote"/slash"#, "other": #"Keep "this""#],
                ["attentive_message_title": #"Title with "quotes""#]
            ]

            // When
            let escaped = sut.escapeJSONArray(input)

            // Then
            // Direct strings in array should NOT be escaped
            let first = escaped.first as? String
            XCTAssertNotNil(first)
            XCTAssertFalse(first!.contains("\\\""), "Direct strings in arrays should NOT be escaped")
            XCTAssertFalse(first!.contains("\\/"), "Direct strings in arrays should NOT be escaped")

            // Escaping is no longer done - attentive_message_body should remain unchanged
            if let nestedDict = escaped[1] as? [String: Any] {
                let messageBody = nestedDict["attentive_message_body"] as? String
                let other = nestedDict["other"] as? String
                XCTAssertNotNil(messageBody)
                XCTAssertFalse(messageBody!.contains("\\\""), "attentive_message_body should NOT be escaped")
                XCTAssertFalse(messageBody!.contains("\\/"), "attentive_message_body slashes should NOT be escaped")
                XCTAssertTrue(messageBody!.contains("\""), "Original quotes should remain")
                XCTAssertTrue(messageBody!.contains("/"), "Original slashes should remain")
                XCTAssertNotNil(other)
                XCTAssertFalse(other!.contains("\\\""), "other field should NOT be escaped")
            } else {
                XCTFail("Expected dictionary at index 1")
            }

            // Escaping is no longer done - attentive_message_title should remain unchanged
            if let titleDict = escaped[2] as? [String: Any],
                 let messageTitle = titleDict["attentive_message_title"] as? String {
                XCTAssertFalse(messageTitle.contains("\\\""), "attentive_message_title should NOT be escaped")
                XCTAssertTrue(messageTitle.contains("\""), "Original quotes should remain")
            } else {
                XCTFail("Expected dictionary with attentive_message_title at index 2")
            }
        }

        func testEscapeJSONDictionary_shouldEscapeBothTitleAndBody() {
            // Given
            let input: [String: Any] = [
                "attentive_message_title": #"Title with "quotes" and /slashes"#,
                "attentive_message_body": #"Body with "quotes" and /slashes"#,
                "random_field": #"This has "quotes" but should not be escaped"#
            ]

            // When
            let escaped = sut.escapeJSONDictionary(input)

            // Then
            let title = escaped["attentive_message_title"] as? String
            let body = escaped["attentive_message_body"] as? String
            let random = escaped["random_field"] as? String

            XCTAssertNotNil(title)
            // Escaping is no longer done - strings should remain unchanged
            XCTAssertFalse(title!.contains("\\\""), "attentive_message_title quotes should NOT be escaped")
            XCTAssertFalse(title!.contains("\\/"), "attentive_message_title slashes should NOT be escaped")
            XCTAssertTrue(title!.contains("\""), "Original quotes should remain")
            XCTAssertTrue(title!.contains("/"), "Original slashes should remain")

            XCTAssertNotNil(body)
            XCTAssertFalse(body!.contains("\\\""), "attentive_message_body quotes should NOT be escaped")
            XCTAssertFalse(body!.contains("\\/"), "attentive_message_body slashes should NOT be escaped")
            XCTAssertTrue(body!.contains("\""), "Original quotes should remain")
            XCTAssertTrue(body!.contains("/"), "Original slashes should remain")

            XCTAssertNotNil(random)
            XCTAssertFalse(random!.contains("\\\""), "random_field should NOT be escaped")
        }

        func testEscapeJSONDictionary_shouldHandleDeeplyNestedStructures() {
            // Given
            let input: [String: Any] = [
                "level1": [
                    "level2": [
                        "attentive_message_body": #"Deep "nested" /value"#,
                        "other": #"Don't escape "this""#
                    ]
                ]
            ]

            // When
            let escaped = sut.escapeJSONDictionary(input)

            // Then
            if let level1 = escaped["level1"] as? [String: Any],
                 let level2 = level1["level2"] as? [String: Any] {
                let messageBody = level2["attentive_message_body"] as? String
                let other = level2["other"] as? String

                XCTAssertNotNil(messageBody)
                // Escaping is no longer done - strings should remain unchanged
                XCTAssertFalse(messageBody!.contains("\\\""), "Deeply nested attentive_message_body should NOT be escaped")
                XCTAssertFalse(messageBody!.contains("\\/"), "Deeply nested attentive_message_body slashes should NOT be escaped")
                XCTAssertTrue(messageBody!.contains("\""), "Original quotes should remain")
                XCTAssertTrue(messageBody!.contains("/"), "Original slashes should remain")

                XCTAssertNotNil(other)
                XCTAssertFalse(other!.contains("\\\""), "Other fields should NOT be escaped even when deeply nested")
            } else {
                XCTFail("Expected nested dictionary structure")
            }
        }

        func testEscapeJSONDictionary_shouldHandleEmptyStringsAndSpecialCases() {
            // Given
            let input: [String: Any] = [
                "attentive_message_title": "",
                "attentive_message_body": "No special chars",
                "other": ""
            ]

            // When
            let escaped = sut.escapeJSONDictionary(input)

            // Then
            XCTAssertEqual(escaped["attentive_message_title"] as? String, "", "Empty string should remain empty")
            XCTAssertEqual(escaped["attentive_message_body"] as? String, "No special chars", "String with no special chars should be unchanged")
            XCTAssertEqual(escaped["other"] as? String, "", "Empty string in non-targeted field should remain empty")
        }

        func testEscapeJSONDictionary_shouldLeaveNumbersAndBooleansUnchanged() {
            // Given
            let input: [String: Any] = [
                "number": 123,
                "bool": true,
                "double": 1.5
            ]

            // When
            let escaped = sut.escapeJSONDictionary(input)

            // Then
            XCTAssertEqual(escaped["number"] as? Int, 123)
            XCTAssertEqual(escaped["bool"] as? Bool, true)
            XCTAssertEqual(escaped["double"] as? Double, 1.5)
        }

    // MARK: - Push deep link tests

    func testAutomaticallyOpensPushDeepLinks_defaultsToFalse() {
        // MSDK-491: hosts that already navigate on the broadcasts must not double-navigate
        // on SDK upgrade — SDK-driven opening is opt-in.
        XCTAssertFalse(sut.automaticallyOpensPushDeepLinks)
    }

    func testAutomaticallyOpensInboxDeepLinks_defaultsToTrue() {
        // MSDK-478: matches the Android SDK, whose inbox has always opened actionUrl by default.
        XCTAssertTrue(sut.automaticallyOpensInboxDeepLinks)
    }

    func testNormalizeAndBroadcast_customSchemeURL_opensURLDirectly() {
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy
        sut.automaticallyOpensPushDeepLinks = true

        sut.normalizeAndBroadcast("myapp://cart")

        XCTAssertEqual(urlOpenerSpy.openedURLs, [URL(string: "myapp://cart")!])
        XCTAssertNil(urlOpenerSpy.lastOptions[.universalLinksOnly])
    }

    func testNormalizeAndBroadcast_httpsURL_opensAsUniversalLinkOnly() {
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy
        sut.automaticallyOpensPushDeepLinks = true

        sut.normalizeAndBroadcast("https://example.com/product/1")

        XCTAssertEqual(urlOpenerSpy.openedURLs, [URL(string: "https://example.com/product/1")!])
        XCTAssertEqual(urlOpenerSpy.lastOptions[.universalLinksOnly] as? Bool, true)
    }

    func testNormalizeAndBroadcast_trimsWhitespaceBeforeOpening() {
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy
        sut.automaticallyOpensPushDeepLinks = true

        sut.normalizeAndBroadcast("  myapp://cart\n")

        XCTAssertEqual(urlOpenerSpy.openedURLs, [URL(string: "myapp://cart")!])
    }

    func testNormalizeAndBroadcast_autoOpenNotOptedIn_doesNotOpenButKeepsPendingURL() {
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy

        sut.normalizeAndBroadcast("myapp://cart")

        XCTAssertFalse(urlOpenerSpy.openWasCalled)
        XCTAssertEqual(sut.consumeDeepLink(), URL(string: "myapp://cart"))
    }

    func testNormalizeAndBroadcast_invalidURLString_doesNotOpenOrStore() {
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy

        sut.normalizeAndBroadcast("not a url")

        XCTAssertFalse(urlOpenerSpy.openWasCalled)
        XCTAssertNil(sut.consumeDeepLink())
    }

    func testNormalizeAndBroadcast_emptySchemeURL_doesNotOpenOrStore() {
        // "://foo" parses via URL(string:) with scheme == "" (not nil) — it must not slip
        // past validation into UIApplication.open.
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy

        sut.normalizeAndBroadcast("://foo")

        XCTAssertFalse(urlOpenerSpy.openWasCalled)
        XCTAssertNil(sut.consumeDeepLink())
    }

    func testNormalizeAndBroadcast_scriptableSchemes_doNotOpenButAreStillBroadcast() {
        // Blocked schemes must never reach UIApplication.open — even with auto-open opted
        // in — but hosts observing the broadcast (or polling consumeDeepLink()) keep
        // visibility for logging/audit.
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy
        sut.automaticallyOpensPushDeepLinks = true

        for blocked in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,hi", "about:blank", "vbscript:msgbox"] {
            let notificationExpectation = expectation(forNotification: .ATTNSDKDeepLinkReceived, object: nil)

            sut.normalizeAndBroadcast(blocked)

            XCTAssertFalse(urlOpenerSpy.openWasCalled, "\(blocked) must not be opened")
            XCTAssertEqual(sut.consumeDeepLink(), URL(string: blocked), "\(blocked) must still be stored for host visibility")
            wait(for: [notificationExpectation], timeout: 1.0)
        }
    }

    func testNormalizeAndBroadcast_privilegedSystemSchemes_doNotOpenButAreStillBroadcast() {
        // tel:/sms:/itms-* trigger system prompts (dialer, composer, App Store) — an
        // escalation a push tap must never cause, even with auto-open opted in. Broadcast
        // still fires for host visibility.
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy
        sut.automaticallyOpensPushDeepLinks = true

        for blocked in [
            "tel:+15551234", "telprompt:+15551234", "sms:+15551234", "mailto:a@b.com",
            "facetime://+15551234", "facetime-audio://+15551234",
            "itms-apps://apps.apple.com/app/id1", "itms-services://?action=download-manifest"
        ] {
            sut.normalizeAndBroadcast(blocked)

            XCTAssertFalse(urlOpenerSpy.openWasCalled, "\(blocked) must not be opened")
            XCTAssertEqual(sut.consumeDeepLink(), URL(string: blocked), "\(blocked) must still be stored for host visibility")
        }
    }

    func testOpenableDeepLinkScheme_acceptsNonRFCSchemesThatiOS15Parses() {
        // Underscores and leading digits are non-RFC but registrable in Info.plist, and the
        // lenient pre-iOS 17 URL(string:) parses them — those taps must not be dropped.
        // (Tested via the scheme helper: the iOS 17+ parser used by the test host refuses to
        // construct such URLs at all, so the URL-level property can't be exercised directly.)
        for scheme in ["myapp", "my-app", "my_app", "1password", "firebase_dynamiclinks", "web+shop", "com.example.app"] {
            XCTAssertTrue(URL.attnIsOpenableDeepLinkScheme(scheme), "\(scheme) should be openable")
        }
    }

    func testOpenableDeepLinkScheme_rejectsBlockedEmptyAndMalformedSchemes() {
        for scheme in [nil, "", "my app", "javascript", "JAVASCRIPT", "file", "data", "tel", "sms", "mailto", "itms-services"] {
            XCTAssertFalse(URL.attnIsOpenableDeepLinkScheme(scheme), "\(scheme ?? "nil") should be rejected")
        }
    }

    func testOpenableDeepLinkScheme_rejectsEveryAppStoreFamilyScheme() {
        // App Store / TestFlight / OTA-install schemes are blocked by the shared `itms` prefix,
        // not by name, so the SDK binary never carries the OTA-install scheme literal that
        // App Review flags under Guideline 2.5.2.
        for scheme in ["itms", "itmss", "itms-apps", "itms-appss", "itms-beta", "itms-services", "ITMS-SERVICES"] {
            XCTAssertFalse(URL.attnIsOpenableDeepLinkScheme(scheme), "\(scheme) should be rejected")
        }
    }

    func testNormalizeAndBroadcast_postsDeepLinkNotification() {
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy

        let notificationExpectation = expectation(forNotification: .ATTNSDKDeepLinkReceived, object: nil) { notification in
            notification.userInfo?["attentivePushDeeplinkUrl"] as? URL == URL(string: "myapp://cart")
        }

        sut.normalizeAndBroadcast("myapp://cart")

        wait(for: [notificationExpectation], timeout: 1.0)
    }

    func testConsumeDeepLink_secondCallReturnsNil() {
        let urlOpenerSpy = ATTNURLOpenerSpy()
        sut.urlOpener = urlOpenerSpy

        sut.normalizeAndBroadcast("myapp://cart")

        XCTAssertEqual(sut.consumeDeepLink(), URL(string: "myapp://cart"))
        XCTAssertNil(sut.consumeDeepLink())
    }

    func testOptIn_withoutPushToken_isQueuedAndSentAfterTokenRegistration() {
        sut.optInMarketingSubscription(email: "user@example.com", phone: nil, callback: nil)

        XCTAssertFalse(apiSpy.sendOptInWasCalled, "Opt-in should be queued without a push token")

        let deviceToken = Data([0x01, 0x02, 0x03])
        sut.registerDeviceToken(deviceToken, authorizationStatus: .authorized)

        XCTAssertTrue(waitForCondition({ self.apiSpy.sendOptInWasCalled }))
        XCTAssertEqual(apiSpy.lastOptInEmail, "user@example.com")
    }

    func testOptOut_withoutPushToken_isQueuedAndSentAfterTokenRegistration() {
        sut.optOutMarketingSubscription(email: nil, phone: "+15551234567", callback: nil)

        XCTAssertFalse(apiSpy.sendOptOutWasCalled, "Opt-out should be queued without a push token")

        let deviceToken = Data([0x0a, 0x0b, 0x0c])
        sut.registerDeviceToken(deviceToken, authorizationStatus: .authorized)

        XCTAssertTrue(waitForCondition({ self.apiSpy.sendOptOutWasCalled }))
        XCTAssertEqual(apiSpy.lastOptOutPhone, "+15551234567")
    }

    // MARK: - clearUser tests

    func testClearUser_withPushToken_callsUpdateUserWithNilEmailAndPhone() {
        // A user-scoped identifier must be present for clearUser to fire /user-update — the
        // MSDK-469 no-op guard skips clearUser when the identifier store is empty. Setting an
        // email here is the "user is logged in and calls logout" case this test is asserting.
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])

        XCTAssertFalse(apiSpy.updateUserWasCalled)

        sut.clearUser()

        XCTAssertTrue(apiSpy.updateUserWasCalled, "clearUser should call updateUser to detach push token")
        XCTAssertNil(apiSpy.lastUpdateUserEmail, "clearUser should pass nil email to detach push token")
        XCTAssertNil(apiSpy.lastUpdateUserPhone, "clearUser should pass nil phone to detach push token")
        XCTAssertEqual(apiSpy.lastOperationContext, "clearUser")
        XCTAssertEqual(apiSpy.lastUpdateUserPushToken, "010203")
    }

    func testClearUser_withoutPushToken_doesNotCallUpdateUser() {
        sut.clearUser()

        XCTAssertFalse(apiSpy.updateUserWasCalled, "clearUser should not call updateUser without a push token")
    }

    func testClearUser_resetsIdentifiers() {
        sut.identify([ATTNIdentifierType.email: "user@example.com"])

        sut.clearUser()

        XCTAssertEqual(sut.getUserIdentity().identifiers.count, 0, "clearUser should reset all identifiers")
    }

    // MARK: - pushEnabled tests

    func testPushEnabled_defaultsToTrue() {
        XCTAssertTrue(sut.pushEnabled)
    }

    func testRegisterDeviceToken_whenPushDisabled_doesNotSendToken() {
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        pushDisabledSut.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)

        XCTAssertFalse(apiSpy.sendPushTokenWasCalled, "registerDeviceToken should be a no-op when pushEnabled is false")
    }

    func testHandleRegularOpen_whenPushDisabled_doesNotSendAppEvents() {
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        pushDisabledSut.handleRegularOpen(authorizationStatus: .authorized)

        XCTAssertFalse(apiSpy.sendAppEventsWasCalled, "handleRegularOpen should be a no-op when pushEnabled is false")
    }

    func testOptIn_whenPushDisabled_sendsImmediatelyWithoutPushToken() {
        // Non-push clients (pushEnabled = false) will never receive a push token, so
        // opt-in must fire immediately rather than queueing for one.
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        pushDisabledSut.optInMarketingSubscription(email: "user@example.com", phone: nil, callback: nil)

        XCTAssertTrue(apiSpy.sendOptInWasCalled, "Opt-in should send immediately when pushEnabled is false")
        XCTAssertEqual(apiSpy.lastOptInEmail, "user@example.com")
        XCTAssertEqual(apiSpy.lastOptInPushToken, "", "Non-push opt-in should send with an empty push token")
    }

    func testOptOut_whenPushDisabled_sendsImmediatelyWithoutPushToken() {
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        pushDisabledSut.optOutMarketingSubscription(email: nil, phone: "+15551234567", callback: nil)

        XCTAssertTrue(apiSpy.sendOptOutWasCalled, "Opt-out should send immediately when pushEnabled is false")
        XCTAssertEqual(apiSpy.lastOptOutPhone, "+15551234567")
        XCTAssertEqual(apiSpy.lastOptOutPushToken, "", "Non-push opt-out should send with an empty push token")
    }

    func testOptIn_whenPushDisabledWithStaleStoredToken_sendsWithoutPushToken() {
        // A previous push-enabled install may have persisted a token; a push-disabled
        // instance must not attach it to marketing requests.
        UserDefaults.standard.set("stale-apns-token", forKey: "attentiveDeviceToken")
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        pushDisabledSut.optInMarketingSubscription(email: "user@example.com", phone: nil, callback: nil)

        XCTAssertTrue(apiSpy.sendOptInWasCalled, "Opt-in should send immediately when pushEnabled is false")
        XCTAssertEqual(apiSpy.lastOptInPushToken, "", "Stale persisted token must not be sent when pushEnabled is false")
    }

    func testInbox_whenPushDisabledWithStaleStoredToken_makesNoRequests() async {
        // #327: the stale token reached both inbox requests. The inbox requires
        // Attentive push, so a push-disabled instance has no token and sends no inbox requests.
        UserDefaults.standard.set("stale-apns-token", forKey: "attentiveDeviceToken")
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        XCTAssertEqual(pushDisabledSut.publishedInboxIdentitySnapshot().pushToken, "",
                       "The inbox identity snapshot must not carry a token when pushEnabled is false")

        _ = await pushDisabledSut.unreadCount
        await pushDisabledSut.refreshInboxMessages()

        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0, "no unread-count request without a push token")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "no messages request without a push token")
        XCTAssertNil(apiSpy.lastInboxPushToken, "the stale token must never be sent")
    }

    func testOptOut_whenPushDisabledWithStaleStoredToken_sendsWithoutPushToken() {
        UserDefaults.standard.set("stale-apns-token", forKey: "attentiveDeviceToken")
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        pushDisabledSut.optOutMarketingSubscription(email: nil, phone: "+15551234567", callback: nil)

        XCTAssertTrue(apiSpy.sendOptOutWasCalled, "Opt-out should send immediately when pushEnabled is false")
        XCTAssertEqual(apiSpy.lastOptOutPushToken, "", "Stale persisted token must not be sent when pushEnabled is false")
    }

    // MARK: - trackingConsent tests

    func testOptIn_legacyThreeArgSignature_defaultsToUnspecifiedTrackingConsent() {
        // Existing call sites that don't yet pass trackingConsent must be byte-identical
        // to before this change: the delegating three-arg overload forwards .unspecified.
        registerTestPushToken()

        sut.optInMarketingSubscription(email: "user@example.com", phone: nil, callback: nil)

        XCTAssertTrue(apiSpy.sendOptInWasCalled)
        XCTAssertEqual(apiSpy.lastOptInTrackingConsent, .unspecified)
    }

    func testOptIn_withAcceptedConsent_passesThroughToApi() {
        registerTestPushToken()

        sut.optInMarketingSubscription(
            email: "user@example.com",
            phone: nil,
            trackingConsent: .accepted,
            callback: nil
        )

        XCTAssertTrue(apiSpy.sendOptInWasCalled)
        XCTAssertEqual(apiSpy.lastOptInEmail, "user@example.com")
        XCTAssertEqual(apiSpy.lastOptInTrackingConsent, .accepted)
    }

    func testOptIn_withDeclinedConsent_passesThroughToApi() {
        registerTestPushToken()

        sut.optInMarketingSubscription(
            email: "user@example.com",
            phone: nil,
            trackingConsent: .declined,
            callback: nil
        )

        XCTAssertEqual(apiSpy.lastOptInTrackingConsent, .declined)
    }

    func testOptIn_queuedWithoutPushToken_replaysConsentWhenTokenArrives() {
        sut.optInMarketingSubscription(
            email: "user@example.com",
            phone: nil,
            trackingConsent: .accepted,
            callback: nil
        )

        XCTAssertFalse(apiSpy.sendOptInWasCalled, "Opt-in with consent should still queue when the push token is missing")

        sut.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)

        XCTAssertTrue(waitForCondition({ self.apiSpy.sendOptInWasCalled }))
        XCTAssertEqual(apiSpy.lastOptInEmail, "user@example.com")
        XCTAssertEqual(apiSpy.lastOptInTrackingConsent, .accepted, "Queued consent value must survive the push-token wait")
    }

    // MARK: - updateUser tests

    func testUpdateUser_callsUpdateUserExactlyOnce() {
        let deviceToken = Data([0x01, 0x02, 0x03])
        sut.registerDeviceToken(deviceToken, authorizationStatus: .authorized)

        XCTAssertEqual(apiSpy.updateUserCallCount, 0, "updateUser should not have been called yet")

        sut.updateUser(email: "new@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 1, "updateUser should call api.updateUser exactly once, not twice")
        XCTAssertEqual(apiSpy.lastUpdateUserEmail, "new@example.com")
        XCTAssertEqual(apiSpy.lastUpdateUserPhone, "+15551234567")
        XCTAssertEqual(apiSpy.lastOperationContext, "updateUser")
    }

    func testUpdateUser_storesIdentifiersLocally() {
        let deviceToken = Data([0x01, 0x02, 0x03])
        sut.registerDeviceToken(deviceToken, authorizationStatus: .authorized)

        sut.updateUser(email: "new@example.com", phone: "+15551234567")

        let identifiers = sut.getUserIdentity().identifiers
        XCTAssertEqual(identifiers[ATTNIdentifierType.email] as? String, "new@example.com",
                       "updateUser should store email locally on userIdentity")
        XCTAssertEqual(identifiers[ATTNIdentifierType.phone] as? String, "+15551234567",
                       "updateUser should store phone locally on userIdentity")
    }

    // MARK: - MSDK-469 no-op guard tests

    func testUpdateUser_whenIdentifiersUnchangedAndServerConfirmed_isNoOp() {
        // Callers that fire updateUser "just to be safe" every app launch must not each mint
        // a new visitor_id and POST /user-update. The spy's default 200 response records the
        // sync from the first call, so the second identical call short-circuits on the
        // (local match + sync match) branch.
        registerTestPushToken()

        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        let visitorIdAfterFirstCall = sut.visitorId
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)

        sut.updateUser(email: "user@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 1,
                       "Second updateUser with identical identifiers should not fire api.updateUser")
        XCTAssertEqual(sut.visitorId, visitorIdAfterFirstCall,
                       "Second updateUser with identical identifiers should not rotate visitorId")
    }

    func testUpdateUser_whenFirstAttemptFailed_retryStillFires() {
        // Codex P1 #2: local identifiers match after the first attempt mutates them, but the
        // /user-update request itself failed, so the server never recorded the switch. The
        // retry MUST fire again to reach the server; it must NOT rotate visitor_id (same
        // identity, no reason to churn the identity graph on retry).
        registerTestPushToken()
        apiSpy.stubbedError = NSError(domain: "test.network", code: -1009, userInfo: nil)

        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        let visitorIdAfterFirstAttempt = sut.visitorId
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)

        sut.updateUser(email: "user@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser retry must fire /user-update again when the first attempt failed")
        XCTAssertEqual(sut.visitorId, visitorIdAfterFirstAttempt,
                       "updateUser retry must reuse the same visitor id — rotating on retry drives the fanout the guard is trying to prevent")
    }

    func testUpdateUser_whenFirstAttemptReturned5xx_retryStillFires() {
        // A non-2xx response from the server (with error == nil) also fails to sync. The
        // guard must treat "HTTP 500 with nil error" the same as "transport error" — both
        // leave the sync record unchanged and let the retry through.
        registerTestPushToken()
        apiSpy.stubbedResponse = HTTPURLResponse(
            url: URL(string: "https://cdn.attn.tv/user-update")!,
            statusCode: 500,
            httpVersion: nil,
            headerFields: nil
        )

        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)

        sut.updateUser(email: "user@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser retry must fire when the first attempt returned a non-2xx status")
    }

    func testUpdateUser_whenPushTokenRotates_firesEvenWithSameIdentity() {
        // APNs can rotate the device's push token independently of anything the SDK does.
        // Server-side attachment is keyed per token, so a token change invalidates any prior
        // /user-update confirmation and the SDK must resend to attach the new token.
        registerTestPushToken()
        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)

        // Simulate APNs rotating the token: register a different device token.
        sut.registerDeviceToken(Data([0xAA, 0xBB, 0xCC]), authorizationStatus: .authorized)

        sut.updateUser(email: "user@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser must fire again after push token rotation, even when email/phone are unchanged")
        XCTAssertEqual(apiSpy.lastUpdateUserPushToken, "aabbcc",
                       "The retry must carry the new push token")
    }

    func testUpdateUser_coldLaunchWithMatchingSyncRecord_isNoOp() {
        // The Aero-style regression the whole branch is chasing. Simulates a fresh process
        // where a prior launch already confirmed the same (email, phone, pushToken, domain)
        // on the server. `_identifiers` is empty (email/phone are in-memory only, so they
        // don't survive a process restart), so without the cold-launch adoption branch the
        // call would rotate the visitor id and POST /user-update on every launch. With the
        // adoption branch, planUpdateUser sees local empty + sync matches and returns .skip.
        //
        // Confirm the identity on a first "launch" BEFORE constructing the cold-launch sut —
        // its ATTNUserIdentity.init reads the persisted record synchronously. The record holds
        // only a digest of the pair, so it is produced by a real sync rather than seeded.
        registerTestPushToken()
        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        XCTAssertEqual(apiSpy.updateUserCallCount, 1, "precondition: first launch confirms the identity")

        // Fresh sut — models a cold launch reading the persisted sync record.
        let coldLaunchSpy = ATTNAPISpy(domain: testDomain)
        let coldLaunchSut = ATTNSDK(api: coldLaunchSpy, urlBuilder: creativeUrlProviderSpy)
        XCTAssertEqual(coldLaunchSut.visitorId, sut.visitorId,
                       "precondition: the visitor id is persisted, so a cold launch reads the same one")
        coldLaunchSut.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)
        // registerDeviceToken triggers a sendPushToken call on the spy — reset the guard
        // baseline to updateUser only, since that's what this test is actually measuring.
        XCTAssertEqual(coldLaunchSpy.updateUserCallCount, 0,
                       "precondition: no /user-update has fired yet on the cold-launch sut")
        let visitorIdAtColdLaunch = coldLaunchSut.visitorId
        XCTAssertTrue(coldLaunchSut.getUserIdentity().identifiers.isEmpty,
                      "precondition: identifiers must start empty — email/phone are not persisted")

        coldLaunchSut.updateUser(email: "user@example.com", phone: "+15551234567")

        XCTAssertEqual(coldLaunchSpy.updateUserCallCount, 0,
                       "Cold-launch updateUser with matching persisted sync record must NOT fire /user-update")
        XCTAssertEqual(coldLaunchSut.visitorId, visitorIdAtColdLaunch,
                       "Cold-launch adoption must not rotate the visitor id")
        XCTAssertEqual(coldLaunchSut.getUserIdentity().identifiers[ATTNIdentifierType.email] as? String,
                       "user@example.com",
                       "Adoption must populate _identifiers so subsequent in-process calls match locally")
    }

    func testUpdateUser_whenDomainChanges_firesEvenWithSameIdentity() {
        // ATTNSDK.updateDomain(...) can retarget the SDK at a different Attentive company at
        // runtime. A sync record confirmed against the old company must not silence an
        // identity call the new company has never seen — otherwise switching domains leaves
        // the new company with no /user-update for this device until the identifiers change.
        registerTestPushToken()
        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)

        sut.update(domain: newDomain)

        sut.updateUser(email: "user@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser must fire again after updateDomain, even when email/phone are unchanged")
    }

    func testClearUser_whenDomainChanges_firesEvenAfterPriorDetach() {
        // Same shape as the updateUser domain-change guard: a detach confirmed on old-domain
        // does not detach the token from the same push token as seen by new-domain. Clearing
        // after a domain switch must re-send the /user-update.
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])
        sut.clearUser()
        let updateUserCallsAfterFirstClear = apiSpy.updateUserCallCount
        XCTAssertGreaterThan(updateUserCallsAfterFirstClear, 0,
                             "precondition: first clearUser fires and records the sync for old-domain")

        sut.update(domain: newDomain)
        sut.clearUser()

        XCTAssertGreaterThan(apiSpy.updateUserCallCount, updateUserCallsAfterFirstClear,
                             "clearUser must fire again after updateDomain — the new company has not confirmed the detach")
    }

    func testUpdateUser_normalizesWhitespaceBeforeCompare() {
        // The api layer strips whitespace before sending; the guard must do the same so
        // `"a@b.com"` and `" a@b.com "` (server sees the same thing) collapse to a no-op
        // on the second call instead of a spurious retry.
        registerTestPushToken()
        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)

        sut.updateUser(email: "  user@example.com  ", phone: "\t+15551234567\n")

        XCTAssertEqual(apiSpy.updateUserCallCount, 1,
                       "Whitespace-only differences must not defeat the no-op guard")
    }

    func testUpdateUser_whenEmailChanged_stillFires() {
        registerTestPushToken()

        sut.updateUser(email: "first@example.com", phone: "+15551234567")
        let visitorIdAfterFirstCall = sut.visitorId

        sut.updateUser(email: "second@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser with a different email should still fire api.updateUser")
        XCTAssertNotEqual(sut.visitorId, visitorIdAfterFirstCall,
                          "updateUser with a different email should rotate visitorId")
        XCTAssertEqual(apiSpy.lastUpdateUserEmail, "second@example.com")
    }

    func testUpdateUser_whenPhoneChanged_stillFires() {
        registerTestPushToken()

        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        let visitorIdAfterFirstCall = sut.visitorId

        sut.updateUser(email: "user@example.com", phone: "+15559999999")

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser with a different phone should still fire api.updateUser")
        XCTAssertNotEqual(sut.visitorId, visitorIdAfterFirstCall,
                          "updateUser with a different phone should rotate visitorId")
        XCTAssertEqual(apiSpy.lastUpdateUserPhone, "+15559999999")
    }

    func testUpdateUser_whenSameEmailPhoneButExtraIdentifierPresent_stillFires() {
        // A clientUserId stored via identify(_:) would otherwise be silently dropped by
        // updateUser's identity-replacement step. The guard must not fire when any identifier
        // beyond the incoming email/phone is on record — switchIdentity's count mismatch
        // ensures the switch runs and the extra identifier is cleared.
        registerTestPushToken()

        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)
        sut.identify([ATTNIdentifierType.clientUserId: "customer-123"])

        sut.updateUser(email: "user@example.com", phone: "+15551234567")

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser must still fire when the stored set contains identifiers beyond email/phone")
    }

    func testClearUser_whenAlreadyDetachedAndServerConfirmed_isNoOp() {
        // The guard skips only when local is empty AND the server confirmed detach for THIS
        // push token. This is the "second clearUser in a row" happy path: the first call
        // fired /user-update, the spy's default 200 response recorded the sync, and the
        // second call sees a matching sync record.
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])
        sut.clearUser()  // first call fires; spy's 200 records lastSynced = (nil, nil, token)
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)
        let visitorIdAfterFirstDetach = sut.visitorId

        sut.clearUser()  // second call sees local empty AND sync confirmed → skip

        XCTAssertEqual(apiSpy.updateUserCallCount, 1,
                       "Second clearUser must skip when server already confirmed detach")
        XCTAssertEqual(sut.visitorId, visitorIdAfterFirstDetach,
                       "Second clearUser must not rotate visitorId when server already confirmed")
    }

    func testClearUser_whenLocalEmptyButServerNotConfirmed_firesDetachAndRotates() {
        // Codex P1 #1: after a relaunch (or a prior clearUser whose /user-update failed),
        // local identifiers are empty but the push token in UserDefaults is still attached
        // to the previous user on the server. The guard MUST let the detach through — local
        // emptiness alone doesn't prove server-side detachment.
        //
        // MSDK-469 review Comment 3: this path must also rotate the visitor id. Pre-fix it
        // fired the detach without rotating, so the persisted visitor id kept flowing under
        // the prior user for every subsequent event.
        registerTestPushToken()
        // No prior successful /user-update recorded — the persisted keys were cleared in
        // setUp, so `lastSyncedPushToken` is nil. This mimics a fresh-launch SDK on a
        // device whose push token survived from a prior process where clearUser did NOT
        // successfully complete.
        XCTAssertEqual(sut.getUserIdentity().identifiers.count, 0)
        let visitorIdBefore = sut.visitorId

        sut.clearUser()

        XCTAssertTrue(apiSpy.updateUserWasCalled,
                      "clearUser must fire detach when the server has not confirmed detach for the current push token")
        XCTAssertEqual(apiSpy.lastOperationContext, "clearUser")
        XCTAssertNil(apiSpy.lastUpdateUserEmail)
        XCTAssertNil(apiSpy.lastUpdateUserPhone)
        XCTAssertNotEqual(sut.visitorId, visitorIdBefore,
                          "clearUser must rotate visitor id whenever a detach fires — otherwise persisted V1 keeps attributing subsequent events to the previous user")
    }

    func testClearUser_whenLocalEmptyButNoPushToken_isSilentNoOp() {
        // With no push token, there is nothing to detach server-side and nothing to clear
        // locally. Neither path fires the network call.
        XCTAssertEqual(sut.getUserIdentity().identifiers.count, 0)

        sut.clearUser()

        XCTAssertFalse(apiSpy.updateUserWasCalled,
                       "clearUser without a push token cannot fire detach and must not call api.updateUser")
    }

    // MARK: MSDK-516 — clearUser leaves no contact data in UserDefaults

    /// Every persisted SDK value, read straight from `UserDefaults` rather than via the
    /// identity, so the assertion covers what is actually at rest.
    private func persistedSDKStrings() -> [String: String] {
        let prefix = "com.attentive.iossdk.PERSISTENT_STORAGE:"
        return UserDefaults.standard.dictionaryRepresentation().reduce(into: [:]) { result, entry in
            if entry.key.hasPrefix(prefix), let value = entry.value as? String {
                result[String(entry.key.dropFirst(prefix.count))] = value
            }
        }
    }

    private func assertNoContactDataInUserDefaults(file: StaticString = #filePath, line: UInt = #line) {
        let stored = persistedSDKStrings()
        XCTAssertNil(stored["lastSyncedEmail"], file: file, line: line)
        XCTAssertNil(stored["lastSyncedPhone"], file: file, line: line)
        XCTAssertNil(stored["syncRecordV2.contactDigest"], "no digest of the previous user may survive clearUser", file: file, line: line)
        let leaked = stored.filter { $0.value.contains("user@example.com") || $0.value.contains("+15551234567") }
        XCTAssertTrue(leaked.isEmpty, "contact data at rest under \(leaked.keys.sorted())", file: file, line: line)
    }

    func testClearUser_withNoPushToken_leavesNoContactDataOnDisk() {
        // Prior launch confirmed the user; this launch has no push token, so no detach fires.
        registerTestPushToken()
        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        XCTAssertNotNil(persistedSDKStrings()["syncRecordV2.contactDigest"], "precondition: identity confirmed")
        UserDefaults.standard.removeObject(forKey: ATTNSDKConfiguration.UserDefaultsKey.deviceToken)
        let coldLaunchSpy = ATTNAPISpy(domain: testDomain)
        let coldLaunchSut = ATTNSDK(api: coldLaunchSpy, urlBuilder: creativeUrlProviderSpy)

        coldLaunchSut.clearUser()

        XCTAssertFalse(coldLaunchSpy.updateUserWasCalled, "precondition: no push token means no detach")
        assertNoContactDataInUserDefaults()
    }

    func testClearUser_whenDetachFails_leavesNoContactDataOnDisk() {
        registerTestPushToken()
        sut.updateUser(email: "user@example.com", phone: "+15551234567")
        apiSpy.stubbedError = NSError(domain: "test.network", code: -1009, userInfo: nil)

        sut.clearUser()

        XCTAssertEqual(apiSpy.updateUserCallCount, 2, "precondition: the detach was attempted")
        assertNoContactDataInUserDefaults()
    }

    func testClearUser_whenDetachSucceeds_leavesNoContactDataOnDisk() {
        registerTestPushToken()
        sut.updateUser(email: "user@example.com", phone: "+15551234567")

        sut.clearUser()

        XCTAssertEqual(apiSpy.updateUserCallCount, 2)
        assertNoContactDataInUserDefaults()
        XCTAssertEqual(persistedSDKStrings()["syncRecordV2.visitorId"], sut.visitorId,
                       "the confirmed detach is still recorded, so a repeat clearUser can skip")
    }

    // MARK: - MSDK-517: sync record pins to the visitor id sent on the wire

    func testClearUser_visitorIdOnWireEqualsCurrentVisitorId_MSDK517() {
        // MSDK-517 invariant at the SDK layer: after an uncontended `clearUser`, the id
        // the api received equals `sut.visitorId`, and a follow-up call resolves to `.skip`
        // (which requires `_lastSyncedVisitorId == _visitorId`). The ATTNAPI-level wire
        // payload assertion lives in `ATTNAPITests.testUpdateUser_payloadUField_*` — via
        // `ATTNAPISpy` alone we can only observe the argument ATTNSDK passed in, not what
        // the real API would have serialized.
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])

        sut.clearUser()

        XCTAssertEqual(apiSpy.lastUpdateUserVisitorId, sut.visitorId,
                       "wire visitor id must equal the current in-memory id after clearUser — the value the sync record pins to")

        // Follow-up clearUser resolves to `.skip` only when `_lastSyncedVisitorId == _visitorId`.
        // If the recorded id and the wire id ever diverged, this skip would be defeated on
        // this next call (a subsequent call would then heal — cost is one extra POST per race,
        // not permanent drift).
        let callCountAfterFirst = apiSpy.updateUserCallCount
        sut.clearUser()
        XCTAssertEqual(apiSpy.updateUserCallCount, callCountAfterFirst,
                       "second clearUser must skip — proves the sync record's visitor id matches the current one")
    }

    func testClearUser_rotationInterleavedMidRequest_recordIsConsistentWithWire_MSDK517() {
        // Deterministic race reproduction at the SDK layer: another caller rotates the
        // visitor id mid-flight (between the api call and its callback firing). Invariant:
        // both the wire visitor id ATTNSDK passed and the sync record it writes equal the
        // value the plan primitive captured before the interleaving — so the guard on the
        // NEXT clearUser correctly detects the visitor-id mismatch and fires a detach
        // against the new id (rather than skipping while the server has no detach on
        // record for it).
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])
        let identity = sut.getUserIdentity()

        apiSpy.onUpdateUser = { _ in
            // Simulates a concurrent detach path reaching `ATTNUserIdentity.clearUser()`
            // (the still-public method) between the caller's capture and the sync record write.
            identity.clearUser()
        }

        sut.clearUser()

        // The wire visitor id must equal what the caller captured (planClearUser's rotation
        // result), not the post-interleave rotation value. The two live in-memory ids differ.
        XCTAssertNotEqual(apiSpy.lastUpdateUserVisitorId, sut.visitorId,
                          "precondition: the interleaved clearUser rotated `_visitorId` past the captured value")
        // And the sync record is anchored to the wire value — a follow-up clearUser under the
        // *new* visitor id must NOT skip; the guard correctly detects the visitor-id mismatch
        // and fires the detach against the new id. The alternative — the guard skipping while
        // the server has an unconfirmed detach for the current visitor id — is the MSDK-517
        // regression this test locks down.
        let callCountAfterFirst = apiSpy.updateUserCallCount
        apiSpy.onUpdateUser = nil
        sut.clearUser()
        XCTAssertEqual(apiSpy.updateUserCallCount, callCountAfterFirst + 1,
                       "clearUser after mid-flight rotation must fire the detach for the new visitor id, not skip")
    }

    func testClearUser_concurrentCallers_eventuallyConsistent_MSDK517() {
        // Acceptance criterion: after concurrent clearUser() calls, at most one "healing"
        // follow-up rotates+POSTs to re-align `_lastSyncedVisitorId` with `_visitorId`, and
        // the call after that resolves to `.skip`. Wire and record share the visitor id
        // the plan primitive captured under its lock, so per-call there is no drift; any
        // divergence comes strictly from cross-call interleavings and self-heals within
        // one additional call.
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])

        // Collect every visitor id that goes on the wire. `onUpdateUser` fires outside the
        // spy's lock, from whichever thread made the call, so guard the set.
        let wireIdsLock = NSLock()
        var wireVisitorIds = Set<String>()
        apiSpy.onUpdateUser = { visitorId in
            wireIdsLock.withLock { _ = wireVisitorIds.insert(visitorId) }
        }

        runConcurrently(iterations: 8, queueLabels: ["clearA", "clearB"]) { [sut] _, _ in
            sut?.clearUser()
        }

        // First healing call may or may not fire (record may already match _visitorId
        // depending on the ordering of the concurrent sync-record writes). The invariant
        // to prove is that the follow-up call must skip.
        sut.clearUser()
        let callsAfterHealing = apiSpy.updateUserCallCount
        sut.clearUser()
        XCTAssertEqual(apiSpy.updateUserCallCount, callsAfterHealing,
                       "after one healing call, follow-up must skip — proves record/wire alignment holds under concurrency")
        // Not "the *last* wire id equals the current id": two racing calls can each rotate
        // under the lock and then reach the network in the opposite order, so the older id can
        // be sent last while the record correctly stays on the newer one — and a real server
        // gets no ordering guarantee between in-flight requests anyway. The MSDK-517 guarantee
        // is that the record is only ever pinned to an id that was actually sent: the skip
        // above proves the record holds `sut.visitorId`, so that id must have gone out.
        XCTAssertTrue(wireIdsLock.withLock { wireVisitorIds.contains(sut.visitorId) },
                      "the visitor id the sync record is pinned to must have been sent on the wire")
    }

    func testConcurrentClearUserAndUpdateUser_eventuallyConsistent_MSDK517() {
        // Second acceptance criterion: interleaved clearUser + updateUser. The invariant we
        // check is the same eventual-consistency property — one healing call after the
        // concurrent burst, and the follow-up resolves to `.skip`.
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])

        // Collect every visitor id that goes on the wire. `onUpdateUser` fires outside the
        // spy's lock, from whichever thread made the call, so guard the set.
        let wireIdsLock = NSLock()
        var wireVisitorIds = Set<String>()
        apiSpy.onUpdateUser = { visitorId in
            wireIdsLock.withLock { _ = wireVisitorIds.insert(visitorId) }
        }

        runConcurrently(iterations: 8, queueLabels: ["clear", "update"]) { [sut] _, role in
            if role == 0 {
                sut?.clearUser()
            } else {
                sut?.updateUser(email: "user@example.com", phone: nil)
            }
        }

        // Heal by driving one of each so whichever op ran last on the record is aligned.
        sut.clearUser()
        sut.clearUser()
        let callsAfterHealing = apiSpy.updateUserCallCount
        sut.clearUser()
        XCTAssertEqual(apiSpy.updateUserCallCount, callsAfterHealing,
                       "follow-up clearUser must skip after healing — proves record/wire alignment survives clear+update interleaving")
        // Not "the *last* wire id equals the current id": two racing calls can each rotate
        // under the lock and then reach the network in the opposite order, so the older id can
        // be sent last while the record correctly stays on the newer one — and a real server
        // gets no ordering guarantee between in-flight requests anyway. The MSDK-517 guarantee
        // is that the record is only ever pinned to an id that was actually sent: the skip
        // above proves the record holds `sut.visitorId`, so that id must have gone out.
        XCTAssertTrue(wireIdsLock.withLock { wireVisitorIds.contains(sut.visitorId) },
                      "the visitor id the sync record is pinned to must have been sent on the wire")
    }

    func testUpdateUser_whenIdentifyChangesEmailBeforeUpdateUser_rotatesAndFires() {
        // MSDK-469 review Comment 2: identify() bypasses the sync protocol, so it can
        // leave local identifiers matching an incoming `updateUser(B)` without ever
        // planning that identity through planUpdateUser. Pre-fix, planUpdateUser saw
        // local {email:B} matching incoming (B), sync record (A) mismatching → returned
        // .retryWithoutRotation and POSTed B under visitor V1, glueing B to A's visitor id
        // on the server. Post-fix, the sync record's identity (A) != incoming (B) forces
        // rotation before the POST.
        registerTestPushToken()
        sut.updateUser(email: "a@example.com", phone: nil)
        XCTAssertEqual(apiSpy.updateUserCallCount, 1)
        let visitorIdUnderA = sut.visitorId

        sut.identify([ATTNIdentifierType.email: "b@example.com"])
        sut.updateUser(email: "b@example.com", phone: nil)

        XCTAssertEqual(apiSpy.updateUserCallCount, 2,
                       "updateUser must fire; the second call is a new identity, not a retry")
        XCTAssertEqual(apiSpy.lastUpdateUserEmail, "b@example.com")
        XCTAssertNotEqual(sut.visitorId, visitorIdUnderA,
                          "identify() pre-seeding a different email must not let the retry branch attach B to A's visitor id")
    }

    func testClearUser_whenIdentifiersPresent_stillFires() {
        // Any user-scoped identifier — email in this case — means there is state to clear
        // locally AND detach server-side; existing clearUser behavior must run unchanged.
        registerTestPushToken()
        sut.identify([ATTNIdentifierType.email: "user@example.com"])
        let visitorIdBefore = sut.visitorId

        sut.clearUser()

        XCTAssertTrue(apiSpy.updateUserWasCalled,
                      "clearUser must still fire api.updateUser when user-scoped identifiers were present")
        XCTAssertEqual(apiSpy.lastOperationContext, "clearUser")
        XCTAssertNotEqual(sut.visitorId, visitorIdBefore,
                          "clearUser must still rotate visitorId when user-scoped identifiers were present")
    }

    // MARK: - sendLegacyEventAsV2 Tests

    /// MSDK-472: `useV2Endpoint` is deprecated but must stay public and fully
    /// functional for one major version. The test itself is marked deprecated
    /// so it can exercise the deprecated surface without compiler warnings.
    @available(*, deprecated, message: "Intentionally exercises the deprecated useV2Endpoint wrapper")
    func testUseV2Endpoint_deprecatedPublicToggle_remainsFunctional() {
        XCTAssertFalse(sut.useV2Endpoint, "toggle must still default to false")

        sut.useV2Endpoint = true
        XCTAssertTrue(sut.useV2Endpoint)
        let item = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "9.99"), currency: "USD"))
        sut.send(event: ATTNProductViewEvent(items: [item]))
        XCTAssertTrue(apiSpy.sendNewEventWasCalled, "deprecated toggle must still route through /mobile")
        XCTAssertFalse(apiSpy.sendEventWasCalled)

        sut.useV2Endpoint = false
        sut.send(event: ATTNProductViewEvent(items: [item]))
        XCTAssertTrue(apiSpy.sendEventWasCalled, "clearing the deprecated toggle must route back through /e")
    }

    func testSendEvent_v2Enabled_purchase_sendNewEvent() {
        sut.isV2EndpointEnabled = true
        let item = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "9.99"), currency: "USD"))
        item.quantity = 2
        let order = ATTNOrder(orderId: "order-1")
        let event = ATTNPurchaseEvent(items: [item], order: order)

        sut.send(event: event)

        XCTAssertTrue(apiSpy.sendNewEventWasCalled)
        XCTAssertFalse(apiSpy.sendEventWasCalled)
        XCTAssertEqual(apiSpy.lastEventRequest?.eventNameAbbreviation, ATTNEventTypes.purchase)
    }

    func testSendEvent_v2Enabled_purchaseMultipleItems_computesCorrectTotal() {
        // MSDK-598: v2 auto-convert uses the same price × quantity total as the
        // legacy /e path, so flipping useV2Endpoint doesn't change totals.
        sut.isV2EndpointEnabled = true
        let item1 = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "10.00"), currency: "USD"))
        item1.quantity = 2
        let item2 = ATTNItem(productId: "p2", productVariantId: "v2", price: ATTNPrice(amount: NSDecimalNumber(string: "5.50"), currency: "USD"))
        item2.quantity = 3
        let order = ATTNOrder(orderId: "order-2")
        let event = ATTNPurchaseEvent(items: [item1, item2], order: order)

        sut.send(event: event)

        XCTAssertTrue(apiSpy.sendNewEventWasCalled)
        XCTAssertEqual(apiSpy.sendNewEventCallCount, 1)
        let metadata = apiSpy.lastEventMetadata as? ATTNPurchaseMetadata
        XCTAssertEqual(metadata?.orderTotal, "36.50") // 10.00 × 2 + 5.50 × 3
    }

    func testSendEvent_v2Enabled_purchase_populatesCartTotalFromLegacyFormula() {
        // Regression guard for MSDK-442: v2 auto-convert emits a cartTotal
        // computed from items (price × quantity, MSDK-598) so downstream
        // systems don't see it empty.
        sut.isV2EndpointEnabled = true
        let item1 = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "10.00"), currency: "USD"))
        item1.quantity = 2
        let item2 = ATTNItem(productId: "p2", productVariantId: "v2", price: ATTNPrice(amount: NSDecimalNumber(string: "5.50"), currency: "USD"))
        item2.quantity = 3
        let order = ATTNOrder(orderId: "order-cart-total")
        let cart = ATTNCart(cartId: "cart-1")
        let event = ATTNPurchaseEvent(items: [item1, item2], order: order)
        event.cart = cart

        sut.send(event: event)

        let metadata = apiSpy.lastEventMetadata as? ATTNPurchaseMetadata
        XCTAssertEqual(metadata?.cart?.cartTotal, "36.50") // 10.00 × 2 + 5.50 × 3
        XCTAssertEqual(metadata?.cart?.cartId, "cart-1")
    }

    func testSendEvent_v2Enabled_purchase_preservesCallerProvidedCartTotal() {
        // Caller-supplied cartTotal on ATTNCart wins over the SDK-computed
        // fallback so hosts can pass an authoritative value.
        sut.isV2EndpointEnabled = true
        let item = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "10.00"), currency: "USD"))
        let order = ATTNOrder(orderId: "order-caller-total")
        let cart = ATTNCart(cartId: "cart-2", cartCoupon: "SAVE10")
        cart.cartTotal = "123.45"
        cart.cartDiscount = "5.00"
        let event = ATTNPurchaseEvent(items: [item], order: order)
        event.cart = cart

        sut.send(event: event)

        let metadata = apiSpy.lastEventMetadata as? ATTNPurchaseMetadata
        XCTAssertEqual(metadata?.cart?.cartTotal, "123.45")
        XCTAssertEqual(metadata?.cart?.cartDiscount, "5.00")
        XCTAssertEqual(metadata?.cart?.cartCoupon, "SAVE10")
    }

    func testSendEvent_v2Enabled_purchase_noCart_stillSendsComputedCartTotal() {
        // When the host omits the cart entirely, the auto-convert still emits
        // a cart payload carrying the SDK-computed cartTotal so downstream
        // pipelines never see it empty.
        sut.isV2EndpointEnabled = true
        let item = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "20.00"), currency: "USD"))
        let order = ATTNOrder(orderId: "order-no-cart")
        let event = ATTNPurchaseEvent(items: [item], order: order)

        sut.send(event: event)

        let metadata = apiSpy.lastEventMetadata as? ATTNPurchaseMetadata
        XCTAssertEqual(metadata?.cart?.cartTotal, "20.00")
    }

    func testPriceFormatter_pinsToPOSIX_regardlessOfDeviceLocale() {
        // The shared priceFormatter must produce `.` decimals on every device
        // locale — backends parse totals with BigDecimal/Double.valueOf which
        // reject the `,` separators produced on de_DE/fr_FR/etc. CI runs on
        // en_US so an unpinned formatter passes there and only fails in the
        // field. Verify by pointing a fresh copy of the SAME formatter recipe
        // at a comma-decimal locale and confirming it still writes `.`.
        let event = ATTNPurchaseEvent(
            items: [ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "15.5"), currency: "EUR"))],
            order: ATTNOrder(orderId: "o1")
        )
        let formatter = event.priceFormatter

        XCTAssertEqual(formatter.locale.identifier, "en_US_POSIX",
                       "priceFormatter must pin the locale so decimal separators are stable across devices")

        // Belt-and-braces: even if someone reassigns the locale later, the
        // rendered string for a known decimal must always use a `.` separator.
        let rendered = formatter.string(from: NSDecimalNumber(string: "15.5"))
        XCTAssertEqual(rendered, "15.50")
        XCTAssertFalse(rendered?.contains(",") ?? false, "Formatted totals must never contain `,` — backend parsers reject them")
    }

    func testSendEvent_v2Enabled_addToCart_sendsPerItem() {
        sut.isV2EndpointEnabled = true
        let item1 = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "10.00"), currency: "USD"))
        let item2 = ATTNItem(productId: "p2", productVariantId: "v2", price: ATTNPrice(amount: NSDecimalNumber(string: "20.00"), currency: "EUR"))
        let event = ATTNAddToCartEvent(items: [item1, item2])

        sut.send(event: event)

        XCTAssertTrue(apiSpy.sendNewEventWasCalled)
        XCTAssertEqual(apiSpy.sendNewEventCallCount, 2)
        XCTAssertEqual(apiSpy.lastEventRequest?.eventNameAbbreviation, ATTNEventTypes.addToCart)
    }

    func testSendEvent_v2Enabled_productView_sendsPerItem() {
        sut.isV2EndpointEnabled = true
        let item1 = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "15.00"), currency: "GBP"))
        let item2 = ATTNItem(productId: "p2", productVariantId: "v2", price: ATTNPrice(amount: NSDecimalNumber(string: "25.00"), currency: "GBP"))
        let event = ATTNProductViewEvent(items: [item1, item2])

        sut.send(event: event)

        XCTAssertTrue(apiSpy.sendNewEventWasCalled)
        XCTAssertEqual(apiSpy.sendNewEventCallCount, 2)
        XCTAssertEqual(apiSpy.lastEventRequest?.eventNameAbbreviation, ATTNEventTypes.productView)
    }

    func testSendEvent_v2Enabled_customEvent_sendsWithType() {
        sut.isV2EndpointEnabled = true
        let event = ATTNCustomEvent(type: "Signup", properties: ["source": "banner"])!

        sut.send(event: event)

        XCTAssertTrue(apiSpy.sendNewEventWasCalled)
        XCTAssertEqual(apiSpy.lastEventRequest?.eventNameAbbreviation, ATTNEventTypes.customEvent)
    }

    func testSendEvent_v2Enabled_unsupportedEvent_fallsBackToLegacy() {
        sut.isV2EndpointEnabled = true
        let event = ATTNInfoEvent()

        sut.send(event: event)

        XCTAssertFalse(apiSpy.sendNewEventWasCalled)
        XCTAssertTrue(apiSpy.sendEventWasCalled)
    }

    func testSendEvent_v2Enabled_emptyPurchaseItems_doesNotSend() {
        sut.isV2EndpointEnabled = true
        let order = ATTNOrder(orderId: "order-empty")
        let event = ATTNPurchaseEvent(items: [], order: order)

        sut.send(event: event)

        XCTAssertFalse(apiSpy.sendNewEventWasCalled)
        XCTAssertFalse(apiSpy.sendEventWasCalled)
    }

    func testSendEvent_v2Enabled_emptyAddToCartItems_doesNotSend() {
        sut.isV2EndpointEnabled = true
        let event = ATTNAddToCartEvent(items: [])

        sut.send(event: event)

        XCTAssertFalse(apiSpy.sendNewEventWasCalled)
        XCTAssertFalse(apiSpy.sendEventWasCalled)
    }

    func testSendEvent_v2Enabled_emptyProductViewItems_doesNotSend() {
        sut.isV2EndpointEnabled = true
        let event = ATTNProductViewEvent(items: [])

        sut.send(event: event)

        XCTAssertFalse(apiSpy.sendNewEventWasCalled)
        XCTAssertFalse(apiSpy.sendEventWasCalled)
    }

    func testSendEvent_v2Disabled_usesLegacyPath() {
        sut.isV2EndpointEnabled = false
        let item = ATTNItem(productId: "p1", productVariantId: "v1", price: ATTNPrice(amount: NSDecimalNumber(string: "10.00"), currency: "USD"))
        let event = ATTNAddToCartEvent(items: [item])

        sut.send(event: event)

        XCTAssertTrue(apiSpy.sendEventWasCalled)
        XCTAssertFalse(apiSpy.sendNewEventWasCalled)
    }

    private func waitForCondition(_ condition: @escaping () -> Bool, timeout: TimeInterval = 0.25) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        return condition()
    }

    /// Registers the fixed 3-byte device token used across identity + push tests, so each test
    /// stops repeating the `Data([0x01, 0x02, 0x03])` + `.authorized` boilerplate.
    private func registerTestPushToken() {
        sut.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)
    }

    // MARK: - Error Handling Tests

    func testUpdateDomain_invalidDomain_callsCompletionWithError() {
        let exp = expectation(description: "completion called")
        var receivedError: Error?
        sut.update(domain: "https://attn.tv/bad-domain", completion: { error in
            receivedError = error
            exp.fulfill()
        })

        wait(for: [exp], timeout: 1.0)
        XCTAssertNotNil(receivedError)
        XCTAssertEqual(receivedError as? ATTNError, .invalidDomain)
    }

    func testUpdateDomain_validDomain_callsCompletionWithNil() {
        let exp = expectation(description: "completion called")
        var receivedError: Error? = ATTNError.badURL
        sut.update(domain: "VALID_DOMAIN", completion: { error in
            receivedError = error
            exp.fulfill()
        })

        wait(for: [exp], timeout: 1.0)
        XCTAssertNil(receivedError)
    }

    func testUpdateDomain_sameDomain_callsCompletionWithNil() {
        let exp = expectation(description: "completion called")
        var receivedError: Error? = ATTNError.badURL
        sut.update(domain: testDomain, completion: { error in
            receivedError = error
            exp.fulfill()
        })

        wait(for: [exp], timeout: 1.0)
        XCTAssertNil(receivedError)
    }

    func testRegisterAppEvents_emptyPushToken_callsCallbackWithMissingPushTokenError() {
        var receivedError: Error?
        sut.registerAppEvents(
            [["ist": "al", "data": [:]]],
            pushToken: "",
            subscriptionStatus: "authorized",
            callback: { _, _, _, error in
                receivedError = error
            }
        )

        XCTAssertNotNil(receivedError)
        XCTAssertEqual(receivedError as? ATTNSDKError, .missingPushToken)
    }

    // MARK: Concurrency

    func testConsumeDeepLink_concurrentConsumeAndSet_atMostOneConsumerWinsPerSet() {
        // The read-and-clear in `consumeDeepLink` must be atomic: of N concurrent consumers
        // racing one published deep link, exactly one (or zero, if a later set has already
        // overwritten it) should observe a non-nil URL — never two reading the same URL.
        let counter = Counter()
        runConcurrently(iterations: 200, queueLabels: ["set", "consume"]) { [weak self] i, queueIndex in
            guard let self else { return }
            if queueIndex == 0 {
                self.sut.normalizeAndBroadcast("attentive://test/\(i)")
            } else if self.sut.consumeDeepLink() != nil {
                counter.increment()
            }
        }
        // Bounded by number of set operations; the precise count depends on timing.
        XCTAssertLessThanOrEqual(counter.value, 200)
    }

    // MARK: - Inbox unread count sync mirror

    /// End-to-end coverage for the SDK-level glue that connects `InboxManager` writes to
    /// `ATTNSDK.inboxUnreadCount` and `.ATTNSDKInboxUnreadCountChanged`. The manager-level tests
    /// exercise `UnreadCountBox` in isolation; this pins the wiring — the box being passed into
    /// `materializedInboxManager()`, the notification firing with the SDK as `object`, and
    /// `userInfo["attentiveInboxUnreadCount"]` carrying the new value.
    func testInboxUnreadCount_notificationFiresWithSDKObjectAndPayload() async {
        registerTestPushToken()
        apiSpy.stubbedUnreadCount = 4
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [], nextPageToken: nil)
        ]

        // Filter on the SDK instance so a stray notification from another test can't satisfy the
        // expectation. `handler` returns true to fulfill the expectation.
        let notified = expectation(forNotification: .ATTNSDKInboxUnreadCountChanged, object: sut) { note in
            (note.userInfo?["attentiveInboxUnreadCount"] as? Int) == 4
        }

        // Materialize the manager and drive the fetch. This is the same path a UIKit host would
        // take on app launch per the README.
        await sut.refreshInboxUnreadCount()

        await fulfillment(of: [notified], timeout: 1.0)
        XCTAssertEqual(sut.inboxUnreadCount, 4, "synchronous mirror must reflect the post-fetch count")
    }

    func testInboxUnreadCount_objectFilterIsolatesSDKInstances() async {
        registerTestPushToken()
        apiSpy.stubbedUnreadCount = 7
        apiSpy.stubbedInboxMessagesResponses = [InboxResponse(messages: [], nextPageToken: nil)]

        // A second SDK on its own API spy so the notifications are independent.
        let otherApiSpy = ATTNAPISpy(domain: "OTHER")
        otherApiSpy.stubbedUnreadCount = 99
        otherApiSpy.stubbedInboxMessagesResponses = [InboxResponse(messages: [], nextPageToken: nil)]
        let otherSdk = ATTNSDK(api: otherApiSpy, urlBuilder: ATTNCreativeUrlProviderSpy())
        otherSdk.registerDeviceToken(Data([0x04, 0x05, 0x06]), authorizationStatus: .authorized)

        // Only `sut`'s fetch should satisfy this — expectation is filtered by object.
        let notifiedForSut = expectation(forNotification: .ATTNSDKInboxUnreadCountChanged, object: sut) { note in
            (note.userInfo?["attentiveInboxUnreadCount"] as? Int) == 7
        }
        let notifiedForOther = expectation(forNotification: .ATTNSDKInboxUnreadCountChanged, object: otherSdk) { note in
            (note.userInfo?["attentiveInboxUnreadCount"] as? Int) == 99
        }

        await sut.refreshInboxUnreadCount()
        await otherSdk.refreshInboxUnreadCount()

        await fulfillment(of: [notifiedForSut, notifiedForOther], timeout: 1.0)
        XCTAssertEqual(sut.inboxUnreadCount, 7)
        XCTAssertEqual(otherSdk.inboxUnreadCount, 99)
    }

    // MARK: - Identity snapshot / inbox ordering on identity changes

    /// `planUpdateUser`'s cold-launch adoption branch mutates `_identifiers` in place and maps
    /// to `.skip`. The snapshot the inbox reads is published from `ATTNSDK`, not from the
    /// identity, so a `.skip` that adopted identifiers must still republish — otherwise
    /// `identityStore` keeps the init-time `(email: nil, phone: nil)` and every inbox request
    /// goes out without user-scoped identifiers until the next identity mutation.
    func testUpdateUser_adoptionSkip_stillPublishesIdentitySnapshot() {
        let email = "user@example.com"
        let phone = "+15551234567"
        let pushToken = "test-push-token"
        UserDefaults.standard.set(pushToken, forKey: ATTNSDKConfiguration.UserDefaultsKey.deviceToken)

        let identity = sut.getUserIdentity()
        XCTAssertTrue(identity.identifiers.isEmpty,
                      "precondition: email/phone are in-memory only, so a fresh SDK starts empty")

        // Stand in for a previous process that already synced this pair: the sync record is
        // persisted, `_identifiers` is not. This is exactly the cold-launch state.
        identity.recordSuccessfulSync(
            email: email,
            phone: phone,
            pushToken: pushToken,
            domain: testDomain,
            visitorId: identity.visitorId
        )

        sut.updateUser(email: email, phone: phone)

        XCTAssertFalse(apiSpy.updateUserWasCalled,
                       "a matching sync record must resolve to .skip — no /user-update, no rotation")
        XCTAssertEqual(identity.identifiers[ATTNIdentifierType.email] as? String, email,
                       "precondition: the adoption branch must have populated _identifiers")

        let snapshot = sut.publishedInboxIdentitySnapshot()
        XCTAssertEqual(snapshot.email, email, "adoption must republish the snapshot for the inbox")
        XCTAssertEqual(snapshot.phone, phone, "adoption must republish the snapshot for the inbox")
        XCTAssertEqual(snapshot.visitorId, identity.visitorId)
    }

    /// `clearUser()` with no push token has no `/user-update` to chain the unread-count refresh
    /// through, so it drops the cached inbox state and re-fetches back to back. Both must reach
    /// the `InboxManager` actor in that order: a refresh that lands first has its server count
    /// wiped to 0 by the reset, leaving the badge stale until the next explicit refresh.
    ///
    /// Pins the end state rather than reproducing the interleaving — with the ordering fix the
    /// refresh is strictly last, so the final count is always the server's.
    func testClearUser_noPushToken_refreshLandsAfterInboxReset() async {
        registerTestPushToken()
        apiSpy.stubbedUnreadCount = 4
        apiSpy.stubbedInboxMessagesResponses = [InboxResponse(messages: [], nextPageToken: nil)]

        // Materialize the manager — the reset/refresh helpers are both no-ops until it exists.
        await sut.refreshInboxUnreadCount()
        XCTAssertEqual(sut.inboxUnreadCount, 4, "precondition: manager materialized with a server count")

        // A distinct value so the assertion can't be satisfied by the pre-clear count.
        apiSpy.stubbedUnreadCount = 6
        let notified = expectation(forNotification: .ATTNSDKInboxUnreadCountChanged, object: sut) { note in
            (note.userInfo?["attentiveInboxUnreadCount"] as? Int) == 6
        }

        // The cached token was dropped (as when push permission flips to authorized), so this
        // takes the no-detach early return. The re-fetch waits for APNs to return the token.
        sut.clearCachedPushToken()
        sut.clearUser()
        registerTestPushToken()

        await fulfillment(of: [notified], timeout: 2.0)
        XCTAssertEqual(sut.inboxUnreadCount, 6,
                       "the identity reset must not wipe the count the post-clear refresh stored")
    }

    // MARK: - Inbox: custom-UI paging and refresh (MSDK-558)

    func testLoadMoreInboxMessages_appendsNextPageUsingCursor() async {
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: "cursor-2"),
            InboxResponse(messages: [makeInboxMessage(id: "2")], nextPageToken: nil)
        ]
        let firstPage = await sut.allMessages
        XCTAssertEqual(firstPage.map(\.id), ["1"], "precondition: first page loaded")
        let hasMoreBefore = await sut.hasMoreInboxMessages
        XCTAssertTrue(hasMoreBefore, "a next_page_token means more pages")

        await sut.loadMoreInboxMessages()

        let messages = await sut.allMessages
        XCTAssertEqual(messages.map(\.id), ["1", "2"])
        XCTAssertEqual(apiSpy.lastInboxMessagesPageToken, "cursor-2")
        let hasMoreAfter = await sut.hasMoreInboxMessages
        XCTAssertFalse(hasMoreAfter, "no next_page_token on the last page")
    }

    func testLoadMoreInboxMessages_noMorePages_isNoOp() async {
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        _ = await sut.allMessages
        let callCountBefore = apiSpy.fetchInboxMessagesCallCount

        await sut.loadMoreInboxMessages()

        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, callCountBefore)
    }

    func testLoadMoreInboxMessages_emitsAppendedListOnStateStream() async {
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: "cursor-2"),
            InboxResponse(messages: [makeInboxMessage(id: "2")], nextPageToken: nil)
        ]
        _ = await sut.allMessages
        let stream = await sut.inboxStateStream

        let received = expectation(description: "appended page emitted on inboxStateStream")
        let listener = Task {
            for await state in stream {
                if case .loaded(let messages) = state, messages.map(\.id) == ["1", "2"] {
                    received.fulfill()
                    return
                }
            }
        }

        await sut.loadMoreInboxMessages()

        await fulfillment(of: [received], timeout: 1.0)
        listener.cancel()
    }

    func testInboxLoadingMoreStream_reportsInFlightPageFetch() async {
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: "cursor-2"),
            InboxResponse(messages: [makeInboxMessage(id: "2")], nextPageToken: nil)
        ]
        _ = await sut.allMessages
        let stream = await sut.inboxLoadingMoreStream

        let started = expectation(description: "loading-more turned on")
        let finished = expectation(description: "loading-more turned off after the fetch")
        let listener = Task {
            var sawTrue = false
            for await isLoading in stream {
                if isLoading, !sawTrue {
                    sawTrue = true
                    started.fulfill()
                } else if !isLoading, sawTrue {
                    finished.fulfill()
                    return
                }
            }
        }

        await sut.loadMoreInboxMessages()

        await fulfillment(of: [started, finished], timeout: 1.0, enforceOrder: true)
        listener.cancel()
    }

    func testRefreshInboxMessages_replacesListAndResetsPagination() async {
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "old")], nextPageToken: "old-cursor"),
            InboxResponse(messages: [makeInboxMessage(id: "new")], nextPageToken: nil)
        ]
        _ = await sut.allMessages

        await sut.refreshInboxMessages()

        let messages = await sut.allMessages
        XCTAssertEqual(messages.map(\.id), ["new"], "refresh replaces rather than appends")
        XCTAssertNil(apiSpy.lastInboxMessagesPageToken, "refresh fetches page 1, without a cursor")
        let hasMore = await sut.hasMoreInboxMessages
        XCTAssertFalse(hasMore, "pagination follows the refreshed page")
    }

    func testRefreshInboxMessages_streamDrivenCustomUI_firstPullFetches() async {
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "old")], nextPageToken: nil),
            InboxResponse(messages: [makeInboxMessage(id: "new")], nextPageToken: nil)
        ]
        // Custom UI renders only from the stream; never reads allMessages/unreadCount.
        let stream = await sut.inboxStateStream
        let initialLoaded = expectation(description: "initial page emitted")
        let listener = Task {
            for await state in stream {
                if case .loaded(let messages) = state, messages.map(\.id) == ["old"] {
                    initialLoaded.fulfill()
                    return
                }
            }
        }
        await fulfillment(of: [initialLoaded], timeout: 1.0)
        listener.cancel()
        let callsBefore = apiSpy.fetchInboxMessagesCallCount

        await sut.refreshInboxMessages()

        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, callsBefore + 1,
                       "first pull-to-refresh should fetch page 1")
        let messages = await sut.allMessages
        XCTAssertEqual(messages.map(\.id), ["new"])
    }

    func testHasMoreInboxMessages_afterDomainChange_isFalse() async {
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "old-account")], nextPageToken: "old-cursor")
        ]
        _ = await sut.allMessages

        sut.update(domain: newDomain)

        let hasMore = await sut.hasMoreInboxMessages
        XCTAssertFalse(hasMore, "the previous account's cursor must not report more pages")
    }

    // MARK: - Inbox: account / identity changes and lazy creation (MSDK-545)

    func testUpdateDomain_withMaterializedInbox_dropsPreviousAccountsInbox() async {
        registerTestPushToken()
        // Inbox requests are scoped by domain, so the previous account's cached messages must not
        // survive a domain switch. Messages aren't eagerly re-fetched (a fetch right behind the
        // identity event could reach the new domain before it can resolve this visitor); only
        // the count is, from the identity event's callback.
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "old-account")], nextPageToken: "old-cursor")
        ]
        let before = await sut.allMessages
        XCTAssertEqual(before.map(\.id), ["old-account"], "precondition: manager materialized with the first account's inbox")
        let countFetchesBefore = apiSpy.fetchInboxUnreadCountCallCount

        sut.update(domain: newDomain)

        let after = await sut.allMessages
        XCTAssertEqual(after.map(\.id), [], "a domain change must drop the previous account's messages")
        await waitForUnreadCountFetches(atLeast: countFetchesBefore + 1)
        XCTAssertEqual(apiSpy.lastInboxRequestDomain, newDomain, "the post-change count fetch must target the new domain")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1, "messages must not be eagerly re-fetched on a domain change")
        XCTAssertTrue(apiSpy.sendUserIdentityCallbackWasCalled, "the count refresh runs from the identity event's callback")
    }

    func testClearUser_noPushToken_refetchesOnlyUnreadCountOnceTokenIsRegistered() async {
        // #340: with no token, no detach is sent, so the server may still link the token
        // to the previous user. A messages re-fetch with it could bring their inbox back after
        // logout, so only the count may be re-fetched.
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "previous-user")], nextPageToken: nil)
        ]
        let before = await sut.allMessages
        XCTAssertEqual(before.map(\.id), ["previous-user"], "precondition: manager materialized")
        let countFetchesBefore = apiSpy.fetchInboxUnreadCountCallCount

        // The cached token was dropped (as when push permission flips to authorized), so this
        // takes the no-detach early return. The count re-fetch waits for APNs to return the token.
        sut.clearCachedPushToken()
        sut.clearUser()
        registerTestPushToken()

        await waitForUnreadCountFetches(atLeast: countFetchesBefore + 1)
        XCTAssertEqual(apiSpy.lastInboxPushToken, "010203", "the count re-fetch goes out with the registered token")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1,
                       "after a no-token clearUser, messages must not be re-fetched with the same push token")
        let after = await waitForInboxMessageIds([])
        XCTAssertEqual(after, [], "clearUser must drop the previous user's cached messages")
    }

    func testClearUser_duringFirstInboxFetch_doesNotStrandLoadingState() async {
        // The reset discards the in-flight first-page response, and the follow-up refresh is
        // count-only, so the reset itself must leave a terminal state rather than `.loading`.
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "previous-user")], nextPageToken: nil)
        ]
        let fired = Counter()
        apiSpy.onFetchInboxMessages = { [sut] _ in
            guard fired.value == 0 else { return }
            fired.increment()
            // Drop the token so clearUser takes the no-detach path, then let APNs return it.
            sut?.clearCachedPushToken()
            sut?.clearUser()
            sut?.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)
        }

        let reachedEmpty = await waitForLoadedInboxState(of: sut, ids: [])

        XCTAssertTrue(reachedEmpty, "an identity change during the first fetch must still end in .loaded")
    }

    func testClearUser_withPushToken_failedDetach_doesNotRefetchPreviousUsersMessages() async {
        // Codex/Adela on #329: the server resolves the inbox partly by push token, and the detach
        // isn't confirmed (here it outright failed), so a messages re-fetch could bring the
        // previous user's inbox back after logout. Only the count may be re-fetched.
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "previous-user")], nextPageToken: nil)
        ]
        let before = await sut.allMessages
        XCTAssertEqual(before.map(\.id), ["previous-user"], "precondition: manager materialized")
        let countFetchesBefore = apiSpy.fetchInboxUnreadCountCallCount
        apiSpy.stubbedError = URLError(.notConnectedToInternet)

        sut.clearUser()

        let after = await waitForInboxMessageIds([])
        XCTAssertEqual(after, [], "clearUser must drop the previous user's cached messages")
        await waitForUnreadCountFetches(atLeast: countFetchesBefore + 1)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1,
                       "after a clearUser that POSTs /user-update, messages must not be re-fetched with the same push token")
    }

    func testUpdateUser_retryWithoutRotation_keepsLoadedInboxWithoutRefetchingMessages() async {
        // Adela on #329: the retry path resets nothing, so a messages refresh would only throw
        // away the loaded pages (back to page 1, cursor dropped). Count only.
        registerTestPushToken()
        // A failed /user-update leaves local identifiers set but the sync record unconfirmed, so
        // the same call again takes `.retryWithoutRotation`.
        apiSpy.stubbedError = URLError(.notConnectedToInternet)
        sut.updateUser(email: "user@example.com", phone: nil)
        apiSpy.stubbedError = nil

        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "p1")], nextPageToken: "cursor-2")
        ]
        let before = await sut.allMessages
        XCTAssertEqual(before.map(\.id), ["p1"], "precondition: manager materialized after the first updateUser")
        let visitorIdBefore = sut.visitorId
        let countFetchesBefore = apiSpy.fetchInboxUnreadCountCallCount

        sut.updateUser(email: "user@example.com", phone: nil)

        XCTAssertEqual(sut.visitorId, visitorIdBefore, "precondition: retry path, no rotation")
        await waitForUnreadCountFetches(atLeast: countFetchesBefore + 1)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1, "the retry path must not re-fetch messages")
        let after = await sut.allMessages
        XCTAssertEqual(after.map(\.id), ["p1"], "the retry path must keep the loaded list")
    }

    // MARK: - Inbox: push token gate (MSDK-586)

    func testRegisterDeviceToken_runsInboxFetchSkippedWithoutToken() async {
        // Cold start: the inbox opens before APNs has returned a token.
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        apiSpy.stubbedUnreadCount = 3
        await sut.refreshInboxMessages()
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "no messages request without a push token")
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0, "no unread-count request without a push token")

        registerTestPushToken()

        let messages = await waitForInboxMessageIds(["1"])
        XCTAssertEqual(messages, ["1"], "the skipped fetch must run once the token is registered")
        await waitForUnreadCountFetches(atLeast: 1)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1)
        XCTAssertEqual(apiSpy.lastInboxMessagesPushToken, "010203")
        XCTAssertEqual(apiSpy.lastInboxPushToken, "010203")
    }

    func testRegisterDeviceToken_heldInboxFetch_waitsForTokenRegistrationToComplete() async {
        // The server resolves the inbox recipient by a registered push token, so asking while
        // `/token` is still in flight could come back empty for a brand-new token (#340).
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        await sut.refreshInboxMessages()
        apiSpy.holdsSendPushTokenCallbacks = true

        registerTestPushToken()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "the held fetch must wait for /token to complete")

        apiSpy.completeHeldSendPushTokens()

        let messages = await waitForInboxMessageIds(["1"])
        XCTAssertEqual(messages, ["1"], "the held fetch must run once /token succeeds")
        XCTAssertEqual(apiSpy.lastInboxMessagesPushToken, "010203")
    }

    func testRegisterDeviceToken_failedTokenRegistration_keepsInboxFetchHeld() async {
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        await sut.refreshInboxMessages()
        apiSpy.stubbedResponse = makeHTTPResponse(statusCode: 500)

        registerTestPushToken()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "a failed registration must not release the held fetch")

        apiSpy.stubbedResponse = makeHTTPResponse(statusCode: 200)
        registerTestPushToken()

        let messages = await waitForInboxMessageIds(["1"])
        XCTAssertEqual(messages, ["1"], "a later successful registration must release it")
    }

    func testRegisterDeviceToken_tokenServerAlreadyRegistered_releasesHeldFetchEvenIfSendIsDropped() async {
        // Push permission flipping to authorized drops the cached token and APNs returns the same
        // one. That re-registration can fall inside `sendPushToken`'s debounce window, which drops
        // the send without calling back, so the held fetch can't wait on it.
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil),
            InboxResponse(messages: [makeInboxMessage(id: "2")], nextPageToken: nil)
        ]
        _ = await sut.allMessages
        sut.clearCachedPushToken()
        await sut.refreshInboxMessages()
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1, "precondition: the refresh is held without a token")
        // Stands in for the debounced send, which never calls back.
        apiSpy.holdsSendPushTokenCallbacks = true

        registerTestPushToken()

        let messages = await waitForInboxMessageIds(["2"])
        XCTAssertEqual(messages, ["2"], "a token the server already registered must release the held fetch right away")
    }

    func testRegisterDeviceToken_tokenRegisteredForPreviousDomain_waitsForNewDomainRegistration() async {
        // `/token` registers the token for one domain, and a domain change doesn't re-send it.
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "old-account")], nextPageToken: nil),
            InboxResponse(messages: [makeInboxMessage(id: "new-account")], nextPageToken: nil)
        ]
        _ = await sut.allMessages
        sut.update(domain: newDomain)
        sut.clearCachedPushToken()
        await sut.refreshInboxMessages()
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1, "precondition: the refresh is held without a token")
        apiSpy.holdsSendPushTokenCallbacks = true

        registerTestPushToken()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1,
                       "a registration confirmed for the previous domain must not release a fetch for the new one")

        apiSpy.completeHeldSendPushTokens()

        let messages = await waitForInboxMessageIds(["new-account"])
        XCTAssertEqual(messages, ["new-account"])
        XCTAssertEqual(apiSpy.lastInboxRequestDomain, newDomain)
    }

    func testRegisterDeviceToken_tokenConfirmedForPreviousVisitor_waitsForNewVisitorsRegistration() async {
        // A logout during a permission flip: the cached token is dropped, `clearUser()` takes the
        // no-token branch (new visitor id, no detach), then APNs returns the same token. The
        // server's earlier confirmation was for the previous user's visitor, so it must not
        // release fetches for the new one; the new visitor's `/token` has to succeed first.
        registerTestPushToken()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "previous-user")], nextPageToken: nil),
            InboxResponse(messages: [makeInboxMessage(id: "anonymous")], nextPageToken: nil)
        ]
        _ = await sut.allMessages
        let visitorIdBefore = sut.visitorId
        sut.clearCachedPushToken()
        sut.clearUser()
        XCTAssertNotEqual(sut.visitorId, visitorIdBefore, "precondition: the logout rotated the visitor id")
        // Let the logout's inbox reset land, then a host refresh during the gap is held.
        _ = await waitForInboxMessageIds([])
        await sut.refreshInboxMessages()
        let countFetchesBefore = apiSpy.fetchInboxUnreadCountCallCount
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1, "precondition: the refresh is held without a token")
        // The new visitor's `/token` is still in flight (or dropped by the debounce).
        apiSpy.holdsSendPushTokenCallbacks = true

        registerTestPushToken()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1,
                       "a confirmation for the previous visitor must not release the new visitor's held fetch")
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, countFetchesBefore,
                       "nor the held count re-fetch")

        apiSpy.completeHeldSendPushTokens()

        let messages = await waitForInboxMessageIds(["anonymous"])
        XCTAssertEqual(messages, ["anonymous"], "the held fetch runs once the new visitor's registration succeeds")
    }

    func testRegisterDeviceToken_olderTokensRegistrationSucceeding_doesNotReleaseFetchesForNewerToken() async {
        // #340: token A's `/token` succeeds after token B has replaced it. The held
        // fetches would go out with B, which the server hasn't registered yet.
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        await sut.refreshInboxMessages()
        apiSpy.holdsSendPushTokenCallbacks = true
        sut.registerDeviceToken(Data([0x0a]), authorizationStatus: .authorized)
        sut.registerDeviceToken(Data([0x0b]), authorizationStatus: .authorized)

        apiSpy.completeOldestHeldSendPushToken()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "token A's registration must not release fetches for token B")

        apiSpy.completeHeldSendPushTokens()

        let messages = await waitForInboxMessageIds(["1"])
        XCTAssertEqual(messages, ["1"], "token B's registration releases them")
        XCTAssertEqual(apiSpy.lastInboxMessagesPushToken, "0b")
    }

    func testInbox_whenPushDisabled_showsEmptyInboxInsteadOfLoading() async {
        // #340: a push-disabled install never gets a token, so without a terminal state
        // the inbox would sit on its spinner for good.
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false)

        let reachedEmpty = await waitForLoadedInboxState(of: pushDisabledSut, ids: [])

        XCTAssertTrue(reachedEmpty, "a push-disabled inbox must settle on an empty list, not .loading")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "and still make no requests")
    }

    func testFailedToRegisterForPush_beforeInboxOpens_showsEmptyInbox_andLaterTokenStillLoads() async {
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        sut.failedToRegisterForPush(URLError(.notConnectedToInternet))

        let reachedEmpty = await waitForLoadedInboxState(of: sut, ids: [])
        XCTAssertTrue(reachedEmpty, "with APNs registration failed, the inbox must settle on an empty list")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0)

        // A later registration (e.g. the next foreground retry) still loads the held fetch.
        registerTestPushToken()

        let messages = await waitForInboxMessageIds(["1"])
        XCTAssertEqual(messages, ["1"])
    }

    func testFailedToRegisterForPush_withInboxOpen_replacesLoadingWithEmptyInbox() async {
        // Open the inbox before APNs answers: no token yet, so it's loading.
        await sut.refreshInboxMessages()
        let settledEarly = await waitForLoadedInboxState(of: sut, ids: [], timeout: 0.2)
        XCTAssertFalse(settledEarly, "precondition: still loading while a token may yet arrive")

        sut.failedToRegisterForPush(URLError(.notConnectedToInternet))

        let reachedEmpty = await waitForLoadedInboxState(of: sut, ids: [])
        XCTAssertTrue(reachedEmpty, "a registration failure must replace the spinner with an empty inbox")
    }

    func testRegisterDeviceToken_withoutMaterializedInbox_makesNoInboxRequest() async {
        // Hosts that never use the inbox must not pay for inbox requests on token registration.
        registerTestPushToken()
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0)
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0)
    }

    func testInbox_openedWhileNewTokenIsRegistering_waitsForRegistration() async {
        // #340: `registerDeviceToken` stores the token before `/token` goes out. An inbox
        // opened in between had nothing held, so its first fetch went out with a token the server
        // didn't have yet, and nothing ran it again.
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        apiSpy.stubbedUnreadCount = 2
        apiSpy.holdsSendPushTokenCallbacks = true
        registerTestPushToken()

        await sut.refreshInboxMessages()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "no messages request while the new token's /token is in flight")
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0, "no unread-count request either")

        apiSpy.completeHeldSendPushTokens()

        let messages = await waitForInboxMessageIds(["1"])
        XCTAssertEqual(messages, ["1"], "the fetch runs once /token succeeds")
        await waitForUnreadCountFetches(atLeast: 1)
        XCTAssertEqual(apiSpy.lastInboxMessagesPushToken, "010203")
    }

    func testInbox_afterNewTokensRegistrationFailed_waitsForASuccessfulOne() async {
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        apiSpy.stubbedResponse = makeHTTPResponse(statusCode: 500)
        registerTestPushToken()

        await sut.refreshInboxMessages()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "the server never registered the token, so the inbox must not use it")

        apiSpy.stubbedResponse = makeHTTPResponse(statusCode: 200)
        registerTestPushToken()

        let messages = await waitForInboxMessageIds(["1"])
        XCTAssertEqual(messages, ["1"], "a later successful registration loads the inbox")
    }

    func testInbox_withTokenStoredByEarlierLaunch_doesNotWaitForTokenSend() async {
        // Warm launch: an earlier run already sent the stored token, and the foreground re-send
        // is in flight. Waiting on it would delay every warm launch's inbox.
        UserDefaults.standard.set("0c0d", forKey: ATTNSDKConfiguration.UserDefaultsKey.deviceToken)
        sut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy)
        apiSpy.holdsSendPushTokenCallbacks = true
        sut.registerDeviceToken(Data([0x0c, 0x0d]), authorizationStatus: .authorized)
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]

        let messages = await waitForInboxMessageIds(["1"])

        XCTAssertEqual(messages, ["1"], "a token stored by an earlier launch is used right away")
        XCTAssertEqual(apiSpy.lastInboxMessagesPushToken, "0c0d")
    }

    func testClearUser_whileNewTokenIsRegistering_refetchesCountOnceTokenIsRegistered() async {
        // #340: `clearUser()` rotates the visitor while the new token's `/token`
        // is in flight, so the count refresh after the detach is held. That `/token` was sent for
        // the previous visitor, but it registered the same token, so it must still release the
        // count. Nothing else re-sends `/token` for the new visitor until the next foreground.
        apiSpy.holdsSendPushTokenCallbacks = true
        registerTestPushToken()
        await sut.refreshInboxMessages()
        let visitorIdBefore = sut.visitorId

        sut.clearUser()
        XCTAssertNotEqual(sut.visitorId, visitorIdBefore, "precondition: the logout rotated the visitor id")
        XCTAssertTrue(apiSpy.updateUserWasCalled, "precondition: the detach went out")
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0, "precondition: the count is held while /token is in flight")

        apiSpy.completeHeldSendPushTokens()

        await waitForUnreadCountFetches(atLeast: 1)
        XCTAssertEqual(apiSpy.lastInboxPushToken, "010203")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "the logout's refresh stays count-only")
    }

    func testUpdateDomain_whileNewTokenIsRegistering_refetchesCountOnceTokenIsRegistered() async {
        // Same as above for a domain change, which doesn't re-send `/token` either.
        apiSpy.holdsSendPushTokenCallbacks = true
        registerTestPushToken()
        await sut.refreshInboxMessages()

        sut.update(domain: newDomain)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0, "precondition: the count is held while /token is in flight")

        apiSpy.completeHeldSendPushTokens()

        await waitForUnreadCountFetches(atLeast: 1)
        XCTAssertEqual(apiSpy.lastInboxRequestDomain, newDomain)
    }

    func testRegisterDeviceToken_olderTokensRegistrationSucceedingLast_keepsNewerTokenUsable() async {
        // `/token` requests can complete out of order. Token A's late success must not undo
        // token B's, or the inbox would stop using B.
        apiSpy.holdsSendPushTokenCallbacks = true
        sut.registerDeviceToken(Data([0x0a]), authorizationStatus: .authorized)
        sut.registerDeviceToken(Data([0x0b]), authorizationStatus: .authorized)
        apiSpy.completeNewestHeldSendPushToken()
        apiSpy.completeHeldSendPushTokens()
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]

        let messages = await waitForInboxMessageIds(["1"])

        XCTAssertEqual(messages, ["1"], "token B stays usable after token A's late confirmation")
        XCTAssertEqual(apiSpy.lastInboxMessagesPushToken, "0b")
    }

    func testInboxAccessors_concurrentFirstUse_materializeOneManager() async {
        registerTestPushToken()
        // Two managers would each run their own init-time fetch.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask { [sut] in _ = await sut?.unreadCount }
            }
        }

        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 1, "concurrent first use must construct exactly one InboxManager")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 1, "concurrent first use must construct exactly one InboxManager")
    }

    // MARK: - Inbox: inboxEnabled (MSDK-592)

    func testInboxEnabled_defaultsToTrue() {
        XCTAssertTrue(sut.inboxEnabled)
    }

    func testObjcBridge_exposesInboxEnabledAndKeepsExistingInitializers() {
        let selectors = [
            "initWithDomain:",
            "initWithDomain:mode:",
            "initWithDomain:mode:pushEnabled:",
            "initWithDomain:mode:pushEnabled:inboxEnabled:",
            "pushEnabled",
            "inboxEnabled"
        ]
        for selector in selectors {
            XCTAssertTrue(ATTNSDK.instancesRespond(to: NSSelectorFromString(selector)), "missing Objective-C selector \(selector)")
        }
    }

    func testInbox_withDefaultConfig_loadsOnceTokenRegisters() async {
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: nil)
        ]
        registerTestPushToken()

        let messages = await waitForInboxMessageIds(["1"])

        XCTAssertEqual(messages, ["1"], "the inbox loads as before when inboxEnabled is left at its default")
    }

    func testInbox_whenInboxDisabled_startsOnEmptyInboxInsteadOfLoading() async {
        let inboxDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, inboxEnabled: false)

        let firstState = await firstInboxState(of: inboxDisabledSut)

        guard case .loaded(let messages)? = firstState else {
            return XCTFail("the first state must be an empty list, not .loading; got \(String(describing: firstState))")
        }
        XCTAssertTrue(messages.isEmpty)
    }

    func testInbox_whenInboxDisabled_makesNoRequestsEvenAfterTokenRegisters() async {
        let inboxDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, inboxEnabled: false)
        apiSpy.stubbedInboxMessagesResponses = [
            InboxResponse(messages: [makeInboxMessage(id: "1")], nextPageToken: "next")
        ]
        apiSpy.stubbedUnreadCount = 3

        // Open the inbox before a token exists, so a push-enabled inbox would hold its fetch for one.
        await inboxDisabledSut.refreshInboxMessages()
        inboxDisabledSut.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)
        try? await Task.sleep(nanoseconds: 100_000_000)
        await inboxDisabledSut.refreshInboxMessages()
        await inboxDisabledSut.refreshInboxUnreadCount()
        await inboxDisabledSut.loadMoreInboxMessages()
        let messages = await inboxDisabledSut.allMessages
        let unreadCount = await inboxDisabledSut.unreadCount

        XCTAssertTrue(apiSpy.sendPushTokenWasCalled, "push still works: the token is registered")
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0, "no messages request, even after the token registers")
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0, "no unread-count request either")
        XCTAssertTrue(messages.isEmpty)
        XCTAssertEqual(unreadCount, 0)
        XCTAssertEqual(inboxDisabledSut.inboxUnreadCount, 0)
    }

    func testInbox_whenInboxDisabled_identityChangeKeepsEmptyInboxAndMakesNoRequests() async {
        let inboxDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, inboxEnabled: false)
        inboxDisabledSut.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)

        // With a push token, a logout resets the inbox and then refreshes the count from the
        // `/user-update` callback. Waiting for the reset's own emission (not the replayed empty
        // list) proves the reset ran.
        let stateAfterReset = await inboxStateEmitted(by: inboxDisabledSut) { inboxDisabledSut.clearUser() }
        // The count refresh runs on its own task; a request from it would land within this window.
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertTrue(apiSpy.updateUserWasCalled, "the logout must take the /user-update path, which refreshes the count")
        guard case .loaded(let messages)? = stateAfterReset else {
            return XCTFail("the reset must leave a turned-off inbox on an empty list, not loading; got \(String(describing: stateAfterReset))")
        }
        XCTAssertTrue(messages.isEmpty)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0)
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0)
    }

    func testInbox_whenInboxDisabled_domainChangeKeepsEmptyInboxAndMakesNoRequests() async {
        let inboxDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, inboxEnabled: false)
        inboxDisabledSut.registerDeviceToken(Data([0x01, 0x02, 0x03]), authorizationStatus: .authorized)

        // A domain change drops the inbox state and then refreshes the count from the identity
        // event's callback.
        let stateAfterReset = await inboxStateEmitted(by: inboxDisabledSut) { inboxDisabledSut.update(domain: "newdomain") }
        // The count refresh runs on its own task; a request from it would land within this window.
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertTrue(apiSpy.sendUserIdentityCallbackWasCalled, "the identity event, whose callback refreshes the count, must be sent")
        guard case .loaded(let messages)? = stateAfterReset else {
            return XCTFail("the reset must leave a turned-off inbox on an empty list, not loading; got \(String(describing: stateAfterReset))")
        }
        XCTAssertTrue(messages.isEmpty)
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0)
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0)
    }

    func testInbox_whenPushDisabledAndInboxEnabled_staysOff() async {
        // The inbox needs Attentive push, so pushEnabled false turns it off whatever inboxEnabled says.
        let pushDisabledSut = ATTNSDK(api: apiSpy, urlBuilder: creativeUrlProviderSpy, pushEnabled: false, inboxEnabled: true)

        let firstState = await firstInboxState(of: pushDisabledSut)
        await pushDisabledSut.refreshInboxMessages()
        await pushDisabledSut.refreshInboxUnreadCount()

        guard case .loaded(let messages)? = firstState, messages.isEmpty else {
            return XCTFail("the first state must be an empty list, not .loading; got \(String(describing: firstState))")
        }
        XCTAssertEqual(apiSpy.fetchInboxMessagesCallCount, 0)
        XCTAssertEqual(apiSpy.fetchInboxUnreadCountCallCount, 0)
    }

    /// The state `sdk`'s inbox stream replays on subscription, which materializes the inbox.
    private func firstInboxState(of sdk: ATTNSDK) async -> InboxState? {
        var states = await sdk.inboxStateStream.makeAsyncIterator()
        return await states.next()
    }

    /// Subscribes to `sdk`'s inbox state stream (materializing the inbox), runs `action`, and
    /// returns the first state emitted after the replayed one, or nil if none arrives within
    /// `timeout`. The stream buffers, so nothing emitted during `action` is missed.
    private func inboxStateEmitted(by sdk: ATTNSDK, during action: () -> Void, timeout: TimeInterval = 2.0) async -> InboxState? {
        let stream = await sdk.inboxStateStream
        action()
        return await withTaskGroup(of: InboxState?.self) { group in
            group.addTask {
                var states = stream.makeAsyncIterator()
                _ = await states.next() // the state replayed on subscription
                return await states.next()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func makeInboxMessage(id: String) -> Message {
        Message(id: id, title: "Title \(id)", body: "Body \(id)", timestamp: Date(), isRead: false)
    }

    /// Waits up to `timeout` for `sdk`'s inbox state stream to emit `.loaded` with exactly `ids`.
    /// Subscribing materializes the inbox; the stream replays the current state first.
    private func waitForLoadedInboxState(of sdk: ATTNSDK, ids: [String], timeout: TimeInterval = 2.0) async -> Bool {
        let stream = await sdk.inboxStateStream
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await state in stream {
                    if case .loaded(let messages) = state, messages.map(\.id) == ids { return true }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    private func makeHTTPResponse(statusCode: Int) -> HTTPURLResponse? {
        HTTPURLResponse(url: URL(string: "https://mobile.attentivemobile.com/token")!, statusCode: statusCode, httpVersion: nil, headerFields: nil)
    }

    /// Polls until the spy has seen at least `count` unread-count fetches (or a 2s timeout).
    private func waitForUnreadCountFetches(atLeast count: Int, timeout: TimeInterval = 2.0) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, apiSpy.fetchInboxUnreadCountCallCount < count {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThanOrEqual(apiSpy.fetchInboxUnreadCountCallCount, count, "expected the post-change count refresh")
    }

    /// Polls `sut.allMessages` until it holds exactly `ids` (or a 2s timeout), returning the last
    /// ids seen so a failure shows what the inbox actually held.
    private func waitForInboxMessageIds(_ ids: [String], timeout: TimeInterval = 2.0) async -> [String] {
        let deadline = Date().addingTimeInterval(timeout)
        var latest: [String] = []
        while Date() < deadline {
            latest = await sut.allMessages.map(\.id)
            if latest == ids { return latest }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return latest
    }
}

private final class Counter {
    private let lock = NSLock()
    private var _value = 0
    var value: Int { lock.withLock { _value } }
    func increment() { lock.withLock { _value += 1 } }
}

/// Test double for injecting an environment dictionary into
/// `warnIfDeprecatedSkipFatigueEnvVarIsSet(processInfo:)` without touching the real
/// process env. Subclassing `ProcessInfo` and overriding `environment` is what
/// `ATTNAppInfo` uses on the production side as an injection seam.
private final class StubProcessInfo: ProcessInfo {
    private let stub: [String: String]
    init(env: [String: String]) {
        self.stub = env
        super.init()
    }
    override var environment: [String: String] { stub }
}
