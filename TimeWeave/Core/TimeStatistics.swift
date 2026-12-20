import Foundation

enum TimeStatistics {
    static func overlap(_ entry: TimeEntry, in interval: DateInterval) -> DateInterval? {
        let start = max(entry.start, interval.start)
        let end = min(entry.end, interval.end)
        return start < end ? DateInterval(start: start, end: end) : nil
    }

    static func recordedDays(_ entries: [TimeEntry], in interval: DateInterval, calendar: Calendar = .current) -> Set<Date> {
        var days = Set<Date>()
        for entry in entries {
            if let clipped = overlap(entry, in: interval) {
                markDays(in: clipped, calendar: calendar, days: &days)
            }
        }
        return days
    }

    static func markDays(in interval: DateInterval, calendar: Calendar, days: inout Set<Date>) {
        var cursor = interval.start
        while cursor < interval.end, let day = calendar.dateInterval(of: .day, for: cursor), day.end > cursor {
            days.insert(day.start)
            cursor = day.end
        }
    }

    static func seconds(_ entries: [TimeEntry], in interval: DateInterval, categoryID: UUID? = nil) -> TimeInterval {
        entries.reduce(0) { total, entry in
            guard categoryID == nil || entry.categoryID == categoryID else { return total }
            return total + (overlap(entry, in: interval)?.duration ?? 0)
        }
    }

    static func days(ending date: Date, count: Int, calendar: Calendar = .current) -> [DateInterval] {
        guard count > 0 else { return [] }
        let endDay = calendar.startOfDay(for: date)
        return (0..<count).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: endDay) else { return nil }
            return calendar.dateInterval(of: .day, for: day)
        }
    }

    /// Walk real calendar-hour boundaries so missing and repeated DST hours keep their duration.
    static func hourly(_ entries: [TimeEntry], in interval: DateInterval, categoryID: UUID? = nil, calendar: Calendar = .current) -> [TimeInterval] {
        var buckets = Array(repeating: 0.0, count: 24)
        for entry in entries where categoryID == nil || entry.categoryID == categoryID {
            var cursor = max(entry.start, interval.start)
            let end = min(entry.end, interval.end)
            while cursor < end {
                guard let hour = calendar.dateInterval(of: .hour, for: cursor), hour.end > cursor else { break }
                let stop = min(end, hour.end)
                buckets[calendar.component(.hour, from: cursor)] += stop.timeIntervalSince(cursor)
                cursor = stop
            }
        }
        return buckets
    }
}

struct PeriodDistribution {
    struct Slice: Identifiable {
        let category: TimeCategory
        let seconds: TimeInterval
        let start: Double
        let end: Double
        var id: UUID { category.id }
        var share: String {
            let ratio = end - start
            return ratio < 0.001 ? "<0.1%" : ratio.formatted(.percent.precision(.fractionLength(1)))
        }
    }

    let slices: [Slice]
    let total: TimeInterval
    let missing: TimeInterval

    init(ledger: TimeLedger, interval: DateInterval, now: Date) {
        var amounts: [UUID: TimeInterval] = [:]
        for entry in ledger.entries {
            if let overlap = TimeStatistics.overlap(entry, in: interval) {
                amounts[entry.categoryID, default: 0] += overlap.duration
            }
        }
        let ranked = ledger.categories.compactMap { category in
            amounts[category.id].map { (category, $0) }
        }.sorted { $0.1 > $1.1 }
        let recorded = ranked.reduce(0.0) { $0 + $1.1 }
        total = recorded
        missing = max(0, min(now, interval.end).timeIntervalSince(interval.start) - recorded)
        var offset = 0.0
        slices = ranked.map { category, amount in
            let start = offset
            offset += amount
            return Slice(category: category, seconds: amount, start: start / recorded, end: offset / recorded)
        }
    }
}

// Match the chart's granularity to the range. Walk sorted, non-overlapping entries once,
// retaining a crossing entry for the next bucket instead of rescanning every day.
struct TrendPoint: Identifiable {
    let date: Date
    let seconds: TimeInterval
    var id: Date { date }

    static func points(entries: [TimeEntry], interval: DateInterval, unit: Calendar.Component, calendar: Calendar = .current) -> [Self] {
        let ordered = entries.filter { $0.start < interval.end && $0.end > interval.start }
            .sorted { $0.start < $1.start }
        var points: [Self] = []
        var index = 0
        var start = interval.start
        while start < interval.end, let bucket = calendar.dateInterval(of: unit, for: start), bucket.end > start {
            let range = DateInterval(start: start, end: min(bucket.end, interval.end))
            var seconds: TimeInterval = 0
            while index < ordered.count, ordered[index].start < range.end {
                let entry = ordered[index]
                seconds += TimeStatistics.overlap(entry, in: range)?.duration ?? 0
                if entry.end > range.end { break }
                index += 1
            }
            points.append(Self(date: bucket.start, seconds: seconds))
            start = range.end
        }
        return points
    }
}
