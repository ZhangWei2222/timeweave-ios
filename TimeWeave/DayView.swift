import SwiftUI

struct DayView: View {
    @EnvironmentObject private var store: TimeStore
    @State private var selectedDate = Date()
    @State private var showsCalendar = false
    @State private var draft: EntryDraft?
    @State private var timerError: String?
    @State private var confirmsTimerCancellation = false

    var body: some View {
        VStack(spacing: 0) {
            dayTimeline
            TimerDock(
                activeTimerStart: store.ledger.activeTimerStart,
                start: startTimer,
                cancel: { confirmsTimerCancellation = true },
                stop: stopTimer
            )
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .navigationTitle("时序")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink { RecordListView() } label: {
                    Label("搜索备注", systemImage: "magnifyingglass")
                }
                .accessibilityIdentifier("searchRecords")
            }
        }
        .sheet(isPresented: $showsCalendar) {
            RecordCalendar(selection: $selectedDate, entries: store.ledger.entries)
                .presentationDetents([.height(470), .large])
                .presentationDragIndicator(.visible)
        }
        .entryEditor(draft: $draft, date: selectedDate)
        .confirmationDialog("放弃本次计时？", isPresented: $confirmsTimerCancellation, titleVisibility: .visible) {
            Button("放弃计时", role: .destructive, action: cancelTimer)
            Button("继续计时", role: .cancel) { }
        } message: {
            Text("已经计过的时间不会保存。")
        }
        .alert("无法更新计时", isPresented: Binding(
            get: { timerError != nil },
            set: { if !$0 { timerError = nil } }
        )) {
            Button("好") { timerError = nil }
        } message: {
            Text(timerError ?? "请稍后重试。")
        }
    }

    private var dayTimeline: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let day = Calendar.current.dateInterval(of: .day, for: selectedDate)!
            let recorded = TimeStatistics.seconds(store.ledger.entries, in: day)
            let elapsed = max(0, min(day.duration, context.date.timeIntervalSince(day.start)))
            let slices = distribution(day: day, elapsed: elapsed, recorded: recorded)
            let entries = store.ledger.entries
                .filter { $0.start < day.end && $0.end > day.start }
                .sorted { $0.start < $1.start }
            ScrollView {
                VStack(spacing: 20) {
                    dateNavigation(now: context.date)
                    Card {
                        HStack {
                            Text("时间都去哪了").font(.headline)
                            Spacer()
                            Text(Calendar.current.isDateInToday(selectedDate) ? "今天" : selectedDate.formatted(.dateTime.month().day()))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        DistributionRing(slices: slices, total: day.duration, recorded: recorded)
                            .frame(maxWidth: .infinity)
                        VStack(spacing: 12) {
                            ForEach(slices) { slice in
                                HStack {
                                    Circle().fill(slice.color).frame(width: 9, height: 9)
                                    Text(slice.name).font(.subheadline)
                                    Spacer()
                                    Text(durationText(slice.seconds)).font(.subheadline.monospacedDigit())
                                    Text(slice.seconds / day.duration, format: .percent.precision(.fractionLength(0)))
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
                                }.accessibilityElement(children: .combine)
                            }
                        }
                        Text("占比以完整一天计算，灰色代表未记录的时间。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Card {
                        HStack {
                            Text("当天记录").font(.headline)
                            Spacer()
                            Text("\(entries.count) 条").font(.caption).foregroundStyle(.secondary)
                        }
                        if entries.isEmpty {
                            EmptyState(icon: "pencil.and.outline", title: "从一段时间开始", detail: "点击下方开始计时，慢慢看见自己的节奏。")
                        } else {
                            ForEach(entries) { entry in
                                Button { draft = EntryDraft(entry: entry) } label: { entryRow(entry, day: day) }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("timeEntry")
                                if entry.id != entries.last?.id { Divider() }
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(Palette.background)
        }
    }

    private func startTimer() {
        let now = Date()
        do {
            try store.startTimer(at: now)
            selectedDate = now
        } catch {
            timerError = error.localizedDescription
        }
    }

    private func stopTimer() {
        do {
            draft = EntryDraft(interval: try store.stopTimer(at: Date()))
        } catch {
            timerError = error.localizedDescription
        }
    }

    private func cancelTimer() {
        do {
            try store.cancelTimer()
        } catch {
            timerError = error.localizedDescription
        }
    }

    private func distribution(day: DateInterval, elapsed: TimeInterval, recorded: TimeInterval) -> [DistributionSlice] {
        var slices = store.ledger.categories.compactMap { category -> DistributionSlice? in
            let seconds = TimeStatistics.seconds(store.ledger.entries, in: day, categoryID: category.id)
            guard seconds > 0 else { return nil }
            return DistributionSlice(id: category.id.uuidString, name: category.name, seconds: seconds, color: category.color.tint)
        }
        let missing = max(0, elapsed - recorded)
        if missing > 0 { slices.append(DistributionSlice(id: "missing", name: "未记录", seconds: missing, color: .secondary.opacity(0.32))) }
        let future = max(0, day.duration - max(elapsed, recorded))
        if future > 0 { slices.append(DistributionSlice(id: "future", name: "尚未到来", seconds: future, color: .secondary.opacity(0.1))) }
        return slices
    }

    private func dateNavigation(now: Date) -> some View {
        HStack {
            Button { moveDay(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 44) }
                .accessibilityLabel("前一天")
            Button { showsCalendar = true } label: {
                HStack(spacing: 6) {
                    Text(selectedDate, format: .dateTime.year().month().day())
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.72)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint("选择日期，查看有记录的日子")
            .accessibilityIdentifier("recordCalendar")
            Button { moveDay(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 44) }
                .disabled(Calendar.current.startOfDay(for: selectedDate) >= Calendar.current.startOfDay(for: now))
                .accessibilityLabel("后一天")
            Button("今天") { selectedDate = now }.font(.subheadline)
        }
    }

    private func moveDay(_ count: Int) {
        if let day = Calendar.current.date(byAdding: .day, value: count, to: selectedDate) { selectedDate = min(day, Date()) }
    }

    private func entryRow(_ entry: TimeEntry, day: DateInterval) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                if let category = store.category(entry.categoryID) { CategoryDot(category: category).font(.subheadline.weight(.semibold)) }
                Spacer()
                Text(durationText(TimeStatistics.seconds([entry], in: day)))
                    .font(.subheadline.monospacedDigit())
                    .accessibilityIdentifier("entryDuration")
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            if !entry.note.isEmpty { Text(entry.note).font(.subheadline).lineLimit(3) }
            Text("\(entry.start.formatted(.dateTime.month().day().hour().minute())) – \(entry.end.formatted(.dateTime.month().day().hour().minute()))")
                .font(.caption).foregroundStyle(.secondary)
            if entry.start < day.start || entry.end > day.end { Text("跨日记录 · 时长仅计算当天部分").font(.caption2).foregroundStyle(.secondary) }
        }.padding(.vertical, 5).contentShape(Rectangle())
    }
}

private struct RecordCalendar: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: Date
    let entries: [TimeEntry]
    @State private var visibleDate: Date
    private let calendar = Calendar.current
    private let weekdays = ["一", "二", "三", "四", "五", "六", "日"]

    init(selection: Binding<Date>, entries: [TimeEntry]) {
        _selection = selection
        _visibleDate = State(initialValue: selection.wrappedValue)
        self.entries = entries
    }

    private var marker: Color { colorScheme == .dark ? .mint : Palette.accent }

    var body: some View {
        let month = calendar.dateInterval(of: .month, for: visibleDate)!
        let marked = TimeStatistics.recordedDays(entries, in: month, calendar: calendar)
        let today = calendar.startOfDay(for: Date())
        let canAdvance = month.end <= today
        let leading = (calendar.component(.weekday, from: month.start) + 5) % 7
        let days = calendar.range(of: .day, in: .month, for: month.start)!
        ScrollView {
            VStack(spacing: 12) {
                HStack {
                    Button("关闭") { dismiss() }
                    Spacer()
                    Button("回到今天") { select(today) }
                }
                .frame(minHeight: 44)
                HStack {
                    Button { visibleDate = month.start.addingTimeInterval(-1) } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("上个月")
                    Text(month.start, format: .dateTime.year().month())
                        .font(.title3.bold()).frame(maxWidth: .infinity)
                    Button { visibleDate = month.end } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    }
                    .disabled(!canAdvance)
                    .accessibilityLabel("下个月")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                    ForEach(weekdays, id: \.self) { name in
                        Text(name).font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                            .accessibilityHidden(true)
                    }
                    ForEach(0..<leading, id: \.self) { _ in Color.clear.frame(height: 1) }
                    ForEach(days, id: \.self) { day in
                        if let date = calendar.date(byAdding: .day, value: day - 1, to: month.start) {
                            let start = calendar.startOfDay(for: date)
                            dayButton(start, number: day, today: today, recorded: marked.contains(start))
                        }
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { gesture in
                    let delta = gesture.translation
                    guard abs(delta.width) > abs(delta.height) else { return }
                    if delta.width > 0 { visibleDate = month.start.addingTimeInterval(-1) }
                    else if canAdvance { visibleDate = month.end }
                })
                HStack(spacing: 6) {
                    Circle().fill(marker).frame(width: 6, height: 6)
                    Text("有记录").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .tint(marker)
    }

    private func dayButton(_ date: Date, number: Int, today: Date, recorded: Bool) -> some View {
        let selected = calendar.isDate(date, inSameDayAs: selection)
        return Button { select(date) } label: {
            VStack(spacing: 2) {
                Text("\(number)")
                    .font(.body.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                    .frame(width: 34, height: 34)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .background(selected ? Palette.accent : .clear, in: Circle())
                    .overlay(Circle().stroke(date == today && !selected ? marker : .clear, lineWidth: 1.5))
                Circle().fill(recorded ? marker : .clear).frame(width: 5, height: 5)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(date > today)
        .opacity(date > today ? 0.3 : 1)
        .accessibilityLabel(Text(date, format: .dateTime.year().month().day().weekday()))
        .accessibilityValue(recorded ? "有记录" : "无记录")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("calendarDay\(number)")
    }

    private func select(_ date: Date) {
        selection = date
        dismiss()
    }
}

private struct TimerDock: View {
    let activeTimerStart: Date?
    let start: () -> Void
    let cancel: () -> Void
    let stop: () -> Void

    var body: some View {
        if let activeTimerStart {
            HStack(spacing: 14) {
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("取消计时")
                .accessibilityIdentifier("cancelTimer")

                Image(systemName: "clock")
                    .font(.title2)
                    .foregroundStyle(Palette.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("正在计时").font(.headline)
                    HStack(spacing: 6) {
                        Text(activeTimerStart.formatted(date: .omitted, time: .shortened))
                        Text("开始 ·")
                        Text(activeTimerStart, style: .timer).monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(action: stop) {
                    Image(systemName: "checkmark")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(Palette.accent, in: Circle())
                }
                .accessibilityLabel("结束计时")
                .accessibilityIdentifier("stopTimer")
            }
            .padding(10)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Palette.accent.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        } else {
            HStack(spacing: 0) {
                Button(action: start) {
                    HStack(spacing: 12) {
                        Text("开始")
                        Image(systemName: "plus")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(Palette.accent, in: Circle())
                    }
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("startTimer")

                Divider().frame(height: 30)

                HStack(spacing: 12) {
                    Image(systemName: "clock")
                        .font(.title3)
                        .frame(width: 48, height: 48)
                    Text("结束")
                }
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("结束，尚未开始计时")
            }
            .font(.headline)
            .padding(6)
            .background(Palette.card, in: Capsule())
            .overlay(Capsule().stroke(Color.secondary.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
        }
    }
}
