import Foundation
import Combine

@MainActor
final class AIAnalysisViewModel: ObservableObject {
    @Published var question = "分析这段时间的分配，指出最值得先关注的一点。"
    @Published private(set) var isLoading = false
    @Published private(set) var response: AnalysisResponse?
    @Published private(set) var error: AgentClientError?
    private let clientProvider: @MainActor () throws -> any AgentAnalyzing
    private let snapshotBuilder: @MainActor () throws -> AnalysisSnapshot
    private var task: Task<Void, Never>?
    private var generation = UUID()

    init(client: any AgentAnalyzing, snapshotBuilder: @escaping @MainActor () throws -> AnalysisSnapshot) {
        self.clientProvider = { client }
        self.snapshotBuilder = snapshotBuilder
    }
    init(clientProvider: @escaping @MainActor () throws -> any AgentAnalyzing, snapshotBuilder: @escaping @MainActor () throws -> AnalysisSnapshot) {
        self.clientProvider = clientProvider
        self.snapshotBuilder = snapshotBuilder
    }
    var canSubmit: Bool {
        let count = question.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
        return !isLoading && (1...500).contains(count)
    }
    func submit() {
        guard canSubmit else { return }
        let client: any AgentAnalyzing
        do { client = try clientProvider() }
        catch {
            response = nil
            self.error = (error as? AgentClientError) ?? .configuration("服务配置不可用，请检查服务设置。")
            return
        }
        let snapshot: AnalysisSnapshot
        do { snapshot = try snapshotBuilder() }
        catch { self.error = .server(code: "snapshot_invalid", message: "无法生成统计快照，请检查本地记录。", retryable: false, runID: nil); return }
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = UUID()
        generation = id
        isLoading = true
        response = nil
        error = nil
        task = Task { [weak self, client] in
            do {
                let result = try await client.analyze(question: question, snapshot: snapshot)
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.response = result
            } catch {
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.error = (error as? AgentClientError) ?? .invalidResponse
            }
            guard let self, self.generation == id else { return }
            self.isLoading = false
            self.task = nil
        }
    }
    func cancel() {
        generation = UUID()
        task?.cancel()
        task = nil
        isLoading = false
    }
    func serviceConfigurationChanged() {
        cancel()
        response = nil
        error = nil
    }
}

enum AIChatMode: Equatable, Sendable {
    case loading
    case chat
    case single
}

@MainActor
final class AIChatViewModel: ObservableObject {
    @Published var draft = "" {
        didSet { if draft != oldValue { draftRevision &+= 1; manualPeriod = nil } }
    }
    @Published private(set) var period: AnalysisPeriod
    @Published private var manualPeriod: AnalysisPeriod?
    @Published private(set) var supportsManagement = false
    let isAssistant: Bool
    @Published private(set) var supportsShoppingVision = false
    @Published private(set) var assistantModels: [AssistantModel] = []
    @Published private var modelChoice: AssistantModel?
    private var homeModel: AssistantModel?

    var selectedModel: AssistantModel? {
        let choice = modelChoice ?? currentConversation?.turns.last?.model.flatMap(AssistantModel.init(rawValue:))
        if let choice, assistantModels.contains(choice) { return choice }
        return assistantModels.contains(.plus) ? .plus : assistantModels.first
    }

    func chooseModel(_ choice: AssistantModel) {
        guard assistantModels.contains(choice), !isSubmitting, !isSwitchingConversation else { return }
        modelChoice = choice
        if let id = currentConversation?.id {
            defaults.set(choice.rawValue, forKey: modelKey(id))
        }
    }

    private func modelKey(_ id: String) -> String {
        "assistant.model." + Data(serviceScope().utf8).base64EncodedString() + "." + id
    }

    @Published private(set) var supportsWebSearch = false
    @Published private(set) var supportsDeviceTools = false
    @Published private(set) var supportsPageObservation = false
    @Published private(set) var supportsPageVision = false

