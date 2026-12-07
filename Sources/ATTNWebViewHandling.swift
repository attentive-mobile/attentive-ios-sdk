//
//  ATTNWebViewHandling.swift
//  attentive-ios-sdk-framework
//
//  Created by Vladimir - Work on 2024-07-04.
//

import Foundation
@preconcurrency import WebKit

protocol ATTNWebViewHandling {
    func launchCreative(parentView view: UIView, creativeId: String?, handler: ATTNCreativeTriggerCompletionHandler?)
    func closeCreative()
}

class ATTNWebViewHandler: NSObject, ATTNWebViewHandling {
    private enum Constants {
        static var visibilityEvent: String { "document-visibility:" }
        static var scriptMessageHandlerName: String { "log" }
    }

    private enum ScriptStatus {
        case success
        case timeout
        case unknown(String)

        static func getRawValue(from value: Any) -> Self? {
            guard let stringValue = value as? String else { return nil }
            switch stringValue {
            case "SUCCESS":
                return .success
            case "TIMED OUT":
                return .timeout
            default:
                return .unknown(stringValue)
            }
        }
    }

    // Internal (rather than private) so tests can drive alternate paths via subclasses.
    weak var webViewProvider: ATTNWebViewProviding?
    private var urlBuilder: ATTNCreativeUrlProviding
    // a serial dispatch queue to synchronize access to webview to prevent race condition
    private let creativeQueue = DispatchQueue(label: "com.attentive.creativeQueue")
    private let stateManager: ATTNCreativeStateManager
    // Minimized creative's frame (when creative is minimized to a bubble instead of full screen)
    private(set) var minimizedFrame: CGRect?
    func updateMinimizedFrame(_ frame: CGRect) {
        minimizedFrame = frame
    }

    // Monotonic id incremented on every launchCreative call. Every async callback
    // captures the epoch under which it was scheduled and no-ops if a newer launch
    // has since started — this prevents a stale timer / JS completion from a
    // previous launch tearing down the current one's WebView.
    // Reads/writes are confined to creativeQueue (the same serial queue used for
    // launch orchestration and the native timeout).
    private var currentLaunchEpoch: UInt64 = 0

    // Lowercased emails reported to the host since the last launch, so a `LEAD` that repeats an
    // email an earlier page already reported isn't reported again. Main-thread only: script
    // messages arrive on the main thread, and launches clear it there.
    private var reportedLeadEmails = Set<String>()

    // Whether `.ctaOpenedMessages` has been reported since the last launch, so a CTA that
    // navigates to `sms:` more than once (a redirect, a double tap) reports it once. Main-thread
    // only, like `reportedLeadEmails`.
    private var didReportCtaOpenedMessages = false

    // Injectable for tests so the launching-timeout unit tests don't have to wait
    // the full 5s per case.
    let launchTimeoutInterval: TimeInterval

    init(webViewProvider: ATTNWebViewProviding,
             creativeUrlBuilder: ATTNCreativeUrlProviding = ATTNCreativeUrlProvider(),
             stateManager: ATTNCreativeStateManager = .shared,
             launchTimeoutInterval: TimeInterval = 5.0) {
        self.webViewProvider = webViewProvider
        self.urlBuilder = creativeUrlBuilder
        self.stateManager = stateManager
        self.launchTimeoutInterval = launchTimeoutInterval
    }

