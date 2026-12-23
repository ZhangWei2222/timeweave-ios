import Foundation

struct ShoppingRequest: Identifiable, Sendable {
    let id = UUID()
    var product = ""
    var offers = platforms.map { AssistantQuote(source: $0) }
    var scanned = false

    static let platforms = ["淘宝", "京东", "拼多多"]
    static let shortcutName = "时序比价"

    static func normalized(_ query: String) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...80).contains(text.unicodeScalars.count),
              text.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil,
              text.range(of: "://") == nil else { return nil }
        return text
    }

    // Only an explicit, single-line price command can leave the app. Never
    // reinterpret general questions or imported screenshot blocks as commands.
    static func product(in message: String) -> String? {
        guard let prefix = message.range(of: #"^(?:请)?(?:帮我|给我)?(?:三家|全网)?比价(?:一下)?[\s：:，,]*"#,
                                          options: .regularExpression),
              !message.contains(where: \.isNewline) else { return nil }
        let value = String(message[prefix.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！! "))
        return normalized(value)
    }

    static func shortcutURL(_ query: String) -> URL? {
        guard let text = normalized(query) else { return nil }
        var parts = URLComponents()
        parts.scheme = "shortcuts"
        parts.host = "run-shortcut"
        parts.queryItems = [URLQueryItem(name: "name", value: shortcutName),
                            URLQueryItem(name: "input", value: "text"),
                            URLQueryItem(name: "text", value: text)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}
