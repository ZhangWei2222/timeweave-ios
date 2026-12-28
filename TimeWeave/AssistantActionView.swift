import AlarmKit
import CryptoKit
import EventKit
import SwiftUI
import UserNotifications

private extension AssistantAction.Kind {
    var label: String {
        switch self {
        case .calendar: "添加日程"
        case .reminder: "添加提醒"
        case .navigate: "驾车路线"
        case .timer: "倒计时"
        case .alarm: "一次性闹钟"
        case .reply: "回复草稿"
        }
    }

    var icon: String {
        switch self {
        case .calendar: "calendar.badge.plus"
        case .reminder: "checklist"
        case .navigate: "location.fill"
        case .timer: "timer"
        case .alarm: "alarm.fill"
        case .reply: "text.bubble"
        }
    }

    var confirmation: String {
        switch self {
        case .calendar: "写入日历"
        case .reminder: "存入提醒事项"
        case .navigate: "打开地图"
        case .timer: "开始倒计时"
        case .alarm: "设置闹钟"
        case .reply: "复制草稿"
        }
    }

    var completed: String {
        switch self {
        case .calendar: "已添加至本机日历"
        case .reminder: "已保存至提醒事项"
        case .navigate: "已打开地图，请在地图中核对路线并开始导航。"
        case .reply: "已复制草稿，请在聊天中自行发送。"
        case .timer, .alarm:
            if #available(iOS 26, *) { "已安排响铃" } else { "已安排通知" }
        }
    }

    var repeatable: Bool { self == .reply || self == .navigate }
}

/// Each confirmed operation is identified by its origin and message ID, not by its text.
/// The receipt intentionally contains neither the title nor the destination.
struct AssistantActionCard: View {
    let action: AssistantAction
    var actionID: String? = nil
    let onDismiss: () -> Void
    var resolution: ((DeviceResult.Status, String) -> Void)? = nil
    @State private var localID = UUID().uuidString
    @EnvironmentObject private var service: AnalysisServiceSettings

    var body: some View {
        let hash = SHA256.hash(data: Data((actionID ?? localID).utf8)).map { String(format: "%02x", $0) }.joined()
        let id = service.actionScope + "." + hash
        ActionPreview(proposal: action, id: id, onDismiss: onDismiss, resolution: resolution).id(id)
    }
}

private struct ActionPreview: View {
    @State private var draft: AssistantAction
    @State private var editing = false
    @State private var busy = false
    @State private var error: String?
    @State private var amap = false
    @State private var repeated = false
    @ObservedObject private var receipts = AssistantReceipts.shared
    private let inlineTitle: Bool
    private let original: AssistantAction
    private let receiptKey: String
    private let onDismiss: () -> Void
    private let resolution: ((DeviceResult.Status, String) -> Void)?

    init(proposal: AssistantAction, id: String, onDismiss: @escaping () -> Void,
         resolution: ((DeviceResult.Status, String) -> Void)?) {
        self.onDismiss = onDismiss
        self.resolution = resolution
        original = proposal
        _draft = State(initialValue: proposal)
        receiptKey = id
        inlineTitle = proposal.title.isEmpty
    }