    func makeWebView(launchEpoch: UInt64 = 0) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: Constants.scriptMessageHandlerName)

        let userScriptWithEventListener = #"window.addEventListener('message', function(event) { if (event.data && event.data.__attentive) { var message = event.data.__attentive; if (typeof message === 'object' && !Array.isArray(message)) { message = Object.assign({}, message, { \#(ATTNCreativeEmailLeadParser.senderOriginKey): event.origin }); } window.webkit.messageHandlers.log.postMessage(message); } }, false); window.addEventListener('visibilitychange', function(event) { window.webkit.messageHandlers.log.postMessage("\#(Constants.visibilityEvent) " + document.hidden); }, false);"#
        let userScript = WKUserScript(source: userScriptWithEventListener, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        configuration.userContentController.addUserScript(userScript)
        let webView = CustomWebView(frame: .zero, configuration: configuration)
        webView.launchEpoch = launchEpoch
        webView.onRemovedFromWindow = { [weak self] in
            // Only close if the creative is currently open.
            if let strongSelf = self, strongSelf.stateManager.getState() != .closed {
                strongSelf.closeCreative()
            }
        }
        return webView
    }

    func launchCreative(
        parentView view: UIView,
        creativeId: String? = nil,
        handler: ATTNCreativeTriggerCompletionHandler? = nil
    ) {
        let creativeIdLog = creativeId ?? "default"
        Loggers.creative.debug("Launching creative - Visitor ID: \(self.userIdentity.visitorId, privacy: .public), Creative ID: \(creativeIdLog, privacy: .public), Domain: \(self.domain, privacy: .public)")

        guard stateManager.compareAndSet(from: .closed, to: .launching) else {
            Loggers.creative.debug("Attempted to trigger creative, but creative is already launching or open. Taking no action - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")
            return
        }

        creativeQueue.async { [weak self] in
            guard let self = self else { return }
            self.currentLaunchEpoch &+= 1
            let epoch = self.currentLaunchEpoch
            guard let webViewProvider = self.webViewProvider else {
                Loggers.creative.error("Cannot show creative: webViewProvider is nil - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")
                return
            }

            webViewProvider.parentView = view
            webViewProvider.triggerHandler = handler

            Loggers.creative.debug("Showing creative - Visitor ID: \(self.userIdentity.visitorId), Domain: \(self.domain, privacy: .public)")

            // Time out logic in case creative doesn't launch
            creativeQueue.asyncAfter(deadline: .now() + self.launchTimeoutInterval) { [weak self] in
                self?.reportNotOpenedAndTearDown(epoch: epoch, reason: "creative launch timed out")
            }

            Loggers.creative.debug("The iOS version is new enough, continuing to show the Attentive creative.")

            let creativePageUrl = urlBuilder.buildCompanyCreativeUrl(
                configuration: ATTNCreativeUrlConfig(
                    domain: domain,
                    creativeId: creativeId,
                    mode: mode.rawValue,
                    userIdentity: userIdentity
                )
            )

            Loggers.creative.debug("Requesting creative page url: \(creativePageUrl, privacy: .public)" )

            guard let url = URL(string: creativePageUrl) else {
                Loggers.creative.error("Failed to create URL from creative page URL string - Visitor ID: \(self.userIdentity.visitorId, privacy: .public), URL String: \(creativePageUrl, privacy: .public)")
                stateManager.updateState(.closed)
                return
            }

            Loggers.creative.debug("Setting up WebView for creative - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let request = URLRequest(url: url)
                let configuration = WKWebViewConfiguration()
                configuration.userContentController.add(self, name: Constants.scriptMessageHandlerName)

                let jsEventListeners =
                    "window.addEventListener('message', (event) => {" +
                    "if (event.data && event.data.__attentive) {" +
                    "window.webkit.messageHandlers.log.postMessage(" +
                    "event.data.__attentive.action);}}, false);" +
                    "window.addEventListener('visibilitychange', (event) => {" +
                    "window.webkit.messageHandlers.log.postMessage(" +
                    "`%@ ${document.hidden}`);}, false);"
                let userScriptWithEventListener = String(
                    format: jsEventListeners,
                    Constants.visibilityEvent
                )
                let userScript = WKUserScript(source: userScriptWithEventListener, injectionTime: .atDocumentStart, forMainFrameOnly: false)
                configuration.userContentController.addUserScript(userScript)
                // Prevent dupes
                if let existingWebView = webViewProvider.webView {
                    DispatchQueue.main.async {
                        existingWebView.removeFromSuperview()
                        existingWebView.stopLoading()
                    }
                    webViewProvider.webView = nil
                }
                self.reportedLeadEmails.removeAll()
                self.didReportCtaOpenedMessages = false
                webViewProvider.webView = self.makeWebView(launchEpoch: epoch)

                guard let webView = webViewProvider.webView as? CustomWebView else { return }

                webView.navigationDelegate = self
                webView.load(request)

                guard let parent = webViewProvider.parentView else { return }
                parent.addSubview(webView)

                webView.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    webView.topAnchor.constraint(equalTo: parent.topAnchor),
                    webView.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
                    webView.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                    webView.trailingAnchor.constraint(equalTo: parent.trailingAnchor)
                ])

                if self.mode == .debug {
                    webViewProvider.parentView?.addSubview(webView)
                } else {
                    webView.isOpaque = false
                    webView.backgroundColor = .clear
                }
            }
        }
    }

    func closeCreative() {
        creativeQueue.async { [weak self] in
            guard let self = self else { return }
            // Guard against re-entry: closeCreative can fire from the CLOSE script
            // message and from onRemovedFromWindow in quick succession. If state is
            // already `.closed`, some earlier caller already ran teardown — no-op
            // so we don't fire `.closed` twice or race on teardown.
            guard self.stateManager.getState() != .closed else { return }
            self.stateManager.updateState(.closed)
            self.detachAndNullWebView(logContext: "Successfully closed creative - Visitor ID: \(self.userIdentity.visitorId)")
            let handler = self.webViewProvider?.triggerHandler
            DispatchQueue.main.async {
                handler?(ATTNCreativeTriggerStatus.closed)
            }
        }
    }

    /// Reports `.notOpened` and tears down the WebView, but only if `epoch` matches
    /// the current launch. A stale callback from a previous launch (e.g. a not-yet-
    /// fired 5s asyncAfter, a late JS completion after stopLoading) is silently
    /// dropped so it can't tear down a healthy WebView belonging to a subsequent
    /// launch.
    /// Internal (rather than private) so test doubles can drive the real teardown
    /// path from stubbed delegate methods.
    func reportNotOpenedAndTearDown(epoch: UInt64, reason: String) {
        creativeQueue.async { [weak self] in
            guard let self = self else { return }
            guard epoch == self.currentLaunchEpoch else { return }
            guard self.stateManager.compareAndSet(from: .launching, to: .closed) else { return }
            Loggers.creative.error("Creative not opened: \(reason, privacy: .public)")
            let handler = self.webViewProvider?.triggerHandler
            DispatchQueue.main.async {
                handler?(ATTNCreativeTriggerStatus.notOpened)
            }
            self.detachAndNullWebView(logContext: "Teardown after \(reason)")
        }
    }

    /// Reports `.ctaOpenedMessages` to the trigger handler at most once per launch.
    /// Called on the main thread from the navigation delegate, before Messages opens.
    /// Internal (rather than private) so tests can drive it without a `WKNavigationAction`.
    func reportCtaOpenedMessagesIfNeeded() {
        guard !didReportCtaOpenedMessages else { return }
        guard stateManager.getState() != .closed else { return }
        didReportCtaOpenedMessages = true
        Loggers.creative.debug("Creative CTA opened Messages")
        webViewProvider?.triggerHandler?(ATTNCreativeTriggerStatus.ctaOpenedMessages)
    }

    /// JS reported the creative iframe is present. Gate the `.launching → .open`
    /// transition on the epoch check so a stale JS-success from an old webview
    /// can't flip a new launch's state and disable its native timeout guard.
    private func handleJSSuccess(epoch: UInt64) {
        creativeQueue.async { [weak self] in
            guard let self = self else { return }
            guard epoch == self.currentLaunchEpoch else { return }
            // Transition out of .launching so the native 5s timeout can't tear
            // down a successfully-rendered creative in the window between
            // .opened firing and IMPRESSION arriving.
            guard self.stateManager.compareAndSet(from: .launching, to: .open) else { return }
            Loggers.creative.debug("Found creative iframe, showing WebView.")
            let handler = self.webViewProvider?.triggerHandler
            DispatchQueue.main.async {
                handler?(ATTNCreativeTriggerStatus.opened)
            }
        }
    }

    /// Shared cleanup primitive for both `closeCreative` (successful dismissal) and
    /// `reportNotOpenedAndTearDown` (failed launch). Detaches the delegate, removes
    /// the view from its parent, stops the load, clears scripts, and nils the
    /// provider's reference. Idempotent — safe to call when there's no webView.
    private func detachAndNullWebView(logContext: String) {
        weak var tornDownWebView = webViewProvider?.webView
        weak var tornDownParent = webViewProvider?.parentView

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let webView = self.webViewProvider?.webView {
                webView.navigationDelegate = nil
                webView.removeFromSuperview()
                webView.stopLoading()
                webView.configuration.userContentController.removeAllUserScripts()
                webView.configuration.userContentController.removeScriptMessageHandler(forName: Constants.scriptMessageHandlerName)
            }
            // Always clear the provider's reference — even if no webView was
            // present (the launch's setup main-hop hadn't yet run). This makes
            // teardown observable to hosts that key off `provider.webView == nil`.
            self.webViewProvider?.webView = nil
            // Verify the detach actually happened. If this ever logs FAIL, the
            // WebView is leaking somewhere and we have a bug.
            let providerCleared = (self.webViewProvider?.webView == nil)
            let stillAttached = tornDownWebView.map { tornDownParent?.subviews.contains($0) ?? false } ?? false
            let passed = providerCleared && !stillAttached
            Loggers.creative.debug("\(logContext, privacy: .public) — \(passed ? "PASS" : "FAIL", privacy: .public) (providerCleared=\(providerCleared ? "YES" : "NO", privacy: .public), stillAttachedToParent=\(stillAttached ? "YES" : "NO", privacy: .public))")
        }
    }
}

