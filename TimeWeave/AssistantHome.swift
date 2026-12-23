import SwiftUI

/// Home stays usable offline. No permissions are requested by opening this view.
struct AssistantHome: View {
    @ObservedObject var model: AIChatViewModel
    @EnvironmentObject private var store: TimeStore
    let propose: (AssistantAction) -> Void
    let compose: (String) -> Void
    let compare: () -> Void
    let showRecords: () -> Void
    let showSettings: () -> Void
    let showAgenda: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            header
            AssistantScheduledAlerts()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 12) {
                shortcut("建日程", "calendar.badge.plus", .blue, id: "calendar") {
                    propose(.init(kind: .calendar, title: "", start: nextHour, end: nextHour.addingTimeInterval(3600)))
                }
                shortcut("设提醒", "checklist", .orange, id: "reminder") {
                    propose(.init(kind: .reminder, title: "", start: nextHour))
                }
                shortcut("去导航", "location.fill", .teal, id: "navigate") {
                    propose(.init(kind: .navigate, title: ""))
                }
                shortcut("倒计时", "timer", .indigo, id: "timer") {
                    propose(.init(kind: .timer, title: "专注", durationSeconds: 1500))
                }
            }
            VStack(spacing: 0) {
                row("calendar", "查看安排", detail: "今天与明天", action: showAgenda)
                Divider().padding(.leading, 50)
                row("tag", "商品比价", detail: "三家搜索与截图识别", action: compare)
                Divider().padding(.leading, 50)
                row("text.bubble", "帮我回复", detail: "生成可编辑的草稿") {
                    compose("请帮我拟一条简洁自然的回复，只给出可复制的草稿。对方说：")
                }
            }.background(Palette.card, in: RoundedRectangle(cornerRadius: 20))
            if store.loadError == nil {
                VStack(spacing: 0) {
                    Button(action: showRecords) {
                        HStack(spacing: 12) {
                            symbol("clock")
                            if let start = store.ledger.activeTimerStart {
                                Text("正在计时")
                                Spacer()
                                Text(start, style: .timer).monospacedDigit().foregroundStyle(Palette.accent)
                            } else {
                                Text("今日记录")
                                Spacer()
                                Text(durationText(today)).foregroundStyle(.secondary)
                            }
                            chevron
                        }.font(.subheadline.weight(.medium)).padding(.trailing, 14).frame(minHeight: 54)
                            .contentShape(Rectangle())
                    }
                    Divider().padding(.leading, 50)
                    NavigationLink(value: AssistantRoute.timeAnalysis) {
                        line("chart.xyaxis.line", "时间分析", detail: "使用时间记录与备注")
                    }
                }.buttonStyle(.plain).background(Palette.card, in: RoundedRectangle(cornerRadius: 20))
            }
            if !model.conversations.isEmpty {
                Text("最近对话").font(.headline)
                VStack(spacing: 0) {
                    ForEach(model.conversations.prefix(3)) { item in
                        row(item.pinned == true ? "pin" : "bubble.left", item.title, detail: "") {
                            Task { await model.selectConversation(id: item.id) }
                        }
                    }
                }.background(Palette.card, in: RoundedRectangle(cornerRadius: 20))
            }
            if model.mode != .chat, let error = model.error {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error.localizedDescription).font(.footnote).foregroundStyle(.secondary)
                    HStack(spacing: 20) {
                        Button("账号与服务", action: showSettings)
                        Button("重新连接") { Task { await model.load() } }
                    }.font(.subheadline)
                }.padding(.horizontal, 4)
            }
        }.buttonStyle(.plain)
    }

    private var nextHour: Date {
        let now = Date()
        return Calendar.current.dateInterval(of: .hour, for: now)?.end ?? now.addingTimeInterval(3600)
    }

    private var today: TimeInterval {
        let now = Date()
        return TimeStatistics.seconds(store.ledger.entries,
                                      in: DateInterval(start: Calendar.current.startOfDay(for: now), end: now))
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 9) {
                Text(Date.now.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday(.wide)))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Palette.accent)
                Text("想做点什么？").font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer()
            if !typeSize.isAccessibilitySize {
                ZStack {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule()
                            .stroke(LinearGradient(colors: [.mint, Palette.accent, .teal.opacity(0.42)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 3)
                            .frame(width: 32, height: 76).rotationEffect(.degrees(60 * Double(i) - 25))
                    }
                    Image(systemName: "sparkle").font(.title3).foregroundStyle(Palette.accent)
                }.frame(width: 84, height: 84).accessibilityHidden(true)
            }
        }.padding(.horizontal, 8)
    }

    private func shortcut(_ name: String, _ icon: String, _ color: Color, id: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 9) {
                Image(systemName: icon).font(.title3.weight(.medium)).foregroundStyle(color).frame(height: 24)
                Text(name).font(.subheadline.weight(.medium)).minimumScaleFactor(0.85)
            }
            .padding(.vertical, 14).frame(maxWidth: .infinity)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 17))
            .contentShape(Rectangle())
        }.accessibilityIdentifier("quick_" + id)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).foregroundStyle(Palette.accent).font(.body.weight(.medium))
            .frame(width: 24).padding(.leading, 14).accessibilityHidden(true)
    }

    private func line(_ icon: String, _ title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            symbol(icon)
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2)
            Spacer(minLength: 2)
            if !detail.isEmpty {
                Text(detail).foregroundStyle(.secondary).font(.caption)
            }
            chevron
        }.padding(.trailing, 14).frame(minHeight: 54).contentShape(Rectangle())
    }

    private func row(_ icon: String, _ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { line(icon, title, detail: detail) }
    }
}
