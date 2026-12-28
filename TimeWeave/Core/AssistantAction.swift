import Combine
import Foundation

/// A proposed action only. Neither decoding nor parsing is allowed to touch the device.
struct AssistantAction: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case calendar, reminder, navigate, timer, alarm, reply
    }

    var kind: Kind
    var title: String
    var start: Date?
    var end: Date?
    var location: String?
    var durationSeconds: Int?
    var alertMinutes: Int?

    func validationError(now: Date = Date()) -> String? {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "请先填写内容。" }
        let limit = kind == .reply ? 2_000 : 200
        guard title.count <= limit else { return "内容不能超过 \(limit) 个字。" }
        switch kind {
        case .calendar, .reminder, .alarm:
            guard let start, start > now else { return "请选择一个将来的时间。" }
            if kind == .calendar {
                guard let end, end > start else { return "结束时间要晚于开始时间。" }
                if let minutes = alertMinutes {
                    guard (0...10_080).contains(minutes) else { return "提醒最多提前 7 天。" }
                    guard start.addingTimeInterval(-Double(minutes) * 60) > now else {
                        return "提醒时间已过，请调整提醒。"
                    }
                }
                if (location?.count ?? 0) > 300 { return "地点不能超过 300 个字。" }
            }
        case .timer:
            guard let durationSeconds, (1...86_400).contains(durationSeconds) else {
                return "请选择 1 秒到 24 小时的倒计时。"
            }
        case .navigate, .reply:
            break
        }
        return nil
    }

    // Only hand off to known map providers. Never execute a URL supplied by the model.
    func routeURL(amap: Bool) -> URL? {
        guard kind == .navigate, validationError() == nil else { return nil }
        var url = URLComponents()
        url.scheme = amap ? "iosamap" : "https"
        url.host = amap ? "path" : "maps.apple.com"
        url.path = amap ? "" : "/"
        url.queryItems = amap ? [
            URLQueryItem(name: "sourceApplication", value: "TimeWeave"),
            URLQueryItem(name: "dname", value: title),
            URLQueryItem(name: "dev", value: "0"),
            URLQueryItem(name: "t", value: "0")
        ] : [URLQueryItem(name: "daddr", value: title), URLQueryItem(name: "dirflg", value: "d")]
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }

    static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Self? {
        guard text.count <= 180, !text.contains(where: \.isNewline) else { return nil }
        let parser = LocalActionParser(now: now, calendar: calendar)
        guard let action = parser.action(text), action.validationError(now: now) == nil else { return nil }
        return action
    }
}

/// Conservative single-intent grammar. Leave uncommon dates and multi-step plans to chat.
private struct LocalActionParser {
    let now: Date
    let calendar: Calendar
    private let number = "[0-9零〇一二两三四五六七八九十]{1,3}"
    private let day = "(今天|明天|后天|(?:下|本|这)?(?:周|星期)[一二三四五六日天])?"
    private let period = "(凌晨|早上|上午|中午|下午|傍晚|晚上)?"
    private let quantity = #"([0-9零〇一二两三四五六七八九十]{1,5}|半)\s*(小时|分钟|秒钟?|分)"#

