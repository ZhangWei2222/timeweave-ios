import SwiftUI

struct RecordPeriodPicker: View {
    @Binding var period: RecordPeriod
    let allowsAll: Bool
    @State private var choosingDates = false

    private enum Kind: String, CaseIterable {
        case all = "全部", year = "年", month = "月", week = "周", day = "天", custom = "自定义"

        func anchored(at date: Date) -> RecordPeriod {
            switch self {
            case .all: return .all
            case .year: return .year(date)
            case .month: return .month(date)
            case .week: return .week(date)
            case .day: return .day(date)
            case .custom: return .custom(date, date)
            }
        }
    }

    private var kind: Kind {
        switch period {
        case .all: return .all
        case .year: return .year
        case .month: return .month
        case .week: return .week
        case .day: return .day
        case .custom: return .custom
        }
    }

    private func select(_ newKind: Kind) {
        if newKind == .custom {
            choosingDates = true
        } else {
            let now = Date()
            // Switching granularity within this month/year should open today, not the first day.
            let focus = period.interval().map { min(now, $0.end.addingTimeInterval(-1)) } ?? now
            period = newKind.anchored(at: focus)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Picker("时间范围", selection: Binding(get: { kind }, set: select)) {
                ForEach(Kind.allCases.filter { allowsAll || $0 != .all }, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("recordPeriod")
            if let range = period.interval() {
                if kind == .custom {
                    Button { choosingDates = true } label: {
                        Label(title(for: range), systemImage: "calendar")
                            .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier("changeCustomRange")
                } else {
                    HStack(spacing: 0) {
                        arrow(-1)
                        Text(title(for: range))
                            .font(.headline).lineLimit(1).minimumScaleFactor(0.65)
                            .frame(maxWidth: .infinity)
                        arrow(1)
                        Button("本期") { period = kind.anchored(at: Date()) }
                            .font(.subheadline).frame(minWidth: 44, minHeight: 44)
                            .disabled(range.end > Date())
                            .accessibilityLabel("回到当前周期")
                    }
                }
            }
        }
        .sheet(isPresented: $choosingDates) {
            CustomRecordRange(period: $period)
                .presentationDetents([.medium, .large])
        }
    }

    private func arrow(_ direction: Int) -> some View {
        let destination = period.adjacent(direction)
        return Button {
            if let destination { period = destination }
        } label: {
            Image(systemName: direction > 0 ? "chevron.right" : "chevron.left")
                .frame(width: 44, height: 44)
        }
        .disabled((destination?.interval()?.start ?? .distantFuture) > Date())
        .accessibilityLabel(direction > 0 ? "下一期" : "上一期")
    }

    private func title(for range: DateInterval) -> String {
        let last = range.end.addingTimeInterval(-1)
        let zh = Locale(identifier: "zh_CN")
        let full = Date.FormatStyle.dateTime.year().month().day().locale(zh)
        switch kind {
        case .year: return range.start.formatted(.dateTime.year().locale(zh))
        case .month: return range.start.formatted(.dateTime.year().month().locale(zh))
        case .day: return range.start.formatted(full)
        case .week, .custom:
            let sameYear = Calendar.current.isDate(range.start, equalTo: last, toGranularity: .year)
            let end = last.formatted(sameYear ? .dateTime.month().day().locale(zh) : full)
            return range.start.formatted(full) + " – " + end
        case .all: return "全部时间"
        }
    }
}

private struct CustomRecordRange: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var period: RecordPeriod
    @State private var start: Date
    @State private var end: Date

    init(period: Binding<RecordPeriod>) {
        _period = period
        let now = Date()
        let range = period.wrappedValue.interval() ?? RecordPeriod.month(now).interval()!
        _start = State(initialValue: range.start)
        _end = State(initialValue: min(now, range.end.addingTimeInterval(-1)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("开始日期", selection: $start, in: ...Date(), displayedComponents: .date)
                        .onChange(of: start) { if $0 > end { end = $0 } }
                    DatePicker("结束日期", selection: $end, in: ...Date(), displayedComponents: .date)
                        .onChange(of: end) { if $0 < start { start = $0 } }
                } footer: {
                    Text("包含开始和结束当天。跨日记录只统计范围内的时长。")
                }
            }
            .navigationTitle("自定义时间")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        period = .custom(start, end)
                        dismiss()
                    }.accessibilityIdentifier("applyRecordRange")
                }
            }
        }
    }
}
