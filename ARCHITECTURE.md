# 架构说明（ARCHITECTURE）

> 本文档随每个开发阶段同步更新，作为跨对话理解项目结构与数据流的唯一入口。

## 1. 工程结构

```text
Areyouok.xcodeproj/          三个共享 Scheme，本地 Swift Package 引用
AreyouokApp/                 iOS 17+ SwiftUI 入口、HealthKit 能力和后台任务配置
├── HealthDataLayer/         HealthKit 只读数据源、睡眠整理、模拟数据源
├── AIAnalysisLayer/         DeepSeek 直连、Keychain、发送授权、后端代理预留
├── Assessment/              评估状态、档案偏好、本机历史、后台刷新调度
└── Views/                   RootTabView 与悬浮 Dock、主屏、即时自查、趋势与记录、设置
AreyouokWatchApp/            watchOS 10+ SwiftUI 入口
AreyouokWatchWidgets/        WidgetKit 矩形表盘组件与扩展 Info.plist
Packages/AreyouokCore/
├── Package.swift
├── Sources/AreyouokCore/
│   ├── Models/              MetricSample、AssessmentInput、QuickCheckSummary、NapSummary、UserProfile、SleepSchedule
│   ├── Baseline/            MetricAggregation、PopulationReference、PersonalBaselineEngine、PersonalBaseline
│   ├── Scoring/             HeartbeatRMSSD、Freshness、LocalVitalityEngine、VitalitySnapshot
│   ├── Safety/              SafetyGuardrail
│   ├── Advice/              LocalAdvisor、AdvisorSummary、AdvisorService、DecisionAdvisor、历史记录模型
│   └── Color/               OKLCHColorInterpolator、SRGBColor
└── Tests/AreyouokCoreTests/  固定输入、引擎与服务测试、XCTest 性能测量
```

三个 Target 各自链接本地 `AreyouokCore`。iPhone App 的 `Watch/` 嵌入 Watch App，Watch App 的 `PlugIns/` 嵌入 WidgetKit 扩展。核心包只使用 Swift 与 Foundation。阶段二由 iPhone 接入 HealthKit、Keychain 和 DeepSeek。Watch 即时检测、WatchConnectivity 和表盘数据更新安排在阶段三。

## 2. 一次评估的数据流

1. `MetricSample` 保存原始单位、真实采样时间、昼夜及参考日期。HealthDataLayer 给夜间样本附醒来日期，给日级静息心率附 HealthKit 区间开始日期。夜间样本缺少显式日期时，归日使用常规作息的清醒时段中点，未设置作息时使用 18:00。即时检测均值仍与日内心率按时间竞争。
2. `MetricAggregation` 提供夜间归日和建模域中位数。HRV 分昼夜和 RMSSD/SDNN 建四条基线。HRV 和日内心率先取绝对时间五分钟窗口的中位数，再按窗口等权取中位数。HRV 全程使用自然对数，展示时还原成毫秒。历史各参考日各计一票，先取中位数，再用 1.4826 × MAD 计算尺度。`PopulationReference` 提供人群中心、尺度和软边界，沿用 ADR-014 的平滑过渡。腕温须有个人历史。使用昨日静息心率或日内窗口跨午夜时，取截至前天的基线。
3. `LocalVitalityEngine` 以主睡眠的醒来日和区间选择夜间读数，日级静息心率以醒来时可用的当日或昨日记录为准。睡眠 40%、夜间体征 60%，缺项重归一化。夜间采用单个 HRV 席位（55%）、夜间心率（28.5%）和静息心率（16.5%）。三项夜间门控单独扣分。睡眠恢复用时长（75%）和入睡后觉醒（25%）评分。仅有日内证据时使用低置信度参考底盘。
4. 日内取各候选信号最新读数之前 60 分钟（HRV）或 120 分钟（心率）。RMSSD 优先，超过一小时按权重向 SDNN 平滑接续。普通心率与即时检测按时间竞争，Core 接受可选 `NapSummary`。每个信号的贡献按距最新样本的时间衰减，15、60、240 分钟的权重分别是 1、0.6、0。合计限幅为 −20～+15，门控激活时上限收紧到 +6。最后把底盘和实际修正相加，取整并限制为 0–100。公式见 ADR-015。
5. `VitalitySnapshot` 携带底盘、来源、日内原始与限幅后的修正、夜间门控和两项晨间子分。`MetricEvidence` 携带物理量、样本数、使用的基线、覆盖起止、影响方向和新鲜度。Dashboard 展示评分拆解、主要影响项及过期证据。已有趋势保留记录当时的分数，当日刷新更新当日记录。
6. `LocalAdvisor` 立即生成本地解读。`AdvisorService` 先检查 `SafetyGuardrail`、可用分数、Provider 和发送同意，再把 `AdvisorSummary` 交给 `VitalityAdvisorProvider`。白名单新增晨间底盘、日内实际修正、门控、限幅与低置信度。时间仅按相对分钟发送。未填写体感时仅接受一个可用维度名，本机渲染事实说明。服务错误或无效响应回退到本地解读。
7. 明显不适时显示固定 `safetyAlert`，无需等待网络。解析用的 `resolve(_:for:)` 同样先检查体感。颜色由分数经过四锚点 OKLCH 插值生成，iOS 18 起使用 `MeshGradient`，iOS 17 使用多层渐变。前景取对比度较高的黑或白。

