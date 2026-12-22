import Foundation
import Combine

struct DailyReviewSettings: Codable, Equatable, Sendable {
    var enabled: Bool
    var hour: Int
    var minute: Int
    var timezone: String
    var includeNotes: Bool

    enum CodingKeys: String, CodingKey {
        case enabled, hour, minute, timezone, includeNotes = "include_notes"
    }
}

struct DailyReview: Codable, Equatable, Sendable, Identifiable {
    let date: String
    let conversationID: String
    let summary: String
    let status: String
    let totalMinutes: Int
    var id: String { conversationID }

    enum CodingKeys: String, CodingKey {
        case date, conversationID = "conversation_id", summary, status, totalMinutes = "total_minutes"
    }
}

extension DailyReviewSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        hour = try values.decode(Int.self, forKey: .hour)
        minute = try values.decode(Int.self, forKey: .minute)
        timezone = try values.decode(String.self, forKey: .timezone)
        includeNotes = try values.decode(Bool.self, forKey: .includeNotes)
        guard (0..<24).contains(hour), (0..<60).contains(minute),
              TimeZone(identifier: timezone) != nil else { throw AgentClientError.invalidResponse }
    }

    var trigger: DateComponents? {
        guard enabled, (0..<24).contains(hour), (0..<60).contains(minute),
              let zone = TimeZone(identifier: timezone) else { return nil }
        return DateComponents(timeZone: zone, hour: hour, minute: minute)
    }

    func nextRun(after now: Date, latestDate: String? = nil) -> Date? {
        guard let trigger, let zone = trigger.timeZone else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let next = calendar.nextDate(after: now, matching: trigger, matchingPolicy: .nextTime)
        guard let next, calendar.reportDate(next, hour: hour, minute: minute) == latestDate else { return next }
        // A manual run already generated this date's only report.
        return calendar.nextDate(after: next, matching: trigger, matchingPolicy: .nextTime)
    }

    func refreshDelay(now: Date, latestDate: String?) -> TimeInterval? {
        // The server checks once a minute. Briefly check for a newly scheduled
        // report even when the user opened this screen seconds after the hour.
        guard let due = nextRun(after: now.addingTimeInterval(-90), latestDate: latestDate) else { return nil }
        return max(4, due.timeIntervalSince(now) + 2)
    }

    func reminderPayload(scope: LedgerScope) -> [String: String] {
        ["scope": scope.cacheName, "timezone": timezone, "hour": String(hour), "minute": String(minute)]
    }
}

private extension Calendar {
    func reportDate(_ scheduled: Date, hour: Int, minute: Int) -> String {
        // The midnight schedule closes the previous local calendar day.
        let day = hour == 0 && minute == 0 ? startOfDay(for: scheduled).addingTimeInterval(-1) : scheduled
        return String(format: "%04d-%02d-%02d", component(.year, from: day),
                      component(.month, from: day), component(.day, from: day))
    }
}

/// The delivery date, not the date of the tap, identifies a report. A delayed
/// notification can arrive after midnight in the schedule's time zone.
struct DailyReviewNotice: Identifiable, Sendable {
    let id = UUID()
    private let scopeID: String
    private let reportDate: String

    init?(payload: [String: String], deliveredAt: Date) {
        guard let scopeID = payload["scope"], let zone = payload["timezone"].flatMap(TimeZone.init(identifier:)),
              let hour = payload["hour"].flatMap(Int.init), (0..<24).contains(hour),
              let minute = payload["minute"].flatMap(Int.init), (0..<60).contains(minute) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let date = calendar.nextDate(after: deliveredAt.addingTimeInterval(1),
                                           matching: DateComponents(hour: hour, minute: minute, second: 0),
                                           matchingPolicy: .nextTime, direction: .backward) else { return nil }
        self.scopeID = scopeID
        reportDate = calendar.reportDate(date, hour: hour, minute: minute)
    }

    func date(for scope: LedgerScope?) -> String? {
        scope?.cacheName == scopeID ? reportDate : nil
    }
}

final class DailyReviewPreferences {
    private let key: String
    private let defaults: UserDefaults
    private(set) var readIDs: Set<String>

    init(scope: LedgerScope, defaults: UserDefaults = .standard) {
        key = "reviews." + scope.cacheName
        self.defaults = defaults
        readIDs = Set(defaults.stringArray(forKey: key + ".read") ?? [])
    }

    var wantsReminder: Bool {
        get { defaults.bool(forKey: key + ".reminder") }
        set { defaults.set(newValue, forKey: key + ".reminder") }
    }

    func isUnread(_ review: DailyReview) -> Bool {
        review.status == "completed" && !readIDs.contains(review.id)
    }

    func forget(_ conversationID: String) {
        readIDs.remove(conversationID)
        defaults.set(Array(readIDs), forKey: key + ".read")
    }

    func markRead(_ conversationID: String) {
        readIDs.insert(conversationID)
        defaults.set(Array(readIDs), forKey: key + ".read")
    }
}

