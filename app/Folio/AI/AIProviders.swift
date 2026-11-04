import FolioKit
import Foundation
import Observation
import Security

/// 接哪家（AI 协作设计稿第三段）。OpenAI 兼容一套代码：OpenAI 本身填官方地址，第三方（DeepSeek、Moonshot、OpenRouter……）填各自的 base URL。
enum AIProviderKind: String, Codable, CaseIterable, Sendable {
    case anthropic
    case openAI
    /// 假的（自测用，Debug 版才显示）：回几句固定的话，用户话里写「原文=>新文」就当改法交出来
    case mock

    var title: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI 兼容"
        case .mock: "假模型（自测）"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .anthropic: "https://api.anthropic.com"
        case .openAI: "https://api.openai.com/v1"
        case .mock: ""
        }
    }

    var defaultModel: String {
        switch self {
        case .anthropic: "claude-sonnet-5-5"
        case .openAI: ""
        case .mock: "mock"
        }
    }

    /// 一开始列出来可选的几个（设置里能加减，也能从服务拉一份）
    var presetModels: [String] {
        switch self {
        case .anthropic: ["claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-1", "claude-haiku-5-5"]
        case .openAI: []
        case .mock: ["mock"]
        }
    }
}

struct AIProviderConfig: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var kind: AIProviderKind
    var baseURL: String
    /// 现在用的模型
    var model: String
    /// 可选的模型（面板上一键切；设置里加减）
    var models: [String]

    init(id: UUID = UUID(), name: String, kind: AIProviderKind, baseURL: String? = nil, model: String? = nil, models: [String]? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.baseURL = baseURL ?? kind.defaultBaseURL
        self.model = model ?? kind.defaultModel
        self.models = models ?? kind.presetModels
    }

    private enum CodingKeys: String, CodingKey { case id, name, kind, baseURL, model, models }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(AIProviderKind.self, forKey: .kind)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        model = try c.decode(String.self, forKey: .model)
        // 早先版本存的没有 models：预设 + 当时填的那个
        var list = try c.decodeIfPresent([String].self, forKey: .models) ?? kind.presetModels
        if !model.isEmpty, !list.contains(model) { list.insert(model, at: 0) }
        models = list
    }

    var needsKey: Bool { kind != .mock }

    /// 面板上显示的模型名：`claude-sonnet-5-5` → 「Sonnet 5.5」，`gpt-5` → 「gpt-5」
    static func displayName(of model: String) -> String {
        var id = model
        if id.hasPrefix("claude-") { id.removeFirst(7) }
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 2, parts.dropFirst().allSatisfy({ Int($0) != nil }) else { return model }
        return parts[0].prefix(1).uppercased() + parts[0].dropFirst() + " " + parts.dropFirst().joined(separator: ".")
    }
}

/// 供应商列表和选中的那个（UserDefaults）；key 在钥匙串（AIKeys）。
@MainActor
@Observable
final class AIProviderStore {
    private enum Keys {
        static let providers = "aiProviders"
        static let selected = "aiSelectedProvider"
    }

    var providers: [AIProviderConfig] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(providers), forKey: Keys.providers) }
    }
    var selectedID: UUID? {
        didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: Keys.selected) }
    }

    init() {
        let d = UserDefaults.standard
        var list = d.data(forKey: Keys.providers).flatMap { try? JSONDecoder().decode([AIProviderConfig].self, from: $0) } ?? []
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-FolioAIMock"), !list.contains(where: { $0.kind == .mock }) {
            list.insert(AIProviderConfig(name: "假模型", kind: .mock), at: 0)
        }
        #endif
        providers = list
        selectedID = d.string(forKey: Keys.selected).flatMap(UUID.init(uuidString:)) ?? list.first?.id
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-FolioAIMock") { selectedID = list.first { $0.kind == .mock }?.id }
        #endif
    }

    var selected: AIProviderConfig? {
        providers.first { $0.id == selectedID } ?? providers.first
    }

    func add(_ config: AIProviderConfig) {
        providers.append(config)
        if selectedID == nil { selectedID = config.id }
    }

    func update(_ config: AIProviderConfig) {
        if let i = providers.firstIndex(where: { $0.id == config.id }) { providers[i] = config }
    }

    /// 面板上切模型：选中那家、用那个模型（不在它列表里的也记进去）
    func select(provider id: UUID, model: String) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[i].model = model
        if !providers[i].models.contains(model) { providers[i].models.append(model) }
        selectedID = id
    }

    func remove(_ id: UUID) {
        providers.removeAll { $0.id == id }
        AIKeys.set(nil, for: id)
        if selectedID == id { selectedID = providers.first?.id }
    }
}

/// key 存哪：数据保护钥匙串（iCloud 钥匙串同步，三端一份；正规签名的版本能用）。临时签名的 Mac 调试版没这个权限（-34018），
/// 退回 App 自己的数据目录（`Application Support/AI/keys.json`，0600，只有当前用户的账户能读）。**不用登录钥匙串**：临时签名每次编译都变，
/// 登录钥匙串会每次弹「输入密码」。只写不显示。
enum AIKeys {
    private static let service = "com.ethanys.folio.ai"
    private static var fileURL: URL { URL.applicationSupportDirectory.appendingPathComponent("AI/keys.json") }

    static func key(for id: UUID) -> String? {
        if let k = keychainKey(for: id), !k.isEmpty { return k }
        return fileKeys()[id.uuidString]
    }

    static func hasKey(for id: UUID) -> Bool { !(key(for: id) ?? "").isEmpty }

    static func set(_ key: String?, for id: UUID) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var query = base(id)
        query[kSecUseDataProtectionKeychain as String] = true
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        SecItemDelete(query as CFDictionary)
        var files = fileKeys()
        files[id.uuidString] = nil
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { writeFileKeys(files); return }
        var add = base(id)
        add[kSecValueData as String] = data
        add[kSecAttrSynchronizable as String] = true
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        add[kSecUseDataProtectionKeychain as String] = true
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess { writeFileKeys(files); return }
        DebugLog.write("ai key: data protection keychain failed \(status), keeping it in app data")
        files[id.uuidString] = trimmed
        writeFileKeys(files)
    }

    private static func keychainKey(for id: UUID) -> String? {
        var query = base(id)
        query[kSecUseDataProtectionKeychain as String] = true
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func fileKeys() -> [String: String] {
        (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    private static func writeFileKeys(_ keys: [String: String]) {
        let url = fileURL
        if keys.isEmpty { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(keys) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func base(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }
}
