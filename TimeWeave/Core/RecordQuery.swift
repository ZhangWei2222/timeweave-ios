import Foundation

enum RecordPeriod: Equatable {
    case all
    case year(Date), month(Date), week(Date), day(Date)
    case custom(Date, Date)

    // The UI includes the last selected day. All calculations use [start, end).
    func interval(calendar: Calendar = .current) -> DateInterval? {
        switch self {
        case .all: return nil
        case .year(let date): return calendar.dateInterval(of: .year, for: date)
        case .month(let date): return calendar.dateInterval(of: .month, for: date)
        case .week(let date):
            var mondayFirst = calendar
            mondayFirst.firstWeekday = 2
            return mondayFirst.dateInterval(of: .weekOfYear, for: date)
        case .day(let date): return calendar.dateInterval(of: .day, for: date)
        case .custom(let first, let last):
            let start = calendar.startOfDay(for: min(first, last))
            guard let end = calendar.dateInterval(of: .day, for: max(first, last))?.end else { return nil }
            return DateInterval(start: start, end: end)
        }
    }

    func adjacent(_ direction: Int, calendar: Calendar = .current) -> RecordPeriod? {
        guard let range = interval(calendar: calendar) else { return nil }
        let next = direction < 0 ? range.start.addingTimeInterval(-1) : range.end
        switch self {
        case .year: return .year(next)
        case .month: return .month(next)
        case .week: return .week(next)
        case .day: return .day(next)
        case .all, .custom: return nil
        }
    }
}

struct RecordQuery {
    var period: RecordPeriod = .all
    var categoryID: UUID?
    var note = ""

    var keyword: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    struct Match: Identifiable {
        let entry: TimeEntry
        let overlap: DateInterval
        var id: UUID { entry.id }
    }

    struct Results {
        let matches: [Match]
        let days: Set<Date>
        let duration: TimeInterval
        var average: TimeInterval { days.isEmpty ? 0 : duration / Double(days.count) }
    }

    func results(in entries: [TimeEntry], calendar: Calendar = .current) -> Results {
        let range = period.interval(calendar: calendar)
        let term = keyword
        var days = Set<Date>()
        var total: TimeInterval = 0
        var matches: [Match] = []
        for entry in entries {
            guard categoryID == nil || entry.categoryID == categoryID else { continue }
            let overlap: DateInterval
            if let range {
                guard let clipped = TimeStatistics.overlap(entry, in: range) else { continue }
                overlap = clipped
            } else {
                overlap = DateInterval(start: entry.start, end: entry.end)
            }
            guard term.isEmpty || entry.note.range(of: term, options: .caseInsensitive) != nil else { continue }
            matches.append(Match(entry: entry, overlap: overlap))
            total += overlap.duration
            TimeStatistics.markDays(in: overlap, calendar: calendar, days: &days)
        }
        matches.sort { $0.entry.start > $1.entry.start }
        return Results(matches: matches, days: days, duration: total)
    }
}
