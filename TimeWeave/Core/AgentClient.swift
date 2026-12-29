import Foundation

struct AccountSession: Codable, Equatable, Sendable {
    let accountID: String
    let username: String
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id", username, accessToken = "access_token"
    }

    var isValid: Bool {
        Self.validUsername(username) && username == username.lowercased() && accountID == "user_" + username &&
            accessToken.utf8.count == 43 && accessToken.allSatisfy(Self.isIdentifierCharacter)
    }

    fileprivate static func validUsername(_ name: String) -> Bool {
        (3...32).contains(name.utf8.count) && name.allSatisfy(isIdentifierCharacter)
    }

    static func validAccountID(_ id: String) -> Bool {
        if id == "remote" { return true } // Existing paired devices keep their original account.
        guard id.hasPrefix("user_"), id == id.lowercased() else { return false }
        return validUsername(String(id.dropFirst("user_".count)))
    }

    private static func isIdentifierCharacter(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber || c == "_" || c == "-")
    }
}

struct RemoteLedger: Sendable, Equatable {
    let accountID: String
    let revision: Int
    let ledger: TimeLedger?
}

extension RemoteLedger: Decodable {
    private enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", accountID = "account_id", revision, ledger
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try values.decode(String.self, forKey: .accountID)
        revision = try values.decode(Int.self, forKey: .revision)
        // The server explicitly sends null for an empty account. A missing field is a protocol error.
        ledger = try values.decode(TimeLedger?.self, forKey: .ledger)
        guard try values.decode(Int.self, forKey: .schemaVersion) == 1,
              AccountSession.validAccountID(accountID), revision >= 0, (revision == 0) == (ledger == nil),
              ledger?.activeTimerStart == nil else { throw AgentClientError.invalidResponse }
        try ledger?.validate()
    }
}

protocol LedgerServing: Sendable {
    func fetchLedger() async throws -> RemoteLedger
    func uploadLedger(_ ledger: TimeLedger, accountID: String, baseRevision: Int) async throws -> Int
}

struct AnalysisResponse: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let runID: String
    let answer: String
    enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", runID = "run_id", answer }
}

struct AgentCapabilities: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let conversations: Bool
    let memories: Bool
    let analysisEntries: Bool?
    var dailyReviews: Bool? = nil
    var conversationManagement: Bool? = nil
    var assistantChat: Bool? = nil
    var shoppingVision: Bool? = nil
    var assistantModels: [String]? = nil
    var webSearch: Bool? = nil
    var deviceTools: Bool? = nil
    var pageObservation: Bool? = nil
    var pageVision: Bool? = nil
    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", conversations, memories, analysisEntries = "analysis_entries"
        case dailyReviews = "daily_reviews", conversationManagement = "conversation_management"
        case shoppingVision = "shopping_vision"
        case assistantModels = "assistant_models", assistantChat = "assistant_chat", webSearch = "web_search", deviceTools = "device_tools"
        case pageObservation = "page_observation", pageVision = "page_vision"
    }
}

struct ConversationSummary: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let updatedAt: String
    var pinned: Bool? = nil
    var reviewDate: String? = nil
    var assistantChat: Bool? = nil
    enum CodingKeys: String, CodingKey { case id = "conversation_id", title, updatedAt = "updated_at", pinned, reviewDate = "review_date", assistantChat = "assistant_chat" }
}

enum ChatMessageRole: String, Codable, Equatable, Sendable { case user, assistant }

struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let turnID: String
    let role: ChatMessageRole
    let text: String
    let createdAt: String
    enum CodingKeys: String, CodingKey { case id, turnID = "turn_id", role, text, createdAt = "created_at" }
}

enum ConversationTurnStatus: String, Codable, Equatable, Sendable {
    case queued, steered, accepted, running, completed, paused
    case needsAttention = "needs_attention"
    case cancelled
    var isTerminal: Bool { self == .completed || self == .paused || self == .needsAttention || self == .cancelled || self == .steered }
}

struct ConversationInputReceipt: Decodable, Equatable, Sendable {
    enum Disposition: String, Decodable, Sendable { case queued, started, steered }

    let schemaVersion: Int
    let messageID: String
    let disposition: Disposition
    let turnID: String
    let conversationRevision: UInt64

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", messageID = "message_id", disposition
        case turnID = "turn_id", conversationRevision = "conversation_revision"
    }
}

struct ConversationSteeringInput: Codable, Equatable, Sendable {
    let messageID: String
    let question: String
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case messageID = "message_id", question, createdAt = "created_at"
    }
}

