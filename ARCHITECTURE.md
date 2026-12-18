# 架构说明（ARCHITECTURE）

> 本文档随每个开发阶段同步更新，作为跨对话理解项目结构与数据流的唯一入口。

## 1. 工程结构

```text
Areyouok.xcodeproj/          三个共享 Scheme，本地 Swift Package 引用
AreyouokApp/                 iOS 17+ SwiftUI 入口、HealthKit 能力和后台任务配置
├── HealthDataLayer/         HealthKit 只读数据源、睡眠整理、模拟数据源
├── AIAnalysisLayer/         DeepSeek 直连、Keychain、发送授权、后端代理预留
├── Assessment/              评估状态、档案偏好、本机历史、后台刷新调度
└── Views/                   RootTabView 与悬浮 Dock
    ├── DashboardView.swift  今日评分、训练负荷与依据、共享动态背景及安全提示
    ├── MetricsOverviewView.swift  数据导航栈、三维概览与板块详情
    ├── MetricCurveView.swift      单项历史曲线、基线与周期统计
    ├── AIAssistantOverlayView.swift  今日圆环长按打开的四项 AI 功能与自查表单入口
    ├── AdvisorView.swift    收纳盒入口、内容导航、结构化结果与收藏管理
    ├── SelfCheckView.swift  即时自查表单
    ├── HistoryView.swift    趋势与自查记录
    └── SettingsView.swift   设置
AreyouokWatchApp/            watchOS 10+，原生竖向翻页与检测、自查弹窗
├── WatchDashboardView.swift 今日活力、安全提示及三维分数
├── WatchAdvisorView.swift   建议、自查与检测入口
├── WatchHistoryView.swift   7 天趋势、近期自查与复盘
├── WatchVitalityBackground.swift  全屏暖色背景、卡片、主按钮及安全提示
└── WatchAssessmentStore.swift     本机评估、历史与待发事件
AreyouokWatchWidgets/        WidgetKit 圆形、角落和矩形表盘复杂功能
SyncLayer/                  iPhone 与 Watch 共用的 WatchConnectivity 传输
Packages/AreyouokCore/
├── Package.swift
├── Sources/AreyouokCore/
│   ├── Models/              MetricSample、MetricSeries、AssessmentInput、QuickCheckSummary、NapSummary、WorkoutRecord、ActivityBucket、WorkoutLoadSnapshot、UserProfile、SleepSchedule
│   ├── Baseline/            MetricAggregation、PopulationReference、PersonalBaselineEngine、PersonalBaseline
│   ├── Scoring/             HeartbeatRMSSD、Freshness、LocalVitalityEngine、WorkoutLoadEngine、VitalitySnapshot
│   ├── Sync/                配对同步载荷、事件排序与脱敏历史
│   ├── Safety/              SafetyGuardrail
│   ├── Advice/              LocalAdvisor、AdvisorSummary、AdvisorService、DecisionAdvisor、TrendAdvisor、MetricsAnalysisAdvisor、ImprovementPlanAdvisor、AIInboxRecord 与历史记录模型
│   └── Color/               OKLCHColorInterpolator、SRGBColor
└── Tests/AreyouokCoreTests/  固定输入、引擎与服务测试、XCTest 性能测量
```

三个 Target 各自链接本地 `AreyouokCore`。iPhone App 的 `Watch/` 嵌入 Watch App，Watch App 的 `PlugIns/` 嵌入 WidgetKit 扩展。核心包只使用 Swift 与 Foundation。iPhone 接入 Keychain 和 DeepSeek。两端共用 HealthKit 查询与样本整理，Watch 优先展示 iPhone 的评分快照，并保留本机评分。

## 2. 一次评估的数据流