extension DailyReview {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        date = try values.decode(String.self, forKey: .date)
        conversationID = try values.decode(String.self, forKey: .conversationID)
        summary = try values.decode(String.self, forKey: .summary)
        status = try values.decode(String.self, forKey: .status)
        totalMinutes = Int(try values.decode(UInt16.self, forKey: .totalMinutes))
        guard !conversationID.isEmpty,
              conversationID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }),
              date.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil else {
            throw AgentClientError.invalidResponse
        }
    }

    var inProgress: Bool { ["accepted", "running", "queued"].contains(status) }
}

@MainActor
final class DailyReviewCenter: ObservableObject {
    @Published private(set) var settings: DailyReviewSettings?
    @Published private(set) var deletedConversationID: String?
    @Published private(set) var history: [DailyReview] = []
    @Published private(set) var loading = false
    @Published private(set) var saving = false
    @Published private(set) var error: String?
    @Published var reminderError: String?
    @Published var wantsReminder: Bool {
        didSet { preferences?.wantsReminder = wantsReminder }
    }

    let scope: LedgerScope?
    private let service: AnalysisServiceSettings
    private let revision: Int
    private let session: URLSession?
    private let preferences: DailyReviewPreferences?
    private var requestID = UUID()

    init(service: AnalysisServiceSettings, session: URLSession? = nil, defaults: UserDefaults = .standard) {
        self.service = service
        revision = service.revision
        scope = service.ledgerScope
        self.session = session
        preferences = scope.map { DailyReviewPreferences(scope: $0, defaults: defaults) }
        wantsReminder = preferences?.wantsReminder ?? false
    }

    var isCurrent: Bool { scope != nil && service.revision == revision && service.ledgerScope == scope }
    var unreadCount: Int { history.filter { isUnread($0) }.count }
    func isUnread(_ review: DailyReview) -> Bool { preferences?.isUnread(review) == true }
    func markRead(_ conversationID: String) {
        guard isCurrent, let preferences, !preferences.readIDs.contains(conversationID) else { return }
        objectWillChange.send()
        preferences.markRead(conversationID)
    }

    func delete(_ review: DailyReview) async {
        guard isCurrent, !saving, history.contains(where: { $0.id == review.id }) else { return }
        saving = true
        defer { saving = false }
        do {
            try await service.makeClient(session: session).deleteConversation(id: review.id, deleteMemories: false)
            didDelete(review.id)
        } catch { self.error = error.localizedDescription }
    }

    func didDelete(_ id: String) {
        guard isCurrent else { return }
        // Supersede a history response that might still contain the deleted report.
        requestID = UUID()
        loading = false
        history.removeAll { $0.id == id }
        preferences?.forget(id)
        deletedConversationID = id
        error = nil
    }

    func refresh(historyOnly: Bool = false) async {
        guard isCurrent, !saving else { return }
        let id = UUID()
        requestID = id
        loading = true
        defer { if requestID == id { loading = false } }
        do {
            let client = try service.makeClient(session: session)
            if settings == nil {
                let capabilities = try await client.capabilities()
                guard isCurrent, id == requestID, !Task.isCancelled else { return }
                guard capabilities.schemaVersion == 1, capabilities.dailyReviews == true, capabilities.conversations else {
                    throw AgentClientError.configuration("当前服务暂不支持每日复盘，请升级 SelfWeave 服务。")
                }
            }
            if !historyOnly || settings == nil {
                let updated = try await client.dailyReviewSettings()
                guard isCurrent, id == requestID, !Task.isCancelled else { return }
                settings = updated
            }
            let reviews = try await client.dailyReviewHistory()
            guard isCurrent, id == requestID, !Task.isCancelled else { return }
            history = reviews.sorted { $0.date > $1.date }
            error = nil
        } catch {
            guard isCurrent, id == requestID, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func save(_ draft: DailyReviewSettings) async {
        guard settings != nil, isCurrent, !saving, !loading else { return }
        saving = true
        defer { saving = false }
        do {
            let saved = try await service.makeClient(session: session).saveDailyReviewSettings(draft)
            guard isCurrent else { return }
            settings = saved
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func run(displaying expected: DailyReviewSettings) async -> DailyReview? {
        guard settings != nil, isCurrent, !saving, !loading else { return nil }
        saving = true
        defer { saving = false }
        do {
            let client = try service.makeClient(session: session)
            let current = try await client.dailyReviewSettings()
            guard isCurrent, !Task.isCancelled else { return nil }
            guard current == expected else {
                settings = current
                error = "复盘设置已在其他设备更新。请核对时间、时区和备注开关后再执行。"
                return nil
            }
            let review = try await client.runDailyReview(expected)
            guard isCurrent else { return nil }
            history = ([review] + history.filter { $0.date != review.date }).sorted { $0.date > $1.date }
            error = nil
            return review
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
}