enum UserMemoryKind: String, Codable, Equatable, Sendable { case goal, preference, constraint }
enum UserMemoryStatus: String, Codable, Equatable, Sendable { case proposed, active, rejected, deleted }
enum UserMemorySensitivity: String, Codable, Equatable, Sendable { case normal, sensitive }

struct MemoryChange: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: UserMemoryKind
    let text: String
    let status: UserMemoryStatus
    let sensitivity: UserMemorySensitivity
    enum CodingKeys: String, CodingKey { case id = "memory_id", kind, text, status, sensitivity }
}

struct ConversationTurn: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let conversationID: String
    let messageID: String
    let threadID: String
    let question: String
    let periodDays: Int
    let action: AssistantProposal?
    let deviceTools: [String]?
    let deviceCall: DeviceCall?
    let deviceSteps: [DeviceStep]
    let deviceOutcome: String?

    var needsInteraction: Bool { status == .running && deviceCall != nil }

    let model: String?
    let webSearch: Bool?
    let timezone: String?
    let status: ConversationTurnStatus
    let runID: String?
    let answer: String?
    let errorCode: String?
    let errorMessage: String?
    let retryable: Bool?
    let memoryChanges: [MemoryChange]
    let steeredInputs: [ConversationSteeringInput]
    let targetTurnID: String?
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id = "turn_id", conversationID = "conversation_id", messageID = "message_id", threadID = "thread_id"
        case action, timezone, model, webSearch = "web_search"
        case deviceTools = "device_tools", deviceCall = "device_call", deviceSteps = "device_steps", deviceOutcome = "device_outcome"
        case question, periodDays = "period_days", status, runID = "run_id", answer
        case errorCode = "error_code", errorMessage = "error_message", retryable
        case steeredInputs = "steered_inputs", targetTurnID = "target_turn_id"
        case memoryChanges = "memory_changes", createdAt = "created_at", updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        conversationID = try values.decode(String.self, forKey: .conversationID)
        messageID = try values.decode(String.self, forKey: .messageID)
        threadID = try values.decode(String.self, forKey: .threadID)
        question = try values.decode(String.self, forKey: .question)
        periodDays = try values.decode(Int.self, forKey: .periodDays)
        action = try? values.decode(AssistantProposal.self, forKey: .action)
        deviceTools = try values.decodeIfPresent([String].self, forKey: .deviceTools)
        deviceSteps = try values.decodeIfPresent([DeviceStep].self, forKey: .deviceSteps) ?? []
        deviceOutcome = try values.decodeIfPresent(String.self, forKey: .deviceOutcome)
        model = try values.decodeIfPresent(String.self, forKey: .model)
        webSearch = try values.decodeIfPresent(Bool.self, forKey: .webSearch)
        timezone = try values.decodeIfPresent(String.self, forKey: .timezone)
        status = try values.decode(ConversationTurnStatus.self, forKey: .status)
        if let call = try values.decodeIfPresent(DeviceCall.self, forKey: .deviceCall) {
            guard periodDays == 0, webSearch != true, status == .running, action == nil,
                  deviceTools?.contains(call.name) == true, !call.id.isEmpty,
                  !deviceSteps.contains(where: { $0.id == call.id }) else { throw AgentClientError.invalidResponse }
            deviceCall = call
        } else { deviceCall = nil }
        runID = try values.decodeIfPresent(String.self, forKey: .runID)
        answer = try values.decodeIfPresent(String.self, forKey: .answer)
        errorCode = try values.decodeIfPresent(String.self, forKey: .errorCode)
        errorMessage = try values.decodeIfPresent(String.self, forKey: .errorMessage)
        retryable = try values.decodeIfPresent(Bool.self, forKey: .retryable)
        memoryChanges = try values.decodeIfPresent([MemoryChange].self, forKey: .memoryChanges) ?? []
        steeredInputs = try values.decodeIfPresent([ConversationSteeringInput].self, forKey: .steeredInputs) ?? []
        targetTurnID = try values.decodeIfPresent(String.self, forKey: .targetTurnID)
        createdAt = try values.decode(String.self, forKey: .createdAt)
        updatedAt = try values.decode(String.self, forKey: .updatedAt)
    }
}