1. `MetricSample` 保存原始单位、真实采样时间、昼夜及参考日期。HealthDataLayer 给夜间样本附醒来日期，给日级静息心率附 HealthKit 区间开始日期。夜间样本缺少显式日期时，归日使用常规作息的清醒时段中点，未设置作息时使用 18:00。即时检测均值仍与日内心率按时间竞争。
2. `MetricAggregation` 提供夜间归日和建模域中位数。HRV 分昼夜和 RMSSD/SDNN 建四条基线。HRV 和日内心率先取绝对时间五分钟窗口的中位数，再按窗口等权取中位数。HRV 全程使用自然对数，展示时还原成毫秒。历史各参考日各计一票，先取中位数，再用 1.4826 × MAD 计算尺度。`PopulationReference` 提供人群中心、尺度和软边界，沿用 ADR-014 的平滑过渡。腕温须有个人历史。使用昨日静息心率或日内窗口跨午夜时，取截至前天的基线。
3. `LocalVitalityEngine` 以主睡眠的醒来日和区间选择夜间读数，日级静息心率取醒来时可用的当日或昨日记录。夜间 HRV 单席位占 48%，夜间心率和日级静息心率分别占 22% 和 12%。呼吸、腕温和血氧提供 7%／7%／4% 的稳态份额及独立异常扣分。两个及以上显著异常激活 `nightGate`。睡眠恢复用时长（75%）和入睡后觉醒（25%）评分。
4. 日内在各路最新读数之前取 30 分钟，以半衰期 10 分钟汇总五分钟窗口。RMSSD 超过一小时后由 SDNN 平滑接续。独立窗口或另一信号可确认持续偏离。时间更新的即时检测可替代普通心率，Core 也接受可选 `NapSummary`。各信号的 15、60、240 分钟新鲜度是 1、0.6、0。三维子分以 75 为稳态，夜间、睡眠、日内的基础权重为 48%／32%／20%。日内显著偏离时目标权重最高 35%。乘新鲜度后归一化并计算加权总分。门控下正向日内证据无法抬升夜间与睡眠的合成分。公式见 ADR-021。
5. `VitalitySnapshot` 保存可用的三维子分、三维生效权重与夜间门控。`MetricEvidence` 保存 HRV 来源、物理量、样本数、覆盖时段、五分钟窗口数、使用的基线、影响方向和新鲜度。Dashboard 展示各子分、权重、主要影响项和过期证据。已有趋势保留记录当时的分数，当日刷新更新当日记录。
6. `LocalAdvisor` 立即生成本地解读。`AdvisorService` 先检查 `SafetyGuardrail`、可用分数、Provider 和发送同意，再把 `AdvisorSummary` 交给 `VitalityAdvisorProvider`。评分白名单包括三维子分、生效权重、门控与低置信度，时间按相对分钟发送。未填写体感时仅接受一个可用维度名，由本机渲染事实说明。服务错误或无效响应回退到本地解读。
7. 明显不适时显示固定 `safetyAlert`，无需等待网络。解析用的 `resolve(_:for:)` 同样先检查体感。背景调用 `OKLCHColorInterpolator.color(for:)` 经过五锚点 OKLCH 插值取色，iOS 18 起使用 `MeshGradient`，iOS 17 使用多层渐变。文字取对比度较高的黑或白。圆环进度与趋势柱调用 `accentColor(for:)`，共用背景色的色相和插值曲线，降低明度并略提高彩度后转为 sRGB。

`WorkoutLoadEngine` 接收纯 Swift 的 `WorkoutRecord`、`ActivityBucket` 和近期基础代谢参考。先用训练区间的并集扣除活动切片的重叠部分，再用基础代谢将动态能量换算为等效净 METs。达标的未记录运动与已有训练共用 28 天个人参考，并分别衰减过去 24 小时内的残余负荷。`LocalVitalityEngine` 将超出参考的负荷与日内传感器扣分软合并，随后计算小憩加分和夜间门控。快照保存来源与实际减少的日内分，首页显示今日累计等级，展开日内状态可看扣分。总分沿用三维加权。参数见 ADR-032 与 ADR-033。

