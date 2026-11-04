import FolioKit
import SwiftUI

/// 设置 → AI：供应商列表（名字、类型、地址、模型、key）。key 只写不显示，进钥匙串。
struct AISettingsView: View {
    @Environment(AIProviderStore.self) private var providers
    @Environment(\.dismiss) private var dismiss
    @State private var editing: AIProviderConfig?

    var body: some View {
        @Bindable var store = providers
        return VStack(spacing: 0) {
            HStack {
                Text("AI 模型").font(.headline)
                Spacer()
                Menu {
                    Button("Anthropic（Claude）") { editing = AIProviderConfig(name: "Claude", kind: .anthropic) }
                    Button("OpenAI 兼容（OpenAI、DeepSeek、Moonshot、OpenRouter…）") { editing = AIProviderConfig(name: "OpenAI", kind: .openAI) }
                    #if DEBUG
                    Button("假模型（自测）") { editing = AIProviderConfig(name: "假模型", kind: .mock) }
                    #endif
                } label: {
                    Label("添加", systemImage: "plus")
                }
                .fixedSize()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
            Divider()
            if providers.providers.isEmpty {
                ContentUnavailableView("还没有模型", systemImage: "sparkles", description: Text("点「添加」，填 key。key 存在钥匙串里，会跟着 iCloud 钥匙串到你的其他设备。"))
            } else {
                List(selection: $store.selectedID) {
                    ForEach(providers.providers) { p in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.headline)
                                Text("\(p.kind.title) · \(p.model.isEmpty ? "（没填模型）" : p.model)" + (p.models.count > 1 ? "（可选 \(p.models.count) 个）" : "")).font(.caption).foregroundStyle(.secondary)
                                if p.needsKey {
                                    Text(AIKeys.hasKey(for: p.id) ? "key 已存" : "还没填 key").font(.caption).foregroundStyle(AIKeys.hasKey(for: p.id) ? Color.secondary : Color.orange)
                                }
                            }
                            Spacer()
                            if providers.selectedID == p.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            Button { editing = p } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                        }
                        .tag(Optional(p.id))
                        .contentShape(Rectangle())
                        .onTapGesture { providers.selectedID = p.id }
                    }
                    .onDelete { offsets in
                        for i in offsets { providers.remove(providers.providers[i].id) }
                    }
                }
                Text("点一个就是面板里默认用的。左滑 / 删除键去掉。").font(.caption).foregroundStyle(.secondary).padding(8)
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .sheet(item: $editing) { config in
            AIProviderEditor(config: config, isNew: !providers.providers.contains { $0.id == config.id })
                .environment(providers)
        }
    }
}

struct AIProviderEditor: View {
    @State var config: AIProviderConfig
    let isNew: Bool
    @Environment(AIProviderStore.self) private var providers
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var hasKey = false
    @State private var newModel = ""
    @State private var fetching = false
    @State private var fetchError: String?

    var body: some View {
        Form {
            TextField("名字", text: $config.name)
            if config.kind != .mock {
                TextField("地址（base URL）", text: $config.baseURL)
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    #endif
                SecureField("key", text: $key, prompt: Text(hasKey ? "已存，要换就贴新的" : "贴 API key"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                Text(config.kind == .anthropic ? "Anthropic 的 key 以 sk-ant- 开头。" : "OpenAI 填 https://api.openai.com/v1；第三方填它给的地址（到 /v1 为止）。")
                    .font(.caption).foregroundStyle(.secondary)
                modelsSection
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "添加" : "存") {
                    if isNew { providers.add(config) } else { providers.update(config) }
                    if !key.isEmpty { AIKeys.set(key, for: config.id) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(config.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 420, minHeight: 360)
        .onAppear { hasKey = AIKeys.hasKey(for: config.id) }
    }

    /// 可选的模型：点一个当现在用的；加一个 / 去掉；从服务拉一份列表
    private var modelsSection: some View {
        Section {
            ForEach(config.models, id: \.self) { m in
                HStack {
                    Image(systemName: config.model == m ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(config.model == m ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AIProviderConfig.displayName(of: m))
                        if AIProviderConfig.displayName(of: m) != m { Text(m).font(.caption2).foregroundStyle(.tertiary) }
                    }
                    Spacer()
                    Button { config.models.removeAll { $0 == m }; if config.model == m { config.model = config.models.first ?? "" } } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { config.model = m }
            }
            HStack {
                TextField("加一个模型", text: $newModel, prompt: Text(config.kind == .anthropic ? "如 claude-opus-5" : "如 gpt-5、deepseek-chat"))
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                    .onSubmit(addModel)
                Button("加", action: addModel).disabled(newModel.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Button {
                    Task { await fetchModels() }
                } label: {
                    if fetching { ProgressView().controlSize(.small) } else { Text("从服务拉一份列表") }
                }
                .disabled(fetching || (!hasKey && key.isEmpty))
                if let fetchError { Text(fetchError).font(.caption).foregroundStyle(.orange).lineLimit(2) }
                else { Text(hasKey || !key.isEmpty ? "用上面的 key 问它有哪些模型，拉来的接在后面。" : "先填 key 才能拉。").font(.caption).foregroundStyle(.secondary) }
            }
        } header: {
            Text("模型（现在用：\(config.model.isEmpty ? "没选" : AIProviderConfig.displayName(of: config.model))）")
        }
    }

    private func addModel() {
        let m = newModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !m.isEmpty else { return }
        if !config.models.contains(m) { config.models.append(m) }
        if config.model.isEmpty { config.model = m }
        newModel = ""
    }

    private func fetchModels() async {
        var k = key.isEmpty ? (AIKeys.key(for: config.id) ?? "") : key
        #if DEBUG
        if let env = ProcessInfo.processInfo.environment["FOLIO_AI_KEY"], !env.isEmpty { k = env }
        #endif
        guard !k.isEmpty else { return }
        fetching = true
        fetchError = nil
        defer { fetching = false }
        do {
            let list = try await AIClient.listModels(provider: config, key: k)
            for m in list where !config.models.contains(m) { config.models.append(m) }
            if config.model.isEmpty { config.model = config.models.first ?? "" }
            if list.isEmpty { fetchError = "它说没有模型" }
        } catch {
            fetchError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
