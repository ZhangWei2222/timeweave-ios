import Foundation

/// A server proposal is data only. The UI must present the editable action before
/// any device access. A malformed proposal must not make a conversation unreadable.
struct AssistantProposal: Codable, Equatable, Sendable {
    let kind: String
    let title: String
    var start: String?
    var end: String?
    var location: String?
    var durationSeconds: Int?
    var alertMinutes: Int?

    var action: AssistantAction? {
        guard let kind = AssistantAction.Kind(rawValue: kind),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              title.count <= (kind == .reply ? 2_000 : 200),
              (location?.count ?? 0) <= 200 else { return nil }
        let parser = ISO8601DateFormatter()
        func date(_ value: String?) -> Date? {
            guard let value else { return nil }
            parser.formatOptions = [.withInternetDateTime]
            if let date = parser.date(from: value) { return date }
            parser.formatOptions.insert(.withFractionalSeconds)
            return parser.date(from: value)
        }
        let from = date(start)
        var to = date(end)
        if let minutes = alertMinutes, !(0...10_080).contains(minutes) { return nil }
        switch kind {
        case .calendar:
            guard let from else { return nil }
            if end == nil { to = from.addingTimeInterval(3600) }
            guard let to, to > from else { return nil }
        case .alarm, .reminder: guard from != nil else { return nil }
        case .timer: guard let durationSeconds, (1...86_400).contains(durationSeconds) else { return nil }
        case .navigate, .reply: break
        }
        return AssistantAction(kind: kind, title: title, start: from, end: to, location: location,
                               durationSeconds: durationSeconds, alertMinutes: alertMinutes)
    }
}

enum AssistantModel: String, CaseIterable, Sendable {
    case flash = "qwen3.8-flash"
    case plus = "qwen3.7-plus"
    case max = "qwen4-max"

    var title: String {
        switch self {
        case .flash: "Qwen3.8 Flash"
        case .plus: "Qwen3.7 Plus"
        case .max: "Qwen4 Max"
        }
    }

    var subtitle: String {
        switch self {
        case .flash: "快速"
        case .plus: "均衡"
        case .max: "深度分析"
        }
    }
}

struct AssistantInput: Encodable, Sendable {
    let schemaVersion = 1
    let periodDays = 0
    let messageID: String
    let question: String
    let timezone: String
    let webSearch: Bool
    var deviceTools: [String]?
    var model: String?

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", messageID = "message_id", question, timezone, model
        case periodDays = "period_days", webSearch = "web_search", deviceTools = "device_tools"
    }
}

enum AssistantSearchURL {
    static func web(_ query: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "www.bing.com"
        parts.path = "/search"
        parts.queryItems = [URLQueryItem(name: "q", value: query)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}