    var body: some View {
        Card {
            HStack {
                Label(draft.kind.label, systemImage: draft.kind.icon)
                    .font(.headline).foregroundStyle(AssistantTheme.accent)
                Spacer()
                Button(action: onDismiss) { Image(systemName: "xmark.circle.fill").font(.title3) }
                    .foregroundStyle(.secondary).disabled(busy)
                    .accessibilityLabel("关闭").accessibilityIdentifier("assistantActionDismiss")
            }
            if busy {
                ProgressView("正在处理…")
            } else if receipts[receiptKey] == .pending {
                Label("上次执行结果未知，请先在系统中核实。为避免重复，本卡片已暂停。", systemImage: "exclamationmark.triangle")
                if let resolution {
                    Button("告知助手结果未知") {
                        resolution(.failed, "上次执行结果未知，请先人工核对，不能自动重试。")
                    }
                }
            } else if let receipt = receipts[receiptKey] {
                switch receipt {
                case .cancelled: Label("已取消", systemImage: "minus.circle")
                case .scheduled(let alert), .performed(_, .some(let alert)):
                    ScheduledAlertRow(key: receiptKey, alert: alert, showExpired: true)
                default: Label(draft.kind.completed, systemImage: "checkmark.circle")
                }
            } else {
                content
                if repeated {
                    Label(draft.kind.completed, systemImage: "checkmark.circle").font(.footnote)
                }
                if let problem = draft.validationError() {
                    Text(problem).foregroundStyle(.secondary).font(.footnote)
                }
                HStack {
                    Button("编辑") { editing = true }
                        .accessibilityIdentifier("assistantActionEdit")
                        .buttonStyle(.bordered)
                    Button(draft.kind.confirmation) { confirm() }
                        .accessibilityIdentifier("assistantActionConfirm")
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.validationError() != nil)
                }
                if resolution != nil {
                    Text("确认后只向当前对话返回执行状态。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let error {
                Text(error).foregroundStyle(.red).font(.footnote)
            }
        }
        .tint(AssistantTheme.accent)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistantActionCard")
        .onAppear {
            // The process may have exited between a successful local write and
            // the server acknowledging its receipt. Replay only the outcome.
            guard !busy, let resolution, let receipt = receipts[receiptKey] else { return }
            switch receipt {
            case .done, .scheduled: resolution(.succeeded, completedMessage(edited: nil))
            case .performed(let edited, _): resolution(.succeeded, completedMessage(edited: edited))
            case .cancelled: resolution(.declined, "已取消本机响铃。")
            case .pending: break
            }
        }
        .sheet(isPresented: $editing) {
            ActionEditor(action: draft) { action in
                draft = action
                error = nil
                repeated = false
            }
        }
    }

    @ViewBuilder private var content: some View {
        if inlineTitle {
            TextField(draft.kind == .navigate ? "输入目的地" : "输入标题", text: $draft.title)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("assistantActionTitle")
        } else {
            Text(draft.title).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        switch draft.kind {
        case .calendar, .reminder, .alarm:
            VStack(alignment: .leading, spacing: 6) {
                if let start = draft.start {
                    Label(Self.timestamp(start), systemImage: "clock")
                }
                if draft.kind == .calendar {
                    if let end = draft.end {
                        Label(Self.timestamp(end) + " 结束", systemImage: "clock.badge.checkmark")
                    }
                    if let place = draft.location, !place.isEmpty {
                        Label(place, systemImage: "mappin.and.ellipse")
                    }
                    if let minutes = draft.alertMinutes {
                        Label(Self.advanceText(minutes), systemImage: "bell")
                    }
                }
            }.font(.subheadline).foregroundStyle(.secondary)
        case .timer:
            Text(Duration.seconds(draft.durationSeconds ?? 0).formatted(.time(pattern: .hourMinuteSecond)))
                .font(.title2.monospacedDigit())
        case .navigate:
            Picker("地图", selection: $amap) {
                Text("Apple 地图").tag(false)
                Text("高德地图").tag(true)
            }.pickerStyle(.segmented)
        case .reply:
            Text("仅复制文字，不会自动发送。").foregroundStyle(.secondary).font(.footnote)
        }
        if draft.kind == .timer || draft.kind == .alarm {
            if #unavailable(iOS 26) {
                Text("当前系统使用本机通知，可能受静音及专注模式影响。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    static func advanceText(_ minutes: Int) -> String {
        minutes == 0 ? "开始时提醒" : "提前 \(minutes) 分钟提醒"
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().weekday().hour().minute().locale(Locale(identifier: "zh_CN")))
    }

    private func completedMessage(edited: Bool?) -> String {
        if edited == false { return "按原参数执行。\(draft.kind.completed)" }
        let note = edited == true ? "用户已修改参数。" : "无法确认是否修改过参数。"
        return draft.kind.completed + " \(note)请勿沿用原参数执行依赖步骤，必要时询问用户。"
    }

    private func confirm() {
        guard !busy, draft.validationError() == nil else { return }
        draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // Reserve synchronously before any permission sheet or async call can suspend.
        let repeatable = draft.kind.repeatable && resolution == nil
        if !repeatable, !receipts.reserve(receiptKey) { return }
        error = nil
        repeated = false
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let alert = try await DeviceActions.perform(draft, amap: amap)
                let edited = draft != original
                if repeatable { repeated = true }
                else if resolution != nil { receipts[receiptKey] = .performed(edited: edited, alert: alert) }
                else { receipts[receiptKey] = alert.map(AssistantReceipts.Status.scheduled) ?? .done }
                resolution?(.succeeded, completedMessage(edited: edited))
            } catch {
                if !repeatable { receipts[receiptKey] = nil }
                self.error = error.localizedDescription
                resolution?(.failed, "手机未能完成操作，请检查设备权限或系统设置。不要自动重复执行。")
            }
        }
    }
}

private struct ActionEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var action: AssistantAction
    let save: (AssistantAction) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section(action.kind == .navigate ? "目的地" : action.kind == .reply ? "草稿" : "标题") {
                    TextField("内容", text: $action.title, axis: .vertical)
                        .lineLimit(1...10).accessibilityIdentifier("assistantActionTitle")
                    if action.kind == .calendar {
                        TextField("地点（可选）", text: Binding(get: { action.location ?? "" }, set: { action.location = $0 }))
                    }
                }
                if action.kind == .calendar || action.kind == .reminder || action.kind == .alarm {
                    DatePicker(action.kind == .calendar ? "开始" : "时间", selection: Binding(
                        get: { action.start ?? Date() },
                        set: { date in
                            if let old = action.start, let end = action.end {
                                action.end = date.addingTimeInterval(end.timeIntervalSince(old))
                            }
                            action.start = date
                        }))
                }
                if action.kind == .calendar {
                    DatePicker("结束", selection: Binding(get: { action.end ?? Date() }, set: { action.end = $0 }))
                    Picker("提醒", selection: $action.alertMinutes) {
                        Text("不额外提醒").tag(Int?.none)
                        let choices = Set([0, 5, 10, 15, 30, 60, 120, 1440, action.alertMinutes ?? 0])
                        ForEach(choices.sorted(), id: \.self) { minutes in
                            Text(ActionPreview.advanceText(minutes)).tag(Int?.some(minutes))
                        }
                    }
                }
                if action.kind == .timer {
                    Section("时长") {
                        duration("小时", unit: 3600, limit: 24)
                        duration("分钟", unit: 60, limit: 59)
                        duration("秒", unit: 1, limit: 59)
                    }
                }
                if let warning = action.validationError() { Text(warning).foregroundStyle(.red) }
            }
            .navigationTitle("编辑" + action.kind.label).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        action.title = action.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        save(action)
                        dismiss()
                    }.disabled(action.validationError() != nil)
                }
            }
        }.environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private func duration(_ label: String, unit: Int, limit: Int) -> some View {
        let total = action.durationSeconds ?? 0
        let component = total / unit % (limit + 1)
        return Picker(label, selection: Binding(get: { component }, set: { action.durationSeconds = total + ($0 - component) * unit })) {
            ForEach(0...limit, id: \.self) { Text(String($0)) }
        }
    }
}