    var pendingDeviceCall: DeviceCall? {
        guard supportsDeviceTools, deviceScope == serviceScope(), let conversation = currentConversation,
              let id = conversation.activeTurnID else { return nil }
        return conversation.turns.first { $0.id == id && $0.conversationID == conversation.id }?.deviceCall
    }
    @Published private(set) var cancelling = false
    private var homeDraft = ""
    private let initialPeriod: AnalysisPeriod
    private var initialConversationID: String?
    private var drafts: [String: (text: String, period: AnalysisPeriod)] = [:]

    var effectivePeriod: AnalysisPeriod {
        if currentConversation?.reviewDate != nil { return .today }
        return manualPeriod ?? AnalysisPeriod.mentioned(in: draft) ?? period
    }

    func choosePeriod(_ selection: AnalysisPeriod) {
        period = selection
        manualPeriod = selection
    }

    @Published private(set) var mode: AIChatMode = .loading
    @Published private(set) var conversations: [ConversationSummary] = []
    @Published private(set) var currentConversation: Conversation?
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var memories: [UserMemory] = []
    @Published private(set) var memoryPreferences = MemoryPreferences(proactiveEnabled: true)
    @Published private(set) var isObserving = false
    @Published private(set) var isSubmitting = false
    @Published private(set) var steeringTurnIDs: Set<String> = []
    @Published private(set) var supportsMemories = false
    @Published private(set) var isSwitchingConversation = false
    @Published private(set) var error: AgentClientError?

    private struct PendingSubmission {
        let question: String
        let messageID: String
        let period: AnalysisPeriod
        var webSearch = false
        var timezone = TimeZone.current.identifier
        var deviceTools: [String]?
        var model: String?
    }

    private var supportsDetails = false
    private var deviceScope: String?

    private let clientProvider: @MainActor () throws -> any AgentConversing & AgentAnalyzing
    private let serviceScope: @MainActor () -> String
    private let defaults: UserDefaults
    private let snapshotBuilder: @MainActor (AnalysisPeriod) throws -> AnalysisSnapshot
    private var pendingSubmission: PendingSubmission?
    private var submissionTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var draftRevision: UInt64 = 0
    private var minimumRevision: UInt64 = 0
    private var generation = UUID()

    init(clientProvider: @escaping @MainActor () throws -> any AgentConversing & AgentAnalyzing,
         serviceScope: @escaping @MainActor () -> String,
         defaults: UserDefaults = .standard,
         period: AnalysisPeriod = .today, conversationID: String? = nil, isAssistant: Bool = false,
         snapshotBuilder: @escaping @MainActor (AnalysisPeriod) throws -> AnalysisSnapshot) {
        self.clientProvider = clientProvider
        self.serviceScope = serviceScope
        self.defaults = defaults
        self.isAssistant = isAssistant
        self.initialPeriod = period
        self.period = period
        self.initialConversationID = conversationID
        self.snapshotBuilder = snapshotBuilder
    }

    var canSubmit: Bool {
        let count = draft.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
        return readyToSubmit && (1...(isAssistant ? AssistantImport.maxScalars : 500)).contains(count)
    }

    private var readyToSubmit: Bool {
        !isSubmitting && !isSwitchingConversation && (!isAssistant && mode == .single || (mode == .chat && (currentConversation != nil || isAssistant)))
    }

    var queuedTurns: [ConversationTurn] {
        currentConversation?.turns.filter { $0.status == .queued } ?? []
    }

    func canSteer(_ turn: ConversationTurn) -> Bool {
        guard !isSwitchingConversation, turn.webSearch != true, let conversation = currentConversation,
              let id = conversation.activeTurnID else { return false }
        guard let active = conversation.turns.first(where: { $0.id == id }) else { return false }
        return active.periodDays == turn.periodDays && active.webSearch != true && active.model == turn.model
    }

