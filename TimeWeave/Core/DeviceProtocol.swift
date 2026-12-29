import Foundation

// A shared capability vocabulary, never an executable URL or model-provided script.
// A name means the client can handle a request, not that permission has been granted.
enum DeviceTools {
    static let titles = [
        "calendar": "添加日程", "reminder": "创建提醒", "alarm": "设置闹钟",
        "timer": "启动倒计时", "navigate": "打开导航", "reply": "准备回复",
        "device_status": "查看手机状态", "calendar_freebusy": "查询日历忙闲",
        "search_products": "查询商品价格", "time_summary": "查看时间分配",
        "web_lookup": "检索公开网页", "inspect_page": "核对页面信息"
    ]

    static func available(web: Bool, pageObservation: Bool = false) -> [String] {
        var names = Set(titles.keys)
        if !pageObservation { names.remove("inspect_page") }
        if !web { names.remove("web_lookup") }
#if os(iOS)
        if #unavailable(iOS 18.2) { names.remove("search_products") }
#endif
        return names.sorted()
    }
}

struct DeviceArguments: Codable, Equatable, Sendable {
    var title: String?
    var start: String?
    var end: String?
    var location: String?
    var durationSeconds: Int?
    var alertMinutes: Int?
    var query: String?
    var days: Int?
}

struct DeviceCall: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let arguments: DeviceArguments

    var label: String { DeviceTools.titles[name] ?? "暂不支持的手机操作" }

    var action: AssistantAction? {
        guard let title = arguments.title else { return nil }
        return AssistantProposal(kind: name, title: title, start: arguments.start, end: arguments.end,
                                 location: arguments.location, durationSeconds: arguments.durationSeconds,
                                 alertMinutes: arguments.alertMinutes).action
    }
}

struct DeviceStep: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let name: String
    let status: String
    private(set) var assessment: String? = nil
    enum CodingKeys: String, CodingKey { case id, name, status, assessment = "outcome" }

    var completion: TaskOutcome {
        guard status == "succeeded" else {
            if status == "declined" { return .declined }
            return assessment == "blocked" ? .blocked : .failed
        }
        guard DeviceTools.titles[name] != nil else { return .needsConfirmation }
        let assessed = assessment.flatMap(TaskOutcome.init(rawValue:))
        if let assessed, assessed != .completed && assessed != .handedOff { return assessed }
        // A map handoff and a prepared draft cannot prove a trip or a send.
        if name == "navigate" || name == "web_lookup" { return .handedOff }
        if name == "reply" { return .needsConfirmation }
        if assessment != nil { return assessed == .completed ? .completed : .needsConfirmation }
        return ["search_products", "inspect_page"].contains(name) ? .partial : .completed
    }
    var label: String { DeviceTools.titles[name] ?? "手机操作" }
    var outcome: String {
        switch completion {
        case .completed: ["calendar", "reminder"].contains(name) ? "已保存" : "已完成"
        case .handedOff: name == "navigate" ? "已打开地图" : "已授权"
        case .needsConfirmation: name == "reply" ? "草稿待发送" : "待确认"
        case .partial: "部分完成"
        case .blocked: "待处理"
        case .declined: "已拒绝"
        case .failed: "未完成"
        }
    }
}

struct DeviceResult: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case succeeded, failed, declined }
    let callID: String
    let status: Status
    let output: String
    var schemaVersion = 1
    enum CodingKeys: String, CodingKey {
        case callID = "call_id", status, output, schemaVersion = "schema_version"
    }
}

extension TaskPolicy {
    /// The call ID and result must be identical. The caller revalidates the
    /// account, conversation and pending action before *each* delivery.
    @MainActor
    static func deliver(_ result: DeviceResult, delay: Duration = .milliseconds(450),
                        operation: @MainActor (DeviceResult) async throws -> Void) async throws {
        try Task.checkCancellation()
        do {
            try await operation(result)
        } catch let error as AgentClientError {
            guard case .transport(let code) = error,
                  [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost].contains(code),
                  retry(.deliverReceipt, evidence: .transient, attempts: 1) else { throw error }
            try await Task.sleep(for: delay)
            try Task.checkCancellation()
            try await operation(result)
        }
    }
}

enum DeviceTimeSummary {
    /// Only explicitly approved aggregates may enter a general conversation.
    /// Existing daily review snapshots, notes, identifiers and timers never leave here.
    static func preview(ledger: TimeLedger, days: Int, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard (1...31).contains(days),
              let first = TimeStatistics.days(ending: now, count: days, calendar: calendar).first,
              first.start <= now else { return nil }
        let range = DateInterval(start: first.start, end: now)
        let totals = PeriodDistribution(ledger: ledger, interval: range, now: now)
        var lines = ["最近 \(days) 天（含今天），仅统计已结束的记录"]
        if totals.slices.isEmpty { lines.append("没有已完成的记录") }
        for slice in totals.slices {
            let seconds = Int(slice.seconds.rounded())
            lines.append("\(slice.category.name)  \(seconds / 3600) 小时 \(seconds / 60 % 60) 分 \(seconds % 60) 秒")
        }
        let preview = lines.joined(separator: "\n")
        return preview.unicodeScalars.count <= 12_000 ? preview : nil
    }
}
