import Foundation
import XCTest
@testable import TimeWeaveCore

final class AssistantSessionTests: XCTestCase {
    func testCalendarDefaultsToOneElapsedHourAcrossDaylightSavingChange() throws {
        let proposal = AssistantProposal(kind: "calendar", title: "出发", start: "2026-03-08T01:30:00-05:00",
                                         location: "火车站", alertMinutes: 0)
        let action = try XCTUnwrap(proposal.action)
        let parser = ISO8601DateFormatter()
        XCTAssertEqual(action, AssistantAction(kind: .calendar, title: "出发",
                                               start: parser.date(from: "2026-03-08T06:30:00Z"),
                                               end: parser.date(from: "2026-03-08T03:30:00-04:00"),
                                               location: "火车站", alertMinutes: 0))
    }

    func testCalendarPreservesExplicitEndFractionalSecondsAndOffset() throws {
        let json = #"{"kind":"calendar","title":"读书","start":"2026-12-24T09:30:00.250+08:00","end":"2026-12-24T02:00:00Z","alertMinutes":15}"#
        let proposal = try JSONDecoder().decode(AssistantProposal.self, from: Data(json.utf8))
        let action = try XCTUnwrap(proposal.action)
        let start = try XCTUnwrap(action.start)
        let end = try XCTUnwrap(action.end)
        XCTAssertEqual(end.timeIntervalSince(start), 1799.75, accuracy: 0.001)
        XCTAssertEqual(action.alertMinutes, 15)
    }

    func testCalendarNeverRepairsExplicitInvalidTimesOrAlertOffsets() {
        let start = "2026-12-24T09:30:00+08:00"
        for end in ["", "无效", "2026-12-24T01:30:00Z", "2026-12-24T01:29:59Z"] {
            XCTAssertNil(AssistantProposal(kind: "calendar", title: "会议", start: start, end: end).action, end)
        }
        for offset in [-1, 10_081] {
            XCTAssertNil(AssistantProposal(kind: "calendar", title: "会议", start: start, alertMinutes: offset).action)
        }
        XCTAssertNil(AssistantProposal(kind: "calendar", title: "会议", start: start,
                                       location: String(repeating: "地", count: 201)).action)
        for kind in ["calendar", "alarm", "reminder"] {
            XCTAssertNil(AssistantProposal(kind: kind, title: "会议").action, kind)
            XCTAssertNil(AssistantProposal(kind: kind, title: "会议", start: "明天").action, kind)
            XCTAssertNotNil(AssistantProposal(kind: kind, title: "会议", start: start).action, kind)
        }
    }

    func testOnlyKnownProposalsAndBoundedTimerDurationsAreAccepted() {
        XCTAssertNil(AssistantProposal(kind: "send", title: "发消息").action)
        XCTAssertNil(AssistantProposal(kind: "navigate", title: " \n ").action)
        XCTAssertNil(AssistantProposal(kind: "navigate", title: String(repeating: "站", count: 201)).action)
        XCTAssertEqual(AssistantProposal(kind: "navigate", title: "北京南站").action,
                       AssistantAction(kind: .navigate, title: "北京南站"))
        XCTAssertNil(AssistantProposal(kind: "timer", title: "专注").action)
        for seconds in [0, -1, 86_401, Int.max] {
            XCTAssertNil(AssistantProposal(kind: "timer", title: "专注", durationSeconds: seconds).action)
        }
        for seconds in [1, 86_400] {
            XCTAssertEqual(AssistantProposal(kind: "timer", title: "专注", durationSeconds: seconds).action,
                           AssistantAction(kind: .timer, title: "专注", durationSeconds: seconds))
        }
    }

    func testReplyKeepsMultilineTextAsADraftEvenWhenItContainsAnInstruction() {
        let text = "导航到北京南站\n" + String(repeating: "好", count: 1_992)
        XCTAssertEqual(text.count, 2_000)
        XCTAssertEqual(AssistantProposal(kind: "reply", title: text).action, AssistantAction(kind: .reply, title: text))
        XCTAssertNil(AssistantProposal(kind: "reply", title: text + "！").action)
    }

