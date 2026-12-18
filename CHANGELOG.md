## Unreleased
### Fixes
- **Purchase totals now count item quantity** (MSDK-598). When the SDK computes a purchase total, it now adds up price × quantity for each item. It used to add each item's price once, so 2 × $10 was sent as $10. Totals for orders with any item quantity above 1 will go up. This changes `cartTotal` on the default endpoint, and `orderTotal` (plus `cartTotal` when you don't set `ATTNCart.cartTotal`) when `useV2Endpoint` is on. Totals you pass to `recordEvent(.purchase(...))` are unchanged.
- A purchase event with a price that isn't a number (for example `NSDecimalNumber(string: "$12.99")`) no longer crashes the app when the SDK computes the total.

## [2.2.1](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.2.0...2.2.1) (2026-11-05)
Fixes App Store rejections under Guideline 2.5.2: the SDK binary no longer contains the `itms-services` string. The SDK still never opens App Store, TestFlight or app-install deep links (any `itms`-prefixed scheme) itself; it still broadcasts them to your app.

## [2.2.0](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.1.1...2.2.0) (2026-10-16)
### What's new

#### Inbox (MVP)
- **Built-in inbox UI:** `inboxView()` (SwiftUI) and `inboxViewController()` (UIKit), styleable with `InboxStyle`.
- **Build your own UI:** render from `inboxStateStream` or `allMessages`, and use `markRead(for:)`, `markUnread(for:)`, `delete(messageID:)` and `markClicked(for:)`.
- **Paging and refresh for custom UIs:** `loadMoreInboxMessages()`, `refreshInboxMessages()`, `hasMoreInboxMessages` and `inboxLoadingMoreStream`.
- **Unread badge:** `inboxUnreadCount`, `unreadCount`, `refreshInboxUnreadCount()` and the `ATTNSDKInboxUnreadCountChanged` notification.
- **Message taps open the message's link by default.** Set `automaticallyOpensInboxDeepLinks = false` to route taps yourself with `onMessageTap` or the `ATTNSDKInboxMessageTapped` notification. Click tracking fires either way.
- **Inbox-specific failures** surface as the new `ATTNInboxError` through `InboxState.error`. `ATTNError` is unchanged.

#### Push deep links
- **Opt-in:** set `automaticallyOpensPushDeepLinks = true` and the SDK opens a tapped push notification's deep link for you. Custom-scheme links route into your app's URL handlers; http(s) links open as universal links only. The default is off, so apps that already handle `ATTNSDKDeepLinkReceived` or `consumeDeepLink()` work unchanged.
- **Server-supplied deep links are validated.** Scriptable schemes (such as `javascript:`) and system-action schemes (such as `tel:` and `sms:`) are never opened. They're still broadcast so your app can see them.

#### Creative email leads
- **`creativeEmailLeadHandler`** is called on the main queue with an `ATTNCreativeEmailLead` (`email`, `creativeId`, `rawPayload`) when a user submits their email in an Attentive creative. Only messages from Attentive's creative host are accepted, and the SDK never logs the address.

#### Debug log capture
- **In-app log capture** for debug tooling: `ATTNSDK.isLogCaptureEnabled`, `recentLogs(since:)`, `logStream` and `ATTNLogEntry`.

### Upgrade notes
- **No breaking changes.** All new APIs are additive.
- **Inbox APIs are Swift-only** (structs and `async`), so they aren't available from Objective-C.
- **Minimum iOS version** is 15.0, unchanged from 2.1.x.

### Known limitations (inbox MVP)
- **After `clearUser()` or `updateUser(...)`,** an open inbox shows an empty list until it's reopened or refreshed. Don't call `refreshInboxMessages()` right after those calls; reload on the user's next action instead.
- **After `update(domain:)`,** the previous account's inbox is cleared, and messages reload on the next refresh.
- **The inbox error screen has no retry control yet.** Reopen the inbox to retry.

## [2.1.1](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.1.0...2.1.1) (2026-10-02)
Added optional `trackingConsent:` to `optInMarketingSubscription` for EU email pixel-tracking consent

