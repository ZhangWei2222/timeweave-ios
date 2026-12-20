import Foundation

enum AnalysisSnapshotBuilder {
    static func build(ledger: TimeLedger, period: Int, now: Date = Date(), calendar: Calendar = .current) throws -> AnalysisSnapshot {
        guard AnalysisPeriod(rawValue: period) != nil, now.timeIntervalSince1970.isFinite else {
            throw LedgerError("请选择今天、近 7 天或近 30 天。")
        }
        try ledger.validate()
        let days = TimeStatistics.days(ending: now, count: period, calendar: calendar)
        guard let first = days.first, let last = days.last, days.count == period else {
            throw LedgerError("无法计算统计日期范围。")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"

        let timestamp = ISO8601DateFormatter()
        timestamp.timeZone = calendar.timeZone
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let range = DateInterval(start: first.start, end: now)
        let names = Dictionary(uniqueKeysWithValues: ledger.categories.map { ($0.id, $0.name) })
        var entries: [AnalysisSnapshot.Entry] = []
        var milliseconds = Array(repeating: [UUID: Int](), count: days.count)
        let selected = ledger.entries.filter { $0.end > range.start && $0.start < range.end }
        for entry in selected.sorted(by: { $0.start < $1.start }) {
            guard let clipped = TimeStatistics.overlap(entry, in: range),
                  let category = names[entry.categoryID] else { continue }
            entries.append(.init(start: timestamp.string(from: clipped.start), end: timestamp.string(from: clipped.end),
                                 category: category, note: entry.note))
            for (index, day) in days.enumerated() {
                if let part = clipped.intersection(with: day), part.duration > 0 {
                    let start = Int((part.start.timeIntervalSince1970 * 1000).rounded())
                    let end = Int((part.end.timeIntervalSince1970 * 1000).rounded())
                    milliseconds[index][entry.categoryID, default: 0] += end - start
                }
            }
        }

        // Round once per category and day, keeping sub-minute entries in the details.
        var dailyMinutes = Array(repeating: 0, count: days.count)
        var categories: [AnalysisSnapshot.Category] = []
        for category in ledger.categories {
            var total = 0
            for (index, day) in milliseconds.enumerated() {
                let minutes = day[category.id, default: 0] / 60_000
                dailyMinutes[index] += minutes
                total += minutes
            }
            if total > 0 { categories.append(.init(name: category.name, minutes: total)) }
        }
        categories.sort { $0.minutes == $1.minutes ? $0.name < $1.name : $0.minutes > $1.minutes }
        let timezone = calendar.timeZone.identifier == "GMT" ? "Etc/GMT" : calendar.timeZone.identifier
        return AnalysisSnapshot(
            range: .init(startDate: formatter.string(from: first.start), endDateExclusive: formatter.string(from: last.end), timezone: timezone),
            totalMinutes: dailyMinutes.reduce(0, +), categories: categories,
            days: zip(days, dailyMinutes).map { .init(date: formatter.string(from: $0.0.start), minutes: $0.1) },
            entries: entries
        )
    }
}
