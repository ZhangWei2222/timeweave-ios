import Foundation
import Combine
import Security

/// Editable form state, kept separate from the last successfully saved settings.
@MainActor
struct AnalysisServiceDraft {
    var remoteAddress: String {
        didSet { if remoteAddress != oldValue { token = "" } }
    }
    var token = ""

    init(service: AnalysisServiceSettings) {
        remoteAddress = service.remoteAddress
    }
    func save(to service: AnalysisServiceSettings) throws {
        try service.save(remoteAddress: remoteAddress, token: token.isEmpty ? nil : token)
    }
}

struct AnalysisEndpoint {
    let url: URL
    var origin: String { url.absoluteString }

    init(address: String) throws {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/",
              parts.port.map({ (1...65535).contains($0) }) ?? true else {
            throw AgentClientError.configuration("请输入 HTTPS 远端域名和可选端口，不要包含路径、账号或参数。")
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last,
              !["local", "localhost", "internal", "lan", "home", "arpa"].contains(String(tld)),
              tld.allSatisfy({ $0.isASCII && $0.isLetter }),
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                      label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }) else {
            throw AgentClientError.configuration("请使用远端服务的 HTTPS 域名，不支持本机、局域网名称或 IP 地址。")
        }
        parts.scheme = "https"
        parts.host = host
        parts.path = ""
        if parts.port == 443 { parts.port = nil }
        guard let url = parts.url else { throw AgentClientError.configuration("服务地址无效。") }
        self.url = url
    }
}

@MainActor
protocol AnalysisTokenStoring {
    func read(origin: String) throws -> String?
    func write(_ token: String, origin: String) throws
    func delete(origin: String) throws
}

@MainActor
struct KeychainAnalysisTokens: AnalysisTokenStoring {
    var service = "com.timeweave.analysis-access"

    private func query(_ origin: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: origin]
    }
    func read(origin: String) throws -> String? {
        var request = query(origin)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw AgentClientError.configuration("钥匙串令牌无法读取，请重新填写。")
        }
        return token
    }
    func write(_ token: String, origin: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query(origin) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            try check(SecItemAdd(query(origin).merging(attributes) { _, new in new } as CFDictionary, nil))
        } else { try check(status) }
    }
    func delete(origin: String) throws {
        let status = SecItemDelete(query(origin) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw AgentClientError.configuration("无法访问系统钥匙串（\(status)），请检查设备解锁状态及 App 签名权限。")
        }
    }
}

@MainActor
final class AnalysisServiceSettings: ObservableObject {
    @Published private(set) var remoteAddress = "https://api.super-vivian.top"
    @Published private(set) var revision = 0
    private let defaults: UserDefaults
    private let tokens: any AnalysisTokenStoring
    private let preferencesKey = "analysis.service.v1"

    private struct Preferences: Codable {
        let remoteAddress: String
    }

    init(defaults: UserDefaults = .standard, tokens: any AnalysisTokenStoring = KeychainAnalysisTokens()) {
        self.defaults = defaults
        self.tokens = tokens
        if let data = defaults.data(forKey: preferencesKey),
           let saved = try? JSONDecoder().decode(Preferences.self, from: data),
           let remote = try? AnalysisEndpoint(address: saved.remoteAddress) {
            // Old preferences also included a local server and selected environment. Ignore both.
            remoteAddress = remote.origin
        }
    }

    func save(remoteAddress: String, token: String?) throws {
        let remote = try AnalysisEndpoint(address: remoteAddress)
        let data = try JSONEncoder().encode(Preferences(remoteAddress: remote.origin))
        if let token {
            try Self.validateToken(token)
            try tokens.write(token, origin: remote.origin)
        } else {
            try Self.validateToken(requiredToken(origin: remote.origin))
        }
        defaults.set(data, forKey: preferencesKey)
        self.remoteAddress = remote.origin
        revision += 1
    }

    func removeRemoteToken() throws {
        try tokens.delete(origin: remoteAddress)
        revision += 1
    }

    func pairRemote(qrPayload: String, address: String, session: URLSession = AgentClient.analysisSession) async throws {
        let endpoint = try AnalysisEndpoint(address: address)
        let prefix = "timeweave-pair="
        guard var payload = URLComponents(string: qrPayload), let fragment = payload.fragment,
              fragment.hasPrefix(prefix) else {
            throw AgentClientError.configuration("请扫描 TimeWeave 的设备配对二维码。")
        }
        let code = String(fragment.dropFirst(prefix.count))
        let standardBase64 = code.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="
        guard code.utf8.count == 43,
              let decoded = Data(base64Encoded: standardBase64), decoded.count == 32,
              decoded.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").dropLast() == code else {
            throw AgentClientError.configuration("配对码格式无效，请重新生成二维码。")
        }
        payload.fragment = nil
        guard let addressInCode = payload.string,
              let qrEndpoint = try? AnalysisEndpoint(address: addressInCode),
              qrEndpoint.origin == endpoint.origin else {
            throw AgentClientError.configuration("二维码与当前远端地址不匹配。")
        }
        let expectedRevision = revision
        let client = AgentClient(session: session, baseURL: endpoint.url)
        let token = try await client.redeemDevicePairing(code: code)
        try Task.checkCancellation()
        guard revision == expectedRevision else {
            throw AgentClientError.configuration("服务设置已变化，请重新生成配对二维码。")
        }
        try save(remoteAddress: endpoint.origin, token: token)
    }

    func makeClient(session: URLSession? = nil) throws -> AgentClient {
        let endpoint = try AnalysisEndpoint(address: remoteAddress)
        let token = try requiredToken(origin: endpoint.origin)
        try Self.validateToken(token)
        return AgentClient(session: session ?? AgentClient.analysisSession, baseURL: endpoint.url, accessToken: token)
    }

    private func requiredToken(origin: String) throws -> String {
        guard let token = try tokens.read(origin: origin) else {
            throw AgentClientError.configuration("请打开右上角的服务设置，扫码配对或填写远端访问令牌。")
        }
        return token
    }
    private static func validateToken(_ token: String) throws {
        guard (32...256).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AgentClientError.configuration("访问令牌需为 32–256 个可见 ASCII 字符，不能含空格或换行。")
        }
    }
}