    func testSearchQueryCannotIntroduceASecondParameterOrFragment() throws {
        let query = "C++ #1 &q=京东? 50%/台"
        let url = try XCTUnwrap(AssistantSearchURL.web(query))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "https")
        XCTAssertEqual(parts.host, "www.bing.com")
        XCTAssertEqual(parts.path, "/search")
        XCTAssertEqual(parts.queryItems, [URLQueryItem(name: "q", value: query)])
        XCTAssertNil(parts.fragment)
        XCTAssertFalse(url.absoluteString.contains("+"))
    }

    func testQuoteCandidatesKeepOrderIgnoreBareNumbersAndRejectPartialMatches() {
        let text = "📱 256 GB ￥ 5,999.90 到手价：4999 ¥5,999.90 券后价 4550.5 实付:4000 补贴后3999"
        XCTAssertEqual(AssistantQuote.prices(in: text), ["5999.90", "4999", "4550.5", "4000", "3999"])
        XCTAssertEqual(AssistantQuote.prices(in: "2026 ¥0 ￥-10 ¥1.234 ¥12,34 ¥123456789 实付 9.99"), ["9.99"])
        let many = (1...10).map { "¥\($0)" }.joined(separator: "\n")
        XCTAssertEqual(AssistantQuote.prices(in: many), (1...8).map(String.init))
    }

    func testOnlyConfirmedPositiveQuotesWithSourcesAreRankedByDecimalValue() {
        for invalid in ["", "0.00", "-2", "1e3", "1.999", "1,000", "123456789"] {
            XCTAssertNil(AssistantQuote(source: "A", price: invalid).amount, invalid)
        }
        let cheaper = AssistantQuote(source: "甲", price: " 9.90 ", terms: "需领券")
        let expensive = AssistantQuote(source: "乙", price: "10.01")
        let unconfirmed = AssistantQuote(source: "丙", candidates: ["1.00"])
        let anonymous = AssistantQuote(source: "  ", price: "2")
        XCTAssertEqual(cheaper.amount, Decimal(990) / 100)
        XCTAssertEqual(AssistantQuote.ranked([expensive, anonymous, unconfirmed, cheaper]), [cheaper, expensive])
    }

    @MainActor
    func testModelChoiceFollowsConversationAndDefaultsToPlus() async throws {
        let client = try AssistantHistoryClient()
        let model = try makeModel(client: client)
        await model.load()
        XCTAssertEqual(model.assistantModels, [.flash, .plus, .max])
        XCTAssertEqual(model.selectedModel, .plus)
        model.chooseModel(.max)
        await model.selectConversation(id: "a")
        XCTAssertEqual(model.selectedModel, .plus)
        model.chooseModel(.flash)
        await model.selectConversation(id: "b")
        XCTAssertEqual(model.selectedModel, .plus)
        await model.selectConversation(id: "a")
        XCTAssertEqual(model.selectedModel, .flash)
        model.returnHome()
        XCTAssertEqual(model.selectedModel, .max)
        model.draft = "保留本轮型号"
        model.submit()
        for _ in 0..<200 where model.isSubmitting { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.selectedModel, .max)
        model.chooseModel(.flash)
        model.retry()
        for _ in 0..<200 where model.isSubmitting { try await Task.sleep(for: .milliseconds(5)) }
        let sent = await client.submissions
        XCTAssertEqual(sent.map(\.model), ["qwen4-max", "qwen4-max"])
        XCTAssertEqual(sent.first?.messageID, sent.last?.messageID)
        XCTAssertEqual(model.selectedModel, .flash)
    }

    @MainActor
    func testHomeAndHistoryDraftsStaySeparateWhenSwitchingAndDeleting() async throws {
        let model = try makeModel()
        await model.load()
        XCTAssertNil(model.currentConversation)
        XCTAssertEqual(model.conversations.map(\.id), ["a", "b"])
        model.draft = "首页未发送的文字"
        await model.selectConversation(id: "a")
        XCTAssertEqual(model.draft, "")
        model.draft = "A 的问题"
        await model.selectConversation(id: "b")
        XCTAssertEqual(model.draft, "")
        model.draft = "B 的问题"
        await model.newConversation()
        XCTAssertEqual(model.draft, "首页未发送的文字")
        await model.selectConversation(id: "a")
        XCTAssertEqual(model.draft, "A 的问题")
        try await model.deleteConversation(id: "a")
        XCTAssertNil(model.currentConversation)
        XCTAssertEqual(model.draft, "首页未发送的文字")
        XCTAssertEqual(model.conversations.map(\.id), ["b"])
        await model.selectConversation(id: "b")
        XCTAssertEqual(model.draft, "B 的问题")
    }

    @MainActor
    func testFailedFirstInputRetainsDraftWhenEmptyConversationIsNotInAssistantHistory() async throws {
        let model = try makeModel()
        await model.load()
        model.draft = "未提交成功的第一条问题"
        model.submit()
        for _ in 0..<200 where model.isSubmitting { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.error, .transport(.timedOut))
        model.cancelPolling()
        await model.load()
        XCTAssertNil(model.currentConversation)
        XCTAssertEqual(model.draft, "未提交成功的第一条问题")
        XCTAssertTrue(model.canSubmit)
    }

    @MainActor
    private func makeModel(client supplied: AssistantHistoryClient? = nil) throws -> AIChatViewModel {
        let client = try supplied ?? AssistantHistoryClient()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AssistantSessionTests." + UUID().uuidString))
        return AIChatViewModel(clientProvider: { client }, serviceScope: { "test" }, defaults: defaults, isAssistant: true) { _ in
            XCTFail("通用助手不应读取账本")
            throw AgentClientError.invalidResponse
        }
    }
}

