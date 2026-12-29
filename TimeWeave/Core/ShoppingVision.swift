import Foundation

/// A local validator shared by the Mac test tool and iPhone. The same
/// evidence rules apply to OCR and to an explicitly requested visual review.
enum ShoppingVision {
    static func quote(query: String, source: String, data: Data) throws -> AssistantQuote {
        let input = try PageReader.input(data)
        return try read(query: query, source: source) {
            try PageReader.lines(input, smallText: $0, region: CGRect(x: 0, y: 0.015, width: 1, height: 0.921))
        }
    }

    static func read(query: String, source: String,
                     recognize: (Bool) throws -> [ShoppingLine]) rethrows -> AssistantQuote {
        try TaskPolicy.read({
            searchResult(query: query, source: source, lines: try recognize($0))
        }, assess: { $0.shouldRetryCapture ? .insufficient : .confirmed }, choose: { first, second in
            // Never combine a name from one read with a price from another.
            first.evidence == .noMatch && second.evidence == .pageUnconfirmed ? first : second
        }).value
    }

    // A query is evidence for the search page only. The offer must still match
    // independently, without borrowing a model or pack size from the header.
    static func searchResult(query: String, source: String, lines: [ShoppingLine]) -> AssistantQuote {
        if let stop = ShoppingComparison.stopReason(source: source, lines: lines) { return stop }
        let top = lines.filter { $0.y < 0.12 }.sorted { $0.x < $1.x }
        let term = headerText(query)
        let header = headerText(top.map(\.text).joined())
        let clipped = top.contains { line in
            let field = headerText(line.text)
            guard let end = field.range(of: #"(?:…|\.{3})$"#, options: .regularExpression) else { return false }
            let prefix = field[..<end.lowerBound]
            return prefix.count >= 8 && term.hasPrefix(prefix)
        }
        guard !term.isEmpty, header.contains(term) || clipped,
              lines.contains(where: { line in
                  line.y < 0.55 && ["综合", "销量", "筛选"].contains(where: { line.text.contains($0) })
              }) else {
            return AssistantQuote(source: source, terms: "未确认目标搜索页，请检查页面是否加载完成",
                                  evidence: .pageUnconfirmed)
        }
        return ShoppingComparison.quote(query: query, source: source, lines: lines)
    }

    private static func headerText(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace }
            .replacingOccurrences(of: "毫升", with: "ml")
            .replacingOccurrences(of: #"(?<=\d)m[1i](?=\d|[×*x.…]|$)"#, with: "ml", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=ml)[×*x](?=\d)"#, with: "", options: .regularExpression)
    }
}
