import SwiftUI
import Charts

struct StatisticsView: View {
    @EnvironmentObject private var service: AnalysisServiceSettings
    @EnvironmentObject private var store: TimeStore
    @State private var period = RecordPeriod.month(Date())

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            ScrollView {
                VStack(spacing: 16) {
                    DailyReviewBanner()
                    RecordPeriodPicker(period: $period, allowsAll: false)
                    if let interval = period.interval() {
                        let summary = PeriodDistribution(ledger: store.ledger, interval: interval, now: context.date)
                        DistributionCard(summary: summary, period: period)
                            .id(interval)
                        if summary.total > 0 {
                            TrendCard(entries: store.ledger.entries, interval: interval, now: context.date)
                        }
                    }
                    Card {
                        Label("AI 助手", systemImage: "sparkles")
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        ViewThatFits(in: .horizontal) {
                            HStack { analysisLinks }
                            VStack { analysisLinks }
                        }
                    }
                }
                .padding(16)
            }
            .background(Palette.background)
        }
        .navigationTitle("时间统计")
        .modifier(WatchReviews())
        .navigationDestination(for: UUID.self) { id in
            RecordListView(period: period, categoryID: id)
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                NavigationLink { DailyReviewSettingsView() } label: {
                    Label("插件", systemImage: "puzzlepiece.extension")
                }
                .accessibilityIdentifier("statisticsPlugins")
                NavigationLink { RecordListView(period: period) } label: {
                    Label("搜索备注", systemImage: "magnifyingglass")
                }
                .accessibilityIdentifier("statisticsSearch")
            }
        }
    }

    private var analysisLinks: some View {
        ForEach(AnalysisPeriod.allCases, id: \.self) { option in
            NavigationLink {
                AIAnalysisView(period: option, store: store, service: service)
            } label: {
                Text(option.title)
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("AI 分析\(option.title)")
        }
    }
}

private struct DistributionCard: View {
    let summary: PeriodDistribution
    let period: RecordPeriod
    @State private var selectedID: UUID?