    var blockedTurn: ConversationTurn? {
        guard let conversation = currentConversation, let id = conversation.queueBlockedByTurnID else { return nil }
        return conversation.turns.first { $0.id == id }
    }

    var blockedTurnError: AgentClientError? {
        blockedTurn.map {
            .server(code: $0.errorCode ?? $0.status.rawValue, message: $0.errorMessage ?? "分析暂时中断。", retryable: $0.retryable ?? false, runID: $0.runID)
        }
    }

    func load() async {
        let expectedGeneration = generation
        do {
            let client = try clientProvider()
            let scope = serviceScope()
            let capabilities = try await client.capabilities()
            guard scope == serviceScope() else { return }
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            guard capabilities.schemaVersion == 1 else { throw AgentClientError.invalidResponse }
            if isAssistant && (!capabilities.conversations || capabilities.assistantChat != true) {
                throw AgentClientError.configuration("服务尚未升级到通用助手，本机工具仍可使用。")
            }
            supportsShoppingVision = isAssistant && capabilities.shoppingVision == true
            let available = capabilities.assistantModels ?? []
            assistantModels = isAssistant ? AssistantModel.allCases.filter { available.contains($0.rawValue) } : []
            supportsWebSearch = isAssistant && capabilities.webSearch == true
            supportsDeviceTools = isAssistant && capabilities.deviceTools == true
            supportsPageObservation = supportsDeviceTools && capabilities.pageObservation == true
            supportsPageVision = supportsPageObservation && capabilities.pageVision == true
            deviceScope = supportsDeviceTools ? scope : nil
            supportsDetails = capabilities.analysisEntries == true
            supportsManagement = capabilities.conversationManagement == true
            if initialConversationID != nil && !capabilities.conversations {
                throw AgentClientError.configuration("服务暂不支持复盘对话，请升级后重试。")
            }
            guard capabilities.conversations else {
                if currentConversation != nil { resetServiceState() }
                mode = .single
                memoryPreferences = MemoryPreferences(proactiveEnabled: false)
                error = nil
                return
            }
            let summaries = try await client.listConversations().filter(matchesMode)
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            // The local assistant is usable without a login. Opening its home must
            // never create an empty remote conversation or read the ledger.
            if isAssistant {
                let selected: Conversation?
                if let current = currentConversation, summaries.contains(where: { $0.id == current.id }) {
                    selected = try await client.getConversation(id: current.id)
                } else { selected = nil }
                guard generation == expectedGeneration, !Task.isCancelled else { return }
                mode = .chat
                conversations = summaries
                error = nil
                if let selected { activateConversation(selected, client: client) }
                else if currentConversation != nil { returnHome() }
                return
            }
            let selected: Conversation
            let openID = currentConversation.flatMap { item in
                item.reviewDate != nil || summaries.contains(where: { $0.id == item.id }) ? item.id : nil
            }
            if let selectedID = initialConversationID ?? openID ?? selectedConversationID(from: summaries) {
                selected = try await client.getConversation(id: selectedID)
            } else {
                selected = try await client.createConversation()
            }
            let loadedMemories = capabilities.memories ? try await client.listMemories() : []
            let loadedPreferences = capabilities.memories ? try await client.memoryPreferences() : MemoryPreferences(proactiveEnabled: false)
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            mode = .chat
            initialConversationID = nil
            conversations = summaries
            supportsMemories = capabilities.memories
            memories = loadedMemories
            memoryPreferences = loadedPreferences
            error = nil
            activateConversation(selected, client: client)
        } catch {
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            mode = .loading
            self.error = normalized(error)
        }
    }

    private func matchesMode(_ item: ConversationSummary) -> Bool {
        (item.assistantChat == true) == isAssistant
    }

