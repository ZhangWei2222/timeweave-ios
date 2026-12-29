import AVFoundation
import SwiftUI
import VisionKit

@MainActor
struct AIAnalysisView: View {
    @StateObject private var model: AIChatViewModel
    @ObservedObject private var service: AnalysisServiceSettings
    @EnvironmentObject private var reviews: DailyReviewCenter
    @EnvironmentObject private var store: TimeStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var destination: ChatDestination?
    @State private var sidebarOpen = false
    @FocusState private var composing: Bool
    @ObservedObject private var inbox = AssistantInbox.shared
    private let showRecords: () -> Void
    @State private var localProposal: LocalProposal?
    @State private var comparison: ShoppingRequest?
    @State private var deviceComparison: ShoppingRequest?
    @State private var incomingPage: PageScan?
    @State private var inspectionPage: PageScan?
    // Public conversation history only carries a step status. Keep the checked
    // rows in this open conversation, never in storage or reconstructed from text.
    @State private var shoppingReceipts: [String: [DeviceToolPayload.Quote]] = [:]
    @State private var showReplyTools = false
    @AppStorage("shopping.shortcut.confirmed") private var shoppingReady = false
    @State private var showAgenda = false
    @State private var agendaTomorrow = false
    @State private var incomingDraft: String?
    @State private var directDraft: String?
    @State private var hiddenActions: Set<String> = []
    @State private var webQuery: String?
    @State private var connectionAlert = false

    private struct LocalProposal: Identifiable {
        let id = UUID()
        let action: AssistantAction
    }