struct Conversation: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let pinned: Bool
    let reviewDate: String?
    let principalID: String
    let title: String
    let revision: UInt64
    let messages: [ChatMessage]
    let turns: [ConversationTurn]
    let activeTurnID: String?
    let queueBlockedByTurnID: String?
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case pinned, reviewDate = "review_date"
        case id = "conversation_id", principalID = "principal_id", title, revision, messages, turns
        case activeTurnID = "active_turn_id", queueBlockedByTurnID = "queue_blocked_by_turn_id"
        case createdAt = "created_at", updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        pinned = try values.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        reviewDate = try values.decodeIfPresent(String.self, forKey: .reviewDate)
        principalID = try values.decode(String.self, forKey: .principalID)
        title = try values.decode(String.self, forKey: .title)
        revision = try values.decode(UInt64.self, forKey: .revision)
        messages = try values.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        turns = try values.decodeIfPresent([ConversationTurn].self, forKey: .turns) ?? []
        activeTurnID = try values.decodeIfPresent(String.self, forKey: .activeTurnID)
        queueBlockedByTurnID = try values.decodeIfPresent(String.self, forKey: .queueBlockedByTurnID)
        createdAt = try values.decode(String.self, forKey: .createdAt)
        updatedAt = try values.decode(String.self, forKey: .updatedAt)
    }
}

struct UserMemory: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let kind: UserMemoryKind
    let text: String
    let status: UserMemoryStatus
    let sensitivity: UserMemorySensitivity
    let origin: String
    let sourceConversationID: String
    let sourceMessageID: String
    let createdAt: String
    let updatedAt: String
    let lastConfirmedAt: String?
    enum CodingKeys: String, CodingKey {
        case id = "memory_id", kind, text, status, sensitivity, origin
        case sourceConversationID = "source_conversation_id", sourceMessageID = "source_message_id"
        case createdAt = "created_at", updatedAt = "updated_at", lastConfirmedAt = "last_confirmed_at"
    }
}

struct MemoryPreferences: Codable, Equatable, Sendable {
    let proactiveEnabled: Bool
    enum CodingKeys: String, CodingKey { case proactiveEnabled = "proactive_enabled" }
}

protocol AgentAnalyzing: Sendable {
    func analyze(question: String, snapshot: AnalysisSnapshot) async throws -> AnalysisResponse
}

protocol AgentConversing: Sendable {
    func capabilities() async throws -> AgentCapabilities
    func listConversations() async throws -> [ConversationSummary]
    func searchConversations(query: String) async throws -> [ConversationSummary]
    func updateConversation(id: String, title: String?, pinned: Bool?) async throws -> Conversation
    func createConversation() async throws -> Conversation
    func getConversation(id: String) async throws -> Conversation
    func deleteConversation(id: String, deleteMemories: Bool) async throws
    func submitAssistant(conversationID: String, input: AssistantInput) async throws -> ConversationInputReceipt
    func submitMessage(conversationID: String, messageID: String, question: String, periodDays: Int, snapshot: AnalysisSnapshot?) async throws -> ConversationInputReceipt
    func steerQueuedTurn(conversationID: String, messageID: String, expectedTurnID: String) async throws -> ConversationInputReceipt
    func submitDeviceResult(conversationID: String, turnID: String, result: DeviceResult) async throws
    func observeTurn(conversationID: String, turnID: String) async throws -> ConversationTurn
    func cancelTurn(conversationID: String, turnID: String) async throws -> ConversationTurn
    func listMemories() async throws -> [UserMemory]
    func confirmMemory(id: String) async throws -> UserMemory
    func rejectMemory(id: String) async throws -> UserMemory
    func deleteMemory(id: String) async throws
    func editMemory(id: String, kind: UserMemoryKind, text: String) async throws -> UserMemory
    func clearMemories() async throws
    func memoryPreferences() async throws -> MemoryPreferences
    func setProactiveMemory(_ enabled: Bool) async throws -> MemoryPreferences
}

enum AgentClientError: LocalizedError, Equatable, Sendable {
    case configuration(String)
    case transport(URLError.Code)
    case invalidResponse
    case server(code: String, message: String, retryable: Bool, runID: String?)

    var errorDescription: String? {
        switch self {
        case .configuration(let message): return message
        case .transport(.timedOut): return "远端请求超时，请重试。"
        case .transport: return "未连接到远端服务，请检查服务地址、网络及服务状态。"
        case .invalidResponse: return "远端服务返回的数据无效，请检查服务版本后重试。"
        case .server(_, let message, _, _): return message
        }
    }
    var retryable: Bool {
        if case .configuration = self { return false }
        if case .server(_, _, let retryable, _) = self { return retryable }
        return true
    }
    var runID: String? {
        if case .server(_, _, _, let runID) = self { return runID }
        return nil
    }
}