## 3. iPhone 状态与刷新

1. `HealthKitDataSource` 请求只读权限，可用出生日期当场计算年龄段和是否满 65 岁，并读取生理性别。睡眠先合并区间，选择分期覆盖最长的来源，再选每个醒来日的主要睡眠。一般夜间读数按实际睡着区间分类，明确的觉醒间隙排除。缺该夜睡眠资料时按常规入睡至起床时间估算，未配置时使用本地 00:00–06:00。睡眠腕温保留其系统指标语义。HRV 使用主要睡眠的起止时间并扣除明确觉醒段，分期间未标注的间隙也可覆盖读数。iOS 27 起读取原生 RMSSD，已有用户可在设置中补请求读取权限。原生已覆盖的五分钟窗口优先，未覆盖的窗口可从 `HKHeartbeatSeriesQueryDescriptor` 返回的逐跳记录补充。Core 的 `HeartbeatRMSSD` 仅使用连续有效的相邻 RR 差分，以五分钟为单位合并平方和。全夜无可用 RMSSD 时采用夜间 SDNN。
2. `AssessmentStore` 在本机保存年龄段和生理性别的手动覆盖及可选作息。选择跟随苹果健康时，每次健康刷新解析可用档案，缺失项使用中性值。更改档案时立即重算基线、分数和本地建议。作息更改会重新分类内存中的健康样本，并发起本地补读以更新逐跳 RMSSD。出生日期和精确年龄不落盘，档案、作息、基线真实中位数和漂移标记不进入 `AdvisorSummary`。单项失败会出现在 HealthKit 诊断中。锁屏保护期间保留内存中的样本，解锁或回前台补读。前台每分钟重算已读样本的新鲜度。
3. `HKObserverQuery` 和系统调度的 `BGAppRefreshTask` 都只刷新本地结果。前台 04:00–12:00 读到更新的夜间样本时，可每天请求一次晨间解读。其他前台自动请求要求距上次请求至少 60 分钟，且总分、底盘或实际修正相差至少 8 分，或夜间门控状态变化，或同一有效指标的偏离量变化至少一个波动尺度。首次在晨间窗口外运行时记录比较起点。用户主动自查可立即请求。
4. 深度解读需要打开授权，并为当前 HTTPS 地址配置 API Key。Keychain 使用仅本机、解锁后可读的条目，按补全后的请求地址存取。`DeepSeekDirectProvider` 为解读与决策共用 HTTPS 请求通道，使用 12 秒超时并拒绝重定向。解读异常时由本地建议接续，决策异常时在卡片内提示。
5. 选择明显不适时，`AssessmentStore` 立即应用护栏并取消正在排队或等待的自查解读。异步回复同时校验请求身份、当前场景与体感，以及评分依据是否仍匹配。切换数据源、撤销授权或更改服务设置也会使旧回复失效。
6. `AssessmentHistoryStore` 在应用容器中保存最近 14 天每天最新的有效分数和最近 90 天的自查记录。旧记录按原分数读取。AI 节流参考新增可选字段，旧文件可按已有总分和偏离量读取。文件采用设备锁屏保护并排除在系统备份之外。模拟数据留在内存中，复用本地评分与界面流程。

## 4. iPhone 页面与 AI 授权

1. `AreyouokApp` 把同一个 `AssessmentStore` 交给 `RootTabView`，后者为今日、趋势、设置各持有一个 `NavigationStack`。自查由今日页以 `.sheet` 打开。悬浮 Dock 使用底部安全区为滚动内容留空间，输入视图可通过环境中的 `isDockHidden` 控制焦点期间的显示状态。
2. `AdvisorSettings` 在本机分别保存健康摘要与用户输入授权，旧记录缺少 `allowsSendingUserInput` 时按关闭读取。设置页在健康摘要关闭时禁用用户输入开关。任一授权的保存值发生变化，`AssessmentStore` 会取消当前 AI 任务并使该请求的旧回复失效。
3. Core 的 `DailyAssessment` 和 `SelfCheckRecord` 增加评分拆解等可选字段，旧历史 JSON 直接解码。iPhone 仍负责读写受保护的历史文件。自查提交时先保存本机记录，健康数据刷新和标签回写使用同一个记录 ID。
4. 双授权开启时，`AdvisorSummary` 从本次随口记截取前 100 字并识别白名单短语。Prompt 将短语作为独立定界的数据。分数与体感有反差时，可随健康摘要发送近 7 个本地日的最多 14 条摘要，内容限于相对天数、场景、体感、分数与白名单标签。明显不适直接走本地护栏。未填体感时保持可用维度选择流程。
5. `DecisionService` 检查护栏、可用分数和双授权，发送当前摘要与独立定界的问题，接收 `DecisionAdvice`。当前摘要不携带随口记或历史记录。iPhone 通过独立任务和请求 ID 管理单轮回复，使用当前评分依据复核异步结果。提问与回复仅保存在本次界面状态中。
