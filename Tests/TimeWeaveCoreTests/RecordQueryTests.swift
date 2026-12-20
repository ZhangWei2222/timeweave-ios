import XCTest
@testable import TimeWeaveCore

final class RecordQueryTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.firstWeekday = 1
        return calendar
    }()

    private func date(_ month: Int, _ day: Int, _ hour: Int = 0, year: Int = 2024) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func entry(_ start: Date, _ end: Date, note: String = "", category: UUID = UUID()) -> TimeEntry {
        TimeEntry(start: start, end: end, note: note, categoryID: category)
    }

    func testWeekStartsMondayEvenWhenSystemWeekStartsSunday() {
        let week = RecordPeriod.week(date(1, 7, 18))
        XCTAssertEqual(week.interval(calendar: calendar), DateInterval(start: date(1, 1), end: date(1, 8)))
        XCTAssertEqual(week.adjacent(-1, calendar: calendar)?.interval(calendar: calendar)?.start,
                       date(12, 25, year: 2023))
    }

    func testMonthAndYearNavigationDoNotSkipLeapFebruary() {
        let february = DateInterval(start: date(2, 1), end: date(3, 1))
        let next = RecordPeriod.month(date(1, 31)).adjacent(1, calendar: calendar)
        let previous = RecordPeriod.month(date(3, 31)).adjacent(-1, calendar: calendar)
        XCTAssertEqual(next?.interval(calendar: calendar), february)
        XCTAssertEqual(previous?.interval(calendar: calendar), february)
        let year = RecordPeriod.year(date(2, 29))
        XCTAssertEqual(year.interval(calendar: calendar), DateInterval(start: date(1, 1), end: date(1, 1, year: 2025)))
        XCTAssertEqual(year.adjacent(1, calendar: calendar)?.interval(calendar: calendar)?.start, date(1, 1, year: 2025))
    }

    func testCustomRangeIncludesBothDaysAndExcludesTouchingEntries() {
        let first = date(2, 28, 14)
        let last = date(2, 29, 9)
        let expected = DateInterval(start: date(2, 28), end: date(3, 1))
        let period = RecordPeriod.custom(first, last)
        XCTAssertEqual(period.interval(calendar: calendar), expected)
        XCTAssertEqual(RecordPeriod.custom(last, first).interval(calendar: calendar), expected)
        let before = entry(date(2, 27, 23), date(2, 28))
        let inside = entry(date(2, 29, 23), date(3, 1))
        let after = entry(date(3, 1), date(3, 1, 1))
        let entries = [before, inside, after]
        let result = RecordQuery(period: period).results(in: entries, calendar: calendar)
        XCTAssertEqual(result.matches.map(\.id), [inside.id])
        XCTAssertEqual(result.days, [date(2, 29)])
        XCTAssertEqual(TimeStatistics.recordedDays(entries, in: expected, calendar: calendar), result.days)
    }

    func testOvernightEntryMarksTwoDaysButCountsOnceAndClipsWithoutChangingOriginal() {
        let sleep = entry(date(1, 31, 23), date(2, 1, 7))
        let all = RecordQuery(note: " \n ").results(in: [sleep], calendar: calendar)
        XCTAssertEqual(all.matches.count, 1)
        XCTAssertEqual(all.days, [date(1, 31), date(2, 1)])
        XCTAssertEqual(all.duration, 8 * 3600)
        XCTAssertEqual(all.average, 4 * 3600)
        let month = DateInterval(start: date(2, 1), end: date(3, 1))
        XCTAssertEqual(TimeStatistics.recordedDays([sleep], in: month, calendar: calendar), [date(2, 1)])
        let morning = RecordQuery(period: .day(date(2, 1))).results(in: [sleep], calendar: calendar)
        XCTAssertEqual(morning.matches.first?.entry, sleep)
        XCTAssertEqual(morning.matches.first?.overlap, DateInterval(start: date(2, 1), end: sleep.end))
        XCTAssertEqual(morning.duration, 7 * 3600)
        XCTAssertEqual(morning.days, [date(2, 1)])
        let evening = RecordQuery(period: .month(date(1, 1))).results(in: [sleep], calendar: calendar)
        XCTAssertEqual(evening.duration, 3600)
    }

    func testCombinedFiltersSortNewestFirstAndAverageOnlyMatchedDays() {
        let reading = UUID()
        let early = entry(date(2, 1, 9), date(2, 1, 10), note: "阅读 Swift 入门", category: reading)
        let middle = entry(date(2, 1, 15), date(2, 1, 16), note: "Swift 进阶", category: reading)
        let late = entry(date(2, 5, 9), date(2, 5, 11), note: "swift 笔记", category: reading)
        let entries = [middle, early, late,
                       entry(date(1, 30), date(1, 30, 1), note: "Swift", category: reading),
                       entry(date(2, 2), date(2, 2, 1), note: "Swift 会议"),
                       entry(date(2, 3), date(2, 3, 1), note: "其他", category: reading)]
        let query = RecordQuery(period: .month(date(2, 1)), categoryID: reading, note: "  SWIFT\n")
        let result = query.results(in: entries, calendar: calendar)
        XCTAssertEqual(result.matches.map(\.id), [late.id, middle.id, early.id])
        XCTAssertEqual(result.days, [date(2, 1), date(2, 5)])
        XCTAssertEqual(result.duration, 4 * 3600)
        XCTAssertEqual(result.average, 2 * 3600)
    }

    func testNoMatchHasZeroAverage() {
        let result = RecordQuery(note: "高效能").results(in: [entry(date(1, 1), date(1, 2))], calendar: calendar)
        XCTAssertTrue(result.matches.isEmpty)
        XCTAssertTrue(result.days.isEmpty)
        XCTAssertEqual(result.duration, 0)
        XCTAssertEqual(result.average, 0)
    }

    func testLocalDayBoundariesAndDurationsAcrossBothDSTChanges() {
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (month, day, hours) in [(3, 10, 23), (11, 3, 25)] {
            let start = date(month, day)
            let end = date(month, day + 1)
            let record = entry(date(month, day - 1, 23), date(month, day + 1, 1))
            let result = RecordQuery(period: .custom(start, start)).results(in: [record], calendar: calendar)
            XCTAssertEqual(result.matches.first?.overlap, DateInterval(start: start, end: end))
            XCTAssertEqual(result.days, [start])
            XCTAssertEqual(result.duration, Double(hours) * 3600)
            XCTAssertEqual(RecordPeriod.day(start).adjacent(1, calendar: calendar)?.interval(calendar: calendar)?.start, end)
        }
    }

    func testDistributionOnlyCountsElapsedTimeAndRanksByRecordedShare() throws {
        var ledger = TimeLedger()
        let work = ledger.categories[0], sleep = ledger.categories[2]
        ledger.entries = [
            entry(date(1, 31, 23), date(2, 1, 6), category: sleep.id),
            entry(date(2, 1, 7), date(2, 1, 9), category: work.id)
        ]
        let interval = try XCTUnwrap(RecordPeriod.month(date(2, 1)).interval(calendar: calendar))
        let now = date(2, 1, 12)
        let summary = PeriodDistribution(ledger: ledger, interval: interval, now: now)
        XCTAssertEqual(summary.total, 8 * 3600)
        XCTAssertEqual(summary.missing, 4 * 3600)
        XCTAssertEqual(summary.slices.map(\.id), [sleep.id, work.id])
        XCTAssertEqual(summary.slices.map(\.start), [0, 0.75])
        XCTAssertEqual(summary.slices.map(\.end), [0.75, 1])
        let empty = PeriodDistribution(ledger: TimeLedger(), interval: interval, now: now)
        XCTAssertTrue(empty.slices.isEmpty)
        XCTAssertEqual(empty.missing, 12 * 3600)
    }

    func testTrendSplitsOvernightEntriesAndIncludesEmptyDays() {
        let entries = [entry(date(2, 2, 22), date(2, 4, 6)), entry(date(1, 31, 23), date(2, 1, 1))]
        let interval = DateInterval(start: date(2, 1), end: date(2, 6))
        let trend = TrendPoint.points(entries: entries, interval: interval, unit: .day, calendar: calendar)
        XCTAssertEqual(trend.map(\.seconds), [1, 2, 24, 6, 0].map { Double($0) * 3600 })
        XCTAssertEqual(trend.map(\.seconds).reduce(0,+), TimeStatistics.seconds(entries, in: interval))
    }
}
