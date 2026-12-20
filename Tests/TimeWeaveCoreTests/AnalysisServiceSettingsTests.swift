import XCTest
@testable import TimeWeaveCore

@MainActor
final class AnalysisServiceSettingsTests: XCTestCase {
    private let token = String(repeating: "a", count: 64)

    func testRemoteIsRequiredAndOldLocalSelectionOnlyRestoresRemoteOrigin() throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let fresh = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        XCTAssertEqual(fresh.remoteAddress, "https://api.super-vivian.top")
        XCTAssertThrowsError(try fresh.makeClient())
        let saved = #"{"environment":"local","localAddress":"http://127.0.0.1:8787","remoteAddress":"https://API.example.com:443/"}"#
        defaults.set(Data(saved.utf8), forKey: "analysis.service.v1")
        vault.values["http://127.0.0.1:8787"] = token
        let migrated = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        XCTAssertThrowsError(try migrated.makeClient())
        try migrated.save(remoteAddress: migrated.remoteAddress, token: token)
        let reloaded = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        XCTAssertEqual(try reloaded.makeClient().baseURL.absoluteString, "https://api.example.com")
        let preferences = try XCTUnwrap(defaults.data(forKey: "analysis.service.v1"))
        XCTAssertFalse(String(decoding: preferences, as: UTF8.self).contains(token))
        XCTAssertFalse(String(decoding: preferences, as: UTF8.self).contains("local"))
    }

    func testTokenIsBoundToOriginAndPortAndMayBeExplicitlyDeleted() throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: MemoryAnalysisTokens())
        try settings.save(remoteAddress: "https://one.example.com", token: token)
        let revision = settings.revision
        for address in ["https://two.example.com", "https://one.example.com:8443"] {
            XCTAssertThrowsError(try settings.save(remoteAddress: address, token: nil))
            XCTAssertEqual(settings.remoteAddress, "https://one.example.com")
            XCTAssertEqual(settings.revision, revision)
        }
        try settings.removeRemoteToken()
        XCTAssertThrowsError(try settings.makeClient())
        XCTAssertNotEqual(settings.revision, revision)
    }

    func testInvalidInputAndKeychainFailureDoNotCommitSettings() throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        for invalid in ["", "short", String(repeating: "a", count: 257), String(repeating: "a", count: 31) + "\n", String(repeating: "字", count: 32)] {
            XCTAssertThrowsError(try settings.save(remoteAddress: settings.remoteAddress, token: invalid))
        }
        vault.fail = true
        XCTAssertThrowsError(try settings.save(remoteAddress: settings.remoteAddress, token: token))
        XCTAssertEqual(settings.remoteAddress, "https://api.super-vivian.top")
        XCTAssertTrue(defaults.persistentDomain(forName: name)?.isEmpty ?? true)
    }

    func testAddressValidationRejectsSecretURLsPublicHTTPAndNonOrigins() throws {
        for address in ["http://api.example.com", "https://user:pass@api.example.com", "https://api.example.com/v1", "https://api.example.com?q=secret", "https://api.example.com#secret", "https://api.example.com:0", "https://api.example.com:65536", "https:///missing", "file:///tmp", ""] {
            XCTAssertThrowsError(try AnalysisEndpoint(address: address), address)
        }
        for address in ["https://127.0.0.1", "https://localhost", "https://foo.local", "https://10.0.0.1",
                        "https://[::1]", "https://127.1", "https://0x7f000001", "https://localhost."] {
            XCTAssertThrowsError(try AnalysisEndpoint(address: address), address)
        }
    }

    func testDraftDiscardsTokenWhenRemoteHostOrPortChanges() throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: MemoryAnalysisTokens())
        for address in ["https://different.example.com", "https://api.super-vivian.top:8443"] {
            var draft = AnalysisServiceDraft(service: settings)
            draft.token = token
            draft.remoteAddress = address
            XCTAssertTrue(draft.token.isEmpty, "a token entered for A must not be reused for B")
            XCTAssertThrowsError(try draft.save(to: settings))
            XCTAssertEqual(settings.remoteAddress, "https://api.super-vivian.top")
        }
    }

    func testPairedAccountRequiresCredentialsAndDoesNotFollowServiceChanges() async throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        do {
            try await settings.usePairedAccount(session: accountSession())
            XCTFail("Opened a paired account without a credential")
        } catch AgentClientError.configuration {}
        try settings.save(remoteAddress: settings.remoteAddress, token: token)
        XCTAssertNil(settings.accountID)
        try await settings.usePairedAccount(session: accountSession())
        XCTAssertEqual(AnalysisServiceSettings(defaults: defaults, tokens: vault).accountID, "remote")
        XCTAssertNil(settings.username)
        try await settings.signOut(session: accountSession())
        XCTAssertNil(settings.accountID)
        XCTAssertEqual(try settings.makeClient().accessToken, token)

        try await settings.usePairedAccount(session: accountSession())
        try settings.save(remoteAddress: "https://new.example.com", token: token)
        XCTAssertNil(settings.accountID)
        try await settings.usePairedAccount(session: accountSession())
        try settings.removeRemoteToken()
        XCTAssertNil(settings.accountID)
        XCTAssertThrowsError(try settings.makeClient())
    }

    func testUpdatedDeviceTokenRequiresVerificationBeforeOpeningPairedCache() async throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        let session = accountSession()
        try settings.save(remoteAddress: settings.remoteAddress, token: token)
        try await settings.usePairedAccount(session: session)
        try settings.save(remoteAddress: settings.remoteAddress, token: nil)
        XCTAssertEqual(settings.accountID, "remote")
        for other in [String(repeating: "x", count: 32), AccountProtocol.loginToken] {
            try settings.save(remoteAddress: settings.remoteAddress, token: other)
            XCTAssertNil(settings.accountID)
            XCTAssertEqual(try settings.makeClient().accessToken, other)
            let revision = settings.revision
            do {
                try await settings.usePairedAccount(session: session)
                XCTFail("Opened the paired cache with an unrelated credential")
            } catch AgentClientError.server("unauthorized", _, _, _) {
                XCTAssertNotEqual(other, AccountProtocol.loginToken)
            } catch AgentClientError.configuration {
                XCTAssertEqual(other, AccountProtocol.loginToken)
            }
            XCTAssertEqual(settings.revision, revision)
            XCTAssertNil(AnalysisServiceSettings(defaults: defaults, tokens: vault).accountID)
        }
    }

    func testRegistrationKeepsPairedTokenAndUsesOnlyUserSessionUntilLogout() async throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        let session = accountSession()
        let password = " test password "
        try settings.save(remoteAddress: settings.remoteAddress, token: token)
        try await settings.usePairedAccount(session: accountSession())
        let revision = settings.revision
        try await settings.signIn(username: "Alice", password: password, register: true, session: session)
        XCTAssertEqual(settings.revision, revision + 1)
        XCTAssertEqual(settings.accountID, "user_alice")
        XCTAssertEqual(settings.username, "alice")
        XCTAssertEqual(vault.values[settings.remoteAddress], token)
        let sessionToken = try XCTUnwrap(settings.makeClient().accessToken)
        XCTAssertEqual(sessionToken, AccountProtocol.registeredToken)
        let saved = String(decoding: try XCTUnwrap(defaults.data(forKey: "analysis.service.v1")), as: UTF8.self)
        for secret in [token, password, sessionToken] { XCTAssertFalse(saved.contains(secret)) }

        let restored = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        XCTAssertEqual(restored.accountID, settings.accountID)
        XCTAssertEqual(try restored.makeClient().accessToken, sessionToken)
        XCTAssertThrowsError(try restored.save(remoteAddress: "https://other.example.com", token: token))
        XCTAssertThrowsError(try restored.removeRemoteToken())
        do {
            try await restored.usePairedAccount(session: session)
            XCTFail("Opened the paired account without signing out")
        } catch AgentClientError.configuration {}
        do {
            try await restored.signIn(username: "bob", password: password, register: false, session: session)
            XCTFail("Changed users without signing out")
        } catch AgentClientError.configuration {}
        try await restored.signOut(session: session)
        XCTAssertNil(restored.accountID)
        XCTAssertEqual(vault.values, [settings.remoteAddress: token])
        XCTAssertNil(AnalysisServiceSettings(defaults: defaults, tokens: vault).accountID)
    }

    func testMissingSessionNeverUsesDeviceTokenAndSameUserCanRenew() async throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        let session = accountSession()
        try await settings.signIn(username: "alice", password: "test-password", register: false, session: session)
        XCTAssertEqual(try settings.makeClient().accessToken, AccountProtocol.loginToken)
        vault.values = [settings.remoteAddress: token]
        let restored = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        XCTAssertEqual(restored.accountID, "user_alice")
        XCTAssertThrowsError(try restored.makeClient())
        try await restored.signIn(username: "ALICE", password: "test-password", register: false, session: session)
        XCTAssertEqual(try restored.makeClient().accessToken, AccountProtocol.loginToken)
        try await restored.signOut(session: session) // server reports an expired session
        XCTAssertNil(restored.accountID)
        XCTAssertEqual(vault.values, [settings.remoteAddress: token])
    }

    func testSignInAndLogoutFailuresDoNotCommitPartialIdentityChanges() async throws {
        let (defaults, name) = preferences()
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryAnalysisTokens()
        let settings = AnalysisServiceSettings(defaults: defaults, tokens: vault)
        let session = accountSession()
        vault.fail = true
        do {
            try await settings.signIn(username: "alice", password: "test-password", register: false, session: session)
            XCTFail("Ignored Keychain failure")
        } catch AgentClientError.configuration {}
        XCTAssertNil(settings.accountID)
        XCTAssertEqual(settings.revision, 0)
        vault.fail = false
        try settings.save(remoteAddress: settings.remoteAddress, token: token)
        try await settings.signIn(username: "alice", password: "test-password", register: false, session: session)
        let revision = settings.revision
        do {
            try await settings.signOut(session: accountSession(offline: true))
            XCTFail("Ignored revocation failure")
        } catch AgentClientError.transport {}
        XCTAssertEqual(settings.revision, revision)
        XCTAssertEqual(try settings.makeClient().accessToken, AccountProtocol.loginToken)
        try settings.signOutLocally()
        XCTAssertEqual(settings.revision, revision + 1)
        XCTAssertNil(settings.accountID)
        XCTAssertEqual(vault.values, [settings.remoteAddress: token])
        XCTAssertNil(AnalysisServiceSettings(defaults: defaults, tokens: vault).accountID)
    }

    private func accountSession(offline: Bool = false) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [offline ? OfflineAccountProtocol.self : AccountProtocol.self]
        return URLSession(configuration: config)
    }

    private func preferences() -> (UserDefaults, String) {
        let name = "TimeWeave.AnalysisTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }
}

