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

/// Prices are only compared after the owner has selected a quote. An OCR match
/// might be an instalment, a coupon, or a crossed-out price.
struct AssistantQuote: Identifiable, Equatable, Sendable {
    enum Evidence: Equatable, Sendable {
        case pageUnconfirmed, verificationRequired, noMatch, ambiguous, unreadable
        case matched, lowestVisible, noResults, blocked, conflictingSpec
    }

    let id = UUID()
    var source: String
    var price = ""
    var terms = ""
    var candidates: [String] = []
    var evidence: Evidence = .unreadable

    var shouldRetryCapture: Bool {
        guard amount == nil, candidates.isEmpty else { return false }
        switch evidence {
        case .pageUnconfirmed, .unreadable, .noMatch:
            return TaskPolicy.retry(.recapture, evidence: .insufficient, attempts: 1)
        default: return false
        }
    }

    var amount: Decimal? {
        let token = price.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: #"^[0-9]{1,8}(?:\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let parsed = Decimal(string: token, locale: Locale(identifier: "en_US_POSIX")), parsed > 0
        else { return nil }
        return parsed
    }

    static func prices(in text: String) -> [String] {
        let pattern = #"(?:[¥￥]\s*|(?:到手价|补贴后|券后价|实付)[：:\s]*)([0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,8})(\.[0-9]{1,2})?(?![0-9.,])"#
        guard let matcher = try? NSRegularExpression(pattern: pattern) else { return [] }
        var results = [String]()
        for hit in matcher.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let main = Range(hit.range(at: 1), in: text) else { continue }
            let cents = Range(hit.range(at: 2), in: text).map { String(text[$0]) } ?? ""
            let token = text[main].replacingOccurrences(of: ",", with: "") + cents
            if !results.contains(token), AssistantQuote(source: "", price: token).amount != nil { results.append(token) }
            if results.count == 8 { break }
        }
        return results
    }

    static func ranked(_ offers: [Self]) -> [Self] {
        offers.filter { $0.amount != nil && !$0.source.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { ($0.amount ?? 0) < ($1.amount ?? 0) }
    }
}