struct AgentClient: AgentAnalyzing, AgentConversing {
    static let analysisSession = URLSession(configuration: .ephemeral)
    let session: URLSession
    let baseURL: URL
    let accessToken: String?
    init(session: URLSession = analysisSession, baseURL: URL, accessToken: String? = nil) {
        self.session = session
        self.baseURL = baseURL
        self.accessToken = accessToken
    }

    func analyze(question: String, snapshot: AnalysisSnapshot) async throws -> AnalysisResponse {
        struct Request: Encodable {
            let schema_version = 1
            let question: String
            let snapshot: AnalysisSnapshot
        }
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/analysis"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let accessToken { request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = 35
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpBody = try JSONEncoder().encode(Request(question: question, snapshot: snapshot))
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: RejectAnalysisRedirects()) }
        catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AgentClientError.transport(error.code)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, data.count <= 4 * 1024 * 1024 else { throw AgentClientError.invalidResponse }
        let decoder = JSONDecoder()
        if http.statusCode == 200 {
            guard let result = try? decoder.decode(AnalysisResponse.self, from: data), result.schemaVersion == 1,
                  !result.runID.isEmpty, !result.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AgentClientError.invalidResponse
            }
            return result
        }
        struct Failure: Decodable {
            struct Detail: Decodable { let code: String; let message: String; let retryable: Bool }
            let schema_version: Int
            let run_id: String?
            let error: Detail
        }
        guard let failure = try? decoder.decode(Failure.self, from: data), failure.schema_version == 1,
              !failure.error.message.isEmpty else { throw AgentClientError.invalidResponse }
        throw AgentClientError.server(code: failure.error.code, message: failure.error.message, retryable: failure.error.retryable, runID: failure.run_id)
    }

    func capabilities() async throws -> AgentCapabilities {
        try await getJSON(path: ["v1", "capabilities"], as: AgentCapabilities.self)
    }

    func compareShopping(_ input: ShoppingUpload) async throws -> ShoppingComparison {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let response = try await requestJSON(path: ["v1", "shopping-comparisons"], method: "POST",
                                             body: encoder.encode(input), expectedStatus: [200], as: ShoppingComparison.self)
        guard response.quotes != nil else { throw AgentClientError.invalidResponse }
        return response
    }

    /// One explicit review of the exact preview selected by the owner. No
    /// conversation, ledger, OCR transcript, tool definitions or automatic retry.
    func reviewPage(goal: String, scan: PageScan) async throws -> PageObservation {
        struct Request: Encodable {
            let schema_version = 1
            let goal: String
            let image_base64: Data
        }
        struct Response: Decodable {
            let schema_version: Int
            let state: PageState
            let summary: String
            let lines: [PageLine]
        }
        let question = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scan.observation.canRequestVision, let jpeg = scan.jpeg,
              jpeg.starts(with: [0xff, 0xd8]), jpeg.count <= 2 * 1024 * 1024,
              (1...200).contains(question.unicodeScalars.count), !question.utf8.contains(0),
              !PageObservation.sensitive(question) else {
            throw AgentClientError.configuration("此页面或问题不适合云端复核。")
        }
        try Task.checkCancellation()
        let response = try await requestJSON(path: ["v1", "page-observations"], method: "POST",
            body: JSONEncoder().encode(Request(goal: question, image_base64: jpeg)),
            expectedStatus: [200], as: Response.self)
        guard response.schema_version == 1, response.summary.unicodeScalars.count <= 500,
              !response.summary.utf8.contains(0), response.lines.count <= 80,
              response.lines.allSatisfy(\.valid) else { throw AgentClientError.invalidResponse }
        if response.state != .ready {
            guard response.lines.isEmpty else { throw AgentClientError.invalidResponse }
            return PageObservation(state: response.state, summary: "", lines: [])
        }
        guard !response.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !response.lines.isEmpty
        else { throw AgentClientError.invalidResponse }
        let result = PageObservation(state: response.state, summary: response.summary, lines: response.lines)
        if result.containsSensitiveInfo {
            return PageObservation(state: .blocked, summary: "", lines: [])
        }
        return result
    }

    func redeemDevicePairing(code: String) async throws -> String {
        struct Request: Encodable {
            let schema_version = 1
            let code: String
        }
        struct Result: Decodable {
            let schema_version: Int
            let access_token: String
        }
        let result = try await requestJSON(path: ["v1", "device-pairings", "redeem"], method: "POST",
                                           body: JSONEncoder().encode(Request(code: code)), expectedStatus: [200], as: Result.self)
        guard result.schema_version == 1 else { throw AgentClientError.invalidResponse }
        return result.access_token
    }

    func dailyReviewSettings() async throws -> DailyReviewSettings {
        try requireRemoteService()
        return try await getJSON(path: ["v1", "daily-review"], as: DailyReviewSettings.self)
    }

    func saveDailyReviewSettings(_ value: DailyReviewSettings) async throws -> DailyReviewSettings {
        try requireRemoteService()
        return try await requestJSON(path: ["v1", "daily-review"], method: "PUT", body: JSONEncoder().encode(value),
                                     expectedStatus: [200], as: DailyReviewSettings.self)
    }

    func dailyReviewHistory() async throws -> [DailyReview] {
        struct Result: Decodable { let reviews: [DailyReview] }
        try requireRemoteService()
        return try await getJSON(path: ["v1", "daily-review", "history"], as: Result.self).reviews
    }

    func runDailyReview(_ settings: DailyReviewSettings) async throws -> DailyReview {
        struct Request: Encodable {
            let expected_settings: DailyReviewSettings
            let timezone: String
        }
        try requireRemoteService()
        return try await requestJSON(path: ["v1", "daily-review", "run"], method: "POST",
                                     body: JSONEncoder().encode(Request(expected_settings: settings, timezone: TimeZone.current.identifier)),
                                     expectedStatus: [200], as: DailyReview.self)
    }

    private struct ConversationList: Decodable {
        let schemaVersion: Int
        let conversations: [ConversationSummary]
        enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", conversations }
    }

    func listConversations() async throws -> [ConversationSummary] {
        let result = try await getJSON(path: ["v1", "conversations"], as: ConversationList.self)
        guard result.schemaVersion == 1 else { throw AgentClientError.invalidResponse }
        return result.conversations
    }

    func searchConversations(query: String) async throws -> [ConversationSummary] {
        let result = try await requestJSON(path: ["v1", "conversation-search"], method: "POST",
                                           body: JSONEncoder().encode(["query": query]),
                                           expectedStatus: [200], as: ConversationList.self)
        guard result.schemaVersion == 1 else { throw AgentClientError.invalidResponse }
        return result.conversations
    }

    func updateConversation(id: String, title: String?, pinned: Bool?) async throws -> Conversation {
        struct Patch: Encodable { let title: String?; let pinned: Bool? }
        let updated = try await requestJSON(path: ["v1", "conversations", id], method: "PATCH",
                                            body: JSONEncoder().encode(Patch(title: title, pinned: pinned)),
                                            expectedStatus: [200], as: Conversation.self)
        guard updated.id == id else { throw AgentClientError.invalidResponse }
        return updated
    }

    func createConversation() async throws -> Conversation {
        try await requestJSON(path: ["v1", "conversations"], method: "POST", body: Data("{}".utf8), expectedStatus: [201], as: Conversation.self)
    }

    func getConversation(id: String) async throws -> Conversation {
        guard !id.isEmpty else { throw AgentClientError.invalidResponse }
        return try await getJSON(path: ["v1", "conversations", id], as: Conversation.self)
    }

    func deleteConversation(id: String, deleteMemories: Bool) async throws {
        var components = URLComponents(url: endpoint(["v1", "conversations", id]), resolvingAgainstBaseURL: false)!
        if deleteMemories { components.queryItems = [URLQueryItem(name: "delete_memories", value: "true")] }
        try await requestEmpty(url: components.url!, method: "DELETE", expectedStatus: [204])
    }

    func submitAssistant(conversationID: String, input: AssistantInput) async throws -> ConversationInputReceipt {
        try await submitInput(path: ["v1", "conversations", conversationID, "inputs"],
                              body: JSONEncoder().encode(input), messageID: input.messageID)
    }

    func submitMessage(conversationID: String, messageID: String, question: String, periodDays: Int, snapshot: AnalysisSnapshot?) async throws -> ConversationInputReceipt {
        struct Request: Encodable {
            let schemaVersion = 1
            let messageID: String
            let question: String
            let periodDays: Int
            let snapshot: AnalysisSnapshot?
            enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", messageID = "message_id", question, periodDays = "period_days", snapshot }
        }
        let body = try JSONEncoder().encode(Request(messageID: messageID, question: question, periodDays: periodDays, snapshot: snapshot))
        return try await submitInput(path: ["v1", "conversations", conversationID, "inputs"], body: body, messageID: messageID)
    }

    func steerQueuedTurn(conversationID: String, messageID: String, expectedTurnID: String) async throws -> ConversationInputReceipt {
        struct Request: Encodable {
            let schemaVersion = 1
            let expectedTurnID: String
            enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", expectedTurnID = "expected_turn_id" }
        }
        let body = try JSONEncoder().encode(Request(expectedTurnID: expectedTurnID))
        return try await submitInput(path: ["v1", "conversations", conversationID, "inputs", messageID, "steer"], body: body, messageID: messageID)
    }

    private func submitInput(path: [String], body: Data, messageID: String) async throws -> ConversationInputReceipt {
        let receipt = try await requestJSON(path: path, method: "POST", body: body, expectedStatus: [202], as: ConversationInputReceipt.self)
        guard receipt.schemaVersion == 1, receipt.messageID == messageID, !receipt.turnID.isEmpty else {
            throw AgentClientError.invalidResponse
        }
        return receipt
    }

    func submitDeviceResult(conversationID: String, turnID: String, result: DeviceResult) async throws {
        guard !result.callID.isEmpty, result.output.unicodeScalars.count <= 12_000 else {
            throw AgentClientError.configuration("这次手机结果无法回传，请核对内容。")
        }
        let url = endpoint(["v1", "conversations", conversationID, "turns", turnID, "device-results"])
        try await requestEmpty(url: url, method: "POST", body: JSONEncoder().encode(result), expectedStatus: [204])
    }

    func observeTurn(conversationID: String, turnID: String) async throws -> ConversationTurn {
        do {
            return try await streamTurn(conversationID: conversationID, turnID: turnID)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return try await pollTurn(conversationID: conversationID, turnID: turnID)
        }
    }

    private func streamTurn(conversationID: String, turnID: String) async throws -> ConversationTurn {
        var request = URLRequest(url: endpoint(["v1", "conversations", conversationID, "turns", turnID, "events"]))
        request.httpMethod = "GET"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let accessToken { request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = 35
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: RejectAnalysisRedirects())
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AgentClientError.transport(error.code)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/event-stream") == true else {
            throw AgentClientError.invalidResponse
        }

        var decoder = TurnEventStreamDecoder()
        var lineBytes: [UInt8] = []
        for try await byte in bytes {
            try Task.checkCancellation()
            if byte == 0x0A {
                if lineBytes.last == 0x0D { lineBytes.removeLast() }
                let line = String(decoding: lineBytes, as: UTF8.self)
                lineBytes.removeAll(keepingCapacity: true)
                if let turn = try decoder.consume(line: line) {
                    try validate(turn: turn)
                    if turn.status.isTerminal || turn.needsInteraction { return turn }
                }
            } else {
                lineBytes.append(byte)
                if lineBytes.count > 4 * 1024 * 1024 {
                    throw AgentClientError.invalidResponse
                }
            }
        }
        if !lineBytes.isEmpty {
            if lineBytes.last == 0x0D { lineBytes.removeLast() }
            if let turn = try decoder.consume(line: String(decoding: lineBytes, as: UTF8.self)) {
                try validate(turn: turn)
                if turn.status.isTerminal || turn.needsInteraction { return turn }
            }
        }
        if let turn = try decoder.finish() {
            try validate(turn: turn)
            if turn.status.isTerminal || turn.needsInteraction {
                return turn
            }
        }
        throw AgentClientError.invalidResponse
    }

    private func pollTurn(conversationID: String, turnID: String) async throws -> ConversationTurn {
        var attempt = 0
        while true {
            if attempt > 0 {
                let milliseconds = min(2_000, 200 * (1 << min(attempt - 1, 3)))
                try await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
            }
            try Task.checkCancellation()
            let turn = try await getJSON(path: ["v1", "conversations", conversationID, "turns", turnID], as: ConversationTurn.self)
            try validate(turn: turn)
            if turn.status.isTerminal || turn.needsInteraction { return turn }
            attempt += 1
        }
    }

    func cancelTurn(conversationID: String, turnID: String) async throws -> ConversationTurn {
        try await requestJSON(path: ["v1", "conversations", conversationID, "turns", turnID, "cancel"], method: "POST", body: Data("{}".utf8), expectedStatus: [200], as: ConversationTurn.self)
    }

    func listMemories() async throws -> [UserMemory] {
        struct Result: Decodable { let schemaVersion: Int; let memories: [UserMemory]; enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", memories } }
        let result = try await getJSON(path: ["v1", "memories"], as: Result.self)
        guard result.schemaVersion == 1 else { throw AgentClientError.invalidResponse }
        return result.memories
    }

    func confirmMemory(id: String) async throws -> UserMemory {
        try await memoryAction(id: id, action: "confirm")
    }

    func rejectMemory(id: String) async throws -> UserMemory {
        try await memoryAction(id: id, action: "reject")
    }

    func deleteMemory(id: String) async throws {
        try await requestEmpty(url: endpoint(["v1", "memories", id]), method: "DELETE", expectedStatus: [204])
    }

    func editMemory(id: String, kind: UserMemoryKind, text: String) async throws -> UserMemory {
        struct Request: Encodable { let kind: UserMemoryKind; let text: String }
        return try await requestJSON(path: ["v1", "memories", id], method: "PATCH", body: JSONEncoder().encode(Request(kind: kind, text: text)), expectedStatus: [200], as: UserMemory.self)
    }

    func clearMemories() async throws {
        try await requestEmpty(url: endpoint(["v1", "memories"]), method: "DELETE", expectedStatus: [204])
    }

    func memoryPreferences() async throws -> MemoryPreferences {
        try await getJSON(path: ["v1", "memory-settings"], as: MemoryPreferences.self)
    }

    func setProactiveMemory(_ enabled: Bool) async throws -> MemoryPreferences {
        struct Request: Encodable { let proactive_enabled: Bool }
        return try await requestJSON(path: ["v1", "memory-settings"], method: "PUT", body: JSONEncoder().encode(Request(proactive_enabled: enabled)), expectedStatus: [200], as: MemoryPreferences.self)
    }

    private func memoryAction(id: String, action: String) async throws -> UserMemory {
        try await requestJSON(path: ["v1", "memories", id, action], method: "POST", body: Data("{}".utf8), expectedStatus: [200], as: UserMemory.self)
    }

    private func validate(turn: ConversationTurn) throws {
        guard !turn.id.isEmpty, !turn.conversationID.isEmpty, !turn.messageID.isEmpty else { throw AgentClientError.invalidResponse }
        if turn.status == .completed {
            guard let answer = turn.answer?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty,
                  let runID = turn.runID, !runID.isEmpty else { throw AgentClientError.invalidResponse }
        }
    }

    private func getJSON<T: Decodable & Sendable>(path: [String], as type: T.Type) async throws -> T {
        try await requestJSON(path: path, method: "GET", body: nil, expectedStatus: [200], as: type)
    }

    private func requestJSON<T: Decodable & Sendable>(path: [String], method: String, body: Data?, expectedStatus: Set<Int>, as type: T.Type) async throws -> T {
        let (data, response) = try await perform(url: endpoint(path), method: method, body: body)
        guard expectedStatus.contains(response.statusCode) else { throw try decodeServerError(data: data) }
        guard let value = try? JSONDecoder().decode(type, from: data) else { throw AgentClientError.invalidResponse }
        return value
    }

    private func requestEmpty(url: URL, method: String, body: Data? = nil, expectedStatus: Set<Int>) async throws {
        let (data, response) = try await perform(url: url, method: method, body: body)
        guard expectedStatus.contains(response.statusCode) else { throw try decodeServerError(data: data) }
    }

    private func perform(url: URL, method: String, body: Data?) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let accessToken { request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization") }
        request.timeoutInterval = 35
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpBody = body
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request, delegate: RejectAnalysisRedirects()) }
        catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw AgentClientError.transport(error.code)
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, data.count <= 4 * 1024 * 1024 else { throw AgentClientError.invalidResponse }
        return (data, http)
    }

    private func endpoint(_ components: [String]) -> URL {
        components.reduce(baseURL) { $0.appendingPathComponent($1) }
    }

    private func decodeServerError(data: Data) throws -> AgentClientError {
        struct Failure: Decodable {
            struct Detail: Decodable { let code: String; let message: String; let retryable: Bool }
            let schemaVersion: Int
            let runID: String?
            let error: Detail
            enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", runID = "run_id", error }
        }
        guard let failure = try? JSONDecoder().decode(Failure.self, from: data), failure.schemaVersion == 1,
              !failure.error.message.isEmpty else { return .invalidResponse }
        return .server(code: failure.error.code, message: failure.error.message, retryable: failure.error.retryable, runID: failure.runID)
    }
}

