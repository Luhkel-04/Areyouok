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
│   ├── Baseline/            MetricAggregation、PersonalBaselineEngine、PersonalBaseline
│   ├── Scoring/             HeartbeatRMSSD、Freshness、LocalVitalityEngine、VitalitySnapshot
│   ├── Safety/              SafetyGuardrail
│   ├── Advice/              LocalAdvisor、AdvisorSummary、AdvisorPrompt、AdvisorService 与协议
│   └── Color/               OKLCHColorInterpolator、SRGBColor
└── Tests/AreyouokCoreTests/  固定输入、引擎与服务测试、XCTest 性能测量
```

三个 Target 各自链接本地 `AreyouokCore`。iPhone App 的 `Watch/` 嵌入 Watch App，Watch App 的 `PlugIns/` 嵌入 WidgetKit 扩展。核心包只使用 Swift 与 Foundation。阶段二由 iPhone 接入 HealthKit、Keychain 和 DeepSeek。Watch 即时检测、WatchConnectivity 和表盘数据更新安排在阶段三。

## 2. 一次评估的数据流

1. `MetricSample` 保存原始单位、真实采样时间、昼夜及参考日期。HealthDataLayer 给夜间样本附醒来日期，给日级静息心率附 HealthKit 区间开始日期。无显式参考日期的旧调用方仍可传夜间标记，18:00 后的夜间样本归入次日。即时检测均值仍与日内心率按时间竞争。
2. `MetricAggregation` 提供夜间归日和建模域中位数。历史和当前用同一口径。过去 14 个参考日（可配置至 30 日）各计一票，取跨日中位数和 1.4826 × MAD，尺度下限为工程参考尺度的一半。HRV 在自然对数域统计，展示时还原成毫秒。日间 SDNN、夜间 SDNN、夜间 RMSSD 分开。1–4 天按天数平滑混合工程参考，第 5 天起用个人统计。手腕温度须有个人历史。当前夜整晚排除在历史之外，使用昨日静息心率时取截至前天的基线。
3. `LocalVitalityEngine` 对每项取醒来日的所有有效记录，夜间 HRV 只占一个席位。日级静息心率优先当日，其次昨日，24–36 小时线性衰减。日内只取最新有效读数，新鲜度权重在 5 分钟、60 分钟、6 小时分别为 1、0.6、0。过期证据可在本机查看。
4. 单项从 84 分起算，正常波动有死区，明显偏离平滑扣分，恢复信号可加分。睡眠和日内各自分配指标权重，夜间按 HRV、夜间心率、日级静息心率、呼吸、腕温、血氧分别分配 38%、19%、11%、13%、13%、6%。多组同时明显不利时额外扣分，最高 6 分。夜间心率与日级静息心率仅构成一个并发组。公式和参数见 ADR-012。
5. 三维权重为 35%、35%、30%，分别乘该维度最可靠样本的新鲜度，再归一化并四舍五入。无有效维度时总分与等级为空。`MetricEvidence` 携带被评分的物理量、样本数、使用的基线、最后采样时间和影响方向。Dashboard 直接显示这些字段，逐跳序列只在本机内存处理。已有趋势保留记录当时的分数，当日重新评估会更新当日记录。
6. `LocalAdvisor` 立即生成本地建议。`AdvisorService` 先检查 `SafetyGuardrail`、可用分数、Provider 和发送同意，再把 `AdvisorSummary` 交给 `VitalityAdvisorProvider`。摘要使用显式字段和相对时间。服务错误、JSON 无效或关键字段为空时使用本地建议，`AdvisorEvaluation` 告知界面结果来源。
7. 明显不适时显示固定 `safetyAlert`，无需等待网络。解析用的 `resolve(_:for:)` 同样先检查体感。颜色由分数经过四锚点 OKLCH 插值生成，iOS 18 起使用 `MeshGradient`，iOS 17 使用多层渐变。前景取对比度较高的黑或白。

## 3. iPhone 状态与刷新

1. `HealthKitDataSource` 请求只读权限。睡眠先合并区间，选择分期覆盖最长的来源，再选每个醒来日的主要睡眠。一般夜间读数按该次实际睡着区间分类，明确的觉醒间隙排除。缺该夜睡眠资料时，心率、SDNN、呼吸、血氧以本地 00:00–06:00 估算。睡眠腕温保留其系统指标语义。逐跳序列仅在已记录睡眠内用 `HKHeartbeatSeriesQueryDescriptor` 读取。Core 的 `HeartbeatRMSSD` 对每个序列和独立睡着区间切段、过滤并输出片段值。没有合格片段时继续使用 SDNN，已有用户可在设置中补请求读取权限。
2. `AssessmentStore` 收到样本后更新基线、分数、证据和本地建议。单项失败会出现在 HealthKit 诊断中。HealthKit 出于隐私不会让 App 区分读取被拒绝与该类型无样本。锁屏保护期间保留内存中的样本，按实际采样时间更新新鲜度，解锁或回前台补读。前台每分钟重算已读样本的新鲜度。
3. `HKObserverQuery` 和系统调度的 `BGAppRefreshTask` 都只刷新本地结果。前台 04:00–12:00 读到更新的夜间样本时，可每天请求一次晨间解读。其他前台自动请求要求距上次请求至少 60 分钟，且活力分相差至少 8 分或同一维度下的一项有效指标的偏离量变化至少一个波动尺度。首次在晨间窗口外运行时记录比较起点。用户主动自查可立即请求。
4. 深度解读需要打开授权，并为当前 HTTPS 地址配置 API Key。Keychain 使用仅本机、解锁后可读的条目，按补全后的请求地址存取。`DeepSeekDirectProvider` 仅发送 `AdvisorPrompt` 和模型所需的请求字段，使用 12 秒超时，避免因重定向把摘要或凭据带到其他地址。无凭据、断网、超时和无效回复均由本地建议接续。
5. 选择明显不适时，`AssessmentStore` 立即应用护栏并取消正在排队或等待的自查解读。异步回复同时校验请求身份、当前场景与体感，以及评分依据是否仍匹配。切换数据源、撤销授权或更改服务设置也会使旧回复失效。
6. `AssessmentHistoryStore` 在应用容器中保存最近 14 天每天最新的有效分数和最近 90 天的自查记录，同文件保存 AI 节流依据。文件采用设备锁屏保护并排除在系统备份之外。模拟数据单独留在内存中，复用本地评分与界面流程。