    var body: some View {
        let selected = summary.slices.first { $0.id == selectedID }
        Card {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.1), lineWidth: 30)
                ForEach(summary.slices) { slice in
                    segment(slice, selected: selected?.id)
                }
                NavigationLink { RecordListView(period: period) } label: {
                    VStack(spacing: 8) {
                        if let selected {
                            Text("\(selected.category.name) · \(selected.share)")
                                .foregroundStyle(selected.category.color.tint)
                        } else {
                            Text("总时长").foregroundStyle(.secondary)
                        }
                        Text(durationText(selected?.seconds ?? summary.total))
                            .font(.title3.weight(.semibold))
                        Label {
                            Text("查看全部记录")
                        } icon: {
                            Image(systemName: "list.bullet")
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Palette.accent.opacity(0.08), in: Capsule())
                    }
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Circle())
                    .padding(28)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("statisticsAllRecords")
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 220)
            .padding(18)
            .frame(maxWidth: .infinity)

            if summary.slices.isEmpty {
                Text("所选时段暂无记录。").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("分类分布").font(.headline)
                VStack(spacing: 0) {
                    ForEach(summary.slices) { slice in
                        NavigationLink(value: slice.id) {
                            HStack(spacing: 6) {
                                CategoryDot(category: slice.category)
                                Spacer(minLength: 0)
                                Text(durationText(slice.seconds)).monospacedDigit()
                                Text(slice.share)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 50, alignment: .trailing)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .font(.subheadline)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .background {
                                if selectedID == slice.id {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(slice.category.color.tint.opacity(0.12)).padding(.horizontal, -8)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("statisticsCategory_\(slice.category.name)")
                    }
                }
            }
            Divider()
            HStack {
                Text("未记录")
                Spacer()
                Text(durationText(summary.missing)).monospacedDigit()
            }
            .font(.subheadline).foregroundStyle(.secondary)
            Text("占比按已记录时长计算，未记录仅统计已过去的时间。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func segment(_ slice: PeriodDistribution.Slice, selected: UUID?) -> some View {
        let active = selected == slice.id
        let shape = Circle().trim(from: slice.start, to: slice.end)
            .stroke(style: StrokeStyle(lineWidth: active ? 36 : 30))
        return Button {
            selectedID = active ? nil : slice.id
        } label: {
            shape.fill(slice.category.color.tint)
                .overlay(shape.stroke(Palette.card, lineWidth: 1))
                .opacity(selected == nil || active ? 1 : 0.32)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .rotationEffect(.degrees(-90))
        .accessibilityLabel("\(slice.category.name)，\(slice.share)，\(durationText(slice.seconds))")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("statisticsSlice_\(slice.category.name)")
    }
}

struct CategoryTrendsView: View {
    let category: TimeCategory
    let entries: [TimeEntry]
    let interval: DateInterval

    var body: some View {
        let filtered = entries.filter { $0.categoryID == category.id }
        ScrollView {
            VStack(spacing: 16) {
                TrendCard(entries: filtered, interval: interval, now: Date(), color: category.color.tint)
                if interval.duration > 25 * 3600 {
                    HourlyCard(entries: filtered, interval: interval, color: category.color.tint)
                }
            }
            .padding(16)
        }
        .background(Palette.background)
        .navigationTitle("\(category.name) · 时间趋势")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TrendCard: View {
    let entries: [TimeEntry]
    let interval: DateInterval
    let now: Date
    var color = Palette.accent

    var body: some View {
        if interval.duration <= 25 * 3600 {
            HourlyCard(entries: entries, interval: interval, color: color)
        } else {
            let range = DateInterval(start: interval.start, end: max(interval.start, min(interval.end, now)))
            let days = range.duration / 86400
            let unit: Calendar.Component = days > 1096 ? .year : days > 63 ? .month : .day
            let points = TrendPoint.points(entries: entries, interval: range, unit: unit)
            Card {
                Text(unit == .year ? "每年趋势" : unit == .month ? "每月趋势" : "每日趋势").font(.headline)
                Chart(points) { point in
                    AreaMark(x: .value("日期", point.date), y: .value("小时", point.seconds / 3600))
                        .foregroundStyle(LinearGradient(colors: [color.opacity(0.18), color.opacity(0.01)], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("日期", point.date), y: .value("小时", point.seconds / 3600))
                        .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2.5))
                    PointMark(x: .value("日期", point.date), y: .value("小时", point.seconds / 3600))
                        .foregroundStyle(color).symbolSize(18)
                }
                .chartYScale(domain: 0...max(1, (points.map { $0.seconds / 3600 }.max() ?? 0) * 1.15))
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: axisFormat(unit))
                    }
                }
                .chartYAxisLabel("小时").frame(height: 190)
            }
        }
    }

    private func axisFormat(_ unit: Calendar.Component) -> Date.FormatStyle {
        switch unit {
        case .year: return .dateTime.year()
        case .month: return .dateTime.year(.twoDigits).month()
        default: return .dateTime.month().day()
        }
    }
}

private struct HourlyCard: View {
    let entries: [TimeEntry]
    let interval: DateInterval
    let color: Color

    var body: some View {
        let hours = TimeStatistics.hourly(entries, in: interval)
        Card {
            Text("时段分布").font(.headline)
            Chart(0..<24, id: \.self) { hour in
                BarMark(x: .value("小时", hour), y: .value("分钟", hours[hour] / 60))
                    .foregroundStyle(color).cornerRadius(3)
            }
            .chartXScale(domain: -0.5...23.5)
            .chartXAxis {
                AxisMarks(values: [0, 6, 12, 18, 23]) { value in
                    AxisValueLabel { if let hour = value.as(Int.self) { Text("\(hour)时") } }
                }
            }
            .chartYAxisLabel("分钟").frame(height: 190)
            if let peak = hours.indices.max(by: { hours[$0] < hours[$1] }), hours[peak] > 0 {
                Label("最集中时段 \(peak):00–\(peak + 1):00 · \(durationText(hours[peak]))", systemImage: "clock")
                    .font(.subheadline).foregroundStyle(color)
            }
        }
    }
}
