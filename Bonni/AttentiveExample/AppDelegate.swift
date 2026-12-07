//
//  AppDelegate.swift
//  AttentiveExample
//
//  Created by Adela Gao on 3/4/25.
//

import UIKit
import ATTNSDKFramework
import os
import UserNotifications
import WebKit

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?
    public var attentiveSdk : ATTNSDK?
    public var productListViewModel: ProductListViewModel?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Capture SDK logs into the in-app debug overlay. Must be set before SDK init
        // so initialization logs are retained.
        ATTNSDK.isLogCaptureEnabled = true
        // POC: start observing app lifecycle for the CTA POC report.
        CtaPocRecorder.shared.install()
        initializeAttentiveSdk()
        UNUserNotificationCenter.current().delegate = self
        // Show push permission prompt
        attentiveSdk?.registerForPushNotifications()
        runCtaPocIfRequested()
        return true
    }

    // MARK: POC — not for merge.
    // Launch with `-ctaPocAction cta` or `-ctaPocAction dismiss`. Triggers the creative, then
    // clicks the creative's real CTA or close button through the DOM, so the real creative code,
    // form POST, server redirect and SDK navigation handling all run. Logs every status.
    private func runCtaPocIfRequested() {
        guard let action = UserDefaults.standard.string(forKey: "ctaPocAction") else { return }
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                NSLog("[CTA-POC] app %@", note.name.rawValue)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, let sdk = self.attentiveSdk,
                  let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                  let view = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController?.view else {
                NSLog("[CTA-POC] no SDK or root view")
                return
            }
            let start = Date()
            var didAct = false
            NSLog("[CTA-POC] trigger called, domain=%@ action=%@", sdk.domain, action)
            let record = CtaPocRecorder.shared.startSession(label: "auto \(action)", domain: sdk.domain)
            let handler: (String) -> Void = { status in
                record(status)
                if status == ATTNCreativeTriggerStatus.closed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        NSLog("[CTA-POC] auto report:\n%@", CtaPocRecorder.shared.report())
                    }
                }
                NSLog("[CTA-POC] status=%@ t+%.2fs", status, Date().timeIntervalSince(start))
                guard status == ATTNCreativeTriggerStatus.opened, !didAct else { return }
                didAct = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    self.ctaPocClick(action, in: view, start: start)
                }
            }
            sdk.trigger(view, creativeId: "1230751", handler: handler)
        }
    }

    private func ctaPocClick(_ action: String, in root: UIView, start: Date, attempt: Int = 1) {
        guard let webView = Self.findWebView(in: root) else {
            NSLog("[CTA-POC] no web view found")
            return
        }
        // Clicks the CTA (or the close button). A teaser bubble is opened first, and the page's
        // buttons, inputs and frame URL are logged at each step so an unknown layout can be read.
        let js = """
        (function(action){
          var f = document.getElementById('attentive_creative') || document.querySelector('iframe');
          if (!f) return 'no iframe';
          var d; try { d = f.contentDocument; } catch (e) { return 'iframe error ' + e; }
          if (!d) return 'no iframe document';
          var desc = function(b){ return (b.id || '-') + '|' + (b.getAttribute('data-testid') || '') + '|' + (b.type || b.tagName) + '|' + (b.innerText || b.value || '').trim().replace(/\\s+/g, ' ').slice(0, 40); };
          var all = Array.from(d.querySelectorAll('button, a[href], input')).map(desc);
          var info = ' frame=' + (d.location && d.location.href) + ' items: ' + all.join(' ;; ');
          var el;
          if (action === 'cta') {
            var email = Array.from(d.querySelectorAll('input[type="email"]')).find(function(i){ return i.offsetParent !== null && !i.value; });
            if (email) {
              var setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
              setter.call(email, 'cta-poc-test@example.com');
              email.dispatchEvent(new Event('input', { bubbles: true }));
              email.dispatchEvent(new Event('change', { bubbles: true }));
              info = ' filled test email;' + info;
            }
            el = Array.from(d.querySelectorAll('button[id^="ctabutton"]')).find(function(b){ return b.offsetParent !== null; });
            if (!el) {
              var subs = Array.from(d.querySelectorAll('button[type="submit"], button'))
                .filter(function(b){ return !/close/i.test((b.id || '') + (b.getAttribute('data-testid') || '') + (b.getAttribute('aria-label') || '')) && b.offsetParent !== null; });
              var bubble = d.getElementById('bubbleWrapper');
              if (bubble && subs.length === 1 && subs[0] === bubble) { bubble.click(); return 'opened bubble;' + info; }
              el = subs[subs.length - 1];
            }
          } else {
            el = d.querySelector('[data-testid="closeIcon"]') || d.querySelector('[aria-label*="lose" i]') || d.querySelector('button[id*="lose" i]');
          }
          if (!el) return 'target not found;' + info;
          el.click();
          return 'clicked ' + desc(el) + ';' + info;
        })('\(action)')
        """
        NSLog("[CTA-POC] click attempt %d starting (app state=%d)", attempt, UIApplication.shared.applicationState.rawValue)
        webView.evaluateJavaScript(js) { result, error in
            let text = (result as? String) ?? String(describing: error)
            NSLog("[CTA-POC] click result t+%.2fs attempt %d: %@", Date().timeIntervalSince(start), attempt, text)
            // Keep stepping through pages until the app leaves the foreground (Messages opened).
            if action == "cta", attempt < 6, UIApplication.shared.applicationState != .background,
               text.hasPrefix("opened bubble") || text.hasPrefix("clicked") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    self.ctaPocClick(action, in: root, start: start, attempt: attempt + 1)
                }
            }
        }
    }

    private static func findWebView(in view: UIView) -> WKWebView? {
        if let webView = view as? WKWebView { return webView }
        for subview in view.subviews {
            if let found = findWebView(in: subview) { return found }
        }
        return nil
    }

    private func initializeAttentiveSdk() {
        // Intialize the Attentive SDK. Replace with your Attentive domain to test
        // with your Attentive account.
        // This only has to be done once per application lifecycle
        let pushEnabled = UserDefaults.standard.object(forKey: "attentivePushEnabled") as? Bool ?? true
        // The SDK doesn't persist the domain, so restore the last one picked via Settings' "Switch domain".
        // POC — not for merge: always start on the games domain, ignoring any domain
        // saved by an earlier "Switch domain", so the on-device CTA test runs against its creative.
        let domain = "games"
        UserDefaults.standard.set(domain, forKey: "attentiveDomain")
        NSLog("[CTA-POC] SDK initialized with domain=%@", domain)
        let sdk = ATTNSDK(domain: domain, mode: .production, pushEnabled: pushEnabled)
        attentiveSdk = sdk

        // Initialize the ATTNEventTracker. This must be done before the ATTNEventTracker can be used to send any events. It only has to be done once per applicaiton lifecycle.
        ATTNEventTracker.setup(with: sdk)

        sdk.useV2Endpoint = UserDefaults.standard.bool(forKey: "attentiveUseV2Endpoint")

        // Opt in to SDK-driven push deep link navigation (default is false so upgrading hosts
        // that already navigate on the broadcasts don't double-navigate; the inbox equivalent,
        // automaticallyOpensInboxDeepLinks, is already on by default). Bonni has no
        // broadcast-driven navigation of its own, so the SDK opens the URLs, which route
        // back into DeepLinkRouter via the bonni:// scheme handlers.
        sdk.automaticallyOpensPushDeepLinks = true

        // Register the current user with the Attentive SDK by calling the `identify` method. Each identifier is optional, but the more identifiers you provide the better the Attentive SDK will function.
        // Every time any identifiers are added/changed, call the SDK's "identify" method
        // sdk.identify(AppDelegate.createUserIdentifiers())
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            guard let self = self else { return }
            let authStatus = settings.authorizationStatus
            attentiveSdk?.registerDeviceToken(deviceToken, authorizationStatus: authStatus, callback: { data, url, response, error in
                DispatchQueue.main.async {
                    self.attentiveSdk?.handleRegularOpen(authorizationStatus: authStatus)
                }
            })
        }

        // Please disregard below. These are for internal debugging purposes only.
        // Store device token as string for display on settings screen.
        let tokenString = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()

        UserDefaults.standard.set(tokenString, forKey: "deviceTokenForDisplay")
        NotificationCenter.default.post(name: NSNotification.Name("DeviceTokenUpdated"), object: nil)

        //store deviceToken as data type for sample app testing on settings screen that needs a data type to manually send push tokens
        UserDefaults.standard.set(deviceToken, forKey: "deviceTokenData")
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        attentiveSdk?.failedToRegisterForPush(error)
    }

    // MARK: - Deep Link Handling (for iOS versions without SceneDelegate)

    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey : Any] = [:]) -> Bool {
        return DeepLinkRouter.shared.handle(url: url)
    }

    public static func createUserIdentifiers() -> [String: Any] {
        [
            ATTNIdentifierType.phone: "",
            ATTNIdentifierType.email: "someemail@email.com",
            ATTNIdentifierType.clientUserId: "APP_USER_ID",
            ATTNIdentifierType.shopifyId: "207119551",
            ATTNIdentifierType.klaviyoId: "555555",
            ATTNIdentifierType.customIdentifiers: ["customId": "customIdValue"]
        ]
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let presentationOptions: UNNotificationPresentationOptions = [.alert, .sound, .badge]
        completionHandler(presentationOptions)
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let authStatus = settings.authorizationStatus
            DispatchQueue.main.async {
                switch UIApplication.shared.applicationState {
                case .active:
                    self.attentiveSdk?.handleForegroundPush(response: response, authorizationStatus: authStatus)

                case .background, .inactive:
                    self.attentiveSdk?.handlePushOpen(response: response, authorizationStatus: authStatus)

                @unknown default:
                    self.attentiveSdk?.handlePushOpen(response: response, authorizationStatus: authStatus)
                }
            }
        }
        completionHandler()
    }
}
