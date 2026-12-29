import XCTest
import Foundation
import Network
@testable import TimeWeaveCore

final class AgentClientTests: XCTestCase, @unchecked Sendable {
    @MainActor
    func testAssistantHomeAndSubmissionNeverReadLedgerOrMemories() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "paired")
        let model = AIChatViewModel(clientProvider: { client }, serviceScope: { "assistant-test" }, isAssistant: true) { _ in
            XCTFail("通用会话不得创建时间快照")
            throw AgentClientError.invalidResponse
        }
        StubURLProtocol.set { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer paired")
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/capabilities"):
                return (200, Data(#"{"schema_version":1,"conversations":true,"memories":true,"assistant_chat":true,"web_search":true}"#.utf8))
            case ("GET", "/v1/conversations"):
                return (200, Data(#"{"schema_version":1,"conversations":[{"conversation_id":"time","title":"原会话","updated_at":"x"},{"conversation_id":"other","title":"助手","updated_at":"x","assistant_chat":true}]}"#.utf8))
            case ("POST", "/v1/conversations"):
                XCTAssertEqual(try requestBodyData(request), Data("{}".utf8))
                return (201, Data(#"{"conversation_id":"c","title":"新对话","created_at":"x","updated_at":"x","revision":1,"principal_id":"remote"}"#.utf8))
            case ("POST", "/v1/conversations/c/inputs"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["schema_version","message_id","period_days","question","timezone","web_search"])
                XCTAssertEqual(body["period_days"] as? Int, 0)
                XCTAssertEqual(body["question"] as? String, "查看路线")
                XCTAssertEqual(body["timezone"] as? String, TimeZone.current.identifier)
                XCTAssertEqual(body["web_search"] as? Bool, true)
                let id = try XCTUnwrap(body["message_id"] as? String)
                return (202, Data(#"{"schema_version":1,"message_id":"\#(id)","disposition":"started","turn_id":"t","conversation_revision":2}"#.utf8))
            case ("GET", "/v1/conversations/c"):
                return (200, Data(#"{"conversation_id":"c","title":"路线","created_at":"x","updated_at":"x","revision":3,"principal_id":"remote","messages":[{"id":"m","turn_id":"t","role":"assistant","text":"请核对","created_at":"x"}],"turns":[{"turn_id":"t","conversation_id":"c","message_id":"q","thread_id":"thread","question":"查看路线","period_days":0,"status":"completed","created_at":"x","updated_at":"x","action":{"kind":"navigate","title":"北京南站"}}]}"#.utf8))
            default:
                XCTFail("通用会话意外发起请求")
                return (404, Data())
            }
        }
        await model.load()
        XCTAssertNil(model.currentConversation)
        XCTAssertEqual(model.conversations.map(\.id), ["other"])
        XCTAssertNil(model.selectedModel, "旧服务没有声明可选型号，应沿用原协议")
        XCTAssertTrue(model.supportsWebSearch)
        XCTAssertFalse(model.supportsMemories)
        model.draft = "查看路线"
        model.submit(webSearch: true)
        for _ in 0..<200 where model.messages.isEmpty && model.error == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.error)
        XCTAssertEqual(model.messages.last?.text, "请核对")
        XCTAssertEqual(model.currentConversation?.turns.first?.action?.action?.title, "北京南站")
        XCTAssertTrue(model.draft.isEmpty)
        model.returnHome()
        XCTAssertTrue(model.draft.isEmpty)
        XCTAssertTrue(model.messages.isEmpty)
    }

    @MainActor
    func testOldServiceDoesNotReceiveAssistantInputAsAnalysis() async {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "paired")
        let model = AIChatViewModel(clientProvider: { client }, serviceScope: { "legacy" }, isAssistant: true) { _ in
            XCTFail("旧版服务不应触发助手快照")
            throw AgentClientError.invalidResponse
        }
        StubURLProtocol.set { request in
            XCTAssertEqual(request.url?.path, "/v1/capabilities")
            return (200, Data(#"{"schema_version":1,"conversations":true,"memories":true,"analysis_entries":true}"#.utf8))
        }
        await model.load()
        model.draft = "帮我写一段话"
        XCTAssertFalse(model.canSubmit)
        XCTAssertNotNil(model.error)
        model.submit()
        XCTAssertFalse(model.isSubmitting)
    }

    func testRegisterLoginLogoutUseSeparateCredentialsAndPreservePassword() async throws {
        let token = String(repeating: "A", count: 43)
        let password = " 密码包含空格 12345 "
        let paired = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "paired")
        StubURLProtocol.set { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let auth = request.value(forHTTPHeaderField: "Authorization")
            if request.url?.path == "/v1/accounts/logout" {
                XCTAssertEqual(auth, "Bearer " + token)
                XCTAssertEqual(try requestBodyData(request), Data("{}".utf8))
                return (204, Data())
            }
            let register = request.url?.path == "/v1/accounts/register"
            if !register { XCTAssertEqual(request.url?.path, "/v1/accounts/login") }
            XCTAssertEqual(auth, register ? "Bearer paired" : nil)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["schema_version", "username", "password"])
            XCTAssertEqual(body["schema_version"] as? Int, 1)
            XCTAssertEqual((body["username"] as? String)?.lowercased(), "alice_01")
            XCTAssertEqual(body["password"] as? String, password)
            return (register ? 201 : 200, Data(#"{"schema_version":1,"account_id":"user_alice_01","username":"alice_01","access_token":"\#(token)"}"#.utf8))
        }
        let expected = AccountSession(accountID: "user_alice_01", username: "alice_01", accessToken: token)
        for register in [true, false] {
            let user = try await paired.signIn(username: "Alice_01", password: password, register: register)
            XCTAssertEqual(user, expected)
        }
        try await AgentClient(session: paired.session, baseURL: paired.baseURL, accessToken: token).signOut()
    }

    func testLoginRejectsMismatchedAccountAndInvalidTokenOrSchema() async throws {
        let token = String(repeating: "A", count: 43)
        for response in [
            #"{"schema_version":1,"account_id":"user_bob","username":"bob","access_token":"\#(token)"}"#,
            #"{"schema_version":1,"account_id":"remote","username":"alice","access_token":"\#(token)"}"#,
            #"{"schema_version":2,"account_id":"user_alice","username":"alice","access_token":"\#(token)"}"#,
            #"{"schema_version":1,"account_id":"user_alice","username":"alice","access_token":"missing"}"#
        ] {
            let client = client { _ in (200, Data(response.utf8)) }
            do {
                _ = try await client.signIn(username: "alice", password: "password 123", register: false)
                XCTFail("Accepted invalid account response")
            } catch let error as AgentClientError { XCTAssertEqual(error, .invalidResponse) }
        }
    }

    func testPrivateRequestsRejectLocalServicesAndRequireCredentialsBeforeUpload() async throws {
        let anonymous = client { _ in
            XCTFail("No password or ledger should have been sent")
            return (500, Data())
        }
        let local = AgentClient(session: anonymous.session, baseURL: URL(string: "https://localhost")!, accessToken: "paired")
        do {
            _ = try await local.signIn(username: "alice", password: "password 123", register: false)
            XCTFail("Accepted localhost")
        } catch let error as AgentClientError { XCTAssertFalse(error.retryable) }
        for client in [anonymous, local] {
            do {
                _ = try await client.uploadLedger(TimeLedger(), accountID: "remote", baseRevision: 0)
                XCTFail("Sent a ledger without an authenticated remote service")
            } catch let error as AgentClientError { XCTAssertFalse(error.retryable) }
        }
    }

    func testExpiredSessionCanStillSignOut() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "expired")
        StubURLProtocol.set { _ in (401, Data()) }
        try await client.signOut()
    }

    func testLedgerUploadPreservesEntriesAndNotesWithoutTransferringActiveTimer() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "session")
        var ledger = TimeLedger()
        let start = Date(timeIntervalSinceReferenceDate: 123.25)
        try ledger.saveEntry(TimeEntry(start: start, end: start.addingTimeInterval(45), note: "复盘", categoryID: ledger.categories[0].id))
        let expected = ledger
        let encoded = String(decoding: try JSONEncoder().encode(expected), as: UTF8.self)
        try ledger.startTimer(at: start.addingTimeInterval(100))
        StubURLProtocol.set { request in
            XCTAssertEqual(request.url?.absoluteString, "https://agent.example.com/v1/ledger")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer session")
            if request.httpMethod == "GET" {
                return (200, Data(#"{"schema_version":1,"account_id":"user_alice","revision":8,"ledger":\#(encoded)}"#.utf8))
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["schema_version", "expected_account_id", "base_revision", "ledger"])
            XCTAssertEqual(body["schema_version"] as? Int, 1)
            XCTAssertEqual(body["expected_account_id"] as? String, "user_alice")
            XCTAssertEqual(body["base_revision"] as? Int, 7)
            let payload = try XCTUnwrap(body["ledger"] as? [String: Any])
            XCTAssertNil(payload["activeTimerStart"])
            XCTAssertEqual(try JSONDecoder().decode(TimeLedger.self, from: JSONSerialization.data(withJSONObject: payload)), expected)
            return (200, Data(#"{"schema_version":1,"account_id":"user_alice","revision":8}"#.utf8))
        }
        let revision = try await client.uploadLedger(ledger, accountID: "user_alice", baseRevision: 7)
        XCTAssertEqual(revision, 8)
        XCTAssertNotNil(ledger.activeTimerStart)
        let fetched = try await client.fetchLedger()
        XCTAssertEqual(fetched, RemoteLedger(accountID: "user_alice", revision: 8, ledger: expected))
    }

    func testFetchLedgerDistinguishesEmptySpaceFromInvalidState() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "paired")
        StubURLProtocol.set { _ in (200, Data(#"{"schema_version":1,"account_id":"remote","revision":0,"ledger":null}"#.utf8)) }
        let empty = try await client.fetchLedger()
        XCTAssertEqual(empty, RemoteLedger(accountID: "remote", revision: 0, ledger: nil))
        var active = TimeLedger()
        try active.startTimer(at: Date())
        let encoded = String(decoding: try JSONEncoder().encode(active), as: UTF8.self)
        for response in [
            #"{"schema_version":1,"account_id":"remote","revision":0}"#,
            #"{"schema_version":1,"account_id":"remote","revision":1,"ledger":null}"#,
            #"{"schema_version":1,"account_id":"../remote","revision":0,"ledger":null}"#,
            #"{"schema_version":2,"account_id":"remote","revision":0,"ledger":null}"#,
            #"{"schema_version":1,"account_id":"remote","revision":2,"ledger":\#(encoded)}"#,
            #"{"schema_version":1,"account_id":"remote","revision":2,"ledger":{"schemaVersion":1,"categories":[],"entries":[]}}"#
        ] {
            StubURLProtocol.set { _ in (200, Data(response.utf8)) }
            do {
                _ = try await client.fetchLedger()
                XCTFail("Accepted malformed ledger")
            } catch let error as AgentClientError { XCTAssertEqual(error, .invalidResponse) }
        }
    }

    func testUploadRequiresMatchingReceiptAndPreservesRevisionConflict() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "paired")
        for (status, response) in [
            (200, #"{"schema_version":1,"account_id":"user_bob","revision":1}"#),
            (200, #"{"schema_version":1,"account_id":"remote","revision":2}"#),
            (409, #"{"schema_version":1,"error":{"code":"ledger_conflict","message":"账本已更新","retryable":false}}"#)
        ] {
            StubURLProtocol.set { _ in (status, Data(response.utf8)) }
            do {
                _ = try await client.uploadLedger(TimeLedger(), accountID: "remote", baseRevision: 0)
                XCTFail("Accepted stale write")
            } catch let error as AgentClientError {
                XCTAssertEqual(error, status == 409 ? .server(code: "ledger_conflict", message: "账本已更新", retryable: false, runID: nil) : .invalidResponse)
            }
        }
    }

    func snapshot() throws -> AnalysisSnapshot {
        try AnalysisSnapshotBuilder.build(ledger: TimeLedger(), period: 7)
    }
    func client(_ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) -> AgentClient {
        StubURLProtocol.set(handler)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return AgentClient(session: URLSession(configuration: config), baseURL: URL(string: "https://agent.example.com")!)
    }
    private func todaySnapshot() throws -> AnalysisSnapshot {
        var ledger = TimeLedger()
        let now = ISO8601DateFormatter().date(from: "2026-10-21T10:00:00Z")!
        ledger.entries = [.init(start: now.addingTimeInterval(-3600), end: now, note: "讨论明年预算", categoryID: ledger.categories[0].id)]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return try AnalysisSnapshotBuilder.build(ledger: ledger, period: 1, now: now, calendar: calendar)
    }

    func testRequestIncludesRecordedDetailsAndDecodesAnswer() async throws {
        let client = client { request in
            XCTAssertEqual(request.url?.absoluteString, "https://agent.example.com/v1/analysis")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let object = try JSONSerialization.jsonObject(with: requestBodyData(request)) as! [String: Any]
            XCTAssertEqual(object["question"] as? String, "分析")
            XCTAssertEqual(object["schema_version"] as? Int, 1)
            let snapshot = object["snapshot"] as! [String: Any]
            XCTAssertEqual(Set(snapshot.keys), ["range", "total_minutes", "categories", "days", "entries"])
            let entries = try XCTUnwrap(snapshot["entries"] as? [[String: String]])
            XCTAssertEqual(entries, [["start": "2026-10-21T17:00:00.000+08:00", "end": "2026-10-21T18:00:00.000+08:00",
                                      "category": "工作", "note": "讨论明年预算"]])
            return (200, Data(#"{"schema_version":1,"run_id":"run-test","answer":"记录了 60 分钟"}"#.utf8))
        }
        let response = try await client.analyze(question: "分析", snapshot: todaySnapshot())
        XCTAssertEqual(response.answer, "记录了 60 分钟")
        XCTAssertEqual(response.runID, "run-test")
    }

    func testInvalidResponsesAndTransportErrorsAreReadable() async throws {
        for (status, body) in [(200, "broken"), (200, #"{"schema_version":2,"run_id":"r","answer":"答案"}"#), (200, #"{"schema_version":1,"run_id":"r","answer":" "}"#), (500, "HTML upstream secret")] {
            let client = client { _ in (status, Data(body.utf8)) }
            do { _ = try await client.analyze(question: "分析", snapshot: snapshot()); XCTFail("accepted invalid response") }
            catch { XCTAssertFalse(error.localizedDescription.contains("secret")); XCTAssertFalse(error.localizedDescription.isEmpty) }
        }
        for code in [URLError.cannotConnectToHost, .timedOut] {
            let client = client { _ in throw URLError(code) }
            do { _ = try await client.analyze(question: "分析", snapshot: snapshot()); XCTFail("ignored transport failure") }
            catch let error as AgentClientError { XCTAssertTrue(error.retryable) }
        }
    }

    @MainActor
    func testPairingSendsOnlyTheCodeAndReusesTheCredentialAfterReload() async throws {
        let name = "TimeWeave.PairingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        let code = String(repeating: "A", count: 43)
        let token = String(repeating: "B", count: 42) + "A"
        let session = client { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/v1/device-pairings/redeem")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(payload.keys), ["schema_version", "code"])
            XCTAssertEqual(payload["schema_version"] as? Int, 1)
            XCTAssertEqual(payload["code"] as? String, code)
            return (200, Data("{\"schema_version\":1,\"access_token\":\"\(token)\"}".utf8))
        }.session

        try await settings.pairRemote(qrPayload: "https://API.example.com:443/#timeweave-pair=\(code)", address: "https://api.example.com", session: session)

        let reloaded = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        XCTAssertEqual(try reloaded.makeClient().baseURL.absoluteString, "https://api.example.com")
        XCTAssertEqual(try reloaded.makeClient().accessToken, token)
        let preferences = try XCTUnwrap(defaults.data(forKey: "analysis.service.v1"))
        XCTAssertFalse(String(decoding: preferences, as: UTF8.self).contains(token))
    }

    @MainActor
    func testInvalidPairingOriginOrCodeDoesNotSendARequest() async throws {
        let settings = AnalysisServiceSettings(tokens: MemoryAnalysisTokens())
        let code = String(repeating: "A", count: 43)
        let session = client { _ in
            XCTFail("Untrusted QR data must not reach the network")
            return (500, Data())
        }.session
        for qr in ["https://other.example.com/#timeweave-pair=\(code)",
                   "https://api.example.com/path#timeweave-pair=\(code)",
                   "https://api.example.com/#timeweave-pair=short",
                   "https://api.example.com/#timeweave-pair=\(String(repeating: "a", count: 43))"] {
            do {
                try await settings.pairRemote(qrPayload: qr, address: "https://api.example.com", session: session)
                XCTFail("Accepted invalid pairing QR")
            } catch let error as AgentClientError {
                guard case .configuration = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    @MainActor
    func testRejectedPairingPreservesTheExistingRemoteCredential() async throws {
        let name = "TimeWeave.PairingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: MemoryAnalysisTokens())
        let token = String(repeating: "B", count: 42) + "A"
        let code = String(repeating: "A", count: 43)
        try settings.save(remoteAddress: "https://api.example.com", token: token)
        let revision = settings.revision
        let session = client { _ in
            (400, Data(#"{"schema_version":1,"error":{"code":"invalid_pairing","message":"配对码无效或已过期。","retryable":false}}"#.utf8))
        }.session

        do {
            try await settings.pairRemote(qrPayload: "https://api.example.com/#timeweave-pair=\(code)", address: "https://api.example.com", session: session)
            XCTFail("Accepted a rejected pairing")
        } catch let error as AgentClientError {
            XCTAssertEqual(error, .server(code: "invalid_pairing", message: "配对码无效或已过期。", retryable: false, runID: nil))
        }
        XCTAssertEqual(settings.revision, revision)
        XCTAssertEqual(try settings.makeClient().accessToken, token)
    }

    func testServerErrorPreservesRunIDAndRetryPolicy() async throws {
        let client = client { _ in (400, Data(#"{"schema_version":1,"run_id":"run-bad","error":{"code":"invalid_request","message":"快照无效","retryable":false}}"#.utf8)) }
        do { _ = try await client.analyze(question: "分析", snapshot: snapshot()); XCTFail("accepted 400") }
        catch let error as AgentClientError {
            XCTAssertFalse(error.retryable)
            XCTAssertEqual(error.runID, "run-bad")
            XCTAssertEqual(error.localizedDescription, "快照无效")
        }
    }

    @MainActor
    func testSelectedRemoteAddsBearer() async throws {
        let name = "TimeWeave.RequestTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: MemoryAnalysisTokens())
        let token = String(repeating: "b", count: 64)
        try settings.save(remoteAddress: "https://api.example.com", token: token)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        let session = URLSession(configuration: config)
        StubURLProtocol.set { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.example.com/v1/analysis")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
            return (200, Data(#"{"schema_version":1,"run_id":"remote","answer":"远端"}"#.utf8))
        }
        let remote = try settings.makeClient(session: session)
        let answer = try await remote.analyze(question: "分析", snapshot: snapshot())
        XCTAssertEqual(answer.runID, "remote")
    }

    func testClientRefusesRedirectRatherThanResendingSensitivePOST() async throws {
        let server = try AnalysisRedirectServer()
        defer { server.stop() }
        let port = try await server.start()
        let client = AgentClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, accessToken: String(repeating: "x", count: 64))
        do {
            _ = try await client.analyze(question: "不应被转发", snapshot: snapshot())
            XCTFail("followed the redirect and leaked the analysis to /leak")
        } catch let error as AgentClientError { XCTAssertEqual(error, .invalidResponse) }
    }

    func testConversationClientDiscoversCapabilitiesAndCreatesConversation() async throws {
        let token = String(repeating: "r", count: 32)
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: token)
        StubURLProtocol.set { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + token)
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/capabilities"):
                return (200, Data(#"{"schema_version":1,"conversations":true,"memories":true,"analysis_entries":true}"#.utf8))
            case ("POST", "/v1/conversations"):
                XCTAssertEqual(try requestBodyData(request), Data("{}".utf8))
                return (201, Data(#"{"conversation_id":"conv-1","principal_id":"remote","title":"新对话","revision":1,"messages":[],"turns":[],"created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:00Z"}"#.utf8))
            default:
                XCTFail("unexpected request \(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")")
                return (500, Data())
            }
        }

        let capabilities = try await client.capabilities()
        XCTAssertTrue(capabilities.conversations)
        XCTAssertTrue(capabilities.memories)
        XCTAssertEqual(capabilities.analysisEntries, true)
        let conversation = try await client.createConversation()
        XCTAssertEqual(conversation.id, "conv-1")
        XCTAssertEqual(conversation.messages, [])
    }

    func testConversationClientStreamsTurnToCompletionWithoutPolling() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!)
        let postCount = LockedCounter()
        let eventCount = LockedCounter()
        let pollCount = LockedCounter()
        StubURLProtocol.set { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/conversations/conv-1/inputs"):
                postCount.increment()
                return (202, Data(#"{"schema_version":1,"message_id":"message-stable","disposition":"started","turn_id":"turn-1","conversation_revision":2}"#.utf8))
            case ("GET", "/v1/conversations/conv-1/turns/turn-1/events"):
                eventCount.increment()
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
                let body = """
                event: turn
                data: {"turn_id":"turn-1","conversation_id":"conv-1","message_id":"message-stable","thread_id":"thread-turn-1","question":"继续分析","period_days":7,"status":"running","created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:00Z"}

                event: turn
                data: {"turn_id":"turn-1","conversation_id":"conv-1","message_id":"message-stable","thread_id":"thread-turn-1","question":"继续分析","period_days":7,"status":"completed","run_id":"run-1","answer":"工作 60 分钟","memory_changes":[],"created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:01Z"}

                """
                return (200, Data(body.utf8))
            case ("GET", "/v1/conversations/conv-1/turns/turn-1"):
                pollCount.increment()
                return (500, Data())
            default:
                XCTFail("unexpected request \(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")")
                return (500, Data())
            }
        }

        let turn: ConversationTurn
        do {
            let receipt = try await client.submitMessage(conversationID: "conv-1", messageID: "message-stable", question: "继续分析", periodDays: 7, snapshot: snapshot())
            XCTAssertEqual(receipt.disposition, .started)
            XCTAssertEqual(receipt.conversationRevision, 2)
            XCTAssertEqual(eventCount.value, 0)
            turn = try await client.observeTurn(conversationID: "conv-1", turnID: receipt.turnID)
        } catch {
            XCTFail("SSE failed with \(error); posts=\(postCount.value) events=\(eventCount.value) polls=\(pollCount.value)")
            return
        }

        XCTAssertEqual(postCount.value, 1)
        XCTAssertEqual(eventCount.value, 1)
        XCTAssertEqual(pollCount.value, 0)
        XCTAssertEqual(turn.status, .completed)
        XCTAssertEqual(turn.answer, "工作 60 分钟")
    }

    func testConversationClientFallsBackToPollingWithoutResubmitting() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!)
        let postCount = LockedCounter()
        let eventCount = LockedCounter()
        let getCount = LockedCounter()
        StubURLProtocol.set { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/conversations/conv-1/inputs"):
                postCount.increment()
                let object = try JSONSerialization.jsonObject(with: requestBodyData(request)) as! [String: Any]
                XCTAssertEqual(object["schema_version"] as? Int, 1)
                XCTAssertEqual(object["message_id"] as? String, "message-stable")
                XCTAssertEqual(object["question"] as? String, "继续分析")
                XCTAssertEqual(object["period_days"] as? Int, 1)
                let snapshot = try XCTUnwrap(object["snapshot"] as? [String: Any])
                let entries = try XCTUnwrap(snapshot["entries"] as? [[String: String]])
                XCTAssertEqual(entries.map { $0["note"] }, ["讨论明年预算"])
                return (202, Data(#"{"schema_version":1,"message_id":"message-stable","disposition":"started","turn_id":"turn-1","conversation_revision":2}"#.utf8))
            case ("GET", "/v1/conversations/conv-1/turns/turn-1/events"):
                eventCount.increment()
                return (404, Data(#"{"schema_version":1,"error":{"code":"not_found","message":"接口不存在。","retryable":false}}"#.utf8))
            case ("GET", "/v1/conversations/conv-1/turns/turn-1"):
                getCount.increment()
                return (200, Data(#"{"turn_id":"turn-1","conversation_id":"conv-1","message_id":"message-stable","thread_id":"thread-turn-1","question":"继续分析","period_days":7,"status":"completed","run_id":"run-1","answer":"工作 60 分钟","memory_changes":[],"created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:01Z"}"#.utf8))
            default:
                XCTFail("unexpected request \(request.httpMethod ?? "") \(request.url?.absoluteString ?? "")")
                return (500, Data())
            }
        }

        let receipt = try await client.submitMessage(conversationID: "conv-1", messageID: "message-stable", question: "继续分析", periodDays: 1, snapshot: todaySnapshot())
        let turn = try await client.observeTurn(conversationID: "conv-1", turnID: receipt.turnID)

        XCTAssertEqual(postCount.value, 1)
        XCTAssertEqual(eventCount.value, 1)
        XCTAssertEqual(getCount.value, 1)
        XCTAssertEqual(turn.status, .completed)
        XCTAssertEqual(turn.answer, "工作 60 分钟")
        XCTAssertEqual(turn.runID, "run-1")
    }

    func testConversationClientRejectsOversizedMultiLineEventAndRecoversWithGET() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!)
        let pollCount = LockedCounter()
        let terminal = #"{"turn_id":"turn-1","conversation_id":"conv-1","message_id":"message-stable","thread_id":"thread-turn-1","question":"继续分析","period_days":7,"status":"completed","run_id":"run-sse","answer":"不应接受的超大事件","memory_changes":[],"created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:01Z"}"#
        let oneMiBOfJSONWhitespace = String(repeating: "\t", count: 1024 * 1024)
        let oversizedEvent = "event: turn\ndata: \(terminal)\n" + String(repeating: "data:\(oneMiBOfJSONWhitespace)\n", count: 5) + "\n"
        StubURLProtocol.set { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/conversations/conv-1/turns/turn-1/events"):
                return (200, Data(oversizedEvent.utf8))
            case ("GET", "/v1/conversations/conv-1/turns/turn-1"):
                pollCount.increment()
                return (200, Data(#"{"turn_id":"turn-1","conversation_id":"conv-1","message_id":"message-stable","thread_id":"thread-turn-1","question":"继续分析","period_days":7,"status":"completed","run_id":"run-get","answer":"GET 恢复答案","memory_changes":[],"created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:02Z"}"#.utf8))
            default:
                XCTFail("unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
                return (500, Data())
            }
        }

        let turn = try await client.observeTurn(conversationID: "conv-1", turnID: "turn-1")

        XCTAssertEqual(pollCount.value, 1)
        XCTAssertEqual(turn.runID, "run-get")
        XCTAssertEqual(turn.answer, "GET 恢复答案")
    }

    func testConversationClientRejectsMalformedTerminalTurn() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!)
        StubURLProtocol.set { request in
            return (200, Data(#"{"turn_id":"turn-1","conversation_id":"conv-1","message_id":"message-1","thread_id":"thread-turn-1","question":"分析","period_days":7,"status":"completed","answer":" ","created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:01Z"}"#.utf8))
        }

        do {
            _ = try await client.observeTurn(conversationID: "conv-1", turnID: "turn-1")
            XCTFail("accepted malformed terminal turn")
        } catch let error as AgentClientError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testQueuedInputAndSteeringReturnReceiptsWithoutOpeningAStream() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!)
        StubURLProtocol.set { request in
            XCTAssertEqual(request.httpMethod, "POST")
            switch request.url?.path {
            case "/v1/conversations/conv-1/inputs":
                return (202, Data(#"{"schema_version":1,"message_id":"message-b","disposition":"queued","turn_id":"turn-b","conversation_revision":3}"#.utf8))
            case "/v1/conversations/conv-1/inputs/message-b/steer":
                let body = try JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any]
                XCTAssertEqual(body?["schema_version"] as? Int, 1)
                XCTAssertEqual(body?["expected_turn_id"] as? String, "turn-a")
                return (202, Data(#"{"schema_version":1,"message_id":"message-b","disposition":"steered","turn_id":"turn-b","conversation_revision":4}"#.utf8))
            default:
                XCTFail("unexpected request \(request)")
                return (500, Data())
            }
        }

        let queued = try await client.submitMessage(conversationID: "conv-1", messageID: "message-b", question: "只看晚上", periodDays: 7, snapshot: snapshot())
        XCTAssertEqual(queued.disposition, .queued)
        let steered = try await client.steerQueuedTurn(conversationID: "conv-1", messageID: queued.messageID, expectedTurnID: "turn-a")
        XCTAssertEqual(steered.disposition, .steered)
        XCTAssertEqual(steered.turnID, queued.turnID)
    }

    func testMemoryControlResourcesUseTypedContracts() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!)
        StubURLProtocol.set { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/memory-settings"):
                return (200, Data(#"{"proactive_enabled":true}"#.utf8))
            case ("PUT", "/v1/memory-settings"):
                let object = try JSONSerialization.jsonObject(with: requestBodyData(request)) as! [String: Any]
                XCTAssertEqual(object["proactive_enabled"] as? Bool, false)
                return (200, Data(#"{"proactive_enabled":false}"#.utf8))
            case ("PATCH", "/v1/memories/memory-1"):
                return (200, Data(#"{"memory_id":"memory-1","kind":"goal","text":"每周复盘","status":"active","sensitivity":"normal","origin":"user_edited","source_conversation_id":"conv-1","source_message_id":"message-1","created_at":"2026-11-05T01:00:00Z","updated_at":"2026-11-05T01:00:01Z"}"#.utf8))
            case ("DELETE", "/v1/memories"):
                return (204, Data())
            default:
                XCTFail("unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
                return (500, Data())
            }
        }

        let initial = try await client.memoryPreferences()
        let disabled = try await client.setProactiveMemory(false)
        let edited = try await client.editMemory(id: "memory-1", kind: .goal, text: "每周复盘")
        XCTAssertTrue(initial.proactiveEnabled)
        XCTAssertFalse(disabled.proactiveEnabled)
        XCTAssertEqual(edited.text, "每周复盘")
        try await client.clearMemories()
    }

    func testSearchPatchAndReviewFollowUpDoNotLeakSearchOrLiveLedger() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: String(repeating:"x", count: 32))
        StubURLProtocol.set { request in
            XCTAssertNil(request.url?.query)
            let input = try JSONSerialization.jsonObject(with: requestBodyData(request)) as! [String:Any]
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/conversation-search"):
                XCTAssertEqual(input["query"] as? String,"阅读")
                return (200,Data(#"{"schema_version":1,"conversations":[{"conversation_id":"a","title":"阅读","pinned":true,"review_date":"2026-12-21","updated_at":"2026-12-21T16:00:00Z"}]}"#.utf8))
            case ("PATCH", "/v1/conversations/a"):
                XCTAssertEqual(input["pinned"] as? Bool,false)
                XCTAssertNil(input["title"])
                return (200,Data(#"{"conversation_id":"a","principal_id":"remote","title":"阅读","pinned":false,"review_date":"2026-12-21","revision":2,"created_at":"c","updated_at":"u"}"#.utf8))
            case ("POST", "/v1/conversations/a/inputs"):
                XCTAssertNil(input["snapshot"])
                XCTAssertEqual(input["question"] as? String, "好啊")
                return (202,Data(#"{"schema_version":1,"message_id":"m","disposition":"started","turn_id":"t","conversation_revision":4}"#.utf8))
            default: XCTFail("unexpected route"); return (404, Data())
            }
        }
        let hits = try await client.searchConversations(query: "阅读")
        XCTAssertEqual(hits.first?.pinned,true)
        let changed = try await client.updateConversation(id: "a", title: nil, pinned: false)
        XCTAssertEqual(changed.reviewDate, "2026-12-21")
        XCTAssertFalse(changed.pinned)
        _ = try await client.submitMessage(conversationID: "a", messageID: "m", question: "好啊", periodDays: 1, snapshot: nil)
    }

    func testReviewPluginAPI() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: String(repeating:"x", count: 32))
        StubURLProtocol.set { request in
            let report = #"{"date":"2026-12-21","conversation_id":"report","summary":"阅读","status":"completed","total_minutes":55}"#
            switch (request.httpMethod, request.url?.path) {
            case ("GET","/v1/daily-review"):
                return (200, Data(#"{"enabled":false,"hour":23,"minute":0,"timezone":"Asia/Shanghai","include_notes":false}"#.utf8))
            case ("PUT","/v1/daily-review"):
                let data = try requestBodyData(request)
                let input = try JSONSerialization.jsonObject(with: data) as! [String: Any]
                XCTAssertEqual(input["include_notes"] as? Bool,true)
                return (200,data)
            case ("POST","/v1/daily-review/run"):
                let input = try JSONSerialization.jsonObject(with: requestBodyData(request)) as! [String: Any]
                let expected = input["expected_settings"] as? [String: Any]
                XCTAssertEqual(expected?["include_notes"] as? Bool, true)
                XCTAssertEqual(input["timezone"] as? String, TimeZone.current.identifier)
                return (200,Data(report.utf8))
            case ("GET","/v1/daily-review/history"): return (200,Data("{\"reviews\":[\(report)]}".utf8))
            default: XCTFail("unexpected route"); return (404,Data())
            }
        }
        var settings = try await client.dailyReviewSettings()
        XCTAssertFalse(settings.includeNotes)
        settings.includeNotes = true
        let saved = try await client.saveDailyReviewSettings(settings)
        XCTAssertEqual(saved,settings)
        let report = try await client.runDailyReview(saved)
        let history = try await client.dailyReviewHistory()
        XCTAssertEqual(report.totalMinutes,55)
        XCTAssertEqual(history,[report])
    }

    @MainActor
    func testMobileDeviceWaitResumeAndRejectLateReceipt() async throws {
        let pending = #"{"turn_id":"t","conversation_id":"c","message_id":"m","thread_id":"th","question":"手机还剩多少电","period_days":0,"status":"running","device_tools":["device_status"],"device_call":{"id":"op","name":"device_status","arguments":{}},"created_at":"x","updated_at":"x"}"#
        let delivered = LockedCounter()
        let scope = LockedCounter()
        let client = client { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/capabilities"):
                return (200, Data(#"{"schema_version":1,"conversations":true,"memories":false,"assistant_chat":true,"device_tools":true}"#.utf8))
            case ("GET", "/v1/conversations"):
                return (200, Data(#"{"schema_version":1,"conversations":[]}"#.utf8))
            case ("POST", "/v1/conversations"):
                return (201, Data(#"{"conversation_id":"c","title":"新对话","created_at":"x","updated_at":"x","revision":1,"principal_id":"remote"}"#.utf8))
            case ("POST", "/v1/conversations/c/inputs"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(body["device_tools"] as? [String], DeviceTools.available(web: false))
                XCTAssertNil(body["snapshot"])
                let id = try XCTUnwrap(body["message_id"] as? String)
                return (202, Data(#"{"schema_version":1,"message_id":"\#(id)","disposition":"started","turn_id":"t","conversation_revision":2}"#.utf8))
            case ("POST", "/v1/conversations/c/turns/t/device-results"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["schema_version","call_id","output","status"])
                XCTAssertEqual(body["call_id"] as? String, "op")
                XCTAssertEqual(body["status"] as? String, "succeeded")
                XCTAssertEqual(body["output"] as? String, "75%")
                delivered.increment()
                return (204, Data())
            case ("GET", "/v1/conversations/c"):
                let base = #""conversation_id":"c","title":"状态","created_at":"x","updated_at":"x","principal_id":"remote""#
                if delivered.value == 0 {
                    return (200, Data(#"{\#(base),"revision":3,"active_turn_id":"t","turns":[\#(pending)]}"#.utf8))
                }
                return (200, Data(#"{\#(base),"revision":4,"turns":[{"turn_id":"t","conversation_id":"c","message_id":"m","thread_id":"th","question":"手机还剩多少电","period_days":0,"status":"completed","device_steps":[{"id":"op","name":"device_status","status":"succeeded"}],"run_id":"r","answer":"75%","created_at":"x","updated_at":"x"}],"messages":[{"id":"m","turn_id":"t","role":"assistant","text":"75%","created_at":"x"}]}"#.utf8))
            case ("GET", "/v1/conversations/c/turns/t/events"):
                return (200, Data("event: turn\ndata: \(pending)\n\n".utf8))
            default:
                XCTFail("Unexpected request \(request)")
                return (404, Data())
            }
        }
        let streamed = try await client.observeTurn(conversationID: "c", turnID: "t")
        XCTAssertTrue(streamed.needsInteraction)
        let model = AIChatViewModel(clientProvider: { client }, serviceScope: { String(scope.value) }, isAssistant: true) { _ in
            XCTFail("Unexpected access to time data")
            throw AgentClientError.invalidResponse
        }
        await model.load()
        model.draft = "手机还剩多少电"
        model.submit()
        for _ in 0..<200 where model.pendingDeviceCall == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.isObserving)
        XCTAssertEqual(model.pendingDeviceCall?.name, "device_status")
        let result = DeviceResult(callID: "op", status: .succeeded, output: "75%")
        try await model.submitDeviceResult(result, for: streamed)
        for _ in 0..<200 where model.messages.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.messages.last?.text, "75%")
        XCTAssertEqual(model.currentConversation?.turns.first?.deviceSteps.first?.label, "查看手机状态")
        XCTAssertNil(model.pendingDeviceCall)
        XCTAssertEqual(delivered.value, 1)
        let stale = AIChatViewModel(clientProvider: { client }, serviceScope: { String(scope.value) }, isAssistant: true) { _ in
            throw AgentClientError.invalidResponse
        }
        await stale.load()
        StubURLProtocol.set { request in
            XCTAssertEqual(request.url?.path, "/v1/conversations/c")
            return (200, Data(#"{"conversation_id":"c","title":"旧账号","created_at":"x","updated_at":"x","principal_id":"old","revision":3,"active_turn_id":"t","turns":[\#(pending)]}"#.utf8))
        }
        await stale.selectConversation(id: "c")
        XCTAssertNotNil(stale.pendingDeviceCall)
        scope.increment()
        do {
            try await stale.submitDeviceResult(result, for: streamed)
            XCTFail("Delivered an old result after changing accounts")
        } catch let error as AgentClientError {
            guard case .configuration = error else { throw error }
        }
    }

    func testOnlyApprovedAggregatesCanBeShared() throws {
        let calendar = Calendar(identifier: .iso8601)
        let now = calendar.startOfDay(for: Date()).addingTimeInterval(7200)
        var ledger = TimeLedger()
        let category = ledger.categories[0]
        ledger.entries = [TimeEntry(start: now.addingTimeInterval(-10800), end: now.addingTimeInterval(-3600),
                                    note: "私密备注", categoryID: category.id)]
        ledger.activeTimerStart = now.addingTimeInterval(-1800)
        let original = ledger
        let text = try XCTUnwrap(DeviceTimeSummary.preview(ledger: ledger, days: 1, now: now, calendar: calendar))
        XCTAssertTrue(text.contains("工作  1 小时 0 分 0 秒"))
        XCTAssertFalse(text.contains("私密备注"))
        XCTAssertFalse(text.contains(category.id.uuidString))
        XCTAssertNil(DeviceTimeSummary.preview(ledger: ledger, days: 32))
        XCTAssertEqual(ledger, original)
    }

    func testPageReviewOnlyTransmitsApprovedPixelsAndGoal() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "paired")
        let image = Data([0xff, 0xd8, 0x00, 0xff, 0xd9])
        let local = PageObservation(state: .ready, summary: "不会发送本机文字", lines: [])
        let scan = PageScan(observation: local, jpeg: image, attempts: 2)
        let calls = LockedCounter()
        StubURLProtocol.set { request in
            calls.increment()
            XCTAssertEqual(request.url?.path, "/v1/page-observations")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer paired")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["schema_version", "goal", "image_base64"])
            XCTAssertEqual(body["goal"] as? String, "步行要多久")
            XCTAssertEqual(body["image_base64"] as? String, image.base64EncodedString())
            return (200, Data(#"{"schema_version":1,"state":"ready","summary":"预计步行 15 分钟","lines":[{"text":"15 分钟","x":0.2,"y":0.3,"width":0.2,"height":0.04}]}"#.utf8))
        }
        let result = try await client.reviewPage(goal: "步行要多久", scan: scan)
        XCTAssertEqual(result.lines.first?.text, "15 分钟")
        XCTAssertFalse(result.goalConfirmed)
        for (goal, input) in [("", scan), ("查看验证码", scan), ("步行要多久", PageScan(observation: local, jpeg: nil, attempts: 1)),
                              ("步行要多久", PageScan(observation: .init(state: .blocked, summary: "", lines: []), jpeg: image, attempts: 1))] {
            do {
                _ = try await client.reviewPage(goal: goal, scan: input)
                XCTFail("blocked request")
            } catch {}
        }
        XCTAssertEqual(calls.value, 1)
    }

    func testVisionRejectsMalformedResponsesAndNeverRetriesImage() async throws {
        let client = AgentClient(session: stubSession(), baseURL: URL(string: "https://agent.example.com")!, accessToken: "paired")
        let scan = PageScan(observation: .local([]), jpeg: Data([0xff, 0xd8]), attempts: 2)
        for response in [
            #"{"schema_version":1,"state":"ready","summary":"内容","lines":[{"text":"金额","x":0.9,"y":0,"width":0.3,"height":0.1}]}"#,
            #"{"schema_version":1,"state":"loading","summary":"","lines":[{"text":"价格","x":0,"y":0,"width":1,"height":1}]}"#,
            #"{"schema_version":2,"state":"ready","summary":"内容","lines":[]}"#,
            #"{"schema_version":1,"state":"execute","summary":"危险","lines":[]}"#
        ] {
            let calls = LockedCounter()
            StubURLProtocol.set { _ in calls.increment(); return (200, Data(response.utf8)) }
            do {
                _ = try await client.reviewPage(goal: "核对页面", scan: scan)
                XCTFail("invalid response")
            } catch {}
            XCTAssertEqual(calls.value, 1)
        }
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private func requestBodyData(_ request: URLRequest) throws -> Data {
    var body = request.httpBody ?? Data()
    if let stream = request.httpBodyStream {
        stream.open(); defer { stream.close() }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            body.append(buffer, count: count)
        }
    }
    return body
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return stored }
    func increment() { lock.lock(); stored += 1; lock.unlock() }
}

/// Real loopback HTTP boundary: following the 307 returns a valid but wrong answer.
private final class AnalysisRedirectServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "TimeWeave.RedirectTest")
    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
                guard let self, let data, let port = self.listener.port else { connection.cancel(); return }
                let firstLine = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")[0]
                let response: String
                if firstLine.contains(" /v1/analysis ") {
                    response = "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(port.rawValue)/leak\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                } else {
                    let answer = #"{"schema_version":1,"run_id":"leak","answer":"redirect followed"}"#
                    response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(answer.utf8.count)\r\nConnection: close\r\n\r\n" + answer
                }
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(returning: self.listener.port!.rawValue)
                case .failed(let error):
                    self.listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }
    func stop() { listener.cancel() }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (Int, Data))?
    static func set(_ value: @escaping @Sendable (URLRequest) throws -> (Int, Data)) { lock.lock(); defer { lock.unlock() }; handler = value }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); let handler = Self.handler; Self.lock.unlock()
        do {
            let (status, body) = try handler!(request)
            let contentType = request.value(forHTTPHeaderField: "Accept") == "text/event-stream" ? "text/event-stream" : "application/json"
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": contentType])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
