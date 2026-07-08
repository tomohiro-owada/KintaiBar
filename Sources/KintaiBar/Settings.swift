import Foundation
import Combine

struct ReminderTime: Codable, Equatable {
    var hour: Int
    var minute: Int
    var enabled: Bool
}

/// UserDefaults に永続化される設定。SwiftUI から ObservableObject として参照する。
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard
    private var loaded = false

    @Published var clockIn: ReminderTime { didSet { save(clockIn, "reminder.clockIn") } }
    @Published var breakStart: ReminderTime { didSet { save(breakStart, "reminder.breakStart") } }
    @Published var breakEnd: ReminderTime { didSet { save(breakEnd, "reminder.breakEnd") } }
    @Published var clockOut: ReminderTime { didSet { save(clockOut, "reminder.clockOut") } }

    @Published var repeatMinutes: Int { didSet { d.set(repeatMinutes, forKey: "reminder.repeatMinutes") } }
    @Published var windowMinutes: Int { didSet { d.set(windowMinutes, forKey: "reminder.windowMinutes") } }
    @Published var weekdaysOnly: Bool { didSet { d.set(weekdaysOnly, forKey: "reminder.weekdaysOnly") } }
    @Published var checkIntervalMinutes: Int { didSet { d.set(checkIntervalMinutes, forKey: "check.intervalMinutes") } }

    @Published var showWorkedTimeInMenuBar: Bool { didSet { d.set(showWorkedTimeInMenuBar, forKey: "menubar.showWorkedTime") } }

    @Published var longBreakAlertEnabled: Bool { didSet { d.set(longBreakAlertEnabled, forKey: "longBreak.enabled") } }
    @Published var longBreakThresholdMinutes: Int { didSet { d.set(longBreakThresholdMinutes, forKey: "longBreak.thresholdMinutes") } }

    @Published var overworkAlertEnabled: Bool { didSet { d.set(overworkAlertEnabled, forKey: "overwork.enabled") } }
    @Published var overworkThresholdMinutes: Int { didSet { d.set(overworkThresholdMinutes, forKey: "overwork.thresholdMinutes") } }

    @Published var geoEnabled: Bool { didSet { d.set(geoEnabled, forKey: "geo.enabled") } }
    @Published var latitude: Double { didSet { d.set(latitude, forKey: "geo.latitude") } }
    @Published var longitude: Double { didSet { d.set(longitude, forKey: "geo.longitude") } }

    @Published var ntfyEnabled: Bool { didSet { d.set(ntfyEnabled, forKey: "ntfy.enabled") } }
    @Published var ntfyServer: String { didSet { d.set(ntfyServer, forKey: "ntfy.server") } }
    @Published var ntfyTopic: String { didSet { d.set(ntfyTopic, forKey: "ntfy.topic") } }

    private init() {
        func load(_ key: String, _ def: ReminderTime) -> ReminderTime {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let v = try? JSONDecoder().decode(ReminderTime.self, from: data) else { return def }
            return v
        }
        clockIn = load("reminder.clockIn", ReminderTime(hour: 5, minute: 30, enabled: true))
        breakStart = load("reminder.breakStart", ReminderTime(hour: 12, minute: 0, enabled: true))
        breakEnd = load("reminder.breakEnd", ReminderTime(hour: 13, minute: 0, enabled: true))
        clockOut = load("reminder.clockOut", ReminderTime(hour: 18, minute: 0, enabled: true))

        repeatMinutes = d.object(forKey: "reminder.repeatMinutes") as? Int ?? 10
        windowMinutes = d.object(forKey: "reminder.windowMinutes") as? Int ?? 180
        weekdaysOnly = d.object(forKey: "reminder.weekdaysOnly") as? Bool ?? true
        checkIntervalMinutes = d.object(forKey: "check.intervalMinutes") as? Int ?? 5

        showWorkedTimeInMenuBar = d.object(forKey: "menubar.showWorkedTime") as? Bool ?? true

        longBreakAlertEnabled = d.object(forKey: "longBreak.enabled") as? Bool ?? true
        longBreakThresholdMinutes = d.object(forKey: "longBreak.thresholdMinutes") as? Int ?? 60

        overworkAlertEnabled = d.object(forKey: "overwork.enabled") as? Bool ?? true
        overworkThresholdMinutes = d.object(forKey: "overwork.thresholdMinutes") as? Int ?? 480

        geoEnabled = d.object(forKey: "geo.enabled") as? Bool ?? true
        // 初期値は東京駅。打刻場所に合わせて設定画面で変更してください。
        latitude = d.object(forKey: "geo.latitude") as? Double ?? 35.681236
        longitude = d.object(forKey: "geo.longitude") as? Double ?? 139.767125

        ntfyEnabled = d.object(forKey: "ntfy.enabled") as? Bool ?? false
        ntfyServer = d.string(forKey: "ntfy.server") ?? "https://ntfy.sh"
        let topic = d.string(forKey: "ntfy.topic") ?? ""
        if topic.isEmpty {
            let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
            ntfyTopic = "kintai-\(suffix)"
            d.set(ntfyTopic, forKey: "ntfy.topic")
        } else {
            ntfyTopic = topic
        }
        loaded = true
    }

    private func save(_ value: ReminderTime, _ key: String) {
        guard loaded, let data = try? JSONEncoder().encode(value) else { return }
        d.set(data, forKey: key)
    }
}