extension ATTNWebViewHandler: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard #available(iOS 14.0, *) else { return }
        let asyncJs =
                """
                var p = new Promise(resolve => {
                        var timeoutHandle = null;
                        const interval = setInterval(function() {
                                e = document.querySelector('iframe');
                                if(e && e.id === 'attentive_creative') {
                                        clearInterval(interval);
                                        resolve('SUCCESS');
                                        if (timeoutHandle != null) {
                                                clearTimeout(timeoutHandle);
                                        }
                                }
                        }, 100);
                        timeoutHandle = setTimeout(function() {
                                clearInterval(interval);
                                resolve('TIMED OUT');
                        }, 5000);
                });
                var status = await p;
                return status;
                """
        // Read the epoch off THIS webView (stamped in makeWebView), not off self —
        // otherwise a late JS completion from an old webview would carry the newest
        // handler-level epoch and tear down the current launch.
        let epoch = (webView as? CustomWebView)?.launchEpoch ?? 0
        webView.callAsyncJavaScript(
            asyncJs,
            in: nil,
            in: .defaultClient
        ) { [weak self] result in
            guard let self = self else { return }
            guard case let .success(statusAny) = result else {
                self.reportNotOpenedAndTearDown(epoch: epoch, reason: "no status returned from JS")
                return
            }

            switch ScriptStatus.getRawValue(from: statusAny) {
            case .success:
                self.handleJSSuccess(epoch: epoch)
            case .timeout:
                self.reportNotOpenedAndTearDown(epoch: epoch, reason: "JS iframe-detection timed out")
            case .unknown(let statusString):
                self.reportNotOpenedAndTearDown(epoch: epoch, reason: "unknown JS status: \(statusString)")
            default: break
            }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            Loggers.creative.error("Navigation policy decision: URL is nil, canceling navigation - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")
            decisionHandler(.cancel)
            return
        }

        if url.scheme == "sms" {
            Loggers.creative.debug("Opening SMS URL externally: \(url, privacy: .public) - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")
            // Report before handing off: once Messages opens the host app is usually suspended,
            // so anything reported after the hand-off may arrive late or not at all.
            reportCtaOpenedMessagesIfNeeded()
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        } else if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            if navigationAction.targetFrame == nil {
                Loggers.creative.debug("Opening URL in external browser (no target frame): \(url, privacy: .public) - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
            } else {
                Loggers.creative.debug("Allowing navigation to URL: \(url, privacy: .public) - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")
                decisionHandler(.allow)
            }
        } else {
            Loggers.creative.debug("Allowing navigation with scheme: \(url.scheme ?? "unknown", privacy: .public) - Visitor ID: \(self.userIdentity.visitorId, privacy: .public)")
            decisionHandler(.allow)
        }
    }
}

