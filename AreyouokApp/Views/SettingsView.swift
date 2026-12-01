import SwiftUI
import AreyouokCore

struct SettingsView: View {
    let store: AssessmentStore
    @Environment(\.isDockHidden) private var isDockHidden
    @FocusState private var focusedField: AIField?
    @State private var baseURL = ""
    @State private var model = ""
    @State private var key = ""
    @State private var allow = false
    @State private var allowUserInput = false
    @State private var message: String?
    @State private var keyStatus: String?
    @State private var loaded = false
    @State private var bedtimeMinutes = 23 * 60
    @State private var wakeMinutes = 7 * 60

    private enum AIField: Hashable {
        case baseURL, model, key
    }

    private struct AgeChoice: Hashable {
        let band: AgeBand?
        var olderAdult = false
    }

    private static let ageChoices = [AgeChoice(band: nil), .init(band: .unspecified), .init(band: .age18To29),
                                     .init(band: .age30To39), .init(band: .age40To49), .init(band: .age50To59),
                                     .init(band: .age60To69), .init(band: .age60To69, olderAdult: true),
                                     .init(band: .age70Plus)]
    private static let clockZone = TimeZone(secondsFromGMT: 0)!

    var body: some View {
        Form {
            profileSection
            Section {
                LabeledContent("服务", value: "DeepSeek")
                TextField("HTTPS Base URL", text: $baseURL)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("服务地址")
                    .focused($focusedField, equals: .baseURL)
                    .onChange(of: baseURL) { _, _ in updateKeyStatus() }
                TextField("模型名称", text: $model)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("模型名称")
                    .focused($focusedField, equals: .model)
                SecureField(keyStatus ?? "API Key", text: $key)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityLabel("API Key")
                    .focused($focusedField, equals: .key)
                Toggle("允许发送健康摘要", isOn: $allow)
                Toggle("允许发送我的提问和自查输入", isOn: Binding(
                    get: { allow && allowUserInput },
                    set: { allowUserInput = $0 }
                ))
                    .disabled(!allow)
                Button("保存 AI 设置") { save() }
                if keyStatus == "已配置 API Key" {
                    Button("移除此地址的 API Key", role: .destructive) { removeKey() }
                }
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                Text("AI 解读")
            } footer: {
                Text("开启健康摘要授权并保存后，AI 解读可将去标识化的活力分、相对基线偏差、新鲜度、场景和体感发到所填服务地址。手动生成趋势复盘时，也会发送所选周期的去标识化记录。两项授权均开启后，今日页可发送你提交的一句话提问，本次自查可发送你填写的活动名称和随口记中识别到的通用短语。随口记原文留在本机。API Key 只保存在本机钥匙串。")
            }
            .submitLabel(.done)
            .onSubmit { focusedField = nil }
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
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: focusedField) { _, field in
            isDockHidden.wrappedValue = field != nil
        }
        .onDisappear {
            if focusedField != nil { isDockHidden.wrappedValue = false }
        }
        .onAppear {
            guard !loaded else { return }
            baseURL = store.settings.baseURL
            model = store.settings.model
            allow = store.settings.allowsSending
            allowUserInput = store.settings.allowsSendingUserInput
            if let schedule = store.profilePreferences.sleepSchedule {
                bedtimeMinutes = schedule.bedtimeMinutes
                wakeMinutes = schedule.wakeMinutes
            }
            loaded = true
            updateKeyStatus()
        }
    }

    private var profileSection: some View {
        Section {
            Picker("年龄段", selection: Binding(get: {
                let saved = store.profilePreferences
                return AgeChoice(band: saved.ageBand, olderAdult: saved.isOlderAdult)
            }, set: { choice in
                var saved = store.profilePreferences
                saved.ageBand = choice.band
                saved.isOlderAdult = choice.olderAdult
                store.updateProfile(saved)
            })) {
                ForEach(Self.ageChoices, id: \.self) { choice in
                    Text(ageTitle(choice)).tag(choice)
                }
            }
            Picker("生理性别", selection: Binding(get: { store.profilePreferences.sex }, set: { sex in
                var saved = store.profilePreferences
                saved.sex = sex
                store.updateProfile(saved)
            })) {
                Text("跟随苹果健康").tag(nil as BiologicalSex?)
                Text("未指定").tag(Optional(BiologicalSex.unspecified))
                Text("男").tag(Optional(BiologicalSex.male))
                Text("女").tag(Optional(BiologicalSex.female))
            }
            Toggle("设置常规作息", isOn: Binding(get: { store.profilePreferences.sleepSchedule != nil }, set: { enabled in
                if enabled && bedtimeMinutes == wakeMinutes {
                    bedtimeMinutes = 23 * 60
                    wakeMinutes = 7 * 60
                }
                saveSchedule(enabled: enabled)
            }))
            if store.profilePreferences.sleepSchedule != nil {
                DatePicker("常规入睡", selection: timeBinding($bedtimeMinutes), displayedComponents: .hourAndMinute)
                DatePicker("常规起床", selection: timeBinding($wakeMinutes), displayedComponents: .hourAndMinute)
                if bedtimeMinutes == wakeMinutes {
                    Text("入睡和起床时间需要不同。当前仍使用上次有效的作息。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("个人档案与作息")
        } footer: {
            Text("档案仅在本机用于评分。苹果健康无档案时使用中性参考值。睡眠记录缺失时，按常规作息估算夜间时段。")
        }
        .environment(\.timeZone, Self.clockZone)
    }

    private func ageTitle(_ choice: AgeChoice) -> String {
        switch choice.band {
        case nil: "跟随苹果健康"
        case .unspecified?: "未指定"
        case .age18To29?: "18–29 岁"
        case .age30To39?: "30–39 岁"
        case .age40To49?: "40–49 岁"
        case .age50To59?: "50–59 岁"
        case .age60To69?: choice.olderAdult ? "65–69 岁" : "60–64 岁"
        case .age70Plus?: "70 岁及以上"
        }
    }

    private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(get: { Date(timeIntervalSinceReferenceDate: Double(minutes.wrappedValue * 60)) }, set: { time in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = Self.clockZone
            calendar.locale = .current
            let components = calendar.dateComponents([.hour, .minute], from: time)
            guard let hour = components.hour, let minute = components.minute else { return }
            minutes.wrappedValue = hour * 60 + minute
            saveSchedule(enabled: true)
        })
    }

    private func saveSchedule(enabled: Bool) {
        var saved = store.profilePreferences
        if enabled {
            guard let schedule = SleepSchedule(bedtimeMinutes: bedtimeMinutes, wakeMinutes: wakeMinutes) else { return }
            saved.sleepSchedule = schedule
        } else {
            saved.sleepSchedule = nil
        }
        store.updateProfile(saved)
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
                if #available(iOS 27.0, *) {
                    Text("升级后可点上方「请求苹果健康读取权限」，补充授权 RMSSD。")
                }
        }
    }

    private func save() {
        do {
            try store.saveAdvisorSettings(baseURL: baseURL, model: model, key: key, allow: allow,
                                          allowUserInput: allowUserInput)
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
