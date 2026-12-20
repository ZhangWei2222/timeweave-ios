import Foundation

enum AnalysisPeriod: Int, CaseIterable {
    case today = 1, week = 7, month = 30

    var title: String { self == .today ? "今天" : "近 \(rawValue) 天" }
}

struct AnalysisSnapshot: Codable, Equatable, Sendable {
    struct Range: Codable, Equatable, Sendable {
        let startDate: String
        let endDateExclusive: String
        let timezone: String
        enum CodingKeys: String, CodingKey {
            case startDate = "start_date", endDateExclusive = "end_date_exclusive", timezone
        }
    }
    struct Category: Codable, Equatable, Sendable {
        let name: String
        let minutes: Int
    }
    struct Day: Codable, Equatable, Sendable {
        let date: String
        let minutes: Int
    }
    struct Entry: Codable, Equatable, Sendable {
        let start: String
        let end: String
        let category: String
        let note: String
    }
    let range: Range
    let totalMinutes: Int
    let categories: [Category]
    let days: [Day]
    let entries: [Entry]
    enum CodingKeys: String, CodingKey {
        case range, totalMinutes = "total_minutes", categories, days, entries
    }
}