extension ATTNWebViewHandler: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let origin = message.frameInfo.securityOrigin
        handleScriptMessage(message.body, originProtocol: origin.protocol, originHost: origin.host)
    }

    /// Handles a message posted by the creative page. Separate from the `WKScriptMessageHandler`
    /// method because `WKScriptMessage` and `WKSecurityOrigin` can't be created in tests.
    func handleScriptMessage(_ rawBody: Any, originProtocol: String, originHost: String) {
        let messageBody = rawBody as? String ?? "Empty"
        Loggers.creative.debug("Web event message: \(messageBody, privacy: .public). is creative open: \(self.stateManager.getState() == .open ? "YES" : "NO", privacy: .public)")

        if messageBody == "CLOSE" {
            closeCreative()
            return
        }

        guard let parent = self.webViewProvider?.parentView else { return }

        guard let body = rawBody as? [String: Any],
                    let action = body["action"] as? String else {
            return
        }

        switch action {
        case "CLOSE":
            closeCreative()

        case "IMPRESSION":
            stateManager.updateState(.open)
            Loggers.creative.debug("Creative opened and generated impression event")

        case ATTNCreativeEmailLeadParser.action, ATTNCreativeEmailLeadParser.leadAction:
            handleEmailLead(action: action, body: body, originProtocol: originProtocol, originHost: originHost)

        case String(format: "%@ true", Constants.visibilityEvent)
            where stateManager.getState() == .open:
            Loggers.creative.debug("document-visibility: true — suppressing premature closure")

        case "RESIZE_FRAME":
            guard let style = body["style"] as? [String: Any] else {
                Loggers.creative.debug("RESIZE_FRAME received but style missing.")
                return
            }

            func parsePx(_ value: String?) -> CGFloat? {
                guard let str = value?.trimmingCharacters(in: .whitespaces),
                            str.hasSuffix("px"),
                            let doubleValue = Double(str.replacingOccurrences(of: "px", with: "")) else {
                    return nil
                }
                return CGFloat(doubleValue)
            }

            guard let width = parsePx(style["width"] as? String),
                        let height = parsePx(style["height"] as? String),
                        let left = parsePx(style["left"] as? String),
                        let bottom = parsePx(style["bottom"] as? String) else {
                Loggers.creative.debug("RESIZE_FRAME style has non-px or missing values. Defaulting to fullscreen.")
                // The same main-queue hop as the px case below, so RESIZE_FRAME messages
                // take effect in the order they arrive.
                DispatchQueue.main.async {
                    if let customWebView = self.webViewProvider?.webView as? CustomWebView {
                        customWebView.updateInteractiveHitAreaToFullView()
                        Loggers.creative.debug("Creative interactive area updated to the full web view: \(customWebView.bounds.width, privacy: .public)x\(customWebView.bounds.height, privacy: .public)")
                    }
                }
                return
            }

            let safeFrame = parent.safeAreaLayoutGuide.layoutFrame
            let flippedY = safeFrame.maxY - bottom - height
            let adjustedX = safeFrame.minX + left
            let newArea = CGRect(x: adjustedX, y: flippedY, width: width, height: height)

            // 100 is a magic number that helps determine if a creative is full screen
            let isFullscreen = height >= 100
            Loggers.creative.debug("Resizing creative to \(isFullscreen ? "fullscreen" : "bubble", privacy: .public)")

            DispatchQueue.main.async {
                if let customWebView = self.webViewProvider?.webView as? CustomWebView {
                    customWebView.updateInteractiveHitArea(newArea)
                    Loggers.creative.debug("Creative interactive area updated to: x: \(newArea.minX, privacy: .public), y: \(newArea.minY, privacy: .public), width: \(newArea.width, privacy: .public), height: \(newArea.height, privacy: .public)")
                }
            }

        default:
            break
        }
    }

    private func handleEmailLead(action: String, body: [String: Any], originProtocol: String, originHost: String) {
        // The frame that calls the message handler and the frame that sent the original
        // `postMessage` can differ, so both must be the creative page.
        let senderOrigin = body[ATTNCreativeEmailLeadParser.senderOriginKey] as? String
        guard ATTNCreativeEmailLeadParser.isTrustedOrigin(protocol: originProtocol, host: originHost),
              ATTNCreativeEmailLeadParser.isTrustedSenderOrigin(senderOrigin) else {
            Loggers.creative.debug("Ignoring \(action, privacy: .public) from untrusted origin: \(originHost, privacy: .public), sender \(senderOrigin ?? "nil", privacy: .public)")
            return
        }
        let lead: ATTNCreativeEmailLead
        if action == ATTNCreativeEmailLeadParser.action {
            guard let emailLead = ATTNCreativeEmailLeadParser.parse(body) else { return }
            if let email = emailLead.email {
                reportedLeadEmails.insert(email.lowercased())
            }
            lead = emailLead
        } else {
            guard let newLead = ATTNCreativeEmailLeadParser.parseLead(body),
                  let email = newLead.email,
                  reportedLeadEmails.insert(email.lowercased()).inserted else {
                Loggers.creative.debug("Creative LEAD received without a new email")
                return
            }
            lead = newLead
        }
        // The email is the user's personal data, so log only whether one was present. Not
        // `privacy: .private`: `ATTNLogger` ignores per-argument privacy and writes the whole
        // message as public, and also keeps it in the in-app log buffer (MSDK-555).
        Loggers.creative.debug("Creative email lead received: has email \(lead.email != nil, privacy: .public), creative \(lead.creativeId ?? "nil", privacy: .public)")
        webViewProvider?.didReceiveCreativeEmailLead(lead)
    }
}