## 3. iPhone 状态与刷新

1. `HealthKitDataSource` 请求只读权限，可用出生日期当场计算年龄段和是否满 65 岁，并读取生理性别。睡眠先合并区间，选择分期覆盖最长的来源，再选每个醒来日的主要睡眠。一般夜间读数按实际睡着区间分类，明确的觉醒间隙排除。缺该夜睡眠资料时按常规入睡至起床时间估算，未配置时使用本地 00:00–06:00。睡眠腕温保留其系统指标语义。HRV 使用主要睡眠的起止时间并扣除明确觉醒段，分期间未标注的间隙也可覆盖读数。iOS 27 起读取原生 RMSSD，已有用户可在设置中补请求读取权限。原生已覆盖的五分钟窗口优先，未覆盖的窗口可从 `HKHeartbeatSeriesQueryDescriptor` 返回的逐跳记录补充。Core 的 `HeartbeatRMSSD` 仅使用连续有效的相邻 RR 差分，以五分钟为单位合并平方和。全夜无可用 RMSSD 时采用夜间 SDNN。
2. `AssessmentStore` 在本机保存年龄段和生理性别的手动覆盖及可选作息。选择跟随苹果健康时，每次健康刷新解析可用档案，缺失项使用中性值。更改档案时立即重算基线、分数和本地建议。作息更改会重新分类内存中的健康样本，并发起本地补读以更新逐跳 RMSSD。出生日期和精确年龄不落盘，档案、作息、基线真实中位数和漂移标记不进入 `AdvisorSummary`。单项失败会出现在 HealthKit 诊断中。锁屏保护期间保留内存中的样本，解锁或回前台补读。前台每分钟重算已读样本的新鲜度。
3. `HKObserverQuery` 和系统调度的 `BGAppRefreshTask` 都只刷新本地结果。前台 04:00–12:00 读到更新的夜间样本时，可每天请求一次晨间解读。其他前台自动请求要求距上次至少 60 分钟，且达到总分 8 分、日内子分 12 分、日内权重 10 个百分点、夜间门控切换或同一有效指标变化 1 个尺度中的一项。首次比较或从 ADR-015 迁移时记录新快照作为比较起点。用户主动自查可立即请求。
4. DeepSeek 请求需要相应的发送授权，以及当前 HTTPS 地址对应的 API Key。Keychain 使用仅本机、解锁后可读的条目，按补全后的请求地址存取。解读、决策、复盘、三维分析和改进计划共用 `DeepSeekDirectProvider` 的请求通道，使用 `json_object` 响应格式、12 秒超时并拒绝重定向。解读异常时由本地建议接续，其他手动请求在各自的卡片内提示失败原因。
   五类中文回复共用 Core 的 `HealthCommunicationStyle.systemPrompt`。Provider 先发送这条系统消息，再发送含任务要求和去标识化数据的用户消息。未填写体感的状态解读只需选择 `focus` 维度，因此只发送用户消息。
5. 选择明显不适时，`AssessmentStore` 立即应用护栏并取消正在排队或等待的自查解读。异步回复同时校验请求身份、当前场景与体感，以及评分依据是否仍匹配。切换数据源、撤销授权或更改服务设置也会使旧回复失效。
6. `AssessmentHistoryStore` 保存最近 14 天每天最新的有效分数、最近 90 天的自查记录、AI 节流状态，以及按 7 天和 14 天分别存放的最新复盘结果。旧记录按原分数读取。`assessment-history.json` 保存在应用容器中，采用设备锁屏保护并排除在系统备份之外。模拟数据留在内存中，复用本地评分与界面流程。

## 4. iPhone 页面与 AI 授权

