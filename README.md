# Areyouok

极简、克制、具备动态情绪色彩反馈的个人身体活力评估应用（iPhone + Apple Watch）。

通过只读读取 Apple Watch 写入苹果「健康（HealthKit）」的睡眠、心率/HRV、生命体征及训练活动数据，结合**本地个人基线与确定性活力分引擎**和**大模型（DeepSeek）情景化解读**，回答一个核心问题：**“我现在精力够不够？应该继续当前活动，还是放缓节奏或立即休息？”**

## 当前状态

- **开发进度**：阶段一至阶段三功能，以及 iPhone 端五页交互、指标曲线、AI 助手收纳盒与双轨训练负荷均已完成并合入 `main`；当前正处于**阶段四（真机联调与实测数据沉淀）**。
- **目标平台**：iOS 17+（兼容 iOS 18 `MeshGradient`）/ watchOS 10+（兼容 watchOS 11）
- **本地验证**：`AreyouokCore` **168/168** 项 XCTest 全部通过（Debug 单次评分约 `0.063 ms`，30 天个人基线计算约 `0.51 ms`）；iPhone、Watch App 与 Watch Widgets 模拟器及设备平台无签名构建通过。

## 阶段进度

- [x] **阶段一**：工程骨架与 `AreyouokCore`（纯 Swift 核心逻辑 + 单元测试）
- [x] **阶段二**：HealthKit 数据层 + DeepSeek 集成 + iPhone 端完整体验
- [x] **阶段三**：Apple Watch 端 + 30s/60s 即时检测 + 双端同步 + 表盘复杂功能
- [x] **阶段三+ 体验升级**：方案 A+ 评分引擎、训练与活动圆环双轨负荷、11 项指标多粒度历史曲线、今日圆环 AI 助手与结果收纳盒、五锚点 OKLCH 动态配色与玻璃悬浮 Dock
- [ ] **阶段四**：真机联调、长期佩戴实测与量化指标沉淀（见 [`PROBE_REPORT.md`](./PROBE_REPORT.md)）

## 核心特性

### 1. 方案 A+ 双引擎架构（本地确定性评分 + 大模型情景解读）
- **本地确定性引擎（离线毫秒级出分）**：按**夜间生命体征（48%）**、**睡眠恢复（32%）**、**日内状态（20%）**三维加权，以 `75` 分为稳态基准。日内持续偏离时日内目标权重最高升至 `35%`；夜间出现两项及以上显著异常时触发 `nightGate`（夜间门控），避免日内正向读数过度掩盖夜间风险。
- **个人稳健基线与 HRV 精细建模**：回溯 14 天个人有效历史，以中位数（Median）+ MAD 建模，并在冷启动阶段平滑衔接人群参考值与长期漂移软校正。HRV 在自然对数域按 5 分钟窗口等权汇总，优先采用原生 RMSSD（iOS 27 / watchOS 27 起）及逐跳 RR 片段补缺，缺失时自动回退 SDNN。
- **训练与活动圆环双轨负荷**：同时读取苹果健康显式训练记录与半小时活动圆环动态能量，按基础代谢归一化为等效净 METs 并与训练时段并集去重，将 24 小时内残余负荷纳入日内评分。
- **DeepSeek 情景化解读与平滑降级**：支持状态解读、「问一问」单轮决策、三维数据分析、短/长线恢复与改进计划以及 7/14 天跨天状态复盘。无网、未授权或超时时自动回退本地规则建议。

### 2. 安全护栏与隐私边界
- **主观不适最高优先级**：只要用户自查选择「明显不适」，代码层立即触发 `safetyAlert`，在顶部固定显示停止活动、休息及必要时就医的提示，并拦截 AI 决策与不当鼓励。
- **严格脱敏与双级授权**：云端请求仅发送去标识化数值摘要与相对时间，严禁携带姓名、出生日期、设备标识等 PII。设置页独立控制「允许发送健康摘要」与「允许发送提问与随口记」两级开关，API Key 仅存本机 Keychain 并按服务地址隔离。
- **可扩展服务边界**：通过 `VitalityAdvisorProvider` 抽象 AI 服务，默认直连 DeepSeek，同时预留 `RemoteProxyAdvisorProvider` 后端代理扩展接口。