    func submit(webSearch: Bool = false, direct: Bool = false) {
        guard canSubmit else { return }
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !webSearch || (supportsWebSearch && question.unicodeScalars.count <= 400) else { return }
        let submission = pendingSubmission.flatMap {
            $0.question == question && $0.period == effectivePeriod &&
                $0.webSearch == webSearch && $0.model == selectedModel?.rawValue ? $0 : nil
        }
            ?? PendingSubmission(question: question, messageID: UUID().uuidString.lowercased(), period: effectivePeriod, webSearch: webSearch,
                                 deviceTools: supportsDeviceTools && !webSearch ?
                                     DeviceTools.available(web: supportsWebSearch, pageObservation: supportsPageObservation) : nil,
                                 model: selectedModel?.rawValue)
        if direct, isAssistant, supportsDeviceTools, !webSearch, deviceScope == serviceScope() {
            DeviceUserInput.shared.register(id: submission.messageID, question: question, scope: serviceScope())
        } else if isAssistant {
            DeviceUserInput.shared.clear()
        }
        submit(submission, clearingDraftAt: draftRevision)
    }

    private func submit(_ submission: PendingSubmission, clearingDraftAt submittedDraftRevision: UInt64?) {
        guard isAssistant || supportsDetails else {
            error = .configuration("当前服务暂不支持记录明细和备注，请升级 SelfWeave 服务后重新进入分析页。")
            return
        }
        let snapshot: AnalysisSnapshot?
        do {
            snapshot = !isAssistant && currentConversation?.reviewDate == nil ? try snapshotBuilder(submission.period) : nil
        }
        catch {
            self.error = .server(code: "snapshot_invalid", message: "无法生成统计快照，请检查本地记录。", retryable: false, runID: nil)
            return
        }

        let selectedID = currentConversation?.id
        let client: any AgentConversing & AgentAnalyzing
        do { client = try clientProvider() }
        catch { self.error = normalized(error); return }
        pendingSubmission = submission
        let expectedGeneration = generation
        isSubmitting = true
        error = nil
        submissionTask = Task { [weak self, client] in
            guard let self else { return }
            do {
                var conversationID = selectedID
                if self.isAssistant && selectedID == nil {
                    let created = try await client.createConversation()
                    guard self.generation == expectedGeneration, !Task.isCancelled else { return }
                    self.currentConversation = created
                    self.homeDraft = ""
                    self.homeModel = nil
                    conversationID = created.id
                }
                if let conversationID {
                    let receipt: ConversationInputReceipt
                    if self.isAssistant {
                        let input = AssistantInput(messageID: submission.messageID, question: submission.question,
                                                   timezone: submission.timezone, webSearch: submission.webSearch,
                                                   deviceTools: submission.deviceTools, model: submission.model)
                        receipt = try await client.submitAssistant(conversationID: conversationID, input: input)
                    } else {
                        receipt = try await client.submitMessage(conversationID: conversationID, messageID: submission.messageID,
                                                               question: submission.question, periodDays: snapshot?.days.count ?? 1, snapshot: snapshot)
                    }
                    guard self.generation == expectedGeneration, !Task.isCancelled else { return }
                    self.minimumRevision = max(self.minimumRevision, receipt.conversationRevision)
                } else if let snapshot {
                    let result = try await client.analyze(question: submission.question, snapshot: snapshot)
                    guard self.generation == expectedGeneration, !Task.isCancelled else { return }
                    let now = Date().ISO8601Format()
                    self.messages = [
                        ChatMessage(id: submission.messageID, turnID: result.runID, role: .user, text: submission.question, createdAt: now),
                        ChatMessage(id: "answer-" + submission.messageID, turnID: result.runID, role: .assistant, text: result.answer, createdAt: now)
                    ]
                }
                self.pendingSubmission = nil
                if self.draftRevision == submittedDraftRevision {
                    self.period = submission.period
                    self.draft = ""
                }
                self.finishSubmitting()
                if let conversationID {
                    await self.refreshAndObserve(client: client, conversationID: conversationID, expectedGeneration: expectedGeneration)
                }
            } catch {
                guard self.generation == expectedGeneration, !Task.isCancelled else { return }
                self.error = self.normalized(error)
                self.finishSubmitting()
            }
        }
    }

