import Foundation

enum PunchType: String, CaseIterable {
    case clockIn, breakStart, breakEnd, clockOut

    /// 打刻履歴・ボタンに現れうるラベル表記
    var labels: [String] {
        switch self {
        case .clockIn: return ["出勤"]
        case .clockOut: return ["退勤"]
        case .breakStart: return ["休始", "休憩開始"]
        case .breakEnd: return ["休終", "休憩終了"]
        }
    }

    var displayName: String { labels[0] }
}

struct TodayPunches: Equatable {
    var times: [PunchType: [String]] = [:]

    func has(_ t: PunchType) -> Bool { !(times[t] ?? []).isEmpty }

    mutating func add(_ t: PunchType, time: String) {
        times[t, default: []].append(time)
    }

    var summary: String {
        PunchType.allCases.compactMap { t in
            guard let v = times[t], !v.isEmpty else { return nil }
            return "\(t.displayName) \(v.joined(separator: ","))"
        }.joined(separator: " / ")
    }

    /// "HH:mm" を 0時からの分に変換
    private func minutesOfDay(_ s: String) -> Int? {
        let parts = s.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return h * 60 + m
    }

    /// 現時点（退勤済なら退勤時刻）までの実労働時間と休憩合計（分）。
    /// 打刻時刻は freee 基準の JST なので、現在時刻も JST で評価する。
    func workedAndBreakMinutes(now: Date = Date()) -> (worked: Int, brk: Int)? {
        guard let inStr = times[.clockIn]?.first, let start = minutesOfDay(inStr) else { return nil }

        let end: Int
        if let outStr = times[.clockOut]?.last, let o = minutesOfDay(outStr) {
            end = o
        } else {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
            let c = cal.dateComponents([.hour, .minute], from: now)
            end = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }

        let starts = (times[.breakStart] ?? []).compactMap(minutesOfDay).sorted()
        let ends = (times[.breakEnd] ?? []).compactMap(minutesOfDay).sorted()
        var brk = 0
        for (i, bs) in starts.enumerated() {
            // 対応する休終があればその差、無ければ（休憩中なので）現時点まで
            let be = i < ends.count ? ends[i] : end
            brk += max(0, be - bs)
        }
        // 日跨ぎ（退勤が翌日扱い）の保険
        let span = end >= start ? end - start : end + 24 * 60 - start
        return (max(0, span - brk), brk)
    }

    /// 休憩中（休始あり・対応する休終なし・退勤前）の場合、最後の休始からの経過分を返す。
    /// それ以外は nil。現在時刻は打刻と同じ JST 基準で評価する。
    func ongoingBreakMinutes(now: Date = Date()) -> Int? {
        guard !has(.clockOut) else { return nil }
        let starts = (times[.breakStart] ?? []).compactMap(minutesOfDay).sorted()
        let ends = (times[.breakEnd] ?? []).compactMap(minutesOfDay).sorted()
        guard starts.count > ends.count, let openStart = starts.last else { return nil }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let c = cal.dateComponents([.hour, .minute], from: now)
        let nowMin = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let elapsed = nowMin >= openStart ? nowMin - openStart : nowMin + 24 * 60 - openStart
        return max(0, elapsed)
    }

    static func formatDuration(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h > 0 { return "\(h)時間\(String(format: "%02d", m))分" }
        return "\(m)分"
    }
}

enum WorkState: Equatable {
    case unknown
    case needsLogin
    case notClockedIn
    case working
    case onBreak
    case clockedOut

    /// メニューバーに表示するコンパクトなアイコン（emojiのみ）。
    /// ノッチ付き・混雑したメニューバーでも隠れにくいよう幅を最小化する。
    var statusIcon: String {
        switch self {
        case .unknown: return "⏱"
        case .needsLogin: return "⚠️"
        case .notClockedIn: return "⏰"
        case .working: return "🏢"
        case .onBreak: return "☕️"
        case .clockedOut: return "🏠"
        }
    }

    /// ツールチップ・メニュー用のフルテキスト
    var statusTitle: String {
        switch self {
        case .unknown: return "⏱ 確認中…"
        case .needsLogin: return "⚠️ 要ログイン"
        case .notClockedIn: return "⏰ 未出勤"
        case .working: return "🏢 勤務中"
        case .onBreak: return "☕️ 休憩中"
        case .clockedOut: return "🏠 退勤済"
        }
    }

    static func derive(from p: TodayPunches) -> WorkState {
        if p.has(.clockOut) { return .clockedOut }
        if !p.has(.clockIn) { return .notClockedIn }
        let starts = p.times[.breakStart]?.count ?? 0
        let ends = p.times[.breakEnd]?.count ?? 0
        if starts > ends { return .onBreak }
        return .working
    }
}

/// 打刻履歴モーダル／ページテキストから今日の打刻を抜き出す。
enum HistoryParser {
    /// source に応じて解析方法を切り替える
    static func parse(payload: HistoryPayload, now: Date = Date()) -> TodayPunches {
        if payload.source == "monthly" {
            return parseMonthlyRows(payload.rows, now: now)
        }
        if !payload.rows.isEmpty {
            return parseRows(payload.rows, now: now)
        }
        return parse(text: payload.text, now: now)
    }

