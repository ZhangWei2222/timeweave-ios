import Foundation
import XCTest
@testable import TimeWeaveCore

final class DailyReviewTests: XCTestCase {
    func testScheduleWireFormatKeepsTimeZoneAndExplicitNoteChoice() throws {
        let settings = DailyReviewSettings(enabled: true, hour: 23, minute: 15, timezone: "Asia/Shanghai", includeNotes: false)
        let encoded = try JSONEncoder().encode(settings)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertEqual(json["include_notes"] as? Bool, false)
        XCTAssertEqual(json["timezone"] as? String, "Asia/Shanghai")
        XCTAssertEqual(try JSONDecoder().decode(DailyReviewSettings.self, from: encoded), settings)
    }

    func testInvalidScheduleAndMalformedHistoryCannotReachTheEditorOrOpenAnotherRoute() {
        let schedule = Data(#"{"hour":2000000000000000000,"minute":0,"enabled":true,"timezone":"Asia/Shanghai","include_notes":false}"#.utf8)
        let report = Data(#"{"date":"2026-12-21","conversation_id":"../memories","summary":"","status":"completed","total_minutes":0}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(DailyReviewSettings.self, from: schedule))
        XCTAssertThrowsError(try JSONDecoder().decode(DailyReview.self, from: report))
    }

    func testHistoryCarriesOriginalConversationAndDate() throws {
        let data = Data(#"{"date":"2026-12-21","conversation_id":"review-1","summary":"阅读 12 分钟","status":"completed","total_minutes":427}"#.utf8)
        let review = try JSONDecoder().decode(DailyReview.self, from: data)
        XCTAssertEqual(review.conversationID, "review-1")
        XCTAssertEqual(review.date, "2026-12-21")
        XCTAssertEqual(review.totalMinutes, 427)
    }
}

extension DailyReviewTests {
    func testNotificationUsesAccountTimeZoneAndStopsWhenDisabled() throws {
        let formatter = ISO8601DateFormatter()
        let now = try XCTUnwrap(formatter.date(from: "2026-12-20T16:05:00Z"))
        var settings = DailyReviewSettings(enabled: true, hour: 23, minute: 10, timezone: "Asia/Shanghai", includeNotes: false)
        XCTAssertEqual(settings.nextRun(after: now), formatter.date(from: "2026-12-21T15:10:00Z"))
        settings.enabled = false
        XCTAssertNil(settings.trigger)
        settings.enabled = true
        settings.hour = 24
        XCTAssertNil(settings.trigger)
        settings.hour = 23
        settings.timezone = "Unknown/City"
        XCTAssertNil(settings.trigger)
    }

    func testRefreshChecksJustAfterRunTimeWithoutPollingAllDayOrDuplicatingManualRuns() throws {
        let calendar = ISO8601DateFormatter()
        let before = try XCTUnwrap(calendar.date(from: "2026-12-21T14:59:55Z"))
        let after = try XCTUnwrap(calendar.date(from: "2026-12-21T15:00:03Z"))
        let report = DailyReview(date: "2026-12-21", conversationID: "a", summary: "已生成", status: "completed", totalMinutes: 12)
        let settings = DailyReviewSettings(enabled: true, hour: 23, minute: 0, timezone: "Asia/Shanghai", includeNotes: false)
        XCTAssertEqual(settings.nextRun(after: before, latestDate: report.date), calendar.date(from: "2026-12-22T15:00:00Z"))
        XCTAssertLessThan(try XCTUnwrap(settings.refreshDelay(now: before, latestDate: nil)), 10)
        XCTAssertLessThan(try XCTUnwrap(settings.refreshDelay(now: after, latestDate: nil)), 10)
        XCTAssertGreaterThan(try XCTUnwrap(settings.refreshDelay(now: after, latestDate: report.date)), 86_000)
        XCTAssertGreaterThan(try XCTUnwrap(settings.refreshDelay(now: after.addingTimeInterval(100), latestDate: nil)), 86_000)
    }

    func testMidnightReminderAndNextRunUseTheDayThatJustEnded() throws {
        let formatter = ISO8601DateFormatter()
        let before = try XCTUnwrap(formatter.date(from: "2026-12-31T15:59:59Z"))
        let midnight = try XCTUnwrap(formatter.date(from: "2026-12-31T16:00:00Z"))
        let scope = LedgerScope(origin: "https://agent.example", accountID: "user_alice")
        var schedule = DailyReviewSettings(enabled: true, hour: 0, minute: 0, timezone: "Asia/Shanghai", includeNotes: false)
        let notice = try XCTUnwrap(DailyReviewNotice(payload: schedule.reminderPayload(scope: scope), deliveredAt: midnight))
        XCTAssertEqual(notice.date(for: scope), "2026-12-31")
        XCTAssertEqual(schedule.nextRun(after: before), midnight)
        XCTAssertEqual(schedule.nextRun(after: before, latestDate: "2026-12-31"), formatter.date(from: "2027-01-01T16:00:00Z"))
        schedule.minute = 1
        let after = midnight.addingTimeInterval(60)
        let later = try XCTUnwrap(DailyReviewNotice(payload: schedule.reminderPayload(scope: scope), deliveredAt: after))
        XCTAssertEqual(later.date(for: scope), "2027-01-01")
        XCTAssertEqual(schedule.nextRun(after: before, latestDate: "2026-12-31"), after)
    }

    func testTappingYesterdayReminderAfterMidnightUsesItsOriginalDateAndAccount() throws {
        let scope = LedgerScope(origin: "https://agent.example", accountID: "user_alice")
        let settings = DailyReviewSettings(enabled: true, hour: 23, minute: 0, timezone: "Asia/Shanghai", includeNotes: false)
        let delivered = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T16:01:00Z"))
        let payload = settings.reminderPayload(scope: scope)
        XCTAssertFalse(payload.values.contains(scope.accountID))
        let target = try XCTUnwrap(DailyReviewNotice(payload: payload, deliveredAt: delivered))
        XCTAssertEqual(target.date(for: scope), "2026-12-21")
        XCTAssertNil(target.date(for: nil))
        XCTAssertNil(target.date(for: LedgerScope(origin: scope.origin, accountID: "user_bob")))
        XCTAssertNil(target.date(for: LedgerScope(origin: "https://other.example", accountID: scope.accountID)))
        XCTAssertNil(DailyReviewNotice(payload: [:], deliveredAt: delivered))
    }

    func testOnlyCompletedReviewsAreUnreadAndReadStateIsAccountScoped() throws {
        let suite = "daily-reviews." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = LedgerScope(origin: "https://agent.example", accountID: "user_alice")
        let b = LedgerScope(origin: a.origin, accountID: "user_bob")
        let alice = DailyReviewPreferences(scope: a, defaults: defaults)
        let bob = DailyReviewPreferences(scope: b, defaults: defaults)
        let running = DailyReview(date: "2026-12-21", conversationID: "same-id", summary: "", status: "running", totalMinutes: 24)
        let completed = DailyReview(date: "2026-12-21", conversationID: "same-id", summary: "深度工作", status: "completed", totalMinutes: 24)
        XCTAssertFalse(alice.isUnread(running))
        XCTAssertTrue(alice.isUnread(completed))
        alice.markRead(completed.id)
        alice.wantsReminder = true
        XCTAssertFalse(DailyReviewPreferences(scope: a, defaults: defaults).isUnread(completed))
        XCTAssertTrue(bob.isUnread(completed))
        XCTAssertFalse(bob.wantsReminder)
    }
}

@MainActor
final class DailyReviewCenterTests: XCTestCase {
    private func makeService(host: String) throws -> (AnalysisServiceSettings, URLSession, UserDefaults) {
        let suite = "daily-reviews." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let service = AnalysisServiceSettings(defaults: defaults, tokens: MemoryAnalysisTokens())
        try service.save(remoteAddress: "https://" + host, token: String(repeating: "a", count: 40))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ReviewProtocol.self]
        return (service, URLSession(configuration: config), defaults)
    }

    private func loadedCenter(host: String) async throws -> DailyReviewCenter {
        let (service, session, defaults) = try makeService(host: host)
        try await service.usePairedAccount(session: session)
        let center = DailyReviewCenter(service: service, session: session, defaults: defaults)
        await center.refresh()
        return center
    }

    func testRunStopsWhenAnotherDeviceEnabledNotes() async throws {
        let center = try await loadedCenter(host: "changed.example")
        var draft = try XCTUnwrap(center.settings)
        draft.includeNotes = false
        await center.save(draft)
        XCTAssertEqual(center.settings?.includeNotes, false)
        // The next GET represents another device having re-enabled notes.
        let result = await center.run(displaying: draft)
        XCTAssertNil(result)
        XCTAssertNotNil(center.error)
        XCTAssertEqual(center.settings?.includeNotes, true)
    }

    func testManualRunDoesNotChangeTheDisabledScheduleOrItsTimeZone() async throws {
        let center = try await loadedCenter(host: "disabled.example")
        let before = try XCTUnwrap(center.settings)
        XCTAssertFalse(before.enabled)
        XCTAssertNotEqual(before.timezone, TimeZone.current.identifier)
        let result = await center.run(displaying: before)
        XCTAssertNotNil(result)
        XCTAssertEqual(center.settings, before)
    }

    func testLoadedHistoryShowsNewestFirstAndManualRunReusesDateAcrossRefreshes() async throws {
        let (service, session, defaults) = try makeService(host: "reviews.example")
        let guest = DailyReviewCenter(service: service, session: session, defaults: defaults)
        await guest.refresh()
        XCTAssertNil(guest.settings)
        XCTAssertTrue(guest.history.isEmpty)

        try await service.usePairedAccount(session: session)
        let center = DailyReviewCenter(service: service, session: session, defaults: defaults)
        await center.refresh()
        XCTAssertNil(center.error)
        XCTAssertEqual(center.settings?.enabled, true)
        XCTAssertEqual(center.history.map(\.date), ["2026-12-21", "2026-12-20"])
        XCTAssertEqual(center.unreadCount, 1)
        center.markRead("a")
        XCTAssertEqual(center.unreadCount, 0)
        let schedule = try XCTUnwrap(center.settings)
        let run = await center.run(displaying: schedule)
        XCTAssertEqual(run?.date, "2026-12-21")
        XCTAssertEqual(center.history.count, 2)
        XCTAssertEqual(center.unreadCount, 1)
        await center.delete(try XCTUnwrap(run))
        XCTAssertEqual(center.deletedConversationID, "b")
        XCTAssertEqual(center.history.map(\.id), ["a"])
        XCTAssertEqual(center.unreadCount, 0)
        await center.delete(try XCTUnwrap(center.history.first))
        XCTAssertNotNil(center.error)
        XCTAssertEqual(center.history.map(\.id), ["a"])
        try service.signOutLocally()
        let stale = await center.run(displaying: schedule)
        XCTAssertNil(stale)
    }
}

private final class ReviewProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data: String
        var status = 200
        switch request.url?.path {
        case "/v1/ledger": data = #"{"schema_version":1,"account_id":"remote","revision":0,"ledger":null}"#
        case "/v1/capabilities":
            data = #"{"schema_version":1,"conversations":true,"memories":true,"daily_reviews":true}"#
        case "/v1/daily-review":
            if request.url?.host == "disabled.example" {
                XCTAssertEqual(request.httpMethod, "GET", "A manual run must never update account settings")
                let zone = TimeZone.current.identifier == "Asia/Shanghai" ? "Europe/Paris" : "Asia/Shanghai"
                data = #"{"enabled":false,"hour":23,"minute":0,"timezone":"\#(zone)","include_notes":false}"#
            } else {
                let notes = request.url?.host == "changed.example" && request.httpMethod == "GET"
                data = #"{"enabled":true,"hour":23,"minute":0,"timezone":"Asia/Shanghai","include_notes":\#(notes)}"#
            }
        case "/v1/daily-review/history":
            data = #"{"reviews":[{"conversation_id":"a","date":"2026-12-20","total_minutes":15,"status":"completed","summary":"已生成"},{"conversation_id":"b","date":"2026-12-21","total_minutes":24,"status":"running","summary":""}]}"#
        case "/v1/daily-review/run":
            XCTAssertNotEqual(request.url?.host, "changed.example", "Do not submit a review after the notes setting changed")
            data = #"{"conversation_id":"b","date":"2026-12-21","total_minutes":24,"status":"completed","summary":"深度工作"}"#
        case "/v1/conversations/b":
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertNil(request.url?.query)
            status = 204
            data = ""
        case "/v1/conversations/a":
            status = 500
            data = #"{"schema_version":1,"error":{"code":"server_error","message":"无法删除","retryable":true}}"#
        default:
            XCTFail("Unexpected review request")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(data.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
