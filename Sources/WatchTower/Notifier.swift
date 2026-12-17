import AppKit
import CoreGraphics
import UserNotifications

/// Mac notifications and phone push (ntfy) for sessions that need you.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// Called with a session id when a notification is clicked.
    var onOpen: ((String) -> Void)?
    private let settings: AppSettings
    private var lastSent: [String: Date] = [:]

    init(settings: AppSettings) {
        self.settings = settings
        super.init()
    }

    func setup() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func handle(_ alert: SessionAlert) {
        let wanted: Bool
        switch alert.kind {
        case .approval: wanted = settings.notifyApproval
        case .finished: wanted = settings.notifyFinished
        case .errored, .looping: wanted = settings.notifyProblems
        case .quiet: wanted = settings.notifyQuiet
        }

        let name = alert.session.displayName
        let title: String
        switch alert.kind {
        case .approval: title = "\(name) needs your approval"
        case .finished: title = "\(name) finished"
        case .errored: title = "\(name) exited unexpectedly"
        case .looping: title = "\(name) may be stuck in a loop"
        case .quiet: title = "\(name) has gone quiet"
        }

        // At most one notification per session and kind every 20 seconds.
        let throttleKey = "\(alert.session.id)|\(title)"
        if let last = lastSent[throttleKey], Date().timeIntervalSince(last) < 20 { return }
        lastSent[throttleKey] = Date()

        if wanted { postLocal(title: title, body: alert.message, sessionID: alert.session.id) }

        if settings.phoneEnabled, alert.kind != .quiet, wanted || alert.kind == .approval {
            if !settings.phoneOnlyWhenAway || Self.secondsSinceLastInput() >= Double(settings.phoneAwayMinutes * 60) {
                // Keep phone messages short: no commands or file names leave your Mac.
                push(title: title, body: "Open Watch Tower on your Mac to respond.")
            }
        }
    }

    func postLocal(title: String, body: String, sessionID: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if settings.notificationSound { content.sound = .default }
        content.userInfo = ["session": sessionID]
        content.threadIdentifier = sessionID
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Sends a push through ntfy (https://ntfy.sh or your own server).
    func push(title: String, body: String, completion: ((Bool) -> Void)? = nil) {
        let topic = settings.phoneTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        var server = settings.phoneServer.trimmingCharacters(in: .whitespacesAndNewlines)
        while server.hasSuffix("/") { server.removeLast() }
        guard !topic.isEmpty,
              let encoded = topic.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(server)/\(encoded)") else {
            completion?(false)
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body.data(using: .utf8)
        // HTTP headers must be plain ASCII.
        let asciiTitle = String(title.unicodeScalars.map { $0.isASCII ? Character($0) : "?" })
        request.setValue(asciiTitle, forHTTPHeaderField: "Title")
        request.setValue("binoculars", forHTTPHeaderField: "Tags")
        URLSession.shared.dataTask(with: request) { _, response, error in
            let ok = error == nil && ((response as? HTTPURLResponse)?.statusCode ?? 500) < 300
            DispatchQueue.main.async { completion?(ok) }
        }.resume()
    }

    /// Seconds since the last keyboard or mouse input on this Mac.
    static func secondsSinceLastInput() -> Double {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let sessionID = response.notification.request.content.userInfo["session"] as? String
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let sessionID { self?.onOpen?(sessionID) }
            }
        }
        completionHandler()
    }
}
