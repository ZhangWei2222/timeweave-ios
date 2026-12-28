import CryptoKit
import Foundation

/// Project device data onto the fields that may leave the phone. Raw screenshots,
/// event names, calendar notes, disk space and guessed prices never cross this boundary.
enum DeviceToolPayload {
    static func calendarWindow(start: String?, end: String?) -> DateInterval? {
        let parser = ISO8601DateFormatter()
        func read(_ value: String?) -> Date? {
            guard let value, value.count <= 40 else { return nil }
            parser.formatOptions = [.withInternetDateTime]
            if let date = parser.date(from: value) { return date }
            parser.formatOptions.insert(.withFractionalSeconds)
            return parser.date(from: value)
        }
        guard let from = read(start), let to = read(end), to > from,
              to.timeIntervalSince(from) <= 48 * 3600 else { return nil }
        return DateInterval(start: from, end: to)
    }

    static func busyTimes(_ events: [DateInterval], within window: DateInterval) -> String? {
        var merged = [DateInterval]()
        for event in events.sorted(by: { $0.start < $1.start }) {
            let start = max(event.start, window.start), end = min(event.end, window.end)
            guard start < end else { continue }
            if let last = merged.last, last.end >= start {
                merged[merged.count - 1] = DateInterval(start: last.start, end: max(end, last.end))
            } else {
                merged.append(DateInterval(start: start, end: end))
            }
        }
        let formatter = ISO8601DateFormatter()
        func range(_ value: DateInterval) -> [String] {
            [formatter.string(from: value.start), formatter.string(from: value.end)]
        }
        // A truncated list could be mistaken for genuinely free time.
        guard merged.count <= 200 else { return nil }
        return json(["window": [range(window)], "busy": merged.map(range)])
    }

    static func json<T: Encodable>(_ value: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.unicodeScalars.count <= 12_000 ? text : nil
    }
}

/// A local, short-lived link to an actual send gesture. The server cannot
/// authorize a device action by putting a sentence in a historical turn.
@MainActor
final class DeviceUserInput {
    static let shared = DeviceUserInput()
    private var last: (id: String, question: SHA256.Digest, scope: String, date: Date)?

    func register(id: String, question: String, scope: String, now: Date = Date()) {
        last = (id, SHA256.hash(data: Data(question.utf8)), scope, now)
    }

    func clear() { last = nil }

    func consume(id: String, question: String, scope: String, now: Date = Date()) -> Bool {
        guard let input = last, id == input.id else { return false }
        clear()
        return input.scope == scope && input.question == SHA256.hash(data: Data(question.utf8)) &&
            (0...60).contains(now.timeIntervalSince(input.date))
    }
}