private actor AssistantHistoryClient: AgentConversing, AgentAnalyzing {
    private var conversations: [Conversation]
    private(set) var submissions: [AssistantInput] = []

    init() throws {
        conversations = try [Self.conversation("a", days: 0), Self.conversation("b", days: 0), Self.conversation("time", days: 7)]
    }

    private static func conversation(_ id: String, days: Int? = nil) throws -> Conversation {
        let turn = days.map { days in
            #"{"turn_id":"t","conversation_id":"\#(id)","message_id":"m","thread_id":"th","question":"问题","period_days":\#(days),"status":"completed","created_at":"a","updated_at":"b"}"#
        } ?? ""
        let json = #"{"conversation_id":"\#(id)","principal_id":"test","title":"\#(id)","revision":1,"turns":[\#(turn)],"created_at":"a","updated_at":"b"}"#
        return try JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
    }

    func capabilities() async throws -> AgentCapabilities {
        AgentCapabilities(schemaVersion: 1, conversations: true, memories: true, analysisEntries: true, assistantChat: true,
                          assistantModels: ["qwen4-max", "qwen3.7-plus", "other", "qwen3.8-flash"])
    }

    func listConversations() async throws -> [ConversationSummary] { conversations.map(\.summary) }
    func getConversation(id: String) async throws -> Conversation {
        try XCTUnwrap(conversations.first { $0.id == id })
    }
    func deleteConversation(id: String, deleteMemories: Bool) async throws {
        conversations.removeAll { $0.id == id }
    }
    func createConversation() async throws -> Conversation {
        let created = try Self.conversation("empty")
        conversations.append(created)
        return created
    }
    func submitAssistant(conversationID: String, input: AssistantInput) async throws -> ConversationInputReceipt {
        submissions.append(input)
        throw AgentClientError.transport(.timedOut)
    }

    private func unexpected(_ method: String = #function) -> AgentClientError {
        XCTFail("意外调用 \(method)")
        return .invalidResponse
    }
    func analyze(question: String, snapshot: AnalysisSnapshot) async throws -> AnalysisResponse { throw unexpected() }
    func searchConversations(query: String) async throws -> [ConversationSummary] { throw unexpected() }
    func updateConversation(id: String, title: String?, pinned: Bool?) async throws -> Conversation { throw unexpected() }
    func submitMessage(conversationID: String, messageID: String, question: String, periodDays: Int, snapshot: AnalysisSnapshot?) async throws -> ConversationInputReceipt { throw unexpected() }
    func steerQueuedTurn(conversationID: String, messageID: String, expectedTurnID: String) async throws -> ConversationInputReceipt { throw unexpected() }
    func observeTurn(conversationID: String, turnID: String) async throws -> ConversationTurn { throw unexpected() }
    func cancelTurn(conversationID: String, turnID: String) async throws -> ConversationTurn { throw unexpected() }
    func listMemories() async throws -> [UserMemory] { throw unexpected() }
    func confirmMemory(id: String) async throws -> UserMemory { throw unexpected() }
    func rejectMemory(id: String) async throws -> UserMemory { throw unexpected() }
    func deleteMemory(id: String) async throws { throw unexpected() }
    func editMemory(id: String, kind: UserMemoryKind, text: String) async throws -> UserMemory { throw unexpected() }
    func clearMemories() async throws { throw unexpected() }
    func memoryPreferences() async throws -> MemoryPreferences { throw unexpected() }
    func setProactiveMemory(_ enabled: Bool) async throws -> MemoryPreferences { throw unexpected() }
}