    func steer(_ turn: ConversationTurn) async {
        guard canSteer(turn), let conversation = currentConversation, let activeTurnID = conversation.activeTurnID,
              queuedTurns.contains(where: { $0.id == turn.id }), steeringTurnIDs.insert(turn.id).inserted else { return }
        let expectedGeneration = generation
        defer { if generation == expectedGeneration { steeringTurnIDs.remove(turn.id) } }
        let client: any AgentConversing
        do { client = try clientProvider() }
        catch { self.error = normalized(error); return }
        error = nil
        do {
            let receipt = try await client.steerQueuedTurn(conversationID: conversation.id, messageID: turn.messageID, expectedTurnID: activeTurnID)
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            minimumRevision = max(minimumRevision, receipt.conversationRevision)
        } catch {
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            self.error = normalized(error)
        }
        await refreshAndObserve(client: client, conversationID: conversation.id, expectedGeneration: expectedGeneration)
    }

    func retry() {
        guard readyToSubmit else { return }
        if let pendingSubmission, error != nil {
            let currentQuestion = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            submit(pendingSubmission, clearingDraftAt: currentQuestion == pendingSubmission.question ? draftRevision : nil)
            return
        }
        guard let conversationID = currentConversation?.id else { return }
        if let blockedTurn, blockedTurn.status == .paused, blockedTurn.retryable == true {
            submit(PendingSubmission(question: blockedTurn.question, messageID: blockedTurn.messageID, period: AnalysisPeriod(rawValue: blockedTurn.periodDays) ?? period,
                                     webSearch: blockedTurn.webSearch == true, timezone: blockedTurn.timezone ?? TimeZone.current.identifier,
                                     deviceTools: blockedTurn.deviceTools, model: blockedTurn.model), clearingDraftAt: nil)
            return
        }
        let expectedGeneration = generation
        do {
            let client = try clientProvider()
            error = nil
            Task { await refreshAndObserve(client: client, conversationID: conversationID, expectedGeneration: expectedGeneration) }
        } catch { self.error = normalized(error) }
    }

    func cancelPolling() {
        if isAssistant { DeviceUserInput.shared.clear() }
        generation = UUID()
        submissionTask?.cancel()
        finishSubmitting()
        observationTask?.cancel()
        observationTask = nil
        isObserving = false
        loadTask?.cancel()
        loadTask = nil
        isSwitchingConversation = false
        cancelling = false
        steeringTurnIDs.removeAll()
    }

    func serviceConfigurationChanged() {
        resetServiceState()
        loadTask = Task { [weak self] in await self?.load() }
    }

    private func resetServiceState() {
        cancelPolling()
        pendingSubmission = nil
        minimumRevision = 0
        mode = .loading
        initialConversationID = nil
        drafts.removeAll()
        assistantModels = []
        supportsShoppingVision = false
        modelChoice = nil
        homeModel = nil
        supportsWebSearch = false
        supportsDeviceTools = false
        supportsPageObservation = false
        supportsPageVision = false
        deviceScope = nil
        homeDraft = ""
        draft = ""
        manualPeriod = nil
        period = initialPeriod
        supportsManagement = false
        conversations = []
        currentConversation = nil
        messages = []
        memories = []
        supportsMemories = false
        memoryPreferences = MemoryPreferences(proactiveEnabled: true)
        error = nil
    }

    // A result belongs to the exact pending operation. Never send it as text
    // or carry it to another account when the user changes services.
    func submitDeviceResult(_ result: DeviceResult, for turn: ConversationTurn) async throws {
        guard !cancelling, deviceScope == serviceScope(), let current = currentConversation,
              current.activeTurnID == turn.id, current.id == turn.conversationID,
              let pending = pendingDeviceCall, pending == turn.deviceCall, result.callID == pending.id else {
            throw AgentClientError.configuration("当前操作已经结束或会话已切换。")
        }
        let expectedGeneration = generation
        let client = try clientProvider()
        try await client.submitDeviceResult(conversationID: current.id, turnID: turn.id, result: result)
        guard generation == expectedGeneration, currentConversation?.id == current.id else { return }
        error = nil
        // A card may disappear during refresh. Do not let view-task cancellation
        // break observation of the next tool or the final answer.
        Task { [weak self] in
            await self?.refreshAndObserve(client: client, conversationID: current.id, expectedGeneration: expectedGeneration)
        }
    }

