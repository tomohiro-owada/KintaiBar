import SwiftUI
import AppKit

private func timeToDate(_ t: ReminderTime) -> Date {
    Calendar.current.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: Date()) ?? Date()
}

private struct TimeRow: View {
    let label: String
    @Binding var time: ReminderTime

    var body: some View {
        HStack {
            Toggle(label, isOn: $time.enabled)
            Spacer()
            DatePicker(
                "",
                selection: Binding(
                    get: { timeToDate(time) },
                    set: { date in
                        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                        time.hour = c.hour ?? time.hour
                        time.minute = c.minute ?? time.minute
                    }
                ),
                displayedComponents: .hourAndMinute
            )
            .labelsHidden()
            .disabled(!time.enabled)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings = Settings.shared
    @State private var ntfyTestResult = ""
    @State private var notifyTestResult = ""

    var body: some View {
        Form {
            Section("リマインド時刻（未打刻のときだけ通知）") {
                TimeRow(label: "出勤", time: $settings.clockIn)
                TimeRow(label: "休憩開始（休始）", time: $settings.breakStart)
                TimeRow(label: "休憩終了（休終）", time: $settings.breakEnd)
                TimeRow(label: "退勤", time: $settings.clockOut)
            }
            Section("通知の挙動") {
                Stepper("再通知の間隔: \(settings.repeatMinutes)分（出勤は時間を過ぎたら1分おき）",
                        value: $settings.repeatMinutes, in: 1...60)
                Stepper("通知をやめるまで: \(settings.windowMinutes)分", value: $settings.windowMinutes, in: 30...720, step: 30)
                Stepper("打刻状況チェック間隔: \(settings.checkIntervalMinutes)分", value: $settings.checkIntervalMinutes, in: 1...60)
                Toggle("平日のみ通知する", isOn: $settings.weekdaysOnly)
                Toggle("メニューバーに勤務時間を表示（例 🏢 8:05）", isOn: $settings.showWorkedTimeInMenuBar)
                HStack {
                    Button("通知をテスト") {
                        notifyTestResult = "確認中…"
                        Notifier.shared.testLocalWithDiagnosis { result in
                            notifyTestResult = result
                        }
                        if settings.ntfyEnabled {
                            Notifier.shared.sendNtfy(title: "KintaiBar テスト通知", body: "スマホ通知テスト")
                        }
                    }
                    Text(notifyTestResult).font(.caption).foregroundColor(.secondary)
                }
            }
            Section("休憩の取り戻し忘れ") {
                Toggle("休終忘れを毎分しつこく通知する", isOn: $settings.longBreakAlertEnabled)
                Stepper("休始から \(settings.longBreakThresholdMinutes)分 を超えたら通知",
                        value: $settings.longBreakThresholdMinutes, in: 15...240, step: 5)
                    .disabled(!settings.longBreakAlertEnabled)
                Text("休始の打刻があるのに休終が打刻されないまま指定時間を超えると、休終が打刻されるまで1分ごとに音付きで通知します（曜日・時間帯に関係なく鳴ります）。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("働きすぎアラート") {
                Toggle("一定時間以上の勤務で通知する", isOn: $settings.overworkAlertEnabled)
                Stepper("勤務 \(TodayPunches.formatDuration(settings.overworkThresholdMinutes)) を超えたら通知",
                        value: $settings.overworkThresholdMinutes, in: 240...720, step: 30)
                    .disabled(!settings.overworkAlertEnabled)
                Text("実労働時間（休憩を除く）が指定時間を超えると、退勤するまで5分ごとに音付きで通知します（曜日・時間帯に関係なく鳴ります）。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("位置情報（打刻に必要）") {
                Toggle("打刻時に位置情報を返す", isOn: $settings.geoEnabled)
                HStack {
                    Text("緯度")
                    TextField("latitude", value: $settings.latitude, format: .number.precision(.fractionLength(8)))
                        .disabled(!settings.geoEnabled)
                }
                HStack {
                    Text("経度")
                    TextField("longitude", value: $settings.longitude, format: .number.precision(.fractionLength(8)))
                        .disabled(!settings.geoEnabled)
                }
                Text("WKWebView は標準では位置情報を取れないため、ここで指定した座標を打刻時に返します。初期値は過去の打刻地点です。変更後は打刻ページを開き直してください。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("スマホ通知（ntfy）") {
                Toggle("ntfy でスマホにも通知する", isOn: $settings.ntfyEnabled)
                TextField("トピック名", text: $settings.ntfyTopic)
                    .disabled(!settings.ntfyEnabled)
                TextField("サーバー", text: $settings.ntfyServer)
                    .disabled(!settings.ntfyEnabled)
                HStack {
                    Button("テスト送信") {
                        ntfyTestResult = "送信中…"
                        Notifier.shared.sendNtfy(title: "KintaiBar テスト", body: "この通知が届いていれば設定OKです") { ok in
                            ntfyTestResult = ok ? "✅ 送信できました" : "❌ 送信に失敗しました"
                        }
                    }
                    .disabled(!settings.ntfyEnabled)
                    Text(ntfyTestResult).font(.caption)
                }
                Text("スマホに ntfy アプリ（App Store / Google Play）を入れて、上のトピック名を購読（Subscribe）してください。トピック名を知っている人は誰でも受信できるので、推測されにくい名前のままにしておくのがおすすめです。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 560)
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    static var shared: SettingsWindowController?

    static func show() {
        if shared == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "KintaiBar 設定"
            window.contentViewController = NSHostingController(rootView: SettingsView())
            window.center()
            let controller = SettingsWindowController(window: window)
            window.delegate = controller
            shared = controller
        }
        NSApp.activate(ignoringOtherApps: true)
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        SettingsWindowController.shared = nil
    }
}
