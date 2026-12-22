import AVFoundation
import SwiftUI
import VisionKit

@MainActor
struct AIAnalysisView: View {
    @StateObject private var model: AIChatViewModel
    @ObservedObject private var service: AnalysisServiceSettings
    @EnvironmentObject private var reviews: DailyReviewCenter
    @EnvironmentObject private var store: TimeStore
    @State private var destination: ChatDestination?
    @State private var sidebarOpen = false
    @FocusState private var composing: Bool

    init(period: AnalysisPeriod, store: TimeStore, service: AnalysisServiceSettings, conversationID: String? = nil) {
        self.service = service
        _model = StateObject(wrappedValue: AIChatViewModel(
            clientProvider: { try service.makeClient() },
            serviceScope: { service.remoteAddress + "#" + (service.accountID ?? "remote") },
            period: period, conversationID: conversationID
        ) { range in try AnalysisSnapshotBuilder.build(ledger: store.ledger, period: range.rawValue) })
    }

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                timeline
                Divider()
                composer
            }
            .background(Palette.background)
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
        .navigationTitle(model.currentConversation.flatMap { $0.title == "新对话" ? nil : $0.title } ?? "AI 助手")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(sidebarOpen ? .hidden : .visible, for: .navigationBar, .tabBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    composing = false
                    withAnimation(.easeOut(duration: 0.2)) { sidebarOpen.toggle() }
                } label: {
                    Label("对话与设置", systemImage: "sidebar.left")
                }.accessibilityIdentifier("analysisConversations")
            }
            if model.mode == .chat {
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
        .task { await model.load() }
        .onChange(of: service.revision) { _ in
            sidebarOpen = false
            model.serviceConfigurationChanged()
        }
        .onChange(of: model.currentConversation) { item in
            if let item, item.reviewDate != nil, item.turns.first?.status == .completed { reviews.markRead(item.id) }
        }
        .onChange(of: reviews.deletedConversationID) { id in
            if let id { Task { await model.conversationDeleted(id: id) } }
        }
        .onDisappear { model.cancelPolling() }
    }

    private func closeSidebar() {
        withAnimation(.easeOut(duration: 0.2)) { sidebarOpen = false }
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

    private var analysisInProgress: Bool { model.isObserving || model.isSubmitting }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if model.messages.isEmpty && model.error == nil && model.blockedTurnError == nil && !analysisInProgress {
                        if model.mode == .loading { ProgressView().padding() } else { welcome }
                    }
                    ForEach(model.messages) { message in
                        messageBubble(message)
                    }
                    if analysisInProgress {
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
                            Text("正在思考…").font(.subheadline).foregroundStyle(.secondary)
                            Spacer()
                        }.padding(12).accessibilityIdentifier("analysisPending")
                    }
                    if let error = model.error ?? model.blockedTurnError {
                        Card {
                            Label("暂时无法分析", systemImage: "exclamationmark.triangle").font(.headline)
                            Text(error.localizedDescription).font(.subheadline)
                            if model.mode == .loading {
                                Button("重试") { Task { await model.load() } }
                                Button("服务设置") { destination = .settings }
                            } else if error.retryable {
                                Button("重试", action: model.retry).disabled(model.isSubmitting)
                            }
                        }.accessibilityIdentifier("analysisError")
                    }
                    Color.clear.frame(height: 1).id("chat-bottom")
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.messages.last?.id) { _ in proxy.scrollTo("chat-bottom", anchor: .bottom) }
            .onChange(of: analysisInProgress) { _ in proxy.scrollTo("chat-bottom", anchor: .bottom) }
            .onChange(of: composing) { typing in
                if typing && !model.messages.isEmpty { proxy.scrollTo("chat-bottom", anchor: .bottom) }
            }
            .accessibilityIdentifier("analysisTimeline")
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func messageBubble(_ message: ChatMessage) -> some View {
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
                    Button("立即发送") { Task { await model.steer(turn) } }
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
                    Text("手动提问会将问题、所选范围的统计、起止时间、分类和完整备注直接发送到此服务及其模型。多轮对话由服务端保存。每日复盘的备注开关在插件中单独设置。首次注册请先扫码配对。")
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
