# 架构说明（ARCHITECTURE）

> 本文档随每个开发阶段同步更新，作为跨对话理解项目结构与数据流的唯一入口。

## 1. 工程结构

```text
Areyouok.xcodeproj/          三个共享 Scheme，本地 Swift Package 引用
AreyouokApp/                 iOS 17+ SwiftUI 入口、HealthKit 能力和后台任务配置
├── HealthDataLayer/         HealthKit 只读数据源、睡眠整理、模拟数据源
├── AIAnalysisLayer/         DeepSeek 直连、Keychain、发送授权、后端代理预留
├── Assessment/              评估状态、本机历史、后台刷新调度
└── Views/                   主屏、即时自查、趋势与记录、设置
AreyouokWatchApp/            watchOS 10+ SwiftUI 入口
AreyouokWatchWidgets/        WidgetKit 矩形表盘组件与扩展 Info.plist
Packages/AreyouokCore/
├── Package.swift
├── Sources/AreyouokCore/
│   ├── Models/              MetricSample、AssessmentInput、QuickCheckSummary
│   ├── Baseline/            PersonalBaselineEngine、PersonalBaseline
│   ├── Scoring/             Freshness、LocalVitalityEngine、VitalitySnapshot
│   ├── Safety/              SafetyGuardrail
│   ├── Advice/              LocalAdvisor、AdvisorSummary、AdvisorPrompt、AdvisorService 与协议
│   └── Color/               OKLCHColorInterpolator、SRGBColor
└── Tests/AreyouokCoreTests/  固定输入、引擎与服务测试、XCTest 性能测量
```

三个 Target 各自链接本地 `AreyouokCore`。iPhone App 的 `Watch/` 嵌入 Watch App，Watch App 的 `PlugIns/` 嵌入 WidgetKit 扩展。核心包只使用 Swift 与 Foundation。阶段二由 iPhone 接入 HealthKit、Keychain 和 DeepSeek。Watch 即时检测、WatchConnectivity 和表盘数据更新安排在阶段三。

## 2. 一次评估的数据流

1. 调用方传入同一个评估时刻和日历。历史样本进入 `PersonalBaselineEngine.build`，当前样本、场景和体感进入 `AssessmentInput`。睡眠、夜间生命体征样本须标记 `.night`，睡眠汇总的时间取该次睡眠结束时刻。可选睡眠分期作为上下文保留；阶段一睡眠子分使用总睡眠与觉醒分钟数。即时检测摘要中的均值与普通心率样本按时间竞争，避免同一次心率重复计分。
2. 基线采用最近 14 个完整自然日（最多 30 天）。每种指标先取每日中位数，再求跨日中位数与 MAD。心率、HRV 各自区分日间和夜间历史。尺度取 `1.4826 × MAD` 与该指标保守尺度一半中的较大值。1–4 天时个人历史按天数逐步占 20%–80%，第 5 天起完全使用个人统计。手腕温度一律相对本人，有历史才参与。
3. `LocalVitalityEngine.assess` 选取每个指标在各维度中最新的有效读数，保留采样时间与新鲜度。日内样本前 5 分钟权重为 1，至 60 分钟线性降到 0.6，至 6 小时降到 0。标记为夜间且采样时间在本地前一日 18:00 至评估时刻之间，按夜间数据计入；更早的夜间记录只保留时间与过期标记。
4. 偏离量等于“当前值减基线中心，再除以个人波动尺度”。睡眠时长、HRV、血氧偏低会扣分，觉醒时长、静息或日内心率偏高会扣分，呼吸频率和手腕温度向两个方向偏离都可扣分。每偏离一个不利尺度扣 20 分，单项最多扣 100 分。子分从 100 减去按新鲜度加权的平均扣分。夜间有多项达到 20 分有效扣分时，从第二项起每项再扣 5 分，子分最低为 0。
5. 三维权重为 35%、35%、30%，分别乘该维度最可靠样本的新鲜度权重，再按可用权重归一化。总分四舍五入为整数。`VitalitySnapshot` 持有可选总分、等级、子分、各项依据和最多三个主要扣分因素。无有效维度时总分与等级为空。
6. `LocalAdvisor` 立即生成本地建议。`AdvisorService` 先检查 `SafetyGuardrail`、可用分数、Provider 和发送同意，再把 `AdvisorSummary` 交给 `VitalityAdvisorProvider`。摘要使用显式字段和相对时间。服务错误、JSON 无效或关键字段为空时使用本地建议，`AdvisorEvaluation` 告知界面结果来源。
7. 明显不适时显示固定 `safetyAlert`，无需等待网络。解析用的 `resolve(_:for:)` 同样先检查体感。颜色由分数经过四锚点 OKLCH 插值生成，iOS 18 起使用 `MeshGradient`，iOS 17 使用多层渐变。前景取对比度较高的黑或白。

## 3. iPhone 状态与刷新

1. `HealthKitDataSource` 在用户点击后请求读取权限。查询窗口覆盖最近 14 个完整自然日、今天及前一个睡眠边界。睡眠区间合并后按夜汇总，若有多个分期来源，使用分期覆盖最长的来源。分期、睡眠和觉醒分钟数分别统计，区间重叠只计一次。心率、HRV、呼吸和血氧优先用睡眠区间判定夜间，缺该夜睡眠记录时使用本地 00:00–06:00。静息心率保留采样时间，睡眠手腕温度按夜间指标处理。
2. `AssessmentStore` 收到样本后更新基线、分数、证据和本地建议。单项失败会出现在 HealthKit 诊断中。HealthKit 出于隐私不会让 App 区分读取被拒绝与该类型无样本。锁屏保护期间保留内存中的样本，按实际采样时间更新新鲜度，解锁或回前台补读。前台每分钟重算已读样本的新鲜度。
3. `HKObserverQuery` 和系统调度的 `BGAppRefreshTask` 都只刷新本地结果。前台 04:00–12:00 读到更新的夜间样本时，可每天请求一次晨间解读。其他前台自动请求要求距上次请求至少 60 分钟，且活力分相差至少 8 分或同一维度下的一项有效指标的偏离量变化至少一个波动尺度。首次在晨间窗口外运行时记录比较起点。用户主动自查可立即请求。
4. 深度解读需要打开授权，并为当前 HTTPS 地址配置 API Key。Keychain 使用仅本机、解锁后可读的条目，按补全后的请求地址存取。`DeepSeekDirectProvider` 仅发送 `AdvisorPrompt` 和模型所需的请求字段，使用 12 秒超时，避免因重定向把摘要或凭据带到其他地址。无凭据、断网、超时和无效回复均由本地建议接续。
5. 选择明显不适时，`AssessmentStore` 立即应用护栏并取消正在排队或等待的自查解读。异步回复同时校验请求身份、当前场景与体感，以及评分依据是否仍匹配。切换数据源、撤销授权或更改服务设置也会使旧回复失效。
6. `AssessmentHistoryStore` 在应用容器中保存最近 14 天每天最新的有效分数和最近 90 天的自查记录，同文件保存 AI 节流依据。文件采用设备锁屏保护并排除在系统备份之外。模拟数据单独留在内存中，复用本地评分与界面流程。