    init(period: AnalysisPeriod, store: TimeStore, service: AnalysisServiceSettings, conversationID: String? = nil,
         isAssistant: Bool = false, showRecords: @escaping () -> Void = {}) {
        self.showRecords = showRecords
        self.service = service
        _model = StateObject(wrappedValue: AIChatViewModel(
            clientProvider: { try service.makeClient() },
            serviceScope: {
                service.remoteAddress + "#" + (service.accountID ?? "remote")
                    + (isAssistant ? "#" + String(describing: service.revision) : "")
            },
            period: period, conversationID: conversationID, isAssistant: isAssistant
        ) { range in
            guard !isAssistant, store.loadError == nil else { throw LedgerError("无法使用时间记录。") }
            return try AnalysisSnapshotBuilder.build(ledger: store.ledger, period: range.rawValue)
        })
    }

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                if model.isAssistant { assistantHeader }
                timeline
                if !assistantHomeVisible {
                    Divider()
                    if model.isAssistant { assistantComposer } else { composer }
                }
            }
            .background {
                if assistantHomeVisible { AssistantTheme.sky }
                else if model.isAssistant { AssistantTheme.surface.ignoresSafeArea() }
                else { Palette.background }
            }
            .accessibilityHidden(sidebarOpen)
            if sidebarOpen {
                Color.black.opacity(0.26).ignoresSafeArea().onTapGesture { closeSidebar() }
                    .transition(.opacity)
                GeometryReader { proxy in
                    ChatSidebar(model: model, dismiss: closeSidebar) { page in
                        closeSidebar()
                        destination = page
                    }
                    .frame(width: min(360, proxy.size.width * 0.87))
                    .accessibilityAction(.escape, closeSidebar)
                    .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { value in
                        if value.translation.width < -65 && abs(value.translation.height) < 50 { closeSidebar() }
                    })
                }.transition(.move(edge: .leading))
            }
        }
        .navigationTitle(model.currentConversation.flatMap { $0.title == "新对话" ? nil : $0.title } ?? (model.isAssistant ? "时序助手" : "AI 助手"))
        .navigationBarTitleDisplayMode(.inline)
        .tint(model.isAssistant ? AssistantTheme.accent : Palette.accent)
        .toolbar(sidebarOpen || model.isAssistant ? .hidden : .visible, for: .navigationBar)
        .toolbar(sidebarOpen || (model.isAssistant && !assistantHomeVisible) ? .hidden : .visible, for: .tabBar)
        .toolbar {
            if !model.isAssistant {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: openSidebar) {
                        Label("对话与设置", systemImage: "sidebar.left")
                    }.accessibilityIdentifier("analysisConversations")
                }
            }
            if !model.isAssistant && model.mode == .chat {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        closeSidebar()
                        Task { await model.newConversation() }
                    } label: {
                        Label("新对话", systemImage: "square.and.pencil")
                    }.accessibilityIdentifier("newAnalysisConversation")
                }
            }
        }
        .sheet(item: $destination) { page in
            switch page {
            case .memories: MemoryManagementView(model: model)
            case .settings where service.username == nil: AnalysisServiceSettingsView(service: service)
            default:
                NavigationStack {
                    Group {
                        switch page {
                        case .plugins: DailyReviewSettingsView()
                        case .history: DailyReviewHistoryView()
                        default: AccountView()
                        }
                    }.toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { destination = nil }
                        }
                    }
                }
            }
        }
        .sheet(item: $localProposal) { item in
            ScrollView {
                AssistantActionCard(action: item.action, actionID: item.id.uuidString) {
                    localProposal = nil
                }.padding()
            }
            .background(Palette.background)
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $comparison) { item in
            AssistantCompare(request: item, model: model, onCompose: importDraft).id(item.id)
        }
        .sheet(item: $incomingPage) { page in
            PageReview(goal: "提取页面关键信息，保留数字和单位", client: model.supportsPageVision ? try? service.makeClient() : nil,
                       confirmation: PageReview.draftAction, fixedScan: page) { result in
                importDraft(PageReview.draftPrefix + result.summary)
            }.id(page.id)
        }
        .sheet(isPresented: $showAgenda) { AssistantAgenda(tomorrow: agendaTomorrow, onCompose: importDraft) }
        .confirmationDialog("输入框里已有草稿。如何处理新内容？", isPresented: Binding(
            get: { incomingDraft != nil }, set: { if !$0 { incomingDraft = nil } }
        ), titleVisibility: .visible, presenting: incomingDraft) { text in
            Button("追加到原草稿") { model.draft += "\n" + text }
            Button("替换原草稿", role: .destructive) { model.draft = text }
            Button("取消", role: .cancel) {}
        }
        .onAppear { receiveIntent() }
        .onChange(of: inbox.pending?.id) { _ in receiveIntent() }
        .task { await model.load() }
        .onChange(of: service.revision) { _ in
            incomingPage = nil
            inspectionPage = nil
            deviceComparison = nil
            sidebarOpen = false
            comparison = nil
            shoppingReceipts.removeAll()
            if !model.isAssistant { model.serviceConfigurationChanged() }
        }
        .onChange(of: model.currentConversation?.id) { _ in
            shoppingReceipts.removeAll()
            webQuery = nil
            hiddenActions = []
            showReplyTools = false
            directDraft = nil
        }
        .onChange(of: model.pendingDeviceCall?.id) { _ in
            deviceComparison = nil
            inspectionPage = nil
        }
        .onChange(of: model.currentConversation) { item in
            if let item, item.reviewDate != nil, item.turns.first?.status == .completed { reviews.markRead(item.id) }
        }
        .onChange(of: reviews.deletedConversationID) { id in
            if let id { Task { await model.conversationDeleted(id: id) } }
        }
        .onChange(of: scenePhase) { phase in
            if model.isAssistant && phase == .background { DeviceUserInput.shared.clear() }
        }
        .onDisappear {
            if model.isAssistant { DeviceUserInput.shared.clear() }
            model.cancelPolling()
        }
    }

    private func closeSidebar() {
        withAnimation(.easeOut(duration: 0.2)) { sidebarOpen = false }
    }

    private func openSidebar() {
        composing = false
        withAnimation(.easeOut(duration: 0.2)) { sidebarOpen = true }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(Palette.accent)
            Text("今天想聊些什么？").font(.title3.bold())
            if let snapshot = try? AnalysisSnapshotBuilder.build(ledger: store.ledger, period: 1) {
                Text("今天已记录 " + durationText(TimeInterval(snapshot.totalMinutes) * 60))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if model.mode == .single {
                Text("当前服务只支持单次分析，每次提问独立处理。").font(.footnote).foregroundStyle(.secondary)
            }
            if let latest = reviews.history.first, latest.status == "completed" {
                Button {
                    Task { await model.selectConversation(id: latest.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "moon.stars.fill")
                        VStack(alignment: .leading, spacing: 5) {
                            Text(latest.date + " · 每日复盘").font(.subheadline.bold())
                            Text(ChatFormatting.answer(latest.summary)).lineLimit(2).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption)
                    }.padding(16).background(Palette.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                }
            }
            suggestion("分析这段时间的分配，指出最值得先关注的一点。", label: "分析这段时间的分配", id: "quickAnalysis")
            suggestion("最近一周的时间分配有什么变化？", label: "最近一周有什么变化？", id: "quickWeek")
            suggestion("结合我的时间记录，帮我安排明天。", label: "帮我安排明天", id: "quickPlan")
        }
        .padding(.top, 24)
    }

    private func suggestion(_ question: String, label: String, id: String) -> some View {
        Button {
            model.draft = question
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.left").foregroundStyle(Palette.accent)
            }.padding(16).background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain).accessibilityIdentifier(id)
    }

    private var analysisInProgress: Bool {
        model.isObserving || model.isSubmitting || model.pendingDeviceCall != nil
    }

    private var assistantHomeVisible: Bool {
        model.isAssistant && model.currentConversation == nil && !analysisInProgress
    }

    private var activeTurn: ConversationTurn? {
        guard let item = model.currentConversation, let active = item.activeTurnID else { return nil }
        return item.turns.first { $0.id == active }
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if assistantHomeVisible {
                        AssistantHome(model: model, composing: composing, propose: propose, compose: importDraft,
                                      compare: { comparison = ShoppingRequest() }, showRecords: showRecords,
                                      showSettings: { destination = .settings },
                                      showAgenda: { agendaTomorrow = false; showAgenda = true },
                                      showConversations: openSidebar) { assistantComposer }.id("home-top")
                    } else if !model.isAssistant && model.messages.isEmpty && model.blockedTurnError == nil
                                && !analysisInProgress && model.error == nil {
                        if model.mode == .loading { ProgressView().padding() } else { welcome }
                    }
                    ForEach(model.messages) { message in
                        messageBubble(message)
                        if model.isAssistant, message.role == .assistant,
                           let turn = model.currentConversation?.turns.first(where: { $0.id == message.turnID }),
                           turn.status == .completed, let action = turn.action?.action {
                            if hiddenActions.contains(turn.id) {
                                Button("重新查看操作") { _ = hiddenActions.remove(turn.id) }
                                    .font(.subheadline)
                            } else {
                                AssistantActionCard(action: action, actionID: receiptID(turn)) {
                                    _ = hiddenActions.insert(turn.id)
                                }
                            }
                        }
                    }
                    if analysisInProgress && model.isAssistant {
                        assistantProgress.id("assistant-progress")
                    } else if analysisInProgress {
                        if let item = model.currentConversation, let active = item.activeTurnID,
                           let turn = item.turns.first(where: { $0.id == active }),
                           item.reviewDate == nil || turn.id != item.turns.first?.id {
                            HStack {
                                Spacer(minLength: 48)
                                Text(turn.question).padding(12).background(Palette.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                            }
                        }
                        HStack {
                            ProgressView()
                            Text(progressLabel).font(.subheadline).foregroundStyle(.secondary)
                            Spacer()
                            if model.currentConversation?.activeTurnID != nil {
                                Button("停止") { Task { await model.cancelActiveTurn() } }
                                    .disabled(model.cancelling)
                            }
                        }.padding(12).accessibilityIdentifier("analysisPending")
                    }
                    if let error = model.error ?? model.blockedTurnError,
                       !(model.isAssistant && model.mode == .loading && model.messages.isEmpty) {
                        Card {
                            Label(model.isAssistant ? "任务暂时中断" : "暂时无法分析", systemImage: "exclamationmark.triangle").font(.headline)
                            Text(error.localizedDescription).font(.subheadline)
                            if model.mode == .loading {
                                Button("重试") { Task { await model.load() } }
                                Button("服务设置") { destination = .settings }
                            } else if error.retryable {
                                Button("重试", action: model.retry).disabled(model.isSubmitting)
                            }
                            if model.blockedTurn != nil {
                                Button("取消本轮任务") { Task { await model.cancelActiveTurn() } }.disabled(model.cancelling)
                            }
                        }.accessibilityIdentifier("analysisError")
                    }
                    if model.isAssistant, model.currentConversation?.turns.last?.status == .cancelled {
                        Text("本轮任务已取消").font(.caption).foregroundStyle(.secondary)
                    }
                    Color.clear.frame(height: 1).id("chat-bottom")
                }
                .padding(.horizontal, 16)
                .padding(.top, assistantHomeVisible ? 0 : 16)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.messages.last?.id) { id in
                if id != nil { proxy.scrollTo("chat-bottom", anchor: .bottom) }
                else { proxy.scrollTo("home-top", anchor: .top) }
            }
            .onChange(of: analysisInProgress) { _ in
                if assistantHomeVisible { proxy.scrollTo("home-top", anchor: .top) }
                else { proxy.scrollTo("chat-bottom", anchor: .bottom) }
            }
            .onChange(of: model.pendingDeviceCall?.id) { id in
                if id != nil { proxy.scrollTo("assistant-progress", anchor: .bottom) }
            }
            .onChange(of: assistantHomeVisible) { visible in
                if visible { proxy.scrollTo("home-top", anchor: .top) }
            }
            .onChange(of: composing) { typing in
                if typing && assistantHomeVisible { proxy.scrollTo("home-top", anchor: .top) }
                else if typing && !model.messages.isEmpty { proxy.scrollTo("chat-bottom", anchor: .bottom) }
            }
            .accessibilityIdentifier("analysisTimeline")
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func messageBubble(_ message: ChatMessage) -> some View {
        if model.isAssistant {
            if message.role == .user {
                outgoing(message.text)
            } else {
                assistantAnswer(message)
            }
        } else {
            legacyBubble(message)
        }
    }

    private func legacyBubble(_ message: ChatMessage) -> some View {
        HStack {
            if message.role == .user { Spacer(minLength: 48) }
            VStack(alignment: .leading, spacing: 6) {
                Text(message.role == .user ? "你" : "TimeWeave")
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(message.role == .assistant ? ChatFormatting.answer(message.text) : AttributedString(message.text))
                    .lineSpacing(3).textSelection(.enabled)
                if message.role == .assistant {
                    if let changes = model.currentConversation?.turns.first(where: { $0.id == message.turnID })?.memoryChanges {
                        ForEach(changes) { change in
                            Label(change.status == .active ? "已记住：\(change.text)" : "待你确认：\(change.text)",
                                  systemImage: change.status == .active ? "checkmark.circle" : "questionmark.circle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(12)
            .background(message.role == .user ? Palette.accent.opacity(0.15) : Palette.card)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityIdentifier(message.role == .user ? "userMessage" : "assistantMessage")
            if message.role == .assistant { Spacer(minLength: 48) }
        }
    }

    private var queuedMessageRows: some View {
        VStack(spacing: 8) {
            ForEach(model.queuedTurns) { turn in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(turn.question).font(.subheadline).lineLimit(2)
                        Text(AnalysisPeriod(rawValue: turn.periodDays).map { "\($0.title) · 排队中" } ?? "排队中")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.isAssistant ? "补充本轮" : "立即发送") { Task { await model.steer(turn) } }
                        .buttonStyle(.bordered)
                        .disabled(!model.canSteer(turn) || model.steeringTurnIDs.contains(turn.id))
                }
                .padding(8)
                .background(Palette.background, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.queuedTurns.isEmpty {
                ViewThatFits(in: .vertical) {
                    queuedMessageRows
                    ScrollView { queuedMessageRows }
                }
                .frame(maxHeight: 160)
            }
            TextField(model.mode == .single ? "输入要独立分析的问题" : "有什么想聊的…", text: $model.draft, axis: .vertical)
                .lineLimit(1...6).focused($composing).padding(.horizontal, 6).padding(.vertical, 8)
                .disabled(model.mode == .loading).accessibilityIdentifier(model.currentConversation?.reviewDate == nil ? "analysisComposer" : "reviewComposer")
            HStack(spacing: 14) {
                if let date = model.currentConversation?.reviewDate {
                    Label(date + " 复盘", systemImage: "moon.stars").font(.subheadline)
                } else {
                    Menu {
                        ForEach(AnalysisPeriod.allCases, id: \.self) { selection in
                            Button { model.choosePeriod(selection) } label: {
                                if selection == model.effectivePeriod {
                                    Label(selection.title, systemImage: "checkmark")
                                } else { Text(selection.title) }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                            Text(model.effectivePeriod.title)
                            Image(systemName: "chevron.down").font(.caption2.bold())
                        }.font(.subheadline.weight(.medium))
                    }
                    .accessibilityLabel(model.effectivePeriod.title).accessibilityIdentifier("analysisPeriod")
                }
                Button { destination = .plugins } label: { Label("插件", systemImage: "puzzlepiece.extension").labelStyle(.iconOnly) }
                    .accessibilityIdentifier("composerPlugins")
                Spacer()
                Button {
                    composing = false
                    model.submit()
                } label: {
                    Label(model.isSubmitting ? "发送中" : "发送", systemImage: "arrow.up")
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .disabled(!model.canSubmit).fixedSize().accessibilityIdentifier(model.currentConversation?.reviewDate == nil ? "sendAnalysisMessage" : "sendReviewMessage")
            }
            if model.draft.unicodeScalars.count > 500 {
                Text("问题最多 500 字。请精简后再试。").font(.caption).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10).background(Palette.card)
    }
}

@MainActor
private struct MemoryManagementView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: AIChatViewModel
    @State private var editingMemory: UserMemory?
    @State private var editText = ""
    @State private var confirmingClear = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("允许 AI 提出候选记忆", isOn: Binding(
                        get: { model.memoryPreferences.proactiveEnabled },
                        set: { enabled in Task { await model.setProactiveMemory(enabled) } }
                    ))
                } footer: {
                    Text("关闭后，AI 不再主动提议；你明确说“记住……”仍然有效。")
                }
                if model.memories.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "brain").font(.largeTitle)
                        Text("还没有长期记忆").font(.headline)
                        Text("你可以在对话中说“记住……”，也可以确认 AI 提出的候选。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                ForEach(model.memories) { memory in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(memory.text)
                        HStack {
                            Text(memory.kind.title).font(.caption).foregroundStyle(.secondary)
                            if memory.sensitivity == .sensitive {
                                Label("敏感", systemImage: "lock").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        Text("来源：\(memory.origin == "explicit_user" ? "你明确要求" : "AI 候选") · \(memory.createdAt)")
                            .font(.caption2).foregroundStyle(.secondary)
                        if memory.status == .proposed {
                            HStack {
                                Button("确认记住") { Task { await model.confirmMemory(id: memory.id) } }
                                    .buttonStyle(.borderedProminent)
                                Button("不保存", role: .destructive) { Task { await model.rejectMemory(id: memory.id) } }
                            }
                        } else {
                            HStack {
                                Button("编辑") { editingMemory = memory; editText = memory.text }
                                Button("删除", role: .destructive) { Task { await model.deleteMemory(id: memory.id) } }
                            }
                        }
                    }.padding(.vertical, 4)
                }
            }
            .navigationTitle("AI 对我的了解")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !model.memories.isEmpty { Button("清空", role: .destructive) { confirmingClear = true } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .alert("编辑长期记忆", isPresented: Binding(get: { editingMemory != nil }, set: { if !$0 { editingMemory = nil } })) {
                TextField("记忆内容", text: $editText)
                Button("保存") {
                    guard let memory = editingMemory else { return }
                    Task { await model.editMemory(id: memory.id, kind: memory.kind, text: editText) }
                    editingMemory = nil
                }
                Button("取消", role: .cancel) { editingMemory = nil }
            }
            .confirmationDialog("清空全部长期记忆？", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) { Task { await model.clearMemories() } }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

private extension UserMemoryKind {
    var title: String {
        switch self { case .goal: "目标"; case .preference: "偏好"; case .constraint: "约束" }
    }
}

@MainActor
struct AnalysisServiceSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var service: AnalysisServiceSettings
    @State private var draft: AnalysisServiceDraft
    @State private var error: String?
    @State private var notice: String?
    @State private var confirmingDelete = false
    @State private var showingPairingScanner = false
    @State private var pairingInProgress = false

    init(service: AnalysisServiceSettings) {
        self.service = service
        _draft = State(initialValue: AnalysisServiceDraft(service: service))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    addressField("HTTPS 远端地址", text: $draft.remoteAddress)
                        .accessibilityIdentifier("remoteServiceAddress")
                    Button(action: openPairingScanner) {
                        Label("扫码配对", systemImage: "qrcode.viewfinder")
                    }.accessibilityIdentifier("scanRemotePairingCode")
                    SecureField("访问令牌（留空保留原令牌）", text: $draft.token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .privacySensitive().accessibilityIdentifier("remoteAccessToken")
                    if draft.remoteAddress == service.remoteAddress {
                        Button("删除已保存的远端令牌", role: .destructive) { confirmingDelete = true }
                    }
                } header: { Text("远端服务") } footer: {
                    Text("时间分析会将问题、所选范围的统计、起止时间、分类和完整备注发送到此服务及其模型。通用助手不自动附带账本。图片和文件在本机提取文字，点击发送才提交草稿。多轮对话由服务端保存。每日复盘的备注开关在插件中单独设置。首次注册请先扫码配对。")
                }
                if pairingInProgress { ProgressView("正在配对…") }
                if let error { Section { Text(error).foregroundStyle(.red).accessibilityIdentifier("serviceSettingsError") } }
                if let notice { Section { Text(notice).foregroundStyle(.secondary) } }
            }
            .disabled(pairingInProgress)
            .navigationTitle("分析服务设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(pairingInProgress) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).accessibilityIdentifier("saveAnalysisService")
                        .disabled(pairingInProgress)
                }
            }
            .confirmationDialog("删除 \(service.remoteAddress) 的访问令牌？", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("删除令牌", role: .destructive) {
                    do {
                        try service.removeRemoteToken()
                        draft.token = ""
                        error = nil
                        notice = "令牌已立即删除。再次使用该远端地址时需要重新填写。"
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
        .interactiveDismissDisabled(pairingInProgress)
        .sheet(isPresented: $showingPairingScanner) {
            NavigationStack {
                PairingCodeScanner(onCode: acceptPairingCode) {
                    guard showingPairingScanner else { return }
                    showingPairingScanner = false
                    error = "无法打开摄像头，请检查相机权限后重试。"
                }
                .navigationTitle("扫描设备配对码")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showingPairingScanner = false }
                    }
                }
            }
        }
    }

    private func addressField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text).keyboardType(.URL)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
    }

    private func save() {
        do {
            try draft.save(to: service)
            draft.token = ""
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    private func openPairingScanner() {
        guard DataScannerViewController.isSupported else {
            error = "这台设备不支持扫码配对，请在支持相机扫码的 iPhone 上操作。"
            return
        }
        pairingInProgress = true
        error = nil
        Task {
            defer { pairingInProgress = false }
            guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
                error = "请在系统设置中允许时序使用相机，再尝试扫码。"
                return
            }
            showingPairingScanner = true
        }
    }

    private func acceptPairingCode(_ payload: String) {
        guard showingPairingScanner, !pairingInProgress else { return }
        showingPairingScanner = false
        pairingInProgress = true
        let address = draft.remoteAddress
        Task {
            defer { pairingInProgress = false }
            do {
                try await service.pairRemote(qrPayload: payload, address: address)
                draft.token = ""
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct PairingCodeScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onUnavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode, onUnavailable: onUnavailable) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        Task { @MainActor [weak scanner] in
            guard let scanner, scanner.delegate != nil else { return }
            do { try scanner.startScanning() }
            catch { coordinator.fail() }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.delegate = nil
        scanner.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        let onUnavailable: () -> Void
        private var finished = false

        init(onCode: @escaping (String) -> Void, onUnavailable: @escaping () -> Void) {
            self.onCode = onCode
            self.onUnavailable = onUnavailable
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !finished else { return }
            for item in addedItems {
                guard case .barcode(let barcode) = item, let payload = barcode.payloadStringValue else { continue }
                finished = true
                scanner.stopScanning()
                onCode(payload)
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            fail()
        }

        func fail() {
            guard !finished else { return }
            finished = true
            onUnavailable()
        }
    }
}

private extension AIAnalysisView {
    private func assistantModelMenu(_ selection: AssistantModel) -> some View {
        Menu {
            Picker("对话模型", selection: Binding(get: { model.selectedModel ?? selection }, set: model.chooseModel)) {
                ForEach(model.assistantModels, id: \.self) { choice in
                    Text("\(choice.title) · \(choice.subtitle)").tag(choice)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(AssistantTheme.accent).frame(width: 7, height: 7)
                Text(selection.title).font(.subheadline.weight(.semibold))
                if selection == .plus {
                    Text("默认").font(.caption).foregroundStyle(AssistantTheme.muted)
                }
                Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(AssistantTheme.muted)
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(AssistantTheme.panel, in: Capsule())
            .overlay(Capsule().strokeBorder(AssistantTheme.edge, lineWidth: 0.75))
            .frame(minHeight: 44)
        }
        .disabled(model.isSubmitting || model.isSwitchingConversation)
        .accessibilityLabel("切换对话模型")
        .accessibilityValue(selection.title)
        .accessibilityHint("从下一条消息生效")
        .accessibilityIdentifier("assistantModelPicker")
    }

    var assistantHeader: some View {
        HStack(spacing: model.selectedModel == nil ? 9 : 0) {
            if assistantHomeVisible {
                AssistantMark().padding(.trailing, model.selectedModel == nil ? 0 : 9)
            } else {
                Button {
                    composing = false
                    model.returnHome()
                } label: {
                    Image(systemName: "chevron.left").font(.body.bold()).frame(width: 44, height: 44)
                }
                .accessibilityLabel("返回助手首页")
                .accessibilityIdentifier("assistantBack")
            }
            if assistantHomeVisible || model.selectedModel == nil {
                Text("时序助手").font(assistantHomeVisible ? .title2.bold() : .headline)
                    .lineLimit(1).minimumScaleFactor(0.8).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 0)
            Button(action: openSidebar) {
                if assistantHomeVisible && model.selectedModel == nil {
                    Label("会话", systemImage: "clock.arrow.circlepath")
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(AssistantTheme.panel, in: Capsule())
                } else {
                    Image(systemName: "clock.arrow.circlepath").font(.body).frame(width: 44, height: 44)
                }
            }
            .accessibilityLabel("会话与设置")
            .accessibilityIdentifier("analysisConversations")
            if !assistantHomeVisible {
                Button {
                    composing = false
                    Task { await model.newConversation() }
                } label: {
                    Label("新会话", systemImage: "square.and.pencil")
                        .labelStyle(.iconOnly)
                        .font(.body).frame(width: 44, height: 44)
                }.accessibilityIdentifier("newAnalysisConversation")
            }
            if let selection = model.selectedModel {
                assistantModelMenu(selection)
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .foregroundStyle(AssistantTheme.ink)
        .padding(.leading, assistantHomeVisible ? 18 : 4).padding(.trailing, 16)
        .padding(.vertical, 6)
    }

    var assistantByline: some View {
        HStack(spacing: 8) {
            AssistantMark(size: 25)
            Text("时序助手").font(.subheadline.weight(.semibold))
        }
    }

    func outgoing(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 30)
            Text(text).lineSpacing(4).textSelection(.enabled)
                .foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 13)
                .background(AssistantTheme.action, in: RoundedRectangle(cornerRadius: 19))
        }
        .accessibilityIdentifier("userMessage")
    }

    func assistantAnswer(_ message: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            assistantByline
            if let turn = model.currentConversation?.turns.first(where: { $0.id == message.turnID }) {
                deviceSteps(turn)
            }
            Text(ChatFormatting.answer(message.text)).lineSpacing(4).textSelection(.enabled)
            HStack(spacing: 20) {
                Button { UIPasteboard.general.string = message.text } label: {
                    Label("复制", systemImage: "doc.on.doc")
                }
                ShareLink(item: message.text) { Label("分享", systemImage: "square.and.arrow.up") }
            }.font(.footnote.weight(.medium)).foregroundStyle(AssistantTheme.muted)
        }
        .foregroundStyle(AssistantTheme.ink)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        .accessibilityElement(children: .contain).accessibilityIdentifier("assistantMessage")
    }

    var assistantProgress: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let turn = activeTurn {
                if !model.messages.contains(where: { $0.turnID == turn.id && $0.role == .user }) {
                    outgoing(turn.question)
                }
                ForEach(turn.steeredInputs, id: \.messageID) { entry in outgoing(entry.question) }
            } else if model.isSubmitting && !trimmed.isEmpty {
                outgoing(trimmed)
            }
            HStack {
                assistantByline
                Spacer()
                if activeTurn != nil {
                    Button("停止") { Task { await model.cancelActiveTurn() } }
                        .font(.subheadline).disabled(model.cancelling)
                        .accessibilityIdentifier("assistantStop")
                }
            }
            if let turn = activeTurn { deviceSteps(turn) }
            if let turn = activeTurn, let call = model.pendingDeviceCall {
                let scope = receiptID(turn)
                let operationID = scope + "#" + call.id
                DeviceToolCard(call: call, scope: scope, comparison: $deviceComparison, incomingPage: $inspectionPage, turn: turn,
                               shoppingModel: model.supportsShoppingVision ? model.selectedModel : nil,
                               supportsPageVision: model.supportsPageVision, recordQuotes: { quotes in
                    shoppingReceipts[operationID] = quotes
                }) { result in
                    try await model.submitDeviceResult(result, for: turn)
                }
                .id(operationID)
            } else {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(progressLabel).font(.subheadline).foregroundStyle(AssistantTheme.muted)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("analysisPending")
    }

    @ViewBuilder func deviceSteps(_ turn: ConversationTurn) -> some View {
        if !turn.deviceSteps.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if turn.deviceSteps.count > 1, turn.status == .completed, turn.deviceOutcome != nil {
                    let verified = turn.deviceSteps.filter { $0.completion == .completed }.count
                    Text("手机操作 · 已核实 \(verified)/\(turn.deviceSteps.count) 项")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("deviceOutcomeSummary")
                }
                ForEach(turn.deviceSteps, id: \.id) { step in
                    if step.name == "search_products" {
                        if let quotes = shoppingReceipts[receiptID(turn) + "#" + step.id] {
                            ShoppingReceipt(quotes: quotes)
                        } else {
                            HStack {
                                Label(step.label, systemImage: "tag")
                                Spacer(minLength: 6)
                                Text(step.outcome)
                                    .foregroundStyle(AssistantTheme.muted)
                            }.accessibilityElement(children: .combine)
                        }
                    } else {
                        let success = step.completion == .completed
                        let opened = step.completion == .handedOff
                        HStack(spacing: 8) {
                            Image(systemName: success ? "checkmark.circle.fill" : (opened ? "arrow.up.forward.circle" : "exclamationmark.circle"))
                                .foregroundStyle(success ? Color.green : (opened ? AssistantTheme.accent : Color.orange))
                                .accessibilityHidden(true)
                            Text(step.label)
                            Spacer(minLength: 6)
                            Text(step.outcome)
                                .foregroundStyle(AssistantTheme.muted)
                        }.accessibilityElement(children: .combine)
                        if step.name == "device_status", success { DeviceStorageRow() }
                    }
                }
            }
            .font(.subheadline)
            .padding(14)
            .background(AssistantTheme.soft, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    var progressLabel: String {
        if model.isSubmitting { return "正在提交…" }
        if let item = model.currentConversation,
           let current = item.turns.first(where: { $0.id == item.activeTurnID }),
           current.webSearch == true { return "正在检索公开资料并整理来源…" }
        return "正在思考…"
    }

    func receiptID(_ turn: ConversationTurn) -> String {
        [service.remoteAddress, service.accountID ?? "remote", turn.conversationID, turn.id].joined(separator: "#")
    }

    func receiveIntent() {
        guard model.isAssistant, let content = inbox.take() else { return }
        closeSidebar()
        destination = nil
        showAgenda = false
        localProposal = nil
        webQuery = nil
        switch content {
        case .page(let page):
            if model.pendingDeviceCall?.name == "inspect_page" {
                inspectionPage = page
            } else {
                incomingPage = page
            }
        case .text(let text):
            comparison = nil
            if model.currentConversation != nil { model.returnHome() }
            importDraft(text)
        case .comparison(let result):
            shoppingReady = true
            if let turn = activeTurn, let call = model.pendingDeviceCall,
               call.name == "search_products",
               call.arguments.query?.trimmingCharacters(in: .whitespacesAndNewlines) == result.product,
               inbox.shopping?.matches(result, scope: receiptID(turn) + "#" + call.id) == true {
                deviceComparison = result
            } else if inbox.shopping?.received != result.id {
                comparison = result
            }
        }
    }

    func propose(_ action: AssistantAction) {
        composing = false
        localProposal = LocalProposal(action: action)
    }

    func importDraft(_ text: String) {
        directDraft = nil
        if model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { model.draft = text }
        else { incomingDraft = text }
    }

    /// Documents, screen text, intent input and restored drafts must stay manual,
    /// even if the user edits them before submitting the request.
    var typedDraft: Binding<String> {
        Binding(get: { model.draft }, set: { text in
            directDraft = (model.draft.isEmpty || directDraft == model.draft) ? text : nil
            model.draft = text
        })
    }

    func importDictation(_ text: String) {
        if trimmed.isEmpty {
            directDraft = text
            model.draft = text
        } else {
            importDraft(text)
        }
    }

    var trimmed: String { model.draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    var shoppingProduct: String? { ShoppingRequest.product(in: trimmed) }

    var localAction: AssistantAction? {
        guard trimmed.count <= 300, !trimmed.contains("\n") else { return nil }
        return AssistantAction.parse(trimmed)
    }

    func sendAssistant() {
        defer { directDraft = nil }
        composing = false
        showReplyTools = false
        if ["开始计时", "停止计时", "结束计时", "时间记录"].contains(trimmed) {
            showRecords()
            model.draft = ""
        } else if model.supportsDeviceTools && model.mode == .chat {
            // An upgraded server decides which tools to call and when to resume.
            // Keep the local grammar only for offline use and older servers.
            if model.canSubmit { model.submit(direct: directDraft == model.draft) } else { connectionAlert = true }
        } else if let product = shoppingProduct, let url = ShoppingRequest.shortcutURL(product) {
            model.draft = ""
            if shoppingReady {
                UIApplication.shared.open(url) { opened in
                    if !opened {
                        shoppingReady = false
                        comparison = ShoppingRequest(product: product)
                    }
                }
            } else {
                comparison = ShoppingRequest(product: product)
            }
        } else if let action = localAction {
            propose(action)
            model.draft = ""
        } else if ["我的日程", "今天的日程", "明天的日程", "查看安排"].contains(trimmed) {
            agendaTomorrow = trimmed.hasPrefix("明天")
            showAgenda = true
            model.draft = ""
        } else if ["商品比价", "帮我比价", "比价"].contains(trimmed) {
            comparison = ShoppingRequest()
            model.draft = ""
        } else if model.canSubmit {
            model.submit()
        } else {
            connectionAlert = true
        }
    }

    var assistantComposer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !model.queuedTurns.isEmpty {
                ScrollView { queuedMessageRows }.frame(maxHeight: 106)
            }
            if assistantHomeVisible {
                entryCard
            } else {
                replyBar
            }
            if trimmed.unicodeScalars.count > AssistantImport.maxScalars {
                Text("超过 12,000 字，请精简").font(.caption).foregroundStyle(.red)
            }
        }
        .alert("连接助手服务", isPresented: $connectionAlert) {
            Button("账号与服务") { destination = .settings }
            Button("重新连接") { Task { await model.load() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.error?.localizedDescription ?? "请稍后重试。你也可以输入「导航到北京南站」或「倒计时25分钟」来使用本机工具。")
        }
        .alert("联网搜索", isPresented: Binding(get: { webQuery != nil }, set: { if !$0 { webQuery = nil } }),
               presenting: webQuery) { query in
            if (1...400).contains(query.unicodeScalars.count) {
                if model.supportsWebSearch && model.canSubmit {
                    Button("搜索并整理") {
                        if query == trimmed {
                            directDraft = nil
                            model.submit(webSearch: true)
                        }
                    }
                }
                Button("在浏览器中搜索") {
                    if let url = AssistantSearchURL.web(query) { UIApplication.shared.open(url) }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { query in
            if !(1...400).contains(query.unicodeScalars.count) {
                Text("在输入框填写 1 到 400 字的公开关键词，再点联网搜索。")
            } else {
                Text("只把下面的文字发送给所选搜索服务。请移除私人信息。\n\n" + query)
            }
        }
    }

    var entryCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            TextField("说说你想做的事，或者发张图…", text: typedDraft,
                      prompt: Text("说说你想做的事，或者发张图…").foregroundColor(AssistantTheme.muted),
                      axis: .vertical)
                .font(.body).lineLimit(3...6).lineSpacing(4)
                .focused($composing)
                .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
                .contentShape(Rectangle())
                .onTapGesture { composing = true }
                .accessibilityIdentifier("assistantComposer")
            inputTools
            HStack(spacing: 9) {
                Label("自动处理", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AssistantTheme.accent)
                    .padding(.horizontal, 11).padding(.vertical, 8)
                    .background(AssistantTheme.soft, in: Capsule())
                Spacer(minLength: 0)
                if !trimmed.isEmpty { searchButton }
                sendButton
            }
        }
        .padding(15)
        .background {
            RoundedRectangle(cornerRadius: 23).fill(AssistantTheme.panel)
                .shadow(color: AssistantTheme.action.opacity(0.08), radius: 14, y: 6)
        }
        .overlay(RoundedRectangle(cornerRadius: 23)
            .stroke(composing ? AssistantTheme.accent : AssistantTheme.edge, lineWidth: composing ? 1.5 : 1))
    }

    var replyBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showReplyTools {
                inputTools
                searchButton
            }
            HStack(alignment: .bottom, spacing: 5) {
                Button { showReplyTools.toggle() } label: {
                    Image(systemName: showReplyTools ? "minus.circle" : "plus.circle")
                        .font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel(showReplyTools ? "收起工具" : "输入工具")
                .accessibilityIdentifier("assistantReplyTools")
                TextField("补充要求", text: typedDraft, prompt:
                    Text(activeTurn == nil ? "继续提问…" : "排队发送或补充本轮…")
                        .foregroundColor(AssistantTheme.muted), axis: .vertical)
                    .font(.body).lineLimit(1...5).focused($composing)
                    .padding(.vertical, 11)
                    .accessibilityIdentifier("assistantComposer")
                sendButton
            }
            .padding(.trailing, 5).padding(.vertical, 5)
            .background(AssistantTheme.soft, in: RoundedRectangle(cornerRadius: 26))
        }.padding(.horizontal, 15).padding(.vertical, 9)
    }

    var inputTools: some View {
        AssistantCaptureBar(supportsPageVision: model.supportsPageVision, onImport: importDraft, onDictation: importDictation)
            .id("\(service.revision)-\(model.currentConversation?.id ?? "home")")
    }

    var searchButton: some View {
        Button {
            composing = false
            webQuery = trimmed
        } label: {
            Label("联网搜索", systemImage: "globe")
                .font(.footnote.weight(.medium)).foregroundStyle(AssistantTheme.muted)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain).accessibilityIdentifier("assistantWebSearch")
    }

    var sendButton: some View {
        let disabled = trimmed.isEmpty || trimmed.unicodeScalars.count > AssistantImport.maxScalars || model.isSubmitting
        return Button(action: sendAssistant) {
            Image(systemName: "arrow.up").font(.title3.bold())
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(AssistantTheme.action, in: Circle())
                .opacity(disabled ? 0.68 : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("发送")
        .accessibilityIdentifier("assistantSend")
        .disabled(disabled)
    }
}