    /// 勤務表（月別勤怠・個人）の行: [日付, 出勤打刻, 退勤打刻, 休憩開始打刻, 休憩終了打刻]
    /// 日付例: "06/11（木）"、打刻セル例: "位置 05:51（沖縄県八重山郡与那国町字与那国)"
    static func parseMonthlyRows(_ rows: [[String]], now: Date = Date()) -> TodayPunches {
        let comps = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: now)
        let (m, dd) = (comps.month!, comps.day!)
        let todayPattern = #"(?:^|\D)0?\#(m)\s*/\s*0?\#(dd)(?:\D|$)"#
        let timeRegex = try! NSRegularExpression(pattern: #"\d{1,2}:\d{2}"#)
        let order: [PunchType] = [.clockIn, .clockOut, .breakStart, .breakEnd]

        var result = TodayPunches()
        for cells in rows where cells.count >= 5 {
            guard cells[0].range(of: todayPattern, options: .regularExpression) != nil else { continue }
            for (i, type) in order.enumerated() {
                let cell = cells[i + 1]
                let range = NSRange(cell.startIndex..., in: cell)
                // 休憩は1日複数回ありうるので全マッチを拾う
                for match in timeRegex.matches(in: cell, range: range) {
                    if let r = Range(match.range, in: cell) {
                        result.add(type, time: String(cell[r]))
                    }
                }
            }
            break
        }
        return result
    }

    /// 打刻履歴モーダルの行例: ["06/11 04:51", "06/11 05:51", "出勤", "OK"]
    /// （送信時刻・打刻時刻・名称・ステータス。打刻時刻=名称の直前のセルを採用する）
    static func parseRows(_ rows: [[String]], now: Date = Date()) -> TodayPunches {
        let comps = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: now)
        let (m, dd) = (comps.month!, comps.day!)
        let dateTimeRegex = try! NSRegularExpression(pattern: #"(\d{1,2})\s*/\s*(\d{1,2})\D*?(\d{1,2}:\d{2})"#)

        var result = TodayPunches()
        for cells in rows {
            guard let labelIdx = cells.firstIndex(where: { cell in
                PunchType.allCases.contains { $0.labels.contains(where: { cell.contains($0) }) }
            }) else { continue }
            let type = PunchType.allCases.first { $0.labels.contains(where: { cells[labelIdx].contains($0) }) }!

            // ステータス列が明示的に失敗を示す行は数えない
            if cells.count > labelIdx + 1 {
                let status = cells[labelIdx + 1].uppercased()
                if status.contains("NG") || status.contains("エラー") || status.contains("失敗") { continue }
            }

            // 名称より前のセルから日付+時刻を拾う（複数あれば後ろ=打刻時刻を優先）
            var found: (month: Int, day: Int, time: String)?
            for cell in cells[..<labelIdx] {
                let range = NSRange(cell.startIndex..., in: cell)
                guard let match = dateTimeRegex.firstMatch(in: cell, range: range) else { continue }
                func group(_ i: Int) -> String? {
                    Range(match.range(at: i), in: cell).map { String(cell[$0]) }
                }
                if let mo = group(1).flatMap(Int.init), let d = group(2).flatMap(Int.init), let t = group(3) {
                    found = (mo, d, t)
                }
            }
            guard let dt = found, dt.month == m, dt.day == dd else { continue }
            result.add(type, time: dt.time)
        }
        return result
    }

    static func parse(text: String, now: Date = Date()) -> TodayPunches {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let (y, m, dd) = (comps.year!, comps.month!, comps.day!)

        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        // 日付らしき行があるか調べる（YYYY/MM/DD, MM/DD, M月D日 など）
        let dateRegex = try! NSRegularExpression(pattern: #"(?:(\d{4})[/年])?(\d{1,2})[/月](\d{1,2})日?"#)
        let timeRegex = try! NSRegularExpression(pattern: #"(\d{1,2}):(\d{2})"#)

        func dateMatch(_ line: String) -> (year: Int?, month: Int, day: Int)? {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = dateRegex.firstMatch(in: line, range: range) else { return nil }
            func group(_ i: Int) -> Int? {
                guard let r = Range(match.range(at: i), in: line) else { return nil }
                return Int(line[r])
            }
            guard let month = group(2), let day = group(3),
                  (1...12).contains(month), (1...31).contains(day) else { return nil }
            return (group(1), month, day)
        }

        let hasDateMarkers = lines.contains { dateMatch($0) != nil }

        var result = TodayPunches()
        var inToday = !hasDateMarkers  // 日付マーカーが無い場合は全行を今日とみなす

        for line in lines {
            if let dm = dateMatch(line) {
                inToday = dm.month == m && dm.day == dd && (dm.year == nil || dm.year == y)
                // 日付と打刻が同一行に並ぶレイアウトもあるので continue しない
            }
            guard inToday else { continue }

            let range = NSRange(line.startIndex..., in: line)
            guard let tMatch = timeRegex.firstMatch(in: line, range: range),
                  let tRange = Range(tMatch.range, in: line) else { continue }
            let time = String(line[tRange])

            for type in PunchType.allCases {
                if type.labels.contains(where: { line.contains($0) }) {
                    result.add(type, time: time)
                    break
                }
            }
        }
        return result
    }
}