extension AgentClient: LedgerServing {
    func signIn(username: String, password: String, register: Bool) async throws -> AccountSession {
        struct Request: Encodable {
            let schema_version = 1
            let username: String
            let password: String
        }
        struct Response: Decodable {
            let schema_version: Int
            let account_id: String
            let username: String
            let access_token: String
        }
        try requireRemoteService(authenticated: register)
        guard AccountSession.validUsername(username), (10...128).contains(password.unicodeScalars.count) else {
            throw AgentClientError.configuration("用户名需为 3–32 位英文字母、数字、下划线或短横线，密码需为 10–128 个字符。")
        }
        // Login never transmits the previous account or device credential.
        let client = register ? self : AgentClient(session: session, baseURL: baseURL)
        let body = try JSONEncoder().encode(Request(username: username, password: password))
        let response = try await client.requestJSON(path: ["v1", "accounts", register ? "register" : "login"],
                                                    method: "POST", body: body, expectedStatus: [register ? 201 : 200], as: Response.self)
        let account = AccountSession(accountID: response.account_id, username: response.username, accessToken: response.access_token)
        guard response.schema_version == 1, account.username == username.lowercased(), account.isValid else {
            throw AgentClientError.invalidResponse
        }
        return account
    }

    func signOut() async throws {
        try requireRemoteService()
        // Expired and already-revoked sessions are also signed out.
        try await requestEmpty(url: endpoint(["v1", "accounts", "logout"]), method: "POST", body: Data("{}".utf8), expectedStatus: [204, 401])
    }