fileprivate extension ATTNWebViewHandler {
    var domain: String {
        webViewProvider?.getDomain() ?? ""
    }
    var mode: ATTNSDKMode {
        webViewProvider?.getMode() ?? .production
    }
    var userIdentity: ATTNUserIdentity {
        webViewProvider?.getUserIdentity() ?? .init()
    }
}
/// Web view with custom hit area where only touches inside the interactive area are handled. This allows users to interact with rest of the app when creative is minimized to a bubble; also calls a closure when it is removed from its window to detect when it's no longer on screen.
class CustomWebView: WKWebView {

    /// Set by `ATTNWebViewHandler.makeWebView` to bind this webview to the
    /// specific launch that created it. Delegate callbacks pass this epoch back
    /// to `reportNotOpenedAndTearDown` so a stale callback from an old webview
    /// can't tear down a newer launch's webview.
    var launchEpoch: UInt64 = 0

    var interactiveHitArea: CGRect = .zero {
        didSet {
            self.setNeedsLayout()
            self.layoutIfNeeded()
        }
    }

    var onRemovedFromWindow: (() -> Void)?
    var lastKnownHitArea: CGRect = .zero

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        setupLifecycleObserver()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupLifecycleObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleDidBecomeActive() {
        updateScrollBehavior()
        Loggers.creative.debug("handleDidBecomeActive: lastKnownHitArea width and height: \(self.lastKnownHitArea.width, privacy: .public)x\(self.lastKnownHitArea.height, privacy: .public)")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// True while a full-screen creative shows: touches anywhere in the web view count, at
    /// whatever size it has now.
    private var hitAreaCoversFullView = false

    /// The area that takes touches right now.
    private var activeHitArea: CGRect {
        hitAreaCoversFullView ? bounds : interactiveHitArea
    }

    func updateInteractiveHitArea(_ newArea: CGRect) {
        hitAreaCoversFullView = false
        interactiveHitArea = newArea
        lastKnownHitArea = newArea
    }

    /// Lets the whole web view take touches, following its size as it changes. Used for
    /// full-screen creatives. The screen's bounds are not the web view's: on iPhone Duo,
    /// `UIScreen.main` reports the outer screen while the app is on the inner one, and a
    /// fixed rect goes stale when the view rotates or the device folds (MSDK-571).
    func updateInteractiveHitAreaToFullView() {
        hitAreaCoversFullView = true
        interactiveHitArea = bounds
        lastKnownHitArea = bounds
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return activeHitArea.contains(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if activeHitArea.contains(point) {
            return super.hitTest(point, with: event)
        }
        return nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Ensure gesture state remains consistent across navigation stack transitions
        updateScrollBehavior()

        // If the web view's window becomes nil, it's no longer on screen.
        if self.window == nil {
            onRemovedFromWindow?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateScrollBehavior()
    }

    private func updateScrollBehavior() {
        let hitArea = activeHitArea
        let shouldReceiveTouches = !hitArea.isEmpty && bounds.intersects(hitArea)

        scrollView.isScrollEnabled = shouldReceiveTouches
        scrollView.isUserInteractionEnabled = shouldReceiveTouches

        // Disable/enable gesture recognizers based on current active area
        scrollView.gestureRecognizers?.forEach { $0.isEnabled = shouldReceiveTouches }
    }
}

extension UIViewController {
    /// Returns true if the view controller is presented modally.
    var isModal: Bool {
        // If there's a presenting view controller, then we're modal…
        if self.presentingViewController != nil {
            return true
        }
        // Or if we're embedded in a navigation controller that itself was presented modally:
        if let nav = self.navigationController, nav.presentingViewController?.presentedViewController == nav {
            return true
        }
        // Or if we're embedded in a tab bar controller that was presented modally:
        if let tab = self.tabBarController, tab.presentingViewController is UITabBarController {
            return true
        }
        return false
    }
}

extension UIView {
    var parentViewController: UIViewController? {
        var responder: UIResponder? = self
        while responder != nil {
            responder = responder?.next
            if let viewController = responder as? UIViewController {
                return viewController
            }
        }
        return nil
    }
}
