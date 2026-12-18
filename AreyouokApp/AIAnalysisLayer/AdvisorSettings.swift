import Foundation
import Security
import AreyouokCore

struct AdvisorSettings: Codable, Equatable {
    static let defaultBaseURL = "https://api.deepseek.com"
    static let defaultModel = "deepseek-chat"

    var baseURL = Self.defaultBaseURL
    var model = Self.defaultModel
    var allowsSending = false
    var allowsSendingUserInput = false

    func provider() throws -> DeepSeekDirectProvider? {
        guard allowsSending else { return nil }
        let endpoint = try Self.endpoint(for: baseURL)
        guard let key = try AdvisorKeychain.read(for: endpoint) else { return nil }
        return DeepSeekDirectProvider(endpoint: endpoint, model: model, apiKey: key)
    }

    static func endpoint(for baseURL: String) throws -> URL {
        guard var parts = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
        else { throw AdvisorSettingsError.invalidURL }
        parts.host = host
        parts.scheme = "https"
        if parts.port == 443 { parts.port = nil }
        let path = parts.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        parts.percentEncodedPath = path.isEmpty ? "" : "/" + path
        guard let url = parts.url else { throw AdvisorSettingsError.invalidURL }
        if url.path.hasSuffix("/chat/completions") { return url }
        return url.appending(path: "chat/completions")
    }
}

extension AdvisorSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        baseURL = try values.decode(String.self, forKey: .baseURL)
        model = try values.decode(String.self, forKey: .model)
        allowsSending = try values.decode(Bool.self, forKey: .allowsSending)
        allowsSendingUserInput = try values.decodeIfPresent(Bool.self, forKey: .allowsSendingUserInput) ?? false
    }
}

enum AdvisorSettingsError: LocalizedError {
    case invalidURL, emptyModel, keychain, invalidKey

    var errorDescription: String? { message(in: .zhHans) }

    func message(in language: AppLanguage) -> String? {
        switch self {
        case .invalidURL: language.ui("请输入不含账号、查询参数或片段的 HTTPS 地址。")
        case .emptyModel: language.ui("请输入模型名称。")
        case .keychain: language.ui("暂时无法访问系统钥匙串。请解锁设备后重试。")
        case .invalidKey: language.ui("API Key 不能包含空格或换行。")
        }
    }
}

enum AdvisorKeychain {
    private static let service = "Areyouok.DeepSeek"

    static func read(for endpoint: URL) throws -> String? {
        var query = identity(for: endpoint)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw AdvisorSettingsError.keychain }
        return key
    }

    static func save(_ key: String, for endpoint: URL) throws {
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AdvisorSettingsError.invalidKey
        }
        let query = identity(for: endpoint)
        let value = [kSecValueData as String: Data(key.utf8)]
        let updated = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw AdvisorSettingsError.keychain }
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AdvisorSettingsError.keychain }
    }

    static func remove(for endpoint: URL) throws {
        let status = SecItemDelete(identity(for: endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AdvisorSettingsError.keychain }
    }

    private static func identity(for endpoint: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: endpoint.absoluteString]
    }
}

struct AdvisorConsent: HealthDataPrivacyConsentManager {
    let granted: Bool
    func allowsSendingHealthSummary() async -> Bool { granted }
}