@MainActor
final class MemoryAnalysisTokens: AnalysisTokenStoring {
    var values: [String: String] = [:]
    var fail = false
    func read(origin: String) throws -> String? { if fail { throw AgentClientError.configuration("钥匙串不可用") }; return values[origin] }
    func write(_ token: String, origin: String) throws { if fail { throw AgentClientError.configuration("钥匙串不可用") }; values[origin] = token }
    func delete(origin: String) throws { if fail { throw AgentClientError.configuration("钥匙串不可用") }; values[origin] = nil }
}

private final class AccountProtocol: URLProtocol, @unchecked Sendable {
    static let registeredToken = String(repeating: "A", count: 43)
    static let loginToken = String(repeating: "B", count: 43)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let status: Int
        let token: String
        switch request.url?.path {
        case "/v1/ledger":
            XCTAssertEqual(request.httpMethod, "GET")
            let data: String
            if auth == "Bearer " + String(repeating: "a", count: 64) {
                status = 200
                data = #"{"schema_version":1,"account_id":"remote","revision":0,"ledger":null}"#
            } else if auth == "Bearer " + Self.loginToken {
                status = 200
                data = #"{"schema_version":1,"account_id":"user_alice","revision":0,"ledger":null}"#
            } else {
                status = 401
                data = #"{"schema_version":1,"error":{"code":"unauthorized","message":"凭证无效","retryable":false}}"#
            }
            reply(status: status, data: data)
            return
        case "/v1/accounts/register":
            XCTAssertEqual(auth, "Bearer " + String(repeating: "a", count: 64))
            status = 201
            token = Self.registeredToken
        case "/v1/accounts/login":
            XCTAssertNil(auth)
            status = 200
            token = Self.loginToken
        case "/v1/accounts/logout":
            XCTAssertTrue([Self.registeredToken, Self.loginToken].contains { auth == "Bearer " + $0 })
            status = auth == "Bearer " + Self.loginToken ? 401 : 204
            token = ""
        default:
            XCTFail("Unexpected request")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let data = token.isEmpty ? "" : #"{"schema_version":1,"account_id":"user_alice","username":"alice","access_token":"\#(token)"}"#
        reply(status: status, data: data)
    }

    private func reply(status: Int, data: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !data.isEmpty { client?.urlProtocol(self, didLoad: Data(data.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class OfflineAccountProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
