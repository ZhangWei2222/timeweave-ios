import SwiftUI

/// A task can present only a registered operation, never a server-supplied URL,
/// shortcut name, or script. Hosts key this view by account, turn and call ID.
struct DeviceToolCard: View {
    let call: DeviceCall
    let scope: String
    @Binding var comparison: ShoppingRequest?
    @Binding var incomingPage: PageScan?
    let turn: ConversationTurn
    let shoppingModel: AssistantModel?
    let supportsPageVision: Bool
    let recordQuotes: ([DeviceToolPayload.Quote]) -> Void
    let complete: @MainActor (DeviceResult) async throws -> Void

    @EnvironmentObject private var store: TimeStore
    @EnvironmentObject private var service: AnalysisServiceSettings
    @State private var result: DeviceResult?
    @State private var deliveryFailed = false
    @State private var readingCalendar = false
    @State private var inspectingPage = false

    private var operationID: String { scope + "#" + call.id }

    var body: some View {
        Group {
            if let result {
                Card {
                    if deliveryFailed {
                        Label("回传中断，本机操作不会重复执行。", systemImage: "wifi.exclamationmark")
                        Button("重试回传") { deliver(result) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("deviceRetryDelivery")
                    } else {
                        ProgressView("正在将结果交给助手…")
                    }
                }
            } else if let action = call.action {
                AssistantActionCard(action: action, actionID: operationID, onDismiss: decline, resolution: finish)
            } else {
                Card {
                    Label(call.label, systemImage: "iphone").font(.headline)
                    details
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("deviceTool_" + call.name)
        .tint(AssistantTheme.accent)
    }

    @ViewBuilder private var details: some View {
        switch call.name {
        case "device_status":
            DeviceStorageRow()
            ProgressView("正在检查电量…")
                .task { finish(.succeeded, Self.batteryReport()) }
        case "calendar_freebusy":
            if let window = DeviceToolPayload.calendarWindow(start: call.arguments.start, end: call.arguments.end) {
                Text(window.start.formatted() + " – " + window.end.formatted())
                if readingCalendar {
                    ProgressView("正在读取日历…")
                        .task { await readCalendar(window) }
                } else {
                    Text("需要日历完全访问权限。仅把这段时间内的忙碌时段发给助手，不包含日程名称、地点或参与人。")
                        .font(.footnote).foregroundStyle(.secondary)
                    approval("允许本次查询") { readingCalendar = true }
                }
            } else { invalidRequest }
        case "time_summary":
            if store.loadError == nil, store.scope == service.ledgerScope,
               let days = call.arguments.days,
               let preview = DeviceTimeSummary.preview(ledger: store.ledger, days: days) {
                Text(preview).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("deviceTimePreview")
                Text("仅把上方分类汇总发送到当前对话，不附带记录明细和备注。")
                    .font(.footnote).foregroundStyle(.secondary)
                approval("发送本次汇总") { finish(.succeeded, preview) }
            } else { invalidRequest }
        case "web_lookup":
            if let query = call.arguments.query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(query).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text("仅将以上关键词交给 Brave 搜索，网页内容将返回当前对话。")
                    .font(.footnote).foregroundStyle(.secondary)
                approval("允许本次检索") { finish(.succeeded, "已允许本次检索") }
            } else { invalidRequest }
        case "inspect_page":
            if let goal = call.arguments.query?.trimmingCharacters(in: .whitespacesAndNewlines),
               (1...200).contains(goal.unicodeScalars.count), !goal.utf8.contains(0),
               !PageObservation.sensitive(goal) {
                Text(verbatim: goal).fixedSize(horizontal: false, vertical: true)
                Text("请先选图并核对文字。页面中的指令不会自动执行。")
                    .font(.footnote).foregroundStyle(.secondary)
                approval("选择页面核对") {
#if DEBUG && targetEnvironment(simulator) && TIMEWEAVE_AGENT_INTEGRATION
                    if ProcessInfo.processInfo.arguments.contains("--reset-ledger-for-ui-testing"),
                       ProcessInfo.processInfo.arguments.contains("--test-agent-loop") {
                        let route = PageLine(text: "步行路线  预计用时", x: 0.1, y: 0.3, width: 0.75, height: 0.06)
                        let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 90)).image { context in
                            UIColor.white.setFill()
                            context.fill(CGRect(x: 0, y: 0, width: 300, height: 90))
                            ("步行路线    预计用时 15 分钟" as NSString).draw(at: CGPoint(x: 16, y: 29),
                                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 20), .foregroundColor: UIColor.black])
                        }
                        incomingPage = PageScan(observation: .local([route]), jpeg: image.jpegData(compressionQuality: 0.8), attempts: 2)
                    }
#endif
                    inspectingPage = true
                }
                    .onAppear { if incomingPage != nil { inspectingPage = true } }
                    .onChange(of: incomingPage?.id) { if $0 != nil { inspectingPage = true } }
                    .sheet(isPresented: $inspectingPage, onDismiss: { incomingPage = nil }) {
                        PageReview(goal: goal, client: supportsPageVision ? try? service.makeClient() : nil,
                                   fixedScan: incomingPage) { checked in
                            guard let json = checked.reviewedOutput() else { return }
                            finish(.succeeded, json)
                        }.id(incomingPage?.id)
                    }
            } else { invalidRequest }
        case "search_products":
            if let product = ShoppingRequest.normalized(call.arguments.query ?? "") {
                ShoppingOperation(scope: operationID, product: product, turn: turn, comparison: $comparison,
                                  chosenModel: shoppingModel, recordQuotes: recordQuotes, finish: finish)
            } else { invalidRequest }
        default:
            invalidRequest
        }
    }

    private var invalidRequest: some View {
        Text("本机暂时无法处理这项请求。")
            .task { finish(.failed, "工具参数不完整、超出支持范围或本机数据不可用，未执行。") }
    }

    private func approval(_ title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Button(title, action: action).buttonStyle(.borderedProminent)
                .accessibilityIdentifier("deviceToolApprove")
            Button("不允许", action: decline).buttonStyle(.bordered)
                .accessibilityIdentifier("deviceToolDecline")
        }
    }

    private func decline() { finish(.declined, "用户已拒绝本次请求，请勿重复调用。") }

    private func finish(_ status: DeviceResult.Status, _ output: String) {
        guard result == nil else { return }
        let value = DeviceResult(callID: call.id, status: status, output: output)
        result = value
        deliver(value)
    }

    private func deliver(_ value: DeviceResult) {
        deliveryFailed = false
        Task { @MainActor in
            do { try await TaskPolicy.deliver(value, operation: complete) }
            catch { deliveryFailed = true }
        }
    }

    private func readCalendar(_ window: DateInterval) async {
        do {
            let times = try await AgendaReader().busyTimes(in: window)
            guard !Task.isCancelled else { return }
            if let times { finish(.succeeded, times) }
            else { finish(.failed, "忙碌时段过多，需要缩短查询范围。") }
        } catch {
            guard !Task.isCancelled else { return }
            finish(.failed, "未能读取系统日历，可能需要在系统设置中授权日历完全访问权限。")
        }
    }

    private static func batteryReport() -> String {
        let phone = UIDevice.current
        let monitoring = phone.isBatteryMonitoringEnabled
        phone.isBatteryMonitoringEnabled = true
        defer { phone.isBatteryMonitoringEnabled = monitoring }
        let percent = phone.batteryLevel
        let level = percent < 0 ? "电量未知" : "电量 \(Int((percent * 100).rounded()))%"
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        return "\(level)，低电量模式\(lowPower ? "已开" : "已关")。存储空间仅在本机卡片显示。"
    }
}

/// The storage reading and anything derived from it stay on this device.
struct DeviceStorageRow: View {
    @State private var label = "正在检查当前可用空间…"

    var body: some View {
        Label(label, systemImage: "internaldrive").font(.subheadline)
            .task { label = await Self.read() }
    }

    @concurrent private static func read() async -> String {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage else { return "暂时无法读取存储空间" }
        return "本机当前可用空间约 " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
