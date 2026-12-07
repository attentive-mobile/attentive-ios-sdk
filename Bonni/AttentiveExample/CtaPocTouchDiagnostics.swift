//
//  CtaPocTouchDiagnostics.swift
//  AttentiveExample
//
//  POC only, not for merge. Diagnoses "nothing is tappable" on device: logs a main-thread
//  heartbeat (to spot a hang), every touch the app's main window receives and which view it hit,
//  and the window stack (to spot a window covering the app).
//

import UIKit

/// The app's main window. Logs each touch it receives before handing it to UIKit.
final class CtaPocTouchWindow: UIWindow {
    override func sendEvent(_ event: UIEvent) {
        if event.type == .touches, let touches = event.allTouches {
            for touch in touches where touch.phase == .began || touch.phase == .ended {
                let point = touch.location(in: self)
                let hit = touch.view.map { String(describing: type(of: $0)) } ?? "nil"
                NSLog("[CTA-POC][touch] main window got touch %@ at (%.0f, %.0f) -> view %@",
                      touch.phase == .began ? "began" : "ended", point.x, point.y, hit)
            }
        }
        super.sendEvent(event)
    }
}

enum CtaPocTouchDiagnostics {
    private static var heartbeatTimer: Timer?
    private static var beats = 0

    static func start(in scene: UIWindowScene) {
        NSLog("[CTA-POC][diag] diagnostics on: heartbeat every 2s, touch logging, window stack at 1s/5s")
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            beats += 1
            // Stop after 2 minutes so the console stays readable.
            if beats > 60 { heartbeatTimer?.invalidate(); return }
            NSLog("[CTA-POC][diag] main thread alive #%d, app state=%d", beats, UIApplication.shared.applicationState.rawValue)
        }
        for delay in [1.0, 5.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { logWindows(in: scene, label: "t+\(Int(delay))s") }
        }
    }

    static func logWindows(in scene: UIWindowScene, label: String) {
        NSLog("[CTA-POC][diag] window stack %@ (%d windows, scene state=%d):", label, scene.windows.count, scene.activationState.rawValue)
        for window in scene.windows.sorted(by: { $0.windowLevel.rawValue > $1.windowLevel.rawValue }) {
            let root = window.rootViewController.map { String(describing: type(of: $0)) } ?? "nil"
            let top = window.rootViewController.map { topController(from: $0) }.map { String(describing: type(of: $0)) } ?? "nil"
            NSLog("[CTA-POC][diag]   %@ level=%.0f hidden=%d key=%d alpha=%.2f interaction=%d frame=%@ root=%@ top=%@",
                  String(describing: type(of: window)), window.windowLevel.rawValue, window.isHidden, window.isKeyWindow,
                  window.alpha, window.isUserInteractionEnabled, NSCoder.string(for: window.frame), root, top)
        }
    }

    private static func topController(from controller: UIViewController) -> UIViewController {
        if let presented = controller.presentedViewController { return topController(from: presented) }
        if let nav = controller as? UINavigationController, let visible = nav.visibleViewController { return topController(from: visible) }
        return controller
    }
}