## [2.1.0](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.17...2.1.0) (2026-09-09)
* MSDK-460: drop stale Inbox iOS 15 guidance from CLAUDE.md
* MSDK-460: bump minimum deployment target to iOS 15.0 (#307)
* MSDK-500: deprecate skipFatigueOnCreative, remove inert URL param (#305)
* MSDK-458: nightly beta schedule at 13:00 UTC per review
* MSDK-458: enforce main-only in-config for nightly beta jobs
* MSDK-458: drive nightly-xcode-beta via Scheduled Pipeline parameter
* MSDK-458: segment gems cache by Xcode toolchain
* MSDK-458: single source of truth for Xcode versions per review
* MSDK-458: pass Xcode cache-key as job parameter per Codex review
* MSDK-458: update fastlane to 2.238.0 for Xcode 26.6 simctl compat
* MSDK-458: widen integration-test event waits to 30s
* MSDK-458: build with Xcode 26.6; validate Xcode 27 beta nightly in CI
* MSDK-504: Add portal doc assets for iOS SDK integration guide (#306)
* MSDK-502: lock-guard spy state per review — write ordering alone has no happens-before
* MSDK-502: fix spy write-ordering race — record args before WasCalled flags
* MSDK-469: guard updateUser/clearUser against no-op regenerations (#298)
* Align encoding-test fixtures with production v2 version value
* MSDK-487: send version=mobile-app on v2 /mobile endpoint
* MSDK-486: make ObjC bridge test ARC ownership canonical per review
* MSDK-486: rename ATTNPrice.price to amount, deprecate stuttering accessors
* MSDK-472: harden parity assertions and document price fallback per review
* MSDK-472: update CLAUDE.md underscore rule per review guidance
* MSDK-472: rename _useV2Endpoint to isV2EndpointEnabled per review
* MSDK-472: close parity-suite gaps — AddToCart special chars, email/phone identity
* MSDK-472: deprecate useV2Endpoint, keep it public and functional
* MSDK-472: add v1/v2 payload parity tests; fix v2 product price formatting
* MSDK-457: add Analytics purpose to EmailAddress and PhoneNumber per review
* MSDK-457: add Analytics purpose to UserID per review
* MSDK-457: address review — declare AdvertisingData, add Analytics to DeviceID, normalize purpose order
* MSDK-457: declare collected data types in privacy manifest
* MSDK-312: widen event-anchored waits to 30s for CI stall headroom
* MSDK-312: fix root causes of concurrency & webview test flake
* Version bump 2.0.17
* Binary Package.swift for 2.0.17
* Version bump 2.0.17

## [2.0.17](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.16...2.0.17) (2026-08-06)
* MSDK-312: bound runConcurrently parallelism to fix CI thread-explosion flake
* MSDK-312: address review — injectable logger, DRY log helper, fix shadowing
* MSDK-312: move visitor-id logging outside the identity lock
* MSDK-450: tear down WebView when a creative fails to render (#291)
* specify iOS Bonni in TestFlight deploy Slack notification
* default TestFlight deploy toggle to off
* separate TestFlight deploy toggle from prerelease flag in release-sdk workflow
* does not create or push version bump branch when its a beta
* Version bump 2.0.16
* MSDK-312: shrink clearUser concurrency test to 50 iterations
* Binary Package.swift for 2.0.16
* Version bump 2.0.16

## [2.0.16](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.15...2.0.16) (2026-07-29)
* MSDK-441: fix v2 event body encoding and restore pd deeplink (#286)
* MSDK-442: relax v2 event API for catalog-hydration clients (#283)
* update project file
* MSDK-312: bump clearUser concurrency test timeout to 15s
* MSDK-312: stub UserDefaults in concurrent clearUser test
* Document write-pr skill in CLAUDE.md
* MSDK-417: document pushEnabled opt-out in README (#269)
* MSDK-312: bump concurrency test timeouts for CI headroom
* MSDK-390: address dry-run review feedback
* MSDK-390: address Codex review feedback
* MSDK-390: Add AGENTS.md for AI agent SDK integration
* Force Bonni status bar to dark content
* Make Bonni example app dark-mode-aware
* Version bump 2.0.15
* Binary Package.swift for 2.0.15
* Version bump 2.0.15

## [2.0.15](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.14...2.0.15) (2026-06-03)
Add pushEnabled init option to ATTNSDK (default true) — set to false when another provider owns push to disable SDK push handling and send marketing subscriptions without a token.

## [2.0.14](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.13...2.0.14) (2026-05-01)
Detach push token from the user on clearUser() and skip geo-domain adjustment for the mobile SDK

## [2.0.13](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.12...2.0.13) (2026-02-27)
Bug Fixes & Improvements
- Push token events are now sent on every app foreground, ensuring more reliable push notification delivery (#197)
- Added error logging for invalid domains, making it easier to diagnose configuration issues
- Added assertion failure in debug mode to surface misconfigurations early during development
- Cleaned up unnecessary optional bindings in the SDK

## [2.0.12](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.11...2.0.12) (2026-02-12)
### Bug fixes
Fixed and issue where the XCFramework was not being built correctly, leading to archiving issues and missing dSYMs.

## [2.0.11](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.9...2.0.11) (2026-02-11)
### Bug fixes
Fixed an issue where marketing subscription requests could proceed with an empty token if the push token was unavailable; requests are now queued and retried once the token is available.

## [2.0.9](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.8...2.0.9) (2026-01-28)
### Features
Added comprehensive logging.
 
## [2.0.8](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.7...2.0.8) (2025-11-20)
### Bug Fixes
Minor bugfix around string encoding in push notifications where question marks were incorrectly escaped.

## [2.0.7](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.6...2.0.7) (2025-11-13)
### Bug Fixes
Minor bugfix around updateUser() function which now includes clearUser() call.

## [2.0.6](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.5...2.0.6) (2025-11-05)
### Bug Fixes
Minor bugfix around push notifications deep link encoding.

## [2.0.5](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.4...2.0.5) (2025-10-23)
### Bug Fixes
Minor bugfix around receiving push after previously denying then allowing push notifications in settings.

## [2.0.4](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.3...2.0.4) (2025-10-14)
### Bug Fixes
Minor bugfix around email/phone opt out.

## [2.0.3](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.2-beta.3...2.0.3) (2025-10-13)
### Bug Fixes
Improved handling of special characters in push notification payloads to ensure proper decoding and display.

## [2.0.2-beta.3](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.2-beta.2...2.0.2-beta.3) (2025-09-24)

### Feature
Added Marketing Subscription Management helpers:
Opt In: Create subscriptions using email, phone (SMS), or both.
Opt Out: Remove subscriptions using email, phone (SMS), or both.
Update User: Switch the identified user via email and/or phone.

## [2.0.2-beta.2](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.2-beta.1...2.0.2-beta.2) (2025-08-05)

### Feature
Add completion handler to `registerForPushNotifications` for async success/error handling

## [2.0.2-beta.1](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.1-beta.4...2.0.2-beta.1) (2025-09-05)

### Feature
- **Rich Push Image Support**
  - Added full support for image-based push notifications using Notification Service Extensions (NSE)
  - Included Swift and Objective-C implementation examples for downloading and displaying remote images via `attentive_image_url`

### Bug Fixes
- Fixed JSON encoding issues in push notification payloads (e.g. newline and special character escaping)
- Improved push reliability by ensuring payloads conform to APNs expectations

## [2.0.1-beta.4](https://github.com/attentive-mobile/attentive-ios-sdk/compare/2.0.0-beta.1...2.0.1-beta.4) (2025-08-14)

### Feature
- **Push Deep Link Support**
  - `ATTNSDKDeepLinkReceived` notification now broadcasts tappable links for in-app navigation
  - Added `consumeDeepLink()` API to let the host app defer handling of a stored deep link
  - Expanded README with Objective-C and Swift examples for both consumption patterns

### Improvements
- Clarified push integration steps in README
- Enhanced push tracking behavior in background/foreground states

## [2.0.0-beta.1](https://github.com/attentive-mobile/attentive-ios-sdk/releases/tag/2.0.0-beta.1) (2025-07-15)

### Initial Beta Release of 2.x
- Major SDK architecture upgrade
- Push notification support
- New sample app:
  - `Bonni/` app (push integration demo)

## [1.1.4](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.1.3...1.1.4) (2025-08-01)

### Bug Fixes
- Fixed a critical issue where the `CustomWebView` interactive area would not update correctly when expanding from bubble to full-screen, or after returning from background.
- Improved fallback behavior to default to full-screen bounds when style data is invalid or missing.

## [1.1.3](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.1.2...1.1.3) (2025-07-23)

### Bug Fixes
- Fixed an issue where the screen could become unresponsive if the user navigated away before the creative finished loading and returned later.
- Improved lifecycle handling of creative web view to ensure proper cleanup and consistent touch passthrough behavior.

## [1.1.2](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.1.1...1.1.2) (2025-07-23)

### Bug Fixes
- Fixed an issue where `CustomWebView` incorrectly intercepted user touches outside the defined `interactiveHitArea`, blocking interaction with underlying views.
- Ensured touch passthrough behavior remains consistent across screen transitions and dynamic content resizing.

## [1.1.1](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.1.0...1.1.1) (2025-07-10)

### Bug Fixes
Improved interactive area detection for creative rendering to better align with user intent and fix layout edge cases. Enhanced UX when interacting with bubble and full-screen creatives.

## [1.1.0](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0...1.1.0) (2025-06-27)

This minor release focuses on bug fixes, internal optimizations, and performance improvements across the SDK. These changes improve SDK stability, reduce startup time, and enhance developer experience without introducing any breaking changes.

### Improvements
- Optimized SDK initialization performance
- Fixed creative rendering issues
- Minor memory and threading optimizations

## [1.0.0](https://github.com/attentive-mobile/attentive-ios-sdk/compare/0.6.0...1.0.0) (2024-07-17)

This major release marks the transition from beta to general availability (GA) for the Attentive iOS SDK. The 1.0.0 version incorporates feedback and improvements made during the beta phases, ensuring a stable and robust SDK.

For detailed changes and pull requests, see the individual beta release notes:
- [Beta.5](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.4...1.0.0-beta.5) (2024-07-15)
- [Beta.4](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.3...1.0.0-beta.4) (2024-07-12)
- [Beta.3](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.2...1.0.0-beta.3) (2024-07-08)
- [Beta.2](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.1...1.0.0-beta.2) (2024-06-27)
- [Beta.1](https://github.com/attentive-mobile/attentive-ios-sdk/compare/0.6.0...1.0.0-beta.1) (2024-06-27)

Merged changes from all beta versions are now available in the main branch ([PR #106](https://github.com/attentive-mobile/attentive-ios-sdk/pull/106)).

## [1.0.0-beta.5](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.4...1.0.0-beta.5) (2024-07-15)

### Feature
* Update README ([113](https://github.com/attentive-mobile/attentive-ios-sdk/pull/113)) ([aabeef1](https://github.com/attentive-mobile/attentive-ios-sdk/commit/aabeef1fe453212df624c5b8f0687c4c87fb571b))

## [1.0.0-beta.4](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.3...1.0.0-beta.4) (2024-07-12)

### Feature
* Add request url to SDK framework ([111](https://github.com/attentive-mobile/attentive-ios-sdk/pull/111)) ([1116ad1](https://github.com/attentive-mobile/attentive-ios-sdk/commit/1116ad1a24d495a22ab06b77c62d11a237cff9d1))

## [1.0.0-beta.3](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.2...1.0.0-beta.3) (2024-07-08)

### Feature
* Create documentation for developers that details how to set up the apps locally, test, and release ([108](https://github.com/attentive-mobile/attentive-ios-sdk/pull/108)) ([2b7a08c](https://github.com/attentive-mobile/attentive-ios-sdk/commit/2b7a08cef032942ba4848b662fc86f71453f03dc))
* Reduce complexity in ATTNSDK ([109](https://github.com/attentive-mobile/attentive-ios-sdk/pull/109)) ([c48edeb](https://github.com/attentive-mobile/attentive-ios-sdk/commit/c48edeb25d3798b0553cc00cd85a17c47e4890bb))

## [1.0.0-beta.2](https://github.com/attentive-mobile/attentive-ios-sdk/compare/1.0.0-beta.1...1.0.0-beta.2) (2024-06-27)

### Bug Fixes
* Release 1.0.0 Beta 1 - Fix ([103](https://github.com/attentive-mobile/attentive-ios-sdk/pull/103)) ([c49d8cc](https://github.com/attentive-mobile/attentive-ios-sdk/commit/c49d8cca52d77a1fc2441ccc0896f97c67ae08dd))

## [1.0.0-beta.1](https://github.com/attentive-mobile/attentive-ios-sdk/compare/0.6.0...1.0.0-beta.1) (2024-06-27)

### Breaking Changes
* Upgraded SDK minimum deployment target from iOS 11 to iOS 14 to support new features from iOS Frameworks.

### Feature
* Add a log level of verbose/standard/light to the SDK Config ([101](https://github.com/attentive-mobile/attentive-ios-sdk/pull/101)) ([0a40997](https://github.com/attentive-mobile/attentive-ios-sdk/commit/0a40997e62803d83731cc35d3b9c95aa5996893f))
* Create (or update) test suite ([100](https://github.com/attentive-mobile/attentive-ios-sdk/pull/100)) ([4e562cd](https://github.com/attentive-mobile/attentive-ios-sdk/commit/4e562cd93f4e17f6f7fd3498076895ec5e8e6fa8))
* Force show creatives on client apps for testing ([97](https://github.com/attentive-mobile/attentive-ios-sdk/pull/97)) ([1a2d81c](https://github.com/attentive-mobile/attentive-ios-sdk/commit/1a2d81cbfbb440638f5c5342225aeb58f11a236e))
* Mobile App Domain Switching ([95](https://github.com/attentive-mobile/attentive-ios-sdk/pull/95)) ([e12028d](e12028d7892ca5fbd785e26b05dfeda4ab187024))

## [0.6.0](https://github.com/attentive-mobile/attentive-ios-sdk/compare/0.5.1...0.6.0) (2024-06-13)

### Breaking Changes
* `ATTNEventTracker.sharedInstance()` returns now and Optional. Update your codebase accordingly to avoid operating over a nil instance.
* For **SPM**, Objective-C target **ATTNSDKFrameworkObjc** was added due to mixed languages limitations in the **Sources/** folder. Please use `import ATTNSDKFrameworkObjc` to access the following global constants.

  | Creative   |
  |------------|
  | CREATIVE_TRIGGER_STATUS_OPENED |
  | CREATIVE_TRIGGER_STATUS_CLOSED |
  | CREATIVE_TRIGGER_STATUS_NOT_OPENED |
  | CREATIVE_TRIGGER_STATUS_NOT_CLOSED |

  | Identity   |
  |------------|
  | IDENTIFIER_TYPE_CLIENT_USER_ID |
  | IDENTIFIER_TYPE_PHONE |
  | IDENTIFIER_TYPE_EMAIL |
  | IDENTIFIER_TYPE_SHOPIFY_ID |
  | IDENTIFIER_TYPE_KLAVIYO_ID |
  | IDENTIFIER_TYPE_CUSTOM_IDENTIFIERS |

### Bug Fixes

* App SDK CocoaPods Download Error ([91](https://github.com/attentive-mobile/attentive-ios-sdk/pull/91)) ([835836f](https://github.com/attentive-mobile/attentive-ios-sdk/commit/835836f8b7268bdb357d2c88fdefea67571ff2de))
  * [**Deprecation**] Cocoapods `attentive-ios-sdk` podspec deprecated in favor of `ATTNSDKFramework`. A Warning will be displayed in the logs after `pod install` or `pod update`.

### Feature

* Migrate SDK to Swift ([92](https://github.com/attentive-mobile/attentive-ios-sdk/pull/92)) ([1c61845](https://github.com/attentive-mobile/attentive-ios-sdk/commit/1c61845c024ebd26ba4b0965ec4939789e76b097))

    * [**Deprecation**] In `ATTNEventTracker`, deprecated `init(domain: String, mode: String)` in favor of `init(domain: String, mode: ATTNSDKMode)`
    * [**Deprecation**] In `ATTNEventTracker`, deprecated `record(_ event: ATTNEvent)` in favor of `record(event: ATTNEvent)`
    * [**Deprecation**] `ATTNCreativeTriggerStatus` created in order to deprecated **Creative** global constants.

      | Global Constants | ATTNCreativeTriggerStatus |  
      |------------|------------|
      | CREATIVE_TRIGGER_STATUS_OPENED | ATTNCreativeTriggerStatus.opened |
      | CREATIVE_TRIGGER_STATUS_CLOSED | ATTNCreativeTriggerStatus.closed |
      | CREATIVE_TRIGGER_STATUS_NOT_OPENED | ATTNCreativeTriggerStatus.notOpened | 
      | CREATIVE_TRIGGER_STATUS_NOT_CLOSED | ATTNCreativeTriggerStatus.notClosed |

    * [**Deprecation**] `ATTNIdentifierType` created in order to deprecated **Identity** global constants.
      | Global Constants | ATTNIdentifierType |  
      |------------|------------|
      | IDENTIFIER_TYPE_CLIENT_USER_ID | ATTNIdentifierType.clientUserId |
      | IDENTIFIER_TYPE_PHONE | ATTNIdentifierType.phone |
      | IDENTIFIER_TYPE_EMAIL | ATTNIdentifierType.email | 
      | IDENTIFIER_TYPE_SHOPIFY_ID | ATTNIdentifierType.shopifyId |
      | IDENTIFIER_TYPE_KLAVIYO_ID | ATTNIdentifierType.klaviyoId | 
      | IDENTIFIER_TYPE_CUSTOM_IDENTIFIERS | ATTNIdentifierType.customIdentifiers |
    

## [0.5.1](https://github.com/attentive-mobile/attentive-ios-sdk/compare/0.5.0...0.5.1) (2024-05-22)

### Bug Fixes

* Fix project structure to push to cocoapods and SPM from one codebase ([83](https://github.com/attentive-mobile/attentive-ios-sdk/pull/83)) ([d2eaaa1](https://github.com/attentive-mobile/attentive-ios-sdk/commit/d2eaaa181f4d4a2e5b99b8a1e83c447f2e681be1))

### Feature

* Update documentation to make identify signature more clear ([84](https://github.com/attentive-mobile/attentive-ios-sdk/pull/84)) ([46691f2](https://github.com/attentive-mobile/attentive-ios-sdk/commit/46691f276e02add53c6f6a0af5cd1c13c04c9497))
