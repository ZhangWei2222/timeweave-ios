import SwiftUI

/// The home is available before the service connects and requests no permissions on display.
struct AssistantHome<Composer: View>: View {
    @ObservedObject var model: AIChatViewModel
    @EnvironmentObject private var store: TimeStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let composing: Bool
    let propose: (AssistantAction) -> Void
    let compose: (String) -> Void
    let compare: () -> Void
    let showRecords: () -> Void
    let showSettings: () -> Void
    let showAgenda: () -> Void
    let showConversations: () -> Void
    @ViewBuilder let composer: Composer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !composing {
                greeting.transition(.opacity)
            }
            composer.padding(.top, composing ? 12 : 4)
            HStack {
                heading("常用操作")
                Spacer()
                capabilities
            }.padding(.top, 12)
            actions
            AssistantScheduledAlerts()
            if !model.conversations.isEmpty {
                HStack {
                    heading("最近会话")
                    Spacer()
                    Button(action: showConversations) { more("全部") }
                }.padding(.top, 12)
                ForEach(model.conversations.prefix(3)) { item in
                    Button {
                        Task { await model.selectConversation(id: item.id) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.pinned == true ? "pin" : "bubble.left")
                                .foregroundStyle(AssistantTheme.accent).accessibilityHidden(true)
                            Text(item.title).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }
            if store.loadError == nil {
                Button(action: showRecords) {
                    HStack(spacing: 10) {
                        Image(systemName: "clock").foregroundStyle(AssistantTheme.accent).accessibilityHidden(true)
                        if let start = store.ledger.activeTimerStart {
                            Text("正在计时")
                            Spacer()
                            Text(start, style: .timer).monospacedDigit().foregroundStyle(AssistantTheme.accent)
                        } else {
                            Text("今日记录")
                            Spacer()
                            Text(durationText(today)).foregroundStyle(AssistantTheme.muted)
                        }
                        chevron
                    }.font(.subheadline.weight(.medium)).frame(minHeight: 50).contentShape(Rectangle())
                }.padding(.top, 8)
            }
            if model.mode != .chat, let error = model.error {
                VStack(alignment: .leading, spacing: 10) {
                    Text(error.localizedDescription).font(.footnote).foregroundStyle(AssistantTheme.muted)
                    HStack(spacing: 24) {
                        Button("账号与服务", action: showSettings)
                        Button("重新连接") { Task { await model.load() } }
                    }.font(.subheadline).foregroundStyle(AssistantTheme.accent)
                }.padding(.top, 12)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(AssistantTheme.ink)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: composing)
    }

    private var greeting: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 9) {
                Text("你好，今天").font(.body).foregroundStyle(AssistantTheme.muted)
                Text("想让我做什么？").font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.85)
                    .accessibilityAddTraits(.isHeader)
            }.layoutPriority(1)
            Spacer(minLength: 0)
            if !typeSize.isAccessibilitySize {
                AssistantMascot().frame(maxWidth: 152, maxHeight: 122)
            }
        }.padding(.leading, 3).padding(.vertical, 4)
    }

    private var actions: some View {
        VStack(spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 12) {
                shortcut("查价格", "bag", .orange, id: "compare", action: compare)
                    .accessibilityLabel("商品比价")
                shortcut("建日程", "calendar", .blue, id: "calendar") {
                    propose(.init(kind: .calendar, title: "", start: nextHour, end: nextHour.addingTimeInterval(3600)))
                }
                shortcut("去导航", "location", .teal, id: "navigate") {
                    propose(.init(kind: .navigate, title: ""))
                }
                shortcut("记时间", "timer", .purple, id: "records", action: showRecords)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2)) {
                Button(action: showAgenda) { tile("查看安排", icon: "calendar.day.timeline.left") }
                if store.loadError == nil {
                    NavigationLink(value: AssistantRoute.timeAnalysis) {
                        tile("时间分析", icon: "chart.xyaxis.line")
                    }
                }
            }
        }.padding(.vertical, 8)
    }

    private var capabilities: some View {
        Menu {
            Button { propose(.init(kind: .reminder, title: "", start: nextHour)) } label: {
                Label("设提醒", systemImage: "checklist")
            }.accessibilityIdentifier("quick_reminder")
            Button { propose(.init(kind: .timer, title: "专注", durationSeconds: 1500)) } label: {
                Label("倒计时", systemImage: "timer")
            }.accessibilityIdentifier("quick_timer")
            Button { propose(.init(kind: .alarm, title: "闹钟", start: nextHour)) } label: {
                Label("设闹钟", systemImage: "alarm")
            }
            Button { compose("请帮我拟一条简洁自然的回复，只给出可复制的草稿。对方说：") } label: {
                Label("帮我回复", systemImage: "text.bubble")
            }
            ShoppingAutoRunToggle(supportsPageVision: model.supportsPageVision)
            Divider()
            Button(action: showSettings) { Label("账号与服务", systemImage: "person.crop.circle") }
        } label: { more("手机能力") }
        .accessibilityIdentifier("assistantCapabilities")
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

    private func shortcut(_ name: String, _ icon: String, _ color: Color, id: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.title3.weight(.medium)).foregroundStyle(color)
                    .frame(width: 48, height: 48)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                Text(name).font(.subheadline.weight(.medium)).minimumScaleFactor(0.85)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.accessibilityIdentifier("quick_" + id)
    }

    private func tile(_ label: String, icon: String) -> some View {
        Label(label, systemImage: icon).font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 47)
            .background(AssistantTheme.soft, in: RoundedRectangle(cornerRadius: 15))
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.headline.bold()).accessibilityAddTraits(.isHeader)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).accessibilityHidden(true)
    }

    private func more(_ title: String) -> some View {
        HStack(spacing: 5) { Text(title); chevron }
            .font(.subheadline).foregroundStyle(AssistantTheme.muted).frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}
