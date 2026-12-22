import SwiftUI

struct DailyReviewSettingsView: View {
    @EnvironmentObject private var reviews: DailyReviewCenter
    @State private var openedReview: DailyReview?

    var body: some View {
        Form {
            Section {
                Label("每日时间复盘", systemImage: "moon.stars.fill")
                    .font(.headline).foregroundStyle(Palette.accent)
                Text("每天回顾时间分配，对比过去 7 天的变化，给明天留一条可执行的建议。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if reviews.scope == nil {
                ReviewSignIn()
            } else {
                if let settings = reviews.settings {
                    ReviewEditor(settings: settings) { openedReview = $0 }
                }
                ReviewLoadStatus()
                Section {
                    NavigationLink { DailyReviewHistoryView() } label: {
                        Label("复盘历史", systemImage: "calendar")
                    }
                    .badge(reviews.unreadCount)
                    .accessibilityIdentifier("dailyReviewHistory")
                }
            }
        }
        .navigationTitle("插件")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reviews.refresh() }
        .navigationDestination(isPresented: Binding(get: { openedReview != nil },
                                                    set: { if !$0 { openedReview = nil } })) {
            if let review = openedReview { ReviewConversation(review: review) }
        }
    }
}

private struct ReviewEditor: View {
    @EnvironmentObject private var reviews: DailyReviewCenter
    @EnvironmentObject private var store: TimeStore
    let settings: DailyReviewSettings
    let open: (DailyReview) -> Void
    @State private var draft: DailyReviewSettings
    @State private var requesting = false

    init(settings: DailyReviewSettings, open: @escaping (DailyReview) -> Void) {
        self.settings = settings
        self.open = open
        _draft = State(initialValue: settings)
    }

    // Bind a clock value, independent of the date or any daylight-saving transition today.
    private var clock: Binding<Date> {
        Binding {
            Date(timeIntervalSince1970: TimeInterval(draft.hour * 3600 + draft.minute * 60))
        } set: { date in
            let minutes = Int(date.timeIntervalSince1970) / 60
            draft.hour = (minutes / 60) % 24
            draft.minute = minutes % 60
        }
    }

    private var dirty: Bool { settings != draft }
    private var busy: Bool { reviews.saving || reviews.loading || requesting }

