import XCTest
@testable import TimeWeaveCore

final class ChatPresentationTests: XCTestCase {
    func testMarkdownKeepsBreaksAndRendersFormatting() {
        let value = ChatFormatting.answer("## 每日复盘\n- 工作 **415 分钟**\n- 阅读 **12 分钟**")
        XCTAssertEqual(String(value.characters), "每日复盘\n• 工作 415 分钟\n• 阅读 12 分钟")
        XCTAssertTrue(value.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    func testSectionsHandleServerFractionalTimestampsAndPinnedChat() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = ISO8601DateFormatter().date(from: "2026-12-21T17:00:00Z")!
        let chats = [
            ConversationSummary(id: "a", title: "A", updatedAt: "2026-12-21T16:00:00.900001Z"),
            ConversationSummary(id: "b", title: "B", updatedAt: "2026-12-21T15:55:00Z"),
            ConversationSummary(id: "p", title: "P", updatedAt: "2026-11-04T10:00:00Z", pinned: true)
        ]
        let groups = ChatSection.grouped(chats, now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.title), ["置顶","今天","昨天"])
        XCTAssertEqual(groups.flatMap(\.items).map(\.id), ["p", "a", "b"])
    }
}
