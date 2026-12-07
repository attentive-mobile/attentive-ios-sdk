//
//  CtaPocRecorder.swift
//  AttentiveExample
//
//  POC only, not for merge. Records what happens after a creative is triggered (each trigger
//  status, app lifecycle changes, and the SDK's creative log lines), checks the order, and builds
//  a plain-text report for the Settings screen's "Copy CTA POC report" button. Every line is also
//  printed to the console with a [CTA-POC] prefix.
//

import UIKit
import ATTNSDKFramework

final class CtaPocRecorder {
    static let shared = CtaPocRecorder()

    private struct Event {
        let date: Date
        let kind: String   // "status", "app", "note"
        let value: String
    }

    private final class Session {
        let number: Int
        let label: String
        let start: Date
        let domain: String
        var events: [Event] = []
        init(number: Int, label: String, start: Date, domain: String) {
            self.number = number
            self.label = label
            self.start = start
            self.domain = domain
        }
    }

    private var sessions: [Session] = []
    private var observers: [NSObjectProtocol] = []
    private let launchDate = Date()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private init() {
        let names: [(Notification.Name, String)] = [
            (UIApplication.willResignActiveNotification, "willResignActive"),
            (UIApplication.didEnterBackgroundNotification, "didEnterBackground"),
            (UIApplication.willEnterForegroundNotification, "willEnterForeground"),
            (UIApplication.didBecomeActiveNotification, "didBecomeActive"),
        ]
        for (name, label) in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.record(kind: "app", value: label)
            })
        }
    }

    /// Call at app launch so lifecycle observers are in place before the first trigger.
    func install() {}

    /// Starts a new session and returns the handler to pass to `ATTNSDK.trigger`.
    func startSession(label: String, domain: String) -> (String) -> Void {
        let session = Session(number: sessions.count + 1, label: label, start: Date(), domain: domain)
        sessions.append(session)
        NSLog("[CTA-POC] session #%d started: %@ (domain=%@)", session.number, label, domain)
        return { [weak self] status in
            DispatchQueue.main.async { self?.record(kind: "status", value: status) }
        }
    }

    private func record(kind: String, value: String) {
        guard let session = sessions.last else { return }
        let event = Event(date: Date(), kind: kind, value: value)
        session.events.append(event)
        NSLog("[CTA-POC] #%d t+%.3fs %@ %@", session.number, event.date.timeIntervalSince(session.start), kind, value)
    }

    func reset() {
        sessions.removeAll()
    }

    // MARK: Report

    func report() -> String {
        let device = UIDevice.current
        var lines: [String] = [
            "=== CTA POC REPORT v1 ===",
            "generated: \(Date())",
            "sdk: \(ATTNSDK.sdkVersion)  ios: \(device.systemName) \(device.systemVersion)  model: \(Self.modelIdentifier())",
            "simulator: \(Self.isSimulator)  app launched: \(Self.timeFormatter.string(from: launchDate))",
            "sessions: \(sessions.count)",
        ]
        if sessions.isEmpty {
            lines.append("(no sessions: tap \"CTA POC: show sign-up creative\" first)")
        }
        for (index, session) in sessions.enumerated() {
            let end = index + 1 < sessions.count ? sessions[index + 1].start : Date()
            lines.append("")
            lines.append("--- session #\(session.number): \(session.label) (domain=\(session.domain)) started \(Self.timeFormatter.string(from: session.start)) ---")
            for event in session.events {
                lines.append(String(format: "  t+%7.3fs  %@  %@ %@",
                                    event.date.timeIntervalSince(session.start),
                                    Self.timeFormatter.string(from: event.date), event.kind, event.value))
            }
            lines.append("  sdk creative logs:")
            let logs = ATTNSDK.recentLogs(since: session.start).filter { $0.category == "creative" && $0.date < end }
            if logs.isEmpty { lines.append("    (none captured)") }
            for entry in logs {
                lines.append(String(format: "    t+%7.3fs  [%@] %@",
                                    entry.date.timeIntervalSince(session.start), entry.level, Self.redacted(entry.message)))
            }
            lines.append(contentsOf: verdict(for: session, logs: logs).map { "  " + $0 })
        }
        lines.append("=== END CTA POC REPORT ===")
        return lines.joined(separator: "\n")
    }

    private func verdict(for session: Session, logs: [ATTNLogEntry]) -> [String] {
        let statuses = session.events.filter { $0.kind == "status" }
        func firstDate(_ status: String) -> Date? { statuses.first { $0.value == status }?.date }
        let cta = statuses.filter { $0.value == ATTNCreativeTriggerStatus.ctaOpenedMessages }
        let opened = firstDate(ATTNCreativeTriggerStatus.opened)
        let closed = firstDate(ATTNCreativeTriggerStatus.closed)
        let smsLog = logs.first { $0.message.contains("Opening SMS URL externally") }
        let background = session.events.first { $0.kind == "app" && $0.value == "didEnterBackground" }?.date

        if firstDate(ATTNCreativeTriggerStatus.notOpened) != nil {
            return ["VERDICT: NOT OPENED (no creative served, timed out, or wrong domain). Retry."]
        }
        guard let opened else {
            return ["VERDICT: INCOMPLETE (creative never reported opened)"]
        }

        var problems: [String] = []
        if cta.isEmpty {
            if smsLog != nil { problems.append("SDK opened an sms: URL but no CTA_OPENED_MESSAGES status was reported") }
            if !problems.isEmpty { return ["VERDICT: FAIL"] + problems.map { "  - " + $0 } }
            if closed != nil { return ["VERDICT: DISMISS PATH OK (closed with no CTA event, as expected for an X tap)"] }
            return ["VERDICT: OPEN (no CTA or close yet)"]
        }

        let ctaDate = cta[0].date
        if cta.count > 1 { problems.append("CTA_OPENED_MESSAGES reported \(cta.count) times (expected once)") }
        if ctaDate < opened { problems.append("CTA_OPENED_MESSAGES came before OPENED") }
        if let closed, closed < ctaDate { problems.append("CLOSED came before CTA_OPENED_MESSAGES") }
        if smsLog == nil { problems.append("no 'Opening SMS URL externally' SDK log (turn on log capture?)") }
        if let smsLog, abs(smsLog.date.timeIntervalSince(ctaDate)) > 0.5 {
            problems.append(String(format: "CTA status was %.3fs away from the sms: hand-off", ctaDate.timeIntervalSince(smsLog.date)))
        }
        if let background, background < ctaDate { problems.append("app went to background before the CTA status was reported") }
        if background == nil { problems.append("app never went to background (did Messages open?)") }
        if !problems.isEmpty { return ["VERDICT: FAIL"] + problems.map { "  - " + $0 } }

        var summary = [String(format: "VERDICT: CTA PATH PASS (CTA_OPENED_MESSAGES at t+%.3fs, before close)", ctaDate.timeIntervalSince(session.start))]
        if let closed {
            summary.append(String(format: "  CLOSED %.3fs after the CTA status", closed.timeIntervalSince(ctaDate)))
        } else {
            summary.append("  CLOSED not received yet (expected while the app is in the background)")
        }
        return summary
    }

    /// Drops the prefilled SMS body so a report doesn't carry the full subscribe text.
    private static func redacted(_ message: String) -> String {
        guard let range = message.range(of: "&body=") else { return message }
        let tail = message[range.upperBound...]
        let suffix = tail.range(of: " - Visitor ID:").map { String(tail[$0.lowerBound...]) } ?? ""
        return String(message[..<range.upperBound]) + "<redacted>" + suffix
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private static func modelIdentifier() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
