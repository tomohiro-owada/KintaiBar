import Foundation

/// 設定時刻を過ぎても打刻が無いときだけ通知するリマインダー。
/// 打刻されるまで repeatMinutes おきに再通知し、windowMinutes を過ぎたら諦める。
final class ReminderScheduler {
    private var lastNotified: [String: Date] = [:]

    private struct Rule {
        let key: String
        let time: ReminderTime
        let message: String
        let shouldRemind: (TodayPunches) -> Bool
    }

    private func rules(_ s: Settings) -> [Rule] {
        [
            Rule(key: "clockIn", time: s.clockIn, message: "出勤の打刻がまだです") {
                !$0.has(.clockIn)
            },
            Rule(key: "breakStart", time: s.breakStart, message: "休憩開始（休始）の打刻がまだです") {
                $0.has(.clockIn) && !$0.has(.breakStart) && !$0.has(.clockOut)
            },
            Rule(key: "breakEnd", time: s.breakEnd, message: "休憩終了（休終）の打刻がまだです") {
                $0.has(.breakStart) && !$0.has(.breakEnd) && !$0.has(.clockOut)
            },
            Rule(key: "clockOut", time: s.clockOut, message: "退勤の打刻がまだです") {
                $0.has(.clockIn) && !$0.has(.clockOut)
            },
        ]
    }

    /// 1分ごとに呼ぶ。state/punches は最後のスクレイプ結果。
    func tick(state: WorkState, punches: TodayPunches, now: Date = Date()) {
        let s = Settings.shared
        // 打刻時刻は freee=JST 基準。Mac のタイムゾーンに依らず JST で時刻・曜日を評価する。
        let cal = jstCalendar
        guard state != .unknown else { return }
        let dayKey = dayString(now)

        // 休憩が長すぎ（休始のまま休終忘れ）の警告。曜日・時間帯に関係なく、
        // しきい値を超えたら1分ごとに音付きで鳴らす。
        if s.longBreakAlertEnabled, let elapsed = punches.ongoingBreakMinutes(now: now),
           elapsed >= s.longBreakThresholdMinutes {
            throttledNotify(key: "\(dayKey)-longbreak", interval: 60, now: now,
                            title: "休憩終わってませんか？",
                            body: "休始から\(TodayPunches.formatDuration(elapsed))経過。休終の打刻を忘れていませんか？")
        }

        // 勤務が長すぎ（しきい値以上・退勤前）の警告。曜日・時間帯に関係なく5分おきに鳴らす。
        if s.overworkAlertEnabled, !punches.has(.clockOut),
           let worked = punches.workedAndBreakMinutes(now: now)?.worked,
           worked >= s.overworkThresholdMinutes {
            throttledNotify(key: "\(dayKey)-overwork", interval: 5 * 60, now: now,
                            title: "もう\(TodayPunches.formatDuration(worked))勤務してます",
                            body: "そろそろ退勤しませんか？退勤の打刻をお忘れなく。")
        }

        if s.weekdaysOnly {
            let weekday = cal.component(.weekday, from: now)
            if weekday == 1 || weekday == 7 { return }  // 日曜・土曜
        }

        // セッション切れはリマインド時間帯にだけ知らせる（1日1回）
        if state == .needsLogin {
            let anyWindowActive = rules(s).contains { rule in
                rule.time.enabled && isInWindow(rule.time, now: now, windowMinutes: s.windowMinutes, cal: cal)
            }
            if anyWindowActive {
                throttledNotify(key: "\(dayKey)-login", interval: 24 * 3600, now: now,
                                title: "勤怠アプリ", body: "freeeのログインが切れています。メニューバーから再ログインしてください")
            }
            return
        }

        for rule in rules(s) where rule.time.enabled {
            guard isInWindow(rule.time, now: now, windowMinutes: s.windowMinutes, cal: cal) else { continue }
            guard rule.shouldRemind(punches) else { continue }
            // 出勤だけは「時間を過ぎたら1分おき」、他は repeatMinutes 間隔
            let interval = TimeInterval((rule.key == "clockIn" ? 1 : s.repeatMinutes) * 60)
            throttledNotify(key: "\(dayKey)-\(rule.key)", interval: interval, now: now,
                            title: "打刻忘れてませんか？", body: rule.message)
        }
    }

    /// freee 基準（JST）で時刻・曜日・日付を評価するためのカレンダー
    private var jstCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        return c
    }

    private func isInWindow(_ t: ReminderTime, now: Date, windowMinutes: Int, cal: Calendar) -> Bool {
        guard let start = cal.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: now) else { return false }
        let end = start.addingTimeInterval(TimeInterval(windowMinutes * 60))
        return now >= start && now <= end
    }

    private func throttledNotify(key: String, interval: TimeInterval, now: Date, title: String, body: String) {
        if let last = lastNotified[key], now.timeIntervalSince(last) < interval { return }
        lastNotified[key] = now
        Notifier.shared.notify(title: title, body: body)
    }

    private func dayString(_ date: Date) -> String {
        let c = jstCalendar.dateComponents([.year, .month, .day], from: date)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }
}