    func action(_ input: String) -> AssistantAction? {
        var text = input.clean
        guard !text.contains("?"), !text.contains("？"), !text.hasSuffix("吗") else { return nil }
        text.strip(#"^请?(?:帮我|给我|替我|帮忙)?\s*"#)
        if text.strip(#"^(?:(?:打开)?(?:高德地图|苹果地图)?导航(?:去|到|至)?|带我(?:去|到))\s*"#) {
            guard !text.contains("，"), !text.contains("然后"), !text.contains("多久"), !text.contains("怎么") else { return nil }
            return AssistantAction(kind: .navigate, title: text.clean)
        }

        text.strip(#"^(?:设定|设置|定|设|开启|开始|启动|创建|新建)(?:一个|个)?\s*"#)
        if text.strip(#"^(?:倒计时|计时)\s*"#) || text.strip(#"(?:的)?倒计时$"#) {
            guard let seconds = duration(text.clean) else { return nil }
            return AssistantAction(kind: .timer, title: "倒计时", durationSeconds: seconds)
        }

        if let range = text.range(of: #"后[，, ]*提醒我?"#, options: .regularExpression),
           let seconds = duration(String(text[..<range.lowerBound]).clean) {
            return AssistantAction(kind: .reminder, title: String(text[range.upperBound...]).clean,
                                   start: now.addingTimeInterval(Double(seconds)))
        }

        var lead: Int?
        if let range = text.range(of: #"提前(.+)提醒我?$"#, options: .regularExpression) {
            var before = String(text[range])
            before.strip("^提前")
            before.strip("提醒我?$")
            guard let seconds = duration(before.clean), seconds.isMultiple(of: 60) else { return nil }
            lead = seconds / 60
            text = String(text[..<range.lowerBound]).clean
        }
        let planning = text.strip(#"^(?:安排|安排一下)(?=今天|明|后天|下?周|下?星期|上午|下午|晚上)"#)
        let reminder = text.strip(#"^提醒我?\s*"#)
        let alarm = text.strip(#"^闹钟\s*"#)
        let schedule = text.strip(#"^(?:在|于)?(?:安排|添加|新建|创建|设置)?(?:一个|个|一次)?(?:日程|会议安排|行程)\s*"#)
        text = text.replacingOccurrences(of: "明早", with: "明天早上")
            .replacingOccurrences(of: "明晚", with: "明天晚上")
            .replacingOccurrences(of: "今晚", with: "今天晚上")
        let clock = #"(\#(number))(?:[:：](\d{1,2})|点(?:(半)|(\#(number))分?|钟)?)"#
        guard let fields = text.captures(#"^\#(day)\s*\#(period)\s*\#(clock)"#),
              let start = time(fields, on: now), let prefix = fields.first else { return nil }
        text = String(text.dropFirst(prefix.count)).clean
        if planning { text.strip("^的") }
        if alarm || text.strip(#"^(?:的)?(?:设(?:置)?(?:一个|个)?)?(?:闹钟|叫我起床|叫醒我|叫我)$"#) {
            guard text.isEmpty, lead == nil else { return nil }
            return AssistantAction(kind: .alarm, title: "闹钟", start: start)
        }

        var end = start.addingTimeInterval(3600)
        if let finish = text.captures(#"^(?:到|至|[-–—])\s*()\#(period)\s*\#(clock)"#) {
            var parts = finish
            if parts[2].isEmpty { parts[2] = fields[2] }
            guard let time = time(parts, on: start, isEnd: true), time > start else { return nil }
            end = time
            text = String(text.dropFirst(finish[0].count)).clean
        }
        guard text.captures(#"(\#(clock)|明天|后天|然后|再帮我)"#) == nil else { return nil }
        if reminder || text.strip(#"^(?:请|帮我)?提醒我?"#) {
            guard lead == nil else { return nil }
            return AssistantAction(kind: .reminder, title: text.clean, start: start)
        }
        let explicit = text.strip(#"^(?:帮我)?(?:创建|新建|添加|安排|建)(?:一个|一次|个|一场)?(?:日程|行程)?"#)
        guard planning || schedule || explicit || lead != nil || text.hasPrefix("开会") || text.hasSuffix("会议") else { return nil }
        return AssistantAction(kind: .calendar, title: text.clean, start: start, end: end, alertMinutes: lead)
    }

    // Captures: day, period, hour, digital minutes, half hour, spoken minutes.
    private func time(_ parts: [String], on base: Date, isEnd: Bool = false) -> Date? {
        guard var hour = value(parts[3]), (0...23).contains(hour) else { return nil }
        let minuteText = parts[4] + parts[6]
        guard let minute = value(minuteText.isEmpty ? (parts[5].isEmpty ? "0" : "30") : minuteText),
              (0...59).contains(minute) else { return nil }
        switch parts[2] {
        case "下午", "晚上", "傍晚": if hour < 12 { hour += 12 }
        case "中午": if hour < 6 { hour += 12 }
        case "凌晨", "上午", "早上":
            if hour > 12 { return nil }
            if hour == 12 && parts[2] == "凌晨" { hour = 0 }
        default: break
        }
        var days = 0
        switch parts[1] {
        case "明天": days = 1
        case "后天": days = 2
        case "今天", "": break
        default:
            let weekday = (calendar.component(.weekday, from: base) + 5) % 7
            let weekdays = Array("一二三四五六日")
            guard let last = parts[1].last, let index = weekdays.firstIndex(of: last == "天" ? "日" : last) else { return nil }
            days = index - weekday
            if parts[1].hasPrefix("下") || (days < 0 && !parts[1].hasPrefix("本") && !parts[1].hasPrefix("这")) {
                days += 7
            }
        }
        guard let date = calendar.date(byAdding: .day, value: days, to: base) else { return nil }
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = hour
        components.minute = minute
        guard let result = calendar.date(from: components),
              calendar.component(.hour, from: result) == hour else { return nil }
        if !isEnd && parts[1].isEmpty && result <= now {
            return calendar.date(byAdding: .day, value: 1, to: result)
        }
        return result
    }

    private func duration(_ source: String) -> Int? {
        var remaining = source
        var total = 0
        var previous = Int.max
        while let fields = remaining.captures("^" + quantity) {
            let unit = fields[2].hasPrefix("秒") ? 1 : fields[2] == "小时" ? 3600 : 60
            guard previous > unit else { return nil }
            previous = unit
            if fields[1] == "半" && unit > 1 {
                total += unit / 2
            } else if let amount = value(fields[1]), (0...86_400).contains(amount) {
                total += amount * unit
            } else { return nil }
            remaining = String(remaining.dropFirst(fields[0].count)).clean
        }
        return remaining.isEmpty && total > 0 ? total : nil
    }

    private func value(_ string: String) -> Int? {
        if let numeric = Int(string) { return numeric }
        let digits = Array("零一二三四五六七八九")
        let spoken = string.replacingOccurrences(of: "两", with: "二").replacingOccurrences(of: "〇", with: "零")
        if let digit = spoken.last, spoken.count == 1, let index = digits.firstIndex(of: digit) { return index }
        if spoken.count == 2, spoken.first == "零", let digit = spoken.last { return digits.firstIndex(of: digit) }
        let parts = spoken.components(separatedBy: "十")
        guard parts.count == 2, parts.allSatisfy({ $0.count <= 1 }),
              let tens = digits.firstIndex(of: parts[0].first ?? "一"),
              let ones = digits.firstIndex(of: parts[1].first ?? "零") else { return nil }
        return tens * 10 + ones
    }
}

private extension String {
    var clean: String {
        trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，。！!：:")))
    }

    @discardableResult
    mutating func strip(_ pattern: String) -> Bool {
        guard let range = range(of: pattern, options: .regularExpression), !range.isEmpty else { return false }
        removeSubrange(range)
        self = clean
        return true
    }

    func captures(_ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: self).map { String(self[$0]) } ?? ""
        }
    }
}

/// Keep a local confirmation across view recreation. Store only opaque identifiers,
/// operation status and cancellation metadata, never a title, address or chat text.
struct AssistantAlert: Codable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let alarmKit: Bool
    let timer: Bool
}

@MainActor
final class AssistantReceipts: ObservableObject {
    enum Status: Codable, Equatable {
        case pending, done, cancelled, scheduled(AssistantAlert)
        // The edited value itself is intentionally never persisted or returned.
        case performed(edited: Bool, alert: AssistantAlert?)
    }

    static let shared = AssistantReceipts()
    private let defaults: UserDefaults
    private let key = "assistant.receipts.v1"
    @Published private var values: [String: Data]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = defaults.dictionary(forKey: key) as? [String: Data] ?? [:]
    }

    subscript(id: String) -> Status? {
        get {
            guard let data = values[id] else { return nil }
            // Unknown receipt versions must not enable a second write.
            return (try? JSONDecoder().decode(Status.self, from: data)) ?? .pending
        }
        set {
            if let newValue {
                guard let data = try? JSONEncoder().encode(newValue) else { return }
                values[id] = data
            } else { values.removeValue(forKey: id) }
            defaults.set(values, forKey: key)
        }
    }

    func reserve(_ id: String) -> Bool {
        guard values[id] == nil else { return false }
        self[id] = .pending
        return true
    }

    func alerts(scope: String, now: Date = Date()) -> [(key: String, alert: AssistantAlert)] {
        values.keys.compactMap { key -> (key: String, alert: AssistantAlert)? in
            guard key.hasPrefix(scope + ".") else { return nil }
            switch self[key] {
            case .scheduled(let alert), .performed(_, .some(let alert)):
                return alert.date > now ? (key, alert) : nil
            default: return nil
            }
        }.sorted { $0.alert.date < $1.alert.date }
    }
}