1. `RootTabView` 把同一个 `AssessmentStore` 传给今日、数据、收纳盒、趋势和设置，每页各有独立的导航栈。今日、数据和收纳盒共用 `VitalityBackground` 与 `SafetyAlertView`。今日的 220 pt 圆环支持长按 0.45 秒和 VoiceOver 操作，外周光点由 `TimelineView` 与 `Canvas` 绘制。减少动态效果时使用静态光点。圆环打开居中的 `AIAssistantOverlayView`，通过当前 Tab 的 `isDockHidden` 收起 Dock。助手显示解读、体感反差、上次读取时间及 HRV 提示，通过 sheet 打开自查，缺少授权或 Key 时可切到设置。明显不适时弹窗显示固定提示，仅提供自查入口。
2. `AdvisorSettings` 在本机分别保存健康摘要与用户输入授权，旧记录缺少 `allowsSendingUserInput` 时按关闭读取。设置页在健康摘要关闭时禁用用户输入开关。决策提问、随口记短语和本次自查的自定义活动名称需要两项授权，趋势复盘只需要健康摘要授权。任一授权的保存值发生变化，`AssessmentStore` 会取消当前 AI 任务并使该请求的旧回复失效。
3. Core 的 `DailyAssessment` 和 `SelfCheckRecord` 可选保存各维度子分及 `scoringModel`。每日记录同时保存夜间门控，自查可保存随口记原文、标签及 `other` 场景的活动名称。旧 JSON 保留原分、晨间底盘和日内修正，自查刷新和标签回写使用同一个记录 ID。
4. `AdvisorService` 在健康摘要获准且通过明显不适护栏后，按用户输入授权向 `AdvisorSummary` 交付本次自查的活动名称和随口记。活动名称去除首尾空白并限制为 20 字。随口记从前 100 字识别白名单短语。Prompt 将两项数据分别定界。分数与体感有反差时，可随健康摘要发送近 7 个本地日的最多 14 条摘要，内容限于相对天数、场景类别、体感、分数与白名单标签。未填体感时保持可用维度选择流程。
5. 助手的「问一问」接受用户手动输入的一句安排。当提问不可用时，可从卡片切换到设置页。`DecisionService` 检查护栏、可用分数和双授权，发送当前摘要与独立定界的问题，接收 `DecisionAdvice`。决策摘要只使用当前健康快照与场景类别。iPhone 通过独立任务和请求 ID 管理单轮回复，使用当前评分依据复核异步结果。成功后将问题与回复一并写入本机收纳盒。「路演演示 · 58分」在 Store 内等待 400 ms 后生成本地决策，复用同一套护栏、任务取消及快照复核，只写入模拟收纳盒。其余模拟档案继续禁用提问。
6. 「数据」由 `MetricsNavigationView` 管理独立路径。概览展示三维子分与摘要，板块详情列出 6 项夜间体征、2 项睡眠指标和 3 项日内指标。路径深度通过各 Tab 独立的 `isDockHidden` 绑定收起 Dock，系统返回和边缘右滑逐级出栈。单项曲线使用 Swift Charts，缺测时段留空，HRV 来源切换时分段。参考线取同一指标、同一昼夜的个人历史中位数。
7. `AssessmentStore.loadCurveSeries` 在打开单项或切换粒度时调用数据源。动态能量由 HealthKit 统计集合按小时或自然日求和。生理指标按需分批读取该项及所需睡眠资料，先压缩为小时或参考日，再由 Core 的 `MetricSeriesAggregator` 合成周、月。曲线缓存限于内存，前台刷新、重新授权、更改档案及本地健康读取更新时失效。聚合和 HRV 回退见 ADR-034。
8. `MetricsAnalysisService` 返回总体概览、优势、关注信号和数据完整度。`ImprovementPlanService` 按短线或长线收取同一份 `AdvisorSummary.withoutUserContext()`。长线额外使用所选 7 或 14 天的 `TrendReviewWindow.summary(checks:)`。有效记录不足 3 天时，模型仅能选择和排列本机限定的恢复步骤，本机说明记录覆盖。两项服务在发送前校验健康授权、分数和体感，解析时再次检查安全。Store 按功能与周期跟踪任务、请求 ID、输入快照和结果。
9. `AdvisorView` 首页显示记录总数与收藏数，推入内容页时以路径深度收起 Dock。内容按四个分区筛选，默认逐条折叠，支持收藏与删除。五类主动结果使用带类型的 `AIInboxRecord.Payload` 保存。自查只在带记录 ID 的请求取得有效远端解读时入盒，其余手动服务在通过异步复核后入盒。自动解读与跨天复盘沿用各自原有存储路径。真实记录位于受完整文件保护、排除备份的 `AssessmentHistory.aiInbox`，旧文件缺少该可选字段时按空盒读取。模拟模式使用独立的内存历史，维持仅本机预览。

