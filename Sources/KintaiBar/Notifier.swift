import Foundation
import UserNotifications

final class Notifier {
    static let shared = Notifier()
    private(set) var authorized = false

    func requestAuth() {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { [weak self] granted, _ in
            self?.authorized = granted
        }
    }

    /// Mac のローカル通知 + （有効なら）ntfy でスマホへも送る
    func notify(title: String, body: String) {
        sendLocal(title: title, body: body)
        let s = Settings.shared
        if s.ntfyEnabled {
            sendNtfy(title: title, body: body)
        }
    }

    func sendLocal(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    func sendNtfy(title: String, body: String, completion: ((Bool) -> Void)? = nil) {
        let s = Settings.shared
        guard !s.ntfyTopic.isEmpty, let url = URL(string: s.ntfyServer) else {
            completion?(false)
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "topic": s.ntfyTopic,
            "title": title,
            "message": body,
            "priority": 4,
            "tags": ["alarm_clock"],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req) { _, response, error in
            let ok = error == nil && (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true
            DispatchQueue.main.async { completion?(ok) }
        }.resume()
    }
}