    func fetchLedger() async throws -> RemoteLedger {
        try requireRemoteService()
        return try await getJSON(path: ["v1", "ledger"], as: RemoteLedger.self)
    }

    func uploadLedger(_ ledger: TimeLedger, accountID: String, baseRevision: Int) async throws -> Int {
        struct Request: Encodable {
            let schema_version = 1
            let expected_account_id: String
            let base_revision: Int
            let ledger: TimeLedger
        }
        struct Receipt: Decodable {
            let schema_version: Int
            let account_id: String
            let revision: Int
        }
        try requireRemoteService()
        guard AccountSession.validAccountID(accountID), (0..<Int.max).contains(baseRevision) else {
            throw AgentClientError.configuration("账号或账本版本无效，已停止上传。")
        }
        var snapshot = ledger
        snapshot.activeTimerStart = nil
        try snapshot.validate()
        let body = try JSONEncoder().encode(Request(expected_account_id: accountID, base_revision: baseRevision, ledger: snapshot))
        guard body.count <= 3 * 1024 * 1024 else {
            throw AgentClientError.configuration("账本超过远端 3 MiB 上传限制，记录仍保留在本机。")
        }
        let receipt = try await requestJSON(path: ["v1", "ledger"], method: "PUT", body: body, expectedStatus: [200], as: Receipt.self)
        guard receipt.schema_version == 1, receipt.account_id == accountID, receipt.revision == baseRevision + 1 else {
            throw AgentClientError.invalidResponse
        }
        return receipt.revision
    }