授权后的健康摘要可携带残余负荷等级、与个人参考的比值、距最近运动的分钟数、今日显式训练次数及基线是否建立中。最近活动依据来自活动圆环时传来源枚举，来自已有训练时传粗粒度类别。动态能量、基础代谢、身高、体重、绝对时间、运动名称、路线和设备信息留在本机。运动负荷参与本地建议，明显不适仍直接触发安全提示。

## 5. 手动跨天复盘

1. `HistoryView` 的趋势图和复盘共用 `TrendReviewWindow`。按本地日历取今天及之前 6 或 13 天内每天最新的有效分数，柱高和强调色均取该记录的分数。至少有 3 个有效日，且用户点击生成按钮时，`AssessmentStore` 才尝试请求。发送前还需有健康摘要授权和 API Key，使用实际记录，并通过当前体感护栏。
2. `TrendSummary` 只发送周期长度、相对天数、活力分、记录中的评分拆解和评分版本，以及当天自查的场景类别、体感和白名单标签。`TrendPrompt` 将三维子分与旧版带符号的修正分开解读，并要求区分单日波动与跨天变化。`TrendService` 在发送前校验授权和有效日数，在返回后校验 `TrendInsight` 的四个非空文本字段。
3. `AssessmentStore` 按周期跟踪请求和错误。更改 AI 设置、移除 Key、切换模拟数据或报告明显不适时取消在途复盘，迟到的回复会被丢弃。成功时写入 `AssessmentHistory.trendReviews`，只替换对应周期的 `CachedTrendReview`。它保存生成时间、当时最新日级记录的本机时间以及结构化复盘。重新生成失败时仍可查看上次结果。最新记录时间更新后，页面提示手动重新生成。旧文件缺少缓存字段时按空缓存读取。

## 6. Apple Watch、双端同步与表盘