private extension AnalysisServiceSettings {
    var actionScope: String { LedgerScope(origin: remoteAddress, accountID: accountID ?? "remote").cacheName }
}

/// Dismissing a card must not remove the only way of cancelling an alarm.
struct AssistantScheduledAlerts: View {
    @EnvironmentObject private var service: AnalysisServiceSettings
    @ObservedObject private var receipts = AssistantReceipts.shared

    var body: some View {
        ForEach(receipts.alerts(scope: service.actionScope), id: \.key) { entry in
            ScheduledAlertRow(key: entry.key, alert: entry.alert, showExpired: false)
        }
    }
}

private struct ScheduledAlertRow: View {
    let key: String
    let alert: AssistantAlert
    let showExpired: Bool
    @State private var error: String?
    @State private var cancelling = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: alert.timer ? 1 : 30)) { context in
            if context.date < alert.date {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        let kind: AssistantAction.Kind = alert.timer ? .timer : .alarm
                        Label(kind.completed, systemImage: kind.icon).foregroundStyle(AssistantTheme.accent)
                        Text(ActionPreview.timestamp(alert.date)).font(.subheadline)
                        if alert.timer { Text(alert.date, style: .timer).font(.title2.monospacedDigit()) }
                        if let error { Text(error).foregroundStyle(.red).font(.caption) }
                    }
                    Spacer()
                    Button("取消", role: .destructive) { cancelling = true }
                        .buttonStyle(.bordered).accessibilityIdentifier("assistantCancelAlert")
                        .confirmationDialog("确认取消这次响铃？", isPresented: $cancelling, titleVisibility: .visible) {
                            Button("取消响铃", role: .destructive) {
                                do {
                                    try DeviceActions.cancel(alert)
                                    AssistantReceipts.shared[key] = .cancelled
                                } catch { self.error = error.localizedDescription }
                            }
                            Button("保留", role: .cancel) {}
                        }
                }.padding(showExpired ? 0 : 14).background(Palette.card, in: RoundedRectangle(cornerRadius: 16))
            } else if showExpired {
                Label("已到预定时间", systemImage: "clock")
            }
        }
    }
}

