import Foundation

extension AnalysisPeriod {
    /// Only infer ranges supported by the snapshot API. Calendar weeks/months
    /// and forward-looking plans are deliberately not treated as rolling ranges.
    static func mentioned(in question: String) -> Self? {
        let text = question.filter { !$0.isWhitespace }
        func mentions(_ units: [String]) -> Bool {
            ["近", "过去", "前面", "最近这"].contains { prefix in
                units.contains { text.contains(prefix + $0) }
            }
        }
        if mentions(["30天", "三十天", "一个月", "一月", "1个月"]) { return .month }
        if mentions(["7天", "七天", "一周", "1周", "一个星期"]) { return .week }
        if text.contains("今天") || text.contains("今日") { return .today }
        return nil
    }
}

extension Conversation {
    var summary: ConversationSummary {
        ConversationSummary(id: id, title: title, updatedAt: updatedAt, pinned: pinned, reviewDate: reviewDate,
                            assistantChat: turns.first?.periodDays == 0 ? true : nil)
    }
    var belongsInChatHistory: Bool { reviewDate == nil || turns.count > 1 }
}

struct ChatSection: Identifiable {
    let title: String
    let items: [ConversationSummary]
    var id: String { title }

    static func grouped(_ conversations: [ConversationSummary], now: Date = Date(), calendar: Calendar = .current) -> [Self] {
        let day = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: day) ?? day
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        let standard = ISO8601DateFormatter()
        let sorted = conversations.map { item in
            (item, fractional.date(from: item.updatedAt) ?? standard.date(from: item.updatedAt) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        let groups = Dictionary(grouping: sorted) { item, date -> String in
            if item.pinned == true { return "置顶" }
            return date >= day ? "今天" : (date >= yesterday ? "昨天" : "更早")
        }
        return ["置顶", "今天", "昨天", "更早"].compactMap { title in
            groups[title].map { Self(title: title, items: $0.map(\.0)) }
        }
    }
}

enum ChatFormatting {
    static func answer(_ text: String) -> AttributedString {
        let lines = text.components(separatedBy: "\n").map { line -> String in
            if line.hasPrefix("- ") || line.hasPrefix("* ") { return "• " + line.dropFirst(2) }
            let heading = line.prefix(while: { $0 == "#" })
            if (1...6).contains(heading.count), line.dropFirst(heading.count).first == " " {
                return "**" + line.dropFirst(heading.count+1) + "**"
            }
            return line
        }
        let source = lines.joined(separator: "\n")
        var result = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        // Render arbitrary model text without activating links to other apps.
        result.link = nil
        return result
    }
}