1. Watch 和 iPhone 编译同一份 HealthKit 读取与样本归日代码。watchOS 27 起可读原生 RMSSD。双方沿用同一套逐跳补缺、SDNN 回退和个人基线规则。Watch 原始样本留在内存中，锁屏时回前台补读。本机评分可复用 iPhone 同日的个人基线，或用最近同步的档案和手表样本自建基线。首次离线使用中性档案。
2. 日常 HealthKit 读取只申请读取权限。首次按「开始检测」时单独申请临时 Workout 会话所需的权限。会话只收集心率，使用单调时钟倒计时，以传感器采样时间去重和聚合。退出路径统一清理并丢弃 builder，系统恢复回调也走停止和丢弃。只有正常收尾且摘要合格时才更新评分并发送。
3. iPhone 在配对会话激活时及状态变化后发布完整 application context，可达时同时发送即时消息。Watch 持久化事件后，可达时发带回执的即时消息，失败或不可达时进入系统队列，还更新独立的最新检测和自查快照。激活、进入前台和解锁时，iPhone 主动读取快照。三条通道共用原始事件 ID 和排序时间。校验接受最多 60 秒未来偏差，记录时间和评分采样时间钳到手机当前时间，新的排序时间单独保存。写入受保护的历史后才确认独立事件。快照同时包含明显不适与检测时先处理安全提示。
4. iPhone 收到新检测后重算当前评估与当日记录，缺当日健康读取时尝试本地补读。锁屏接收的最新自查在能写入时保存，后续进入前台补读和解读。真实历史和模拟状态各自维护。表端真实明显不适仍优先显示，真实检测切回实际数据后按新鲜度参与评分。
5. Watch 刷新或恢复可达时，发送轻量 `requestSync` 即时消息。真实模式下，iPhone 更新评分即发布 `SyncedAssessment`，并在受保护数据可读时响应主动拉取，补读 HealthKit 后强制回传。模拟模式省略评分和个人基线。
6. Watch 缓存最近的 iPhone 评分。总分、三维子分及生效权重、夜间门控按手机结果直接展示。手机可达时使用同一本地日的结果，不可达时最多沿用该次评分 15 分钟。未被手机评分覆盖的新自查、即时检测或明显不适立即使用本机评估。检测事件 ID 用于识别已处理但评分最终采用被动心率的检测。两端权重均显示至多一位小数。
7. Watch App 将当前展示结果的精简快照原子写入 App Group，并请求刷新表盘时间线。WidgetKit 按系统预算刷新。快照在更新满一小时、本地午夜、参与评分的最早日内证据满四小时或断连宽限结束时标记过期，以最早到达者为准。明显不适持续到更新后的明确体感。
8. Watch 通过原生竖向 `TabView` 展示今日、建议和趋势。详情、检测、自查通过独立导航弹窗打开，避免与主页面的表冠翻页抢焦点。收到或提交明显不适后取消检测并返回今日护栏。暖色背景通过 tab 与导航容器覆盖屏幕，watchOS 11 起使用网格渐变，watchOS 10 使用线性与径向渐变。
9. `PhoneState` 可携带精简 AI 建议、最近 7 天分数、最多 14 条脱敏自查和缓存复盘。AI 建议仅在同一自查、同一分档、同一本地日且距生成小于 60 分钟时使用。Watch 趋势按本地日合并有手机记录的日期和本机离线记录，自查按 UUID 合并并优先显示本机当时的评分。评分和个人基线仅在配对设备间同步。载荷上限与裁剪规则见 ADR-030 和 ADR-031。

双端 HealthKit 数据源均可读训练及关联强度。活动圆环按半小时批量读取动态能量与锻炼分钟，复用已读的日间心率，基础能量取过去 14 个完整本地日内有效日总量的中位数。iPhone 观察活动更新，Watch 在既有训练观察与定期刷新中合并读取。单项读取失败记录诊断并回退为空值。两端用系统授权请求状态显示补充读取入口。iPhone 在内存中使用从苹果健康得到的年龄估算最大心率，手动选年龄段或 Watch 离线缺少精确年龄时使用 185 bpm。Watch 优先展示手机的三维拆解，配对可选快照只携带负荷汇总与证据时间。


## 7. iPhone 显示语言

设置页将简体中文或英文选择交给 `AssessmentStore.setLanguage`，用独立的 `appLanguage` 偏好持久化。根视图向当前导航、弹窗和图表注入语言与 Locale。iPhone 文案位于 `AreyouokApp/Localizable.xcstrings`，系统健康授权说明位于 `InfoPlist.xcstrings`。Core 的展示名称、安全提示和本地解读由 `Localization/AppLanguage.swift` 按调用方传入的语言读取包资源。

每个 AI 请求捕获发起时的语言。切换会清理正在执行的任务与可见结果，回调仍须通过请求身份和语言复核才可入盒。旧记录缺少可选语言时按简体中文展示。复盘支持按当前语言重新生成，收纳盒支持显式查看已归档的原文。随口记白名单在本机映射中英文，跨天摘要仍只包含通用标签。