    var body: some View {
        Section {
            Toggle("每天自动生成", isOn: $draft.enabled)
                .onChange(of: draft.enabled) { enabled in
                    if enabled && !settings.enabled { draft.timezone = TimeZone.current.identifier }
                }
                .accessibilityIdentifier("dailyReviewEnabled")
            DatePicker("执行时间", selection: clock, displayedComponents: .hourAndMinute)
                .environment(\.timeZone, .gmt)
            if draft.hour == 0 && draft.minute == 0 {
                Text("00:00 自动复盘前一天的记录。「立即执行」仍复盘今天。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if draft.enabled && draft.timezone != TimeZone.current.identifier {
                LabeledContent("任务时区", value: draft.timezone)
                Button("改用本机时区") { draft.timezone = TimeZone.current.identifier }
            }
            Toggle("分析记录备注", isOn: $draft.includeNotes)
                .accessibilityIdentifier("dailyReviewNotes")
            if dirty {
                Button("保存修改") { Task { await reviews.save(draft) } }
                    .accessibilityIdentifier("saveDailyReview")
            } else if let next = draft.nextRun(after: Date(), latestDate: reviews.history.first?.date) {
                LabeledContent("下次执行（本机时间）") {
                    Text(next, format: .dateTime.month().day().hour().minute())
                }.font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("账号设置")
        } footer: {
            Text("自动和手动复盘都使用已同步的时段、分类和时长。开启备注后，复盘日期内的完整备注也会发给远端模型。未保存、未同步的记录不计入复盘。当天没有记录时跳过。退出账号后自动任务仍会继续，关闭请在此保存修改。")
        }
        .disabled(busy)
        .onChange(of: settings) { draft = $0 }

        if settings.enabled {
            Section {
                Toggle("本机消息提醒", isOn: Binding(get: { reviews.wantsReminder }, set: { enabled in
                    if enabled {
                        requesting = true
                        Task {
                            await ReviewNotifications.requestPermission(for: reviews)
                            requesting = false
                        }
                    } else {
                        reviews.wantsReminder = false
                        reviews.reminderError = nil
                    }
                }))
                .disabled(busy || dirty)
                .accessibilityIdentifier("dailyReviewReminder")
            } footer: {
                if let error = reviews.reminderError { Text(error).foregroundStyle(.red) }
                Text("按任务时间提醒。点击可查看对应日期的复盘进度。")
            }
        }

        Section {
            Button {
                Task { [draft] in
                    if let review = await reviews.run(displaying: draft) { open(review) }
                }
            } label: {
                Label("立即执行", systemImage: "play.circle")
            }
            .accessibilityIdentifier("runDailyReview")
            .disabled(busy || dirty)
        } footer: {
            Text("每个日期只生成一份复盘。选择「立即执行」后，自动任务会复用当天的结果。")
            if store.hasPendingChanges || store.syncError != nil || store.conflict != nil {
                Text("有记录尚未同步，建议先到「账号」检查同步状态。").foregroundStyle(.orange)
            }
        }
    }
}

private struct ReviewSignIn: View {
    var body: some View {
        Section {
            Text("复盘需要云端账本。请登录账号或启用原配对账号同步。")
            NavigationLink("账号与同步") { AccountView() }
        }
    }
}

private struct ReviewLoadStatus: View {
    @EnvironmentObject private var reviews: DailyReviewCenter

    var body: some View {
        if let error = reviews.error {
            Section {
                Text(error).font(.subheadline).foregroundStyle(.red)
                Button("刷新") { Task { await reviews.refresh() } }
            }
        } else if reviews.saving || (reviews.loading && reviews.settings == nil) {
            ProgressView(reviews.saving ? "正在提交…" : "正在载入…")
        }
    }
}

struct DailyReviewHistoryView: View {
    @EnvironmentObject private var reviews: DailyReviewCenter
    @State private var deleting: DailyReview?

    var body: some View {
        List {
            if reviews.scope == nil {
                ReviewSignIn()
            } else {
                ReviewLoadStatus()
                if reviews.history.isEmpty && reviews.error == nil && !reviews.loading {
                    EmptyState(icon: "moon.stars", title: "还没有复盘", detail: "开启每日复盘或在插件中点「立即执行」。")
                        .listRowBackground(Color.clear)
                }
                let months = Dictionary(grouping: reviews.history) { String($0.date.prefix(7)) }
                ForEach(months.keys.sorted(by: >), id: \.self) { month in
                    Section(month) {
                        ForEach(months[month] ?? []) { review in
                            NavigationLink { ReviewConversation(review: review) } label: {
                                ReviewSummary(review: review)
                            }
                            .swipeActions(allowsFullSwipe: false) { deleteButton(for: review) }
                            .contextMenu { deleteButton(for: review) }
                            .disabled(reviews.saving)
                        }
                    }
                }
            }
        }
        .navigationTitle("复盘历史")
        .refreshable { await reviews.refresh() }
        .modifier(WatchReviews())
        .confirmationDialog("删除这份复盘？", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { review in
            Button("删除复盘", role: .destructive) {
                Task { await reviews.delete(review) }
            }
            Button("取消", role: .cancel) {}
        } message: { review in
            Text("将从当前账号永久删除 \(review.date) 的复盘和全部追问。时间记录与长期记忆会保留。")
        }
    }

    private func deleteButton(for review: DailyReview) -> some View {
        Button(role: .destructive) { deleting = review } label: {
            Label("删除复盘", systemImage: "trash")
        }
    }
}

struct DailyReviewBanner: View {
    @EnvironmentObject private var reviews: DailyReviewCenter

    var body: some View {
        if let report = reviews.history.first {
            Card {
                HStack {
                    Label("每日复盘", systemImage: "moon.stars.fill")
                        .font(.headline).foregroundStyle(Palette.accent)
                    Spacer()
                    NavigationLink("历史") { DailyReviewHistoryView() }
                        .font(.subheadline)
                }
                NavigationLink { ReviewConversation(review: report) } label: {
                    HStack {
                        ReviewSummary(review: report)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("latestDailyReview")
            }
        }
    }
}

private struct ReviewSummary: View {
    @EnvironmentObject private var reviews: DailyReviewCenter
    let review: DailyReview

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(review.date).font(.subheadline.weight(.medium))
                Text(durationText(Double(review.totalMinutes) * 60)).foregroundStyle(.secondary)
                if reviews.isUnread(review) {
                    Text("未读").foregroundStyle(Palette.accent)
                }
            }.font(.caption)
            if review.inProgress {
                Label("正在生成…", systemImage: "clock").foregroundStyle(.secondary)
            } else if review.status != "completed" {
                Label("生成中断，点开查看详情", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            } else {
                Text(ChatFormatting.answer(review.summary))
                    .font(.subheadline).lineLimit(2).multilineTextAlignment(.leading)
            }
        }.padding(.vertical, 4)
    }
}

private struct ReviewConversation: View {
    @EnvironmentObject private var service: AnalysisServiceSettings
    @EnvironmentObject private var store: TimeStore
    let review: DailyReview

    var body: some View {
        AIAnalysisView(period: .today, store: store, service: service, conversationID: review.conversationID)
    }
}

struct WatchReviews: ViewModifier {
    @EnvironmentObject private var reviews: DailyReviewCenter
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.task(id: phase) {
            guard phase == .active else { return }
            await reviews.refresh()
            while !Task.isCancelled && reviews.isCurrent && reviews.error == nil {
                let delay: Double
                if reviews.history.contains(where: \.inProgress) {
                    delay = 4
                } else if let wait = reviews.settings?.refreshDelay(now: Date(), latestDate: reviews.history.first?.date) {
                    delay = wait
                } else { return }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                await reviews.refresh(historyOnly: true)
            }
        }
    }
}

struct DailyReviewNoticeView: View {
    @EnvironmentObject private var reviews: DailyReviewCenter
    let target: DailyReviewNotice
    @State private var waiting = true
    @State private var retry = 0

    var body: some View {
        if let date = target.date(for: reviews.scope) {
            if let review = reviews.history.first(where: { $0.date == date }) {
                ReviewConversation(review: review)
            } else {
                VStack(spacing: 12) {
                    Text(date).font(.headline)
                    if waiting {
                        ProgressView("正在查找当天复盘…")
                    } else {
                        Text(reviews.error ?? "暂未生成复盘。当天没有已同步记录时会跳过。")
                            .multilineTextAlignment(.center)
                        Button("刷新") { retry += 1 }
                    }
                    NavigationLink("复盘历史") { DailyReviewHistoryView() }
                }
                .padding()
                .navigationTitle("每日复盘")
                .task(id: retry) {
                    waiting = true
                    // The device can deliver a reminder just before the server starts its job.
                    for attempt in 0...15 {
                        if attempt > 0 {
                            do { try await Task.sleep(for: .seconds(4)) } catch { return }
                        }
                        await reviews.refresh(historyOnly: true)
                        if reviews.error != nil || reviews.history.contains(where: { $0.date == date }) { break }
                    }
                    waiting = false
                }
            }
        } else {
            EmptyState(icon: "person.crop.circle", title: "请先切换账号", detail: "这条提醒来自其他账号。")
        }
    }
}