    func cancelActiveTurn() async {
        if isAssistant { DeviceUserInput.shared.clear() }
        guard !cancelling, let current = currentConversation, let active = current.activeTurnID ?? current.queueBlockedByTurnID else { return }
        let expectedGeneration = generation
        cancelling = true
        defer { if generation == expectedGeneration { cancelling = false } }
        do {
            let client = try clientProvider()
            _ = try await client.cancelTurn(conversationID: current.id, turnID: active)
            guard generation == expectedGeneration else { return }
            error = nil
            await refreshAndObserve(client: client, conversationID: current.id, expectedGeneration: expectedGeneration)
        } catch {
            guard generation == expectedGeneration else { return }
            self.error = normalized(error)
        }
    }

    func returnHome() {
        guard isAssistant else { return }
        cancelPolling()
        if let previous = currentConversation {
            // An interrupted first submit has no visible history item to return
            // to. Its draft still belongs to the assistant home.
            if previous.turns.isEmpty {
                homeModel = modelChoice
                homeDraft = draft
            } else {
                drafts[previous.id] = (draft, period)
                draft = homeDraft
            }
        }
        modelChoice = homeModel
        currentConversation = nil
        messages = []
        error = nil
        minimumRevision = 0
        pendingSubmission = nil
    }

    func newConversation() async {
        if isAssistant { returnHome(); return }
        guard mode == .chat else { return }
        cancelPolling()
        isSwitchingConversation = true
        let expectedGeneration = generation
        defer { if generation == expectedGeneration { isSwitchingConversation = false } }
        do {
            let client = try clientProvider()
            let created = try await client.createConversation()
            guard generation == expectedGeneration else { return }
            let updated = try await client.listConversations().filter(matchesMode)
            guard generation == expectedGeneration else { return }
            conversations = updated
            error = nil
            activateConversation(created, client: client)
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    func selectConversation(id: String) async {
        guard mode == .chat else { return }
        cancelPolling()
        isSwitchingConversation = true
        let expectedGeneration = generation
        defer { if generation == expectedGeneration { isSwitchingConversation = false } }
        do {
            let client = try clientProvider()
            let selected = try await client.getConversation(id: id)
            guard generation == expectedGeneration else { return }
            error = nil
            activateConversation(selected, client: client)
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    func search(_ query: String) async throws -> [ConversationSummary] {
        if !supportsManagement {
            return conversations.filter { $0.title.localizedCaseInsensitiveContains(query) }
        }
        let original = generation
        let result = try await clientProvider().searchConversations(query: query)
        guard generation == original, !Task.isCancelled else { throw CancellationError() }
        return result.filter(matchesMode)
    }

    func updateConversation(id: String, title: String? = nil, pinned: Bool? = nil) async throws {
        let original = generation
        let item = try await clientProvider().updateConversation(id: id, title: title, pinned: pinned)
        guard generation == original, !Task.isCancelled else { throw CancellationError() }
        if currentConversation?.id == id {
            guard item.revision >= minimumRevision else { return }
            applyConversation(item)
        } else if let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index] = item.summary
        }
    }

    func deleteConversation(id: String) async throws {
        let original = generation
        let client = try clientProvider()
        try await client.deleteConversation(id: id, deleteMemories: false)
        guard generation == original else { return }
        await conversationDeleted(id: id)
    }

    func conversationDeleted(id: String) async {
        conversations.removeAll { $0.id == id }
        drafts[id] = nil
        if isAssistant { defaults.removeObject(forKey: modelKey(id)) }
        guard currentConversation?.id == id else { return }
        cancelPolling()
        currentConversation = nil
        minimumRevision = 0
        messages = []
        pendingSubmission = nil
        modelChoice = homeModel
        draft = isAssistant ? homeDraft : ""
        manualPeriod = nil
        period = initialPeriod
        mode = .loading
        await load()
    }

    func confirmMemory(id: String) async {
        let expectedGeneration = generation
        do {
            let updated = try await clientProvider().confirmMemory(id: id)
            guard generation == expectedGeneration else { return }
            replaceMemory(updated)
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    func rejectMemory(id: String) async {
        let expectedGeneration = generation
        do {
            _ = try await clientProvider().rejectMemory(id: id)
            guard generation == expectedGeneration else { return }
            memories.removeAll { $0.id == id }
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    func deleteMemory(id: String) async {
        let expectedGeneration = generation
        do {
            try await clientProvider().deleteMemory(id: id)
            guard generation == expectedGeneration else { return }
            memories.removeAll { $0.id == id }
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    func editMemory(id: String, kind: UserMemoryKind, text: String) async {
        let expectedGeneration = generation
        do {
            let updated = try await clientProvider().editMemory(id: id, kind: kind, text: text)
            guard generation == expectedGeneration else { return }
            replaceMemory(updated)
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    func clearMemories() async {
        let expectedGeneration = generation
        do {
            try await clientProvider().clearMemories()
            guard generation == expectedGeneration else { return }
            memories = []
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    func setProactiveMemory(_ enabled: Bool) async {
        let expectedGeneration = generation
        do {
            let updated = try await clientProvider().setProactiveMemory(enabled)
            guard generation == expectedGeneration else { return }
            memoryPreferences = updated
        } catch { guard generation == expectedGeneration else { return }; self.error = normalized(error) }
    }

    private func finishSubmitting() {
        isSubmitting = false
        submissionTask = nil
    }

    private func activateConversation(_ conversation: Conversation, client: any AgentConversing) {
        if !conversation.turns.isEmpty, (conversation.turns.first?.periodDays == 0) != isAssistant {
            error = .configuration("此会话属于其他模式，请从对应入口打开。")
            return
        }
        if currentConversation?.id != conversation.id {
            if isAssistant {
                if currentConversation == nil || currentConversation?.turns.isEmpty == true {
                    homeModel = modelChoice
                }
                modelChoice = defaults.string(forKey: modelKey(conversation.id)).flatMap(AssistantModel.init(rawValue:))
            }
            if isAssistant && currentConversation == nil {
                homeDraft = draft
                draft = drafts[conversation.id]?.text ?? ""
            }
            if let previous = currentConversation {
                if isAssistant && previous.turns.isEmpty { homeDraft = draft }
                else { drafts[previous.id] = (draft, effectivePeriod) }
                let saved = drafts[conversation.id]
                draft = saved?.text ?? ""
                period = saved?.period ?? conversation.turns.last.flatMap { AnalysisPeriod(rawValue: $0.periodDays) } ?? initialPeriod
                manualPeriod = saved?.period
            }
            pendingSubmission = nil
            minimumRevision = 0
        }
        if conversation.revision >= minimumRevision {
            applyConversation(conversation)
        }
        if !isAssistant && conversation.reviewDate == nil { persistSelection(conversation.id) }
        startObservingIfNeeded(client: client)
    }

    private func applyConversation(_ conversation: Conversation) {
        minimumRevision = conversation.revision
        currentConversation = conversation
        // Until the chosen model appears in history, keep the unsent choice
        // locally. Once confirmed, other devices can update it via the last turn.
        if let modelChoice, conversation.turns.last?.model == modelChoice.rawValue {
            defaults.removeObject(forKey: modelKey(conversation.id))
            self.modelChoice = nil
        }
        messages = conversation.messages
        conversations.removeAll { $0.id == conversation.id }
        if conversation.belongsInChatHistory && matchesMode(conversation.summary) {
            conversations.insert(conversation.summary, at: 0)
        }
    }

    private func refreshAndObserve(client: any AgentConversing, conversationID: String, expectedGeneration: UUID) async {
        do {
            try await refreshConversation(client: client, conversationID: conversationID, expectedGeneration: expectedGeneration)
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            startObservingIfNeeded(client: client)
        } catch {
            guard generation == expectedGeneration, !Task.isCancelled else { return }
            if self.error == nil { self.error = normalized(error) }
        }
    }

    private func refreshConversation(client: any AgentConversing, conversationID: String, expectedGeneration: UUID) async throws {
        let refreshed = try await client.getConversation(id: conversationID)
        guard generation == expectedGeneration, !Task.isCancelled, let current = currentConversation,
              current.id == conversationID, refreshed.id == conversationID,
              refreshed.revision >= minimumRevision else { return }
        let messagesWereAdded = refreshed.messages.count > current.messages.count
        applyConversation(refreshed)
        if supportsMemories, messagesWereAdded {
            Task { [weak self] in
                guard let updated = try? await client.listMemories(),
                      let self, self.generation == expectedGeneration,
                      self.currentConversation?.messages.count == refreshed.messages.count else { return }
                self.memories = updated
            }
        }
    }

    private func startObservingIfNeeded(client: any AgentConversing) {
        guard observationTask == nil, pendingDeviceCall == nil, let conversation = currentConversation,
              conversation.activeTurnID != nil || (conversation.queueBlockedByTurnID == nil && !queuedTurns.isEmpty) else { return }
        let expectedGeneration = generation
        let conversationID = conversation.id
        isObserving = true
        observationTask = Task { [weak self, client] in
            guard let self else { return }
            defer {
                if self.generation == expectedGeneration {
                    self.isObserving = false
                    self.observationTask = nil
                }
            }
            var handoffDelay: UInt64 = 100
            do {
                while self.generation == expectedGeneration, !Task.isCancelled, let current = self.currentConversation {
                    if self.pendingDeviceCall != nil { break }
                    if let activeTurnID = current.activeTurnID {
                        _ = try await client.observeTurn(conversationID: conversationID, turnID: activeTurnID)
                        handoffDelay = 100
                    } else if current.queueBlockedByTurnID == nil && current.turns.contains(where: { $0.status == .queued }) {
                        try await Task.sleep(for: .milliseconds(handoffDelay))
                        handoffDelay = min(handoffDelay * 2, 2_000)
                    } else {
                        break
                    }
                    guard self.generation == expectedGeneration, !Task.isCancelled else { return }
                    try await self.refreshConversation(client: client, conversationID: conversationID, expectedGeneration: expectedGeneration)
                    if let activeTurnID = current.activeTurnID, self.currentConversation?.activeTurnID == activeTurnID {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
            } catch {
                guard self.generation == expectedGeneration, !Task.isCancelled else { return }
                if self.error == nil { self.error = self.normalized(error) }
            }
        }
    }

    private func selectedConversationID(from summaries: [ConversationSummary]) -> String? {
        let saved = defaults.string(forKey: selectionKey())
        if let saved, summaries.contains(where: { $0.id == saved }) { return saved }
        return summaries.first(where: { $0.reviewDate == nil })?.id
    }

    private func persistSelection(_ id: String) { defaults.set(id, forKey: selectionKey()) }

    private func selectionKey() -> String {
        "analysis.chat.last." + Data(serviceScope().utf8).base64EncodedString()
    }

    private func replaceMemory(_ memory: UserMemory) {
        if let index = memories.firstIndex(where: { $0.id == memory.id }) { memories[index] = memory }
        else { memories.append(memory) }
    }

    private func normalized(_ error: Error) -> AgentClientError {
        (error as? AgentClientError) ?? .invalidResponse
    }
}
