import EventKit
import SwiftUI

struct AssistantAgenda: View {
    let onCompose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var tomorrow: Bool
    @State private var includeTitles = false
    @State private var result: AgendaDay?
    @State private var request: UUID?
    @State private var failure: String?

    init(tomorrow: Bool = false, onCompose: @escaping (String) -> Void) {
        _tomorrow = State(initialValue: tomorrow)
        self.onCompose = onCompose
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("选择日期", selection: $tomorrow) {
                        Text("今天").tag(false)
                        Text("明天").tag(true)
                    }.pickerStyle(.segmented)
                }
                if let result {
                    schedule(result)
                    proposal(result)
                } else if request != nil {
                    ProgressView("正在读取本机日历…")
                } else {
                    Section {
                        Label("查看这一天的安排", systemImage: "calendar")
                            .font(.headline)
                        Text("查看日程需要系统日历的完全访问权限。助手仅在本机读取所选日期的日程，不修改日历。")
                        Text("生成计划时默认只引用忙碌时段。你可以先核对草稿，发送前不会上传。")
                            .foregroundStyle(.secondary)
                        if let failure {
                            Text(failure).foregroundStyle(.secondary)
                        }
                        Button(failure == nil ? "查看安排" : "重试") { reload() }
                            .accessibilityIdentifier("assistantAgendaRead")
                        if failure != nil, let url = URL(string: UIApplication.openSettingsURLString) {
                            Link("打开系统设置", destination: url)
                        }
                    }
                }
            }
            .navigationTitle("我的日程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                if result != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button { reload() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    }
                }
            }
            .onChange(of: tomorrow) { _ in
                if result != nil || request != nil { reload() }
            }
            .onChange(of: scenePhase) { phase in
                if phase == .background {
                    request = nil
                    includeTitles = false
                    result = nil
                }
            }
            .task(id: request) {
                guard let id = request else { return }
                do {
                    let day = try await AgendaReader().read(tomorrow: tomorrow)
                    guard id == request, !Task.isCancelled else { return }
                    result = day
                } catch {
                    guard id == request, !Task.isCancelled else { return }
                    failure = (error as? AgendaReader.Failure)?.localizedDescription ?? "暂时无法读取日历，请检查日历权限后重试。"
                }
                request = nil
            }
        }
    }

    private func reload() {
        includeTitles = false
        result = nil
        failure = nil
        request = UUID()
    }

    private func schedule(_ day: AgendaDay) -> some View {
        Section(day.date) {
            if day.events.isEmpty {
                Label("当天没有日程", systemImage: "calendar.badge.checkmark")
                    .foregroundStyle(.secondary)
            }
            ForEach(day.events) { event in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(event.time).monospacedDigit().foregroundStyle(.tint)
                        if event.free { Text("空闲").foregroundStyle(.secondary) }
                    }.font(.subheadline)
                    Text(event.title).font(.headline)
                    if !event.location.isEmpty {
                        Label(event.location, systemImage: "mappin.and.ellipse")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 3)
            }
        }
    }

    private func proposal(_ day: AgendaDay) -> some View {
        let draft = day.draft(includeTitles: includeTitles)
        let tooLong = draft.unicodeScalars.count > AssistantImport.maxScalars
        return Section {
            if day.events.contains(where: { !$0.free }) {
                Toggle("附上忙碌日程的名称", isOn: $includeTitles)
                    .accessibilityIdentifier("assistantAgendaIncludeTitles")
            }
            Text(draft).font(.subheadline).textSelection(.enabled)
                .accessibilityIdentifier("assistantAgendaPreview")
            if tooLong {
                Text("草稿内容过长，请关闭日程名称后再试。").foregroundStyle(.secondary)
            }
            Button("使用草稿") {
                dismiss()
                onCompose(draft)
            }
            .accessibilityIdentifier("assistantAgendaUse")
            .disabled(tooLong)
        } header: {
            Text("安排我的一天 · 草稿预览")
        } footer: {
            Text("不会附加地点、备注或参与人。加入草稿后仍可编辑，需要你手动发送。")
        }
    }
}

private struct AgendaDay: Sendable {
    struct Event: Identifiable, Sendable {
        let id = UUID()
        let time: String
        let title: String
        let location: String
        let free: Bool
    }
    let date: String
    let events: [Event]

    func draft(includeTitles: Bool) -> String {
        let busy = events.filter { !$0.free }
        let slots = busy.map { includeTitles ? "\($0.time)  \($0.title)" : $0.time }
        let schedule = slots.isEmpty ? "日历没有标记为忙碌的时段。" : "已占用时段\n" + slots.joined(separator: "\n")
        return "请帮我安排\(date)的时间，避开已占用和已经过去的时段，留出休息时间。只给出建议。\n\n" + schedule
    }
}

// Keep the EventKit store and the events it owns off the UI actor. Only the small
// local display model crosses to SwiftUI; draft() restricts the outgoing fields.
actor AgendaReader {
    enum Failure: LocalizedError {
        case denied, invalidDate

        var errorDescription: String? {
            switch self {
            case .denied: "当前没有日历读取权限。可以在系统设置中选择「完全访问」。"
            case .invalidDate: "无法确定这一天的时间范围。"
            }
        }
    }

    private func read<T>(_ interval: DateInterval, transform: (EKEvent, Date, Date) -> T?) async throws -> [T] {
        let store = EKEventStore()
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = try await store.requestFullAccessToEvents()
        } else {
            granted = try await store.requestAccess(to: .event)
        }
        try Task.checkCancellation()
        guard granted else { throw Failure.denied }
        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
        let events = store.events(matching: predicate)
        return events.sorted { $0.compareStartDate(with: $1) == .orderedAscending }.compactMap { item in
            guard item.status != .canceled, let start = item.startDate, let end = item.endDate,
                  start < interval.end, end > interval.start,
                  item.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true
            else { return nil }
            return transform(item, start, end)
        }
    }

    func busyTimes(in interval: DateInterval) async throws -> String? {
        let occupied: [DateInterval] = try await read(interval) { event, start, end in
            event.availability == .free || start >= end ? nil : DateInterval(start: start, end: end)
        }
        return DeviceToolPayload.busyTimes(occupied, within: interval)
    }

    fileprivate func read(tomorrow: Bool) async throws -> AgendaDay {
        let calendar = Calendar.current
        guard let date = calendar.date(byAdding: .day, value: tomorrow ? 1 : 0, to: Date()),
              let day = calendar.dateInterval(of: .day, for: date) else { throw Failure.invalidDate }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "zh_CN")
        clock.timeZone = calendar.timeZone
        clock.dateFormat = "HH:mm"
        let events: [AgendaDay.Event] = try await read(day) { item, start, end in
            let from = clock.string(from: max(start, day.start))
            let to = end >= day.end ? "24:00" : clock.string(from: end)
            let time = item.isAllDay ? "全天" : "\(from)–\(to)"
            let title = item.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AgendaDay.Event(time: time, title: title.isEmpty ? "未命名日程" : title,
                                   location: item.location ?? "", free: item.availability == .free)
        }
        clock.dateFormat = "yyyy 年 M 月 d 日 EEEE"
        let label = (tomorrow ? "明天" : "今天") + "（" + clock.string(from: date) + "）"
        return AgendaDay(date: label, events: events)
    }
}
