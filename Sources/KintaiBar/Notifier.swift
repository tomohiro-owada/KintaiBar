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

    /// time-sensitive 扱いの通知内容を作る。集中モードを貫通して前面に出やすくなる。
    private func makeContent(title: String, body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        return content
    }

    func sendLocal(title: String, body: String) {
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: makeContent(title: title, body: body), trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// 設定画面のテスト用。許可状態を診断し、結果を文字列で返す。
    func testLocalWithDiagnosis(completion: @escaping (String) -> Void) {
        let center = UNUserNotificationCenter.current()
        func report(_ s: String) { DispatchQueue.main.async { completion(s) } }

        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .denied:
                report("❌ 通知が拒否されています。システム設定 → 通知 → KintaiBar を「許可」にしてください")
            case .notDetermined:
                center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
                    if granted {
                        self.sendChecked(title: "KintaiBar テスト通知", body: "許可ありがとうございます。これが見えればOKです", report: report)
                    } else {
                        report("❌ 許可されませんでした\(error.map { "（\($0.localizedDescription)）" } ?? "")")
                    }
                }
            default:
                // authorized / provisional / ephemeral
                if settings.alertSetting == .disabled {
                    report("⚠️ 許可済みですが通知スタイルが「なし」です。システム設定 → 通知 → KintaiBar でバナー/通知を有効にしてください")
                } else {
                    self.sendChecked(title: "KintaiBar テスト通知", body: "この通知（と音）が出れば設定OKです", report: report)
                }
            }
        }
    }

    private func sendChecked(title: String, body: String, report: @escaping (String) -> Void) {
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: makeContent(title: title, body: body), trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                report("❌ 送信エラー: \(error.localizedDescription)")
            } else {
                report("✅ 送信しました。数秒以内に表示されます（出ない場合は集中モード/おやすみを確認）")
            }
        }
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
            "priority": 5,            // max/urgent: 昼寝からでも気づけるよう最も強い割り込みで鳴らす
            "tags": ["alarm_clock"],
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        URLSession.shared.dataTask(with: req) { _, response, error in
            let ok = error == nil && (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true
            DispatchQueue.main.async { completion?(ok) }
        }.resume()
    }
}
