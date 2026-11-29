import SwiftUI
import AreyouokCore

struct SettingsView: View {
    let store: AssessmentStore
    @State private var baseURL = ""
    @State private var model = ""
    @State private var key = ""
    @State private var allow = false
    @State private var message: String?
    @State private var keyStatus: String?
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                LabeledContent("服务", value: "DeepSeek")
                TextField("HTTPS Base URL", text: $baseURL)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("服务地址")
                    .onChange(of: baseURL) { _, _ in updateKeyStatus() }
                TextField("模型名称", text: $model)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("模型名称")
                SecureField(keyStatus ?? "API Key", text: $key)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("API Key")
                Toggle("允许发送健康摘要", isOn: $allow)
                Button("保存 AI 设置") { save() }
                if keyStatus == "已配置 API Key" {
                    Button("移除此地址的 API Key", role: .destructive) { removeKey() }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("AI 解读")
            } footer: {
                Text("开启并保存后，会将活力分、相对基线偏差、新鲜度、场景和体感发到所填服务地址。API Key 只保存在本机钥匙串。")
            }
            healthSection
            Section {
                Picker("模拟数据", selection: Binding(get: { store.mockProfile }, set: { profile in
                    Task { await store.setMockProfile(profile) }
                })) {
                    Text("关闭，使用苹果健康").tag(nil as MockProfile?)
                    ForEach(MockProfile.allCases) { profile in Text(profile.title).tag(Optional(profile)) }
                }
            } header: {
                Text("模拟数据调试")
            } footer: {
                Text("模拟样本和自查在本次运行中单独保存，不会写入苹果健康或发送给 AI。")
            }
            Section("关于") { Text(SafetyGuardrail.disclaimer).font(.footnote) }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            baseURL = store.settings.baseURL
            model = store.settings.model
            allow = store.settings.allowsSending
            loaded = true
            updateKeyStatus()
        }
    }

    private var healthSection: some View {
        Section {
            if store.mockProfile != nil {
                Text("当前正在使用模拟数据。")
            } else {
                Text(store.healthStatus.message ?? (store.snapshot.score == nil
                    ? "已完成读取，目前没有足够的可用样本。"
                    : "已读到可用于评分的健康样本。"))
                if let read = store.lastReadAt {
                    LabeledContent("上次读取", value: read.formatted(date: .abbreviated, time: .shortened))
                }
                if !store.failedMetrics.isEmpty {
                    Text("本次读取失败：\(store.failedMetrics.map(\.title).sorted().joined(separator: "、"))")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let enabled = store.backgroundDelivery {
                    LabeledContent("HealthKit 后台投递", value: enabled ? "已注册" : "部分或全部未注册")
                }
                Button("请求苹果健康读取权限") { Task { await store.requestHealthAccess() } }
                    .disabled(store.isRequestingHealthAccess || store.healthStatus == .unavailable)
                Button("重新读取") { Task { await store.refreshForeground() } }
            }
        } header: {
            Text("HealthKit 诊断")
        } footer: {
            Text("若未读到样本，可在 iPhone 的「健康 → 个人头像 → App 和服务」检查 Areyouok 的读取权限。")
        }
    }

    private func save() {
        do {
            try store.saveAdvisorSettings(baseURL: baseURL, model: model, key: key, allow: allow)
            key = ""
            updateKeyStatus()
            message = "已保存。"
        } catch {
            message = (error as? AdvisorSettingsError)?.errorDescription ?? "暂时无法保存设置。"
        }
    }

    private func removeKey() {
        do {
            try store.removeKey(for: baseURL)
            key = ""
            updateKeyStatus()
            message = "已移除 API Key。"
        } catch {
            message = (error as? AdvisorSettingsError)?.errorDescription ?? "暂时无法移除 API Key。"
        }
    }

    private func updateKeyStatus() {
        guard let endpoint = try? AdvisorSettings.endpoint(for: baseURL) else { keyStatus = nil; return }
        do {
            keyStatus = try AdvisorKeychain.read(for: endpoint) == nil ? nil : "已配置 API Key"
        } catch {
            keyStatus = nil
        }
    }
}