### 3. iPhone 五页悬浮 Dock 体验
- **今日**：五锚点 OKLCH 感知均匀动态暖色背景（暖陶红 → 暖鼠尾草绿）、220 pt 活力分圆环与随分值变化的环绕光点、今日负荷与可展开三维评分依据；长按圆环呼出居中 AI 助手悬浮窗。
- **数据**：夜间体征、睡眠恢复、日内状态三维概览及 11 项生理指标详情，基于 Swift Charts 提供小时/日/周/月曲线、个人中位数参考线、缺测留空、HRV 来源分段与单点浮窗查看。
- **收纳盒**：独立线条插画开盒动效，本机归档五类主动 AI 结果（支持分区筛选、收藏与删除；自动解读不入盒）。
- **趋势**：7/14 天每日活力柱状图、近期即时自查记录（含随口记与白名单标签）及手动跨天复盘。
- **设置**：个人档案与跨午夜/夜班作息配置、AI 授权与 Keychain 管理、HealthKit 诊断与内置多场景离线模拟调试器。

### 4. Apple Watch 离线协同与表盘复杂功能
- **三页竖向原生导航**：今日（全屏暖色背景与三维分数）、建议（自查与检测入口）、趋势（7 天活力与复盘）。
- **双端一致与离线兜底**：配对可达时优先展示 iPhone 真实评分快照，断连 15 分钟内沿用并在超时后自动切回手表独立本地评分；离线自查与检测本地排队，重连后同步去重。
- **零污染 30s / 60s 即时检测**：基于 `HKWorkoutSession` + `HKLiveWorkoutBuilder` 搭配呼吸引导采集高频实时心率流，结束后调用 `discardWorkout()` 丢弃临时会话，避免向苹果「健身」写入虚假训练记录。
- **WidgetKit 表盘复杂功能**：提供圆形、角落与矩形样式，覆盖缺分、过期与明显不适状态。

## 架构概览

```text
Areyouok/
├── Packages/AreyouokCore/    # 纯 Swift 共享核心包（模型、基线、A+ 评分、训练负荷、安全护栏、Prompt、OKLCH 配色、同步协议）
├── AreyouokApp/              # iPhone 端（HealthKit 数据层、DeepSeek/Keychain、评估与历史存储、五页 SwiftUI 界面）
├── AreyouokWatchApp/         # Apple Watch 端（离线评分、30s/60s 即时检测、三页原生界面）
├── AreyouokWatchWidgets/     # WidgetKit 表盘复杂功能
└── SyncLayer/                # iPhone ↔ Apple Watch 共用的 WatchConnectivity 同步层
```

```text
HealthKit 样本 + 训练/活动圆环 (+ Watch 30s/60s 即时心率)
   │
   ▼
PersonalBaselineEngine（14 天中位数/MAD 基线 + 人群参考平滑过渡 + Freshness）
   │
   ▼
LocalVitalityEngine & WorkoutLoadEngine（方案 A+ 三维子分、动态权重、夜间门控、残余负荷）
   │
   ├──▶ SafetyGuardrail（主观明显不适最高优先级拦截）
   ├──▶ OKLCHColorInterpolator（五锚点感知均匀动态背景与强调色）
   └──▶ VitalityAdvisorProvider（脱敏摘要 → DeepSeek 结构化回复 / 本地降级）
          │
          ▼
     WatchConnectivity 同步（iPhone ↔ Apple Watch ↔ Watch Widgets）
```

## 读懂一次评估

引擎先将当日各项指标与个人 14 天基线比较，得出三个以 `75` 分为稳态基准的子分，再按**夜间生命体征 48%、睡眠恢复 32%、日内状态 20%**的基础权重合成总分：

- 当日内状态出现持续偏离时，日内目标权重最高提升至 **35%**，更灵敏反映当下负荷或恢复变化；
- 某维度缺测或日内证据超过 4 小时过期时，其余可用维度会自动按比例重归一化；所有维度均缺乏依据时显示「数据不足」；
- 若夜间同时出现两项及以上显著异常，触发**夜间门控**，限制正向日内证据将总分过度拉高；
- 一旦自查选择**「明显不适」**，立即触发本地安全护栏并覆盖所有日常建议。活力评估仅供日常参考，不构成医疗诊断。

## 开发与运行

### 1. 运行核心包单元测试（离线）

```sh
swift test --package-path Packages/AreyouokCore
```

### 2. 使用 Xcode 运行与模拟调试

