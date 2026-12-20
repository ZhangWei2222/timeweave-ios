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