@available(iOS 26, *)
private struct AssistantAlarmMetadata: AlarmMetadata {}

@MainActor
private enum DeviceActions {
    private struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func perform(_ action: AssistantAction, amap: Bool) async throws -> AssistantAlert? {
        if let issue = action.validationError() { throw Failure(issue) }
        switch action.kind {
        case .reply:
            UIPasteboard.general.setItems([["public.utf8-plain-text": action.title]],
                                         options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
        case .navigate:
            guard let url = action.routeURL(amap: amap), await UIApplication.shared.open(url) else {
                throw Failure(amap ? "无法打开高德地图，请确认已安装或选用 Apple 地图。" : "无法打开地图。")
            }
        case .calendar, .reminder:
            try await saveToEventKit(action)
        case .timer, .alarm:
            return try await schedule(action)
        }
        return nil
    }

    private static func saveToEventKit(_ action: AssistantAction) async throws {
        let store = EKEventStore()
        let reminder = action.kind == .reminder
        let granted: Bool
        if #available(iOS 17, *) {
            if reminder { granted = try await store.requestFullAccessToReminders() }
            else { granted = try await store.requestWriteOnlyAccessToEvents() }
        } else {
            granted = try await store.requestAccess(to: reminder ? .reminder : .event)
        }
        guard granted else {
            throw Failure("未获授权，请在系统设置中允许访问\(reminder ? "提醒事项" : "日历")。")
        }
        if let issue = action.validationError() { throw Failure(issue) }
        guard let date = action.start else { throw Failure("缺少时间。") }
        if reminder {
            guard let list = store.defaultCalendarForNewReminders() else { throw Failure("请先在提醒事项中设置默认列表。") }
            let item = EKReminder(eventStore: store)
            item.calendar = list
            item.title = action.title
            item.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            item.addAlarm(EKAlarm(absoluteDate: date))
            try store.save(item, commit: true)
        } else {
            guard let calendar = store.defaultCalendarForNewEvents else { throw Failure("未找到默认日历。") }
            let item = EKEvent(eventStore: store)
            item.calendar = calendar
            item.title = action.title
            item.startDate = date
            item.endDate = action.end
            item.location = action.location
            if let minutes = action.alertMinutes { item.addAlarm(EKAlarm(relativeOffset: -Double(minutes) * 60)) }
            try store.save(item, span: .thisEvent, commit: true)
        }
    }

    // Schedule a one-off alert. The app shows the remaining time itself, without
    // requiring a Widget Extension or a custom Live Activity for the countdown.
    private static func schedule(_ action: AssistantAction) async throws -> AssistantAlert {
        let id = UUID()
        func deadline() throws -> Date {
            if action.kind == .timer, let seconds = action.durationSeconds {
                return Date().addingTimeInterval(Double(seconds))
            }
            guard let date = action.start, date > Date() else { throw Failure("请选择一个将来的时间。") }
            return date
        }
        if #available(iOS 26, *) {
            let manager = AlarmManager.shared
            guard try await manager.requestAuthorization() == .authorized else {
                throw Failure("未获闹钟权限，请在系统设置中允许。")
            }
            let title: LocalizedStringResource = "\(action.title)"
            let alert: AlarmPresentation.Alert
            if #available(iOS 26.1, *) {
                alert = .init(title: title)
            } else {
                alert = .init(title: title, stopButton: .init(text: "停止", textColor: .white, systemImageName: "stop.fill"))
            }
            let attributes = AlarmAttributes<AssistantAlarmMetadata>(presentation: .init(alert: alert), tintColor: Palette.accent)
            let date = try deadline()
            _ = try await manager.schedule(id: id, configuration: .alarm(schedule: .fixed(date), attributes: attributes))
            return AssistantAlert(id: id, date: date, alarmKit: true, timer: action.kind == .timer)
        } else {
            let center = UNUserNotificationCenter.current()
            guard try await center.requestAuthorization(options: [.alert, .sound]) else {
                throw Failure("未获通知权限，请在系统设置中允许通知。")
            }
            let content = UNMutableNotificationContent()
            content.title = action.title
            content.sound = .default
            let date = try deadline()
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
            try await center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: trigger))
            return AssistantAlert(id: id, date: date, alarmKit: false, timer: action.kind == .timer)
        }
    }

    static func cancel(_ alert: AssistantAlert) throws {
        if #available(iOS 26, *), alert.alarmKit {
            try AlarmManager.shared.cancel(id: alert.id)
        } else {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [alert.id.uuidString])
        }
    }
}
