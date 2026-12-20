import XCTest
@testable import TimeWeaveCore

final class AnalysisSnapshotTests: XCTestCase {
    func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    func calendar(_ zone: String = "Asia/Shanghai") -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = TimeZone(identifier: zone)!
        return result
    }

    func testSnapshotSplitsDailyTotalsButSendsOneEntryWithoutIdentifiers() throws {
        var ledger = TimeLedger()
        let category = ledger.categories[0].id
        ledger.entries = [TimeEntry(start: date("2026-10-20T15:30:00Z"), end: date("2026-10-20T16:30:00Z"), note: "private-secret-note", categoryID: category)]
        let snapshot = try AnalysisSnapshotBuilder.build(ledger: ledger, period: 7, now: date("2026-10-21T12:00:00Z"), calendar: calendar())
        XCTAssertEqual(snapshot.range.startDate, "2026-10-15")
        XCTAssertEqual(snapshot.range.endDateExclusive, "2026-10-22")
        XCTAssertEqual(snapshot.totalMinutes, 60)
        XCTAssertEqual(snapshot.categories.map(\.minutes), [60])
        XCTAssertEqual(snapshot.days.map(\.minutes), [0, 0, 0, 0, 0, 30, 30])
        XCTAssertEqual(snapshot.entries.map(\.note), ["private-secret-note"])
        let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertTrue(json.contains("private-secret-note"))
        for secret in ["category_id", category.uuidString, ledger.entries[0].id.uuidString] {
            XCTAssertFalse(json.contains(secret))
        }
        XCTAssertTrue(json.contains("end_date_exclusive"))
    }

    func testTodayClipsToElapsedLocalDayAndIncludesEveryNoteInTimeOrder() throws {
        var ledger = TimeLedger()
        let now = date("2026-10-21T04:00:00Z")
        let work = ledger.categories[0].id
        let reading = ledger.categories[1].id
        let note = "复盘\n讨论下周安排 ✨"
        ledger.entries = [
            .init(start: date("2026-10-21T03:59:50Z"), end: date("2026-10-21T04:10:00Z"), note: "", categoryID: reading),
            .init(start: date("2026-10-20T14:00:00Z"), end: date("2026-10-20T15:00:00Z"), note: "昨天", categoryID: work),
            .init(start: date("2026-10-20T15:30:00Z"), end: date("2026-10-20T16:30:00Z"), note: note, categoryID: work),
            .init(start: date("2026-10-21T04:10:00Z"), end: date("2026-10-21T05:00:00Z"), note: "未来", categoryID: work)
        ]
        let snapshot = try AnalysisSnapshotBuilder.build(ledger: ledger, period: 1, now: now, calendar: calendar())
        XCTAssertEqual(snapshot.range.startDate, "2026-10-21")
        XCTAssertEqual(snapshot.range.endDateExclusive, "2026-10-22")
        XCTAssertEqual(snapshot.days.map(\.minutes), [30])
        XCTAssertEqual(snapshot.totalMinutes, 30)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        let entries = try XCTUnwrap(object["entries"] as? [[String: String]])
        XCTAssertEqual(entries.map { $0["category"] }, ["工作", "阅读"])
        XCTAssertEqual(entries.map { $0["note"] }, [note, ""])
        XCTAssertEqual(entries.first?["start"], "2026-10-21T00:00:00.000+08:00")
        XCTAssertEqual(entries.first?["end"], "2026-10-21T00:30:00.000+08:00")
        XCTAssertEqual(entries.last?["end"], "2026-10-21T12:00:00.000+08:00")
    }

    func testEntryEndingAtMidnightStaysOutOfTodayAndInLongerRanges() throws {
        var ledger = TimeLedger()
        let now = date("2026-10-20T16:00:00Z")
        ledger.entries = [.init(start: date("2026-10-20T15:30:00Z"), end: now, note: "晚读", categoryID: ledger.categories[1].id)]
        ledger.activeTimerStart = now
        for period in [1, 7, 30] {
            let snapshot = try AnalysisSnapshotBuilder.build(ledger: ledger, period: period, now: now, calendar: calendar())
            let json = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
            XCTAssertEqual(snapshot.totalMinutes, period == 1 ? 0 : 30)
            XCTAssertEqual(json.contains("晚读"), period != 1)
        }
    }

    func testEmptyThirtyDaySnapshotAndMinuteConservation() throws {
        var ledger = TimeLedger()
        let now = date("2026-10-21T12:00:00Z")
        let empty = try AnalysisSnapshotBuilder.build(ledger: ledger, period: 30, now: now, calendar: calendar())
        XCTAssertEqual(empty.days.count, 30)
        XCTAssertEqual(empty.totalMinutes, 0)
        XCTAssertEqual(empty.categories, [])
        ledger.entries = [TimeEntry(start: date("2026-10-20T15:59:30Z"), end: date("2026-10-20T16:01:10Z"), note: "", categoryID: ledger.categories[0].id)]
        let snapshot = try AnalysisSnapshotBuilder.build(ledger: ledger, period: 7, now: now, calendar: calendar())
        XCTAssertEqual(snapshot.totalMinutes, 1)
        XCTAssertEqual(snapshot.categories.reduce(0) { $0 + $1.minutes }, 1)
        XCTAssertEqual(snapshot.days.reduce(0) { $0 + $1.minutes }, 1)
        XCTAssertThrowsError(try AnalysisSnapshotBuilder.build(ledger: ledger, period: 0, now: now, calendar: calendar()))
    }

    func testDSTDaysPreserveRealMinutes() throws {
        let cal = calendar("America/Los_Angeles")
        for (nowText, expected) in [("2026-03-08T19:00:00Z", 1380), ("2026-11-01T20:00:00Z", 1500)] {
            let now = date(nowText)
            let day = cal.dateInterval(of: .day, for: now)!
            var ledger = TimeLedger()
            ledger.entries = [TimeEntry(start: day.start, end: day.end, note: "", categoryID: ledger.categories[0].id)]
            // Measure a completed DST day from the following midnight.
            let result = try AnalysisSnapshotBuilder.build(ledger: ledger, period: 7, now: day.end, calendar: cal)
            XCTAssertEqual(result.totalMinutes, expected)
            XCTAssertEqual(result.days.suffix(2).map(\.minutes), [expected, 0])
            let today = try AnalysisSnapshotBuilder.build(ledger: ledger, period: 1, now: now, calendar: cal)
            XCTAssertEqual(today.totalMinutes, expected == 1380 ? 660 : 780)
        }
    }

    func testMidnightDSTAndEmojiCategoriesMatchServerContract() throws {
        for (zone, nowText, minutes) in [("America/Santiago", "2026-09-06T16:00:00Z", 1380), ("America/Havana", "2025-11-02T18:00:00Z", 1500)] {
            let cal = calendar(zone)
            let now = date(nowText)
            let day = cal.dateInterval(of: .day, for: now)!
            var ledger = TimeLedger()
            ledger.categories[0].name = String(repeating: "🇨🇳", count: 13)
            ledger.entries = [TimeEntry(start: day.start, end: day.end, note: "", categoryID: ledger.categories[0].id)]
            let result = try AnalysisSnapshotBuilder.build(ledger: ledger, period: 7, now: day.end, calendar: cal)
            XCTAssertEqual(result.totalMinutes, minutes)
            XCTAssertEqual(result.days.suffix(2).map(\.minutes), [minutes, 0])
            XCTAssertEqual(result.categories.first?.name.count, 13)
        }
    }
}