用 Xcode 打开 `Areyouok.xcodeproj`，选择 `AreyouokApp` Scheme 在 iPhone 模拟器运行。进入「设置 → 模拟数据调试」，可切换「恢复良好」「力量训练后 2 小时」「活动圆环运动后 90 分钟」等预设场景，离线体验完整评分依据、多粒度曲线、趋势和自查流程。iPhone Scheme 会一并构建嵌入的 Watch App 与表盘组件，请在 Xcode 中安装 iOS 与 watchOS 平台支持。

```sh
xcodebuild -project Areyouok.xcodeproj -scheme AreyouokApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Areyouok.xcodeproj -scheme AreyouokWatchApp -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Areyouok.xcodeproj -scheme AreyouokWatchWidgets -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

### 3. 在真机上配置 Signing 和 HealthKit

1. 在 Xcode 的 `Settings → Accounts` 登录 Apple ID。打开工程，选择 `AreyouokApp` Target 的 `Signing & Capabilities`，勾选 `Automatically manage signing`，并选择支持 HealthKit 的开发团队。若 `Personal Team` 无法签出 HealthKit，请选择具备该能力的 Apple Developer Program 团队。
2. `AreyouokWatchApp` 和 `AreyouokWatchWidgets` 为嵌入目标，请为它们选择同一团队。若提示 Bundle Identifier 已占用，请为三个目标统一更换专属前缀（例如 `com.yourname.areyouok`、`.watchkitapp`、`.watchkitapp.widgets`），并在 Watch App 的 Build Settings 中将 `WKCompanionAppBundleIdentifier` 同步为 iPhone 的 Bundle ID。
3. 确认 `AreyouokApp → Signing & Capabilities` 包含 **HealthKit**、**Background Delivery** 与 **Background Modes → Background fetch**。
4. 连接并解锁 iPhone（必要时在「设置 → 隐私与安全性 → 开发者模式」开启 Developer Mode），在 Xcode 选择真机并点击 Run。
5. 在 App 主屏点击「连接苹果健康」按需授权读取权限，也可随时在「设置 → HealthKit 诊断」查看权限与上次读取时间。

### 4. 在真表上启用即时检测和表盘

1. 核对 `AreyouokWatchApp` 的 **HealthKit**、**Background Modes → Workout processing** 和 **App Groups**，并在 `AreyouokWatchWidgets` 中启用同一 App Group（默认 `group.org.areyouok.app.watch`；如需替换，请在两处 entitlements 与 `WidgetSnapshotStore.group` 中同步修改）。
2. 保持 iPhone 与 Apple Watch 配对，在 Watch App 中授权健康读取；首次使用「即时检测」时系统会额外询问临时 Workout 会话权限。
3. 长按表盘编辑复杂功能，在圆形、角落或矩形槽位中选择「身体活力」。详细验收步骤见 [`PROBE_REPORT.md`](./PROBE_REPORT.md#阶段三真机步骤)。

### 5. 启用 DeepSeek 解读

在「设置 → AI 解读」填入 API Key，开启「允许发送健康摘要」（如需使用「问一问」与随口记标签提取，可再开启「允许发送我的提问与随口记」）并保存。默认接口地址为 `https://api.deepseek.com`，默认模型为 `deepseek-chat`，也支持兼容 OpenAI Chat Completions 的自定义 HTTPS 服务。API Key 仅保存在本机 Keychain，不写入代码或备份。

## 核心文档索引

| 文档 | 用途 |
| --- | --- |
| [`SPEC.md`](./SPEC.md) | 产品定位、架构分层、数据/算法/UI 规范与四阶段交付标准 |
| [`ARCHITECTURE.md`](./ARCHITECTURE.md) | 工程目录结构、模块边界与完整数据流说明 |
| [`DECISIONS.md`](./DECISIONS.md) | 关键架构与技术选型决策记录（ADR） |
| [`CHANGELOG.md`](./CHANGELOG.md) | 版本迭代、功能演进与验证记录 |
| [`BENCHMARKS.md`](./BENCHMARKS.md) | 实测性能、算法回放对照与测试数据（量化指标沉淀） |
| [`PROBE_REPORT.md`](./PROBE_REPORT.md) | iPhone / Apple Watch 真机联调清单与实测记录 |
| [`AGENTS.md`](./AGENTS.md) | AI 协作工程约定 |
