import Foundation
import XCTest
@testable import TimeWeaveCore

final class AssistantActionTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func parse(_ text: String) -> AssistantAction? {
        // 2026 年 12 月 23 日，周三，上海时间 17:10
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 17, minute: 10))!
        return AssistantAction.parse(text, now: now, calendar: calendar)
    }

    func testNavigationWithCharactersThatNeedEscaping() throws {
        let action = try XCTUnwrap(parse("请帮我导航到北京南站。"))
        XCTAssertEqual(action, AssistantAction(kind: .navigate, title: "北京南站"))
        var special = action
        special.title = "A&B 广场 #1?门+北"
        for amap in [true, false] {
            let url = try XCTUnwrap(special.routeURL(amap: amap))
            let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.host, amap ? "path" : "maps.apple.com")
            XCTAssertEqual(components.queryItems?.first(where: { $0.name == (amap ? "dname" : "daddr") })?.value, special.title)
            XCTAssertNil(components.fragment)
            XCTAssertFalse(url.absoluteString.contains("+"))
        }
    }

    func testCalendarTimeAndAdvanceAlert() throws {
        let action = try XCTUnwrap(parse("明天下午三点去北京南站接人，提前一小时提醒我。"))
        XCTAssertEqual(action.kind, .calendar)
        XCTAssertEqual(action.title, "去北京南站接人")
        XCTAssertEqual(action.start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 15)))
        XCTAssertEqual(action.end?.timeIntervalSince(try XCTUnwrap(action.start)), 3600)
        XCTAssertEqual(action.alertMinutes, 60)
        XCTAssertEqual(parse("明天下午三点安排一个会议")?.title, "会议")
        XCTAssertEqual(parse("帮我安排明天下午三点的项目会")?.title, "项目会")
        let range = try XCTUnwrap(parse("下周一下午两点半到四点，安排一次评审会"))
        XCTAssertEqual(range.start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 14, minute: 30)))
        XCTAssertEqual(range.end, calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 16)))
        XCTAssertEqual(range.title, "评审会")
    }

    func testAlarmAndCountdown() {
        XCTAssertEqual(parse("倒计时25分钟"), AssistantAction(kind: .timer, title: "倒计时", durationSeconds: 1500))
        XCTAssertEqual(parse("帮我设一个半小时的倒计时")?.durationSeconds, 1800)
        XCTAssertEqual(parse("计时 45 秒")?.durationSeconds, 45)
        XCTAssertEqual(parse("开启1小时30分钟倒计时")?.durationSeconds, 5400)
        let alarm = parse("帮我设个早上七点半的闹钟")
        XCTAssertEqual(alarm?.kind, .alarm)
        XCTAssertEqual(alarm?.start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 7, minute: 30)))
        XCTAssertEqual(parse("明早8:05叫我起床")?.start, calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 8, minute: 5)))
    }

    func testReminderWithExplicitTimeOrDelay() {
        XCTAssertEqual(parse("30分钟后提醒我喝水"),
                       AssistantAction(kind: .reminder, title: "喝水",
                                       start: calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 17, minute: 40))))
        XCTAssertEqual(parse("提醒我明晚八点取快递"),
                       AssistantAction(kind: .reminder, title: "取快递",
                                       start: calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 20))))
        XCTAssertEqual(parse("明天上午10:30提醒我买2杯咖啡")?.title, "买2杯咖啡")
    }

    func testOnlyExplicitAndUnambiguousCommands() {
        for text in ["帮我回复：导航到北京南站", "带我了解一下气候变化", "导航到", "导航到北京要多久？", "怎么设置闹钟", "三点几分了",
                     "明天九点开会吗？", "明天下午开会", "明天25:31提醒我复盘", "明天9:99提醒我吃饭", "今天早上8点提醒我",
                     "五分钟后提醒我", "倒计时0秒", "每周一早上7点设闹钟", "帮我规划明天的日程", "明天三点提醒我开会，后天五点也开会",
                     "下周一开会", "上周一下午三点创建日程", "明天上午十点到九点开会"] {
            XCTAssertNil(parse(text), text)
        }
    }

    func testValidationAndCodable() throws {
        let action = try XCTUnwrap(parse("明天9:00创建日程 读书，提前15分钟提醒"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(action)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(AssistantAction.self, from: data), action)
        XCTAssertNil(action.validationError(now: Date(timeIntervalSince1970: 0)))
        XCTAssertNotNil(action.validationError(now: try XCTUnwrap(action.start)))
        XCTAssertNotNil(AssistantAction(kind: .timer, title: "x", durationSeconds: .max).validationError())
        XCTAssertNotNil(AssistantAction(kind: .reminder, title: "x").validationError())
        XCTAssertNotNil(AssistantAction(kind: .reply, title: " ").validationError())
        XCTAssertNotNil(AssistantAction(kind: .calendar, title: "x", start: .distantFuture, end: .distantPast).validationError())
    }
}

extension AssistantActionTests {
    @MainActor func testReceiptsSurviveReopeningAndRejectRepeatedConfirmation() throws {
        let domain = "assistant.action.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = AssistantReceipts(defaults: defaults)
        XCTAssertTrue(store.reserve("a.1"))
        XCTAssertFalse(store.reserve("a.1"))
        XCTAssertEqual(AssistantReceipts(defaults: defaults)["a.1"], .pending)
        store["a.1"] = nil
        XCTAssertTrue(store.reserve("a.1"))
        store["a.1"] = .done
        let another = AssistantReceipts(defaults: defaults)
        XCTAssertEqual(another["a.1"], .done)
        XCTAssertFalse(another.reserve("a.1"))
        XCTAssertTrue(another.reserve("b.1"))
    }

    @MainActor func testActiveAlertsAreScopedAndDisappearWhenCancelledOrExpired() throws {
        let domain = "assistant.action.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = AssistantReceipts(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1760000000)
        let alert = AssistantAlert(id: UUID(), date: now.addingTimeInterval(30), alarmKit: true, timer: true)
        store["a.1"] = .scheduled(alert)
        store["aa.2"] = .scheduled(alert)
        let another = AssistantReceipts(defaults: defaults)
        XCTAssertEqual(another.alerts(scope: "a", now: now).map(\.alert), [alert])
        XCTAssertTrue(another.alerts(scope: "a", now: alert.date).isEmpty)
        another["a.1"] = .cancelled
        XCTAssertTrue(another.alerts(scope: "a", now: now).isEmpty)
        XCTAssertFalse(another.reserve("a.1"))
    }
}