    private func requireRemoteService(authenticated: Bool = true) throws {
        _ = try AnalysisEndpoint(address: baseURL.absoluteString)
        if authenticated && (accessToken ?? "").isEmpty {
            throw AgentClientError.configuration("请先登录账号或完成设备配对。")
        }
    }
}

private struct TurnEventStreamDecoder {
    private static let maxDataBytes = 4 * 1024 * 1024

    private var event: String?
    private var dataLines: [String] = []
    private var dataBytes = 0

    mutating func consume(line: String) throws -> ConversationTurn? {
        if line.isEmpty {
            return try dispatch()
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        let value: Substring
        if let separator = line.firstIndex(of: ":") {
            field = line[..<separator]
            let start = line.index(after: separator)
            value = line[start...].drop(while: { $0 == " " })
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data":
            let text = String(value)
            let additionalBytes = text.utf8.count + (dataLines.isEmpty ? 0 : 1)
            guard additionalBytes <= Self.maxDataBytes,
                  dataBytes <= Self.maxDataBytes - additionalBytes else {
                throw AgentClientError.invalidResponse
            }
            dataBytes += additionalBytes
            dataLines.append(text)
        default: break
        }
        return nil
    }

    mutating func finish() throws -> ConversationTurn? {
        try dispatch()
    }

    private mutating func dispatch() throws -> ConversationTurn? {
        defer {
            event = nil
            dataLines.removeAll(keepingCapacity: true)
            dataBytes = 0
        }
        guard event == nil || event == "turn" else { return nil }
        guard !dataLines.isEmpty else { return nil }
        let data = Data(dataLines.joined(separator: "\n").utf8)
        guard let turn = try? JSONDecoder().decode(ConversationTurn.self, from: data) else {
            throw AgentClientError.invalidResponse
        }
        return turn
    }
}

/// Never forward a user's analysis payload or credential to a redirect target.
final class RejectAnalysisRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
