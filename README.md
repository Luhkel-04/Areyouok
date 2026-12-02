# Areyouok

极简、克制、具备情绪色彩反馈的个人身体活力评估应用（iPhone + Apple Watch）。

通过读取 Apple Watch 写入苹果“健康（HealthKit）”的睡眠、心率/HRV 与生命体征数据，结合**本地个人基线与确定性活力分引擎**以及**大模型（DeepSeek）情景化解读**，回答一个核心问题：**“我现在精力够不够？应该继续当前活动，还是放缓节奏/立即休息？”**

## 当前状态

- 当前阶段：阶段三功能已进入 `Unreleased`，真机联调按验证清单执行
- 目标平台：iOS 17+ / watchOS 10+

## 核心文档索引

| 文档 | 用途 |
| --- | --- |
| [`SPEC.md`](./SPEC.md) | 产品定位、架构分层、数据/算法/UI 规范与四阶段交付标准 |
| [`ARCHITECTURE.md`](./ARCHITECTURE.md) | 工程目录结构、模块边界与数据流说明（随开发同步更新） |
| [`DECISIONS.md`](./DECISIONS.md) | 关键架构与技术选型决策记录（含原因与权衡） |
| [`CHANGELOG.md`](./CHANGELOG.md) | 版本迭代与 Bug 修复记录 |
| [`BENCHMARKS.md`](./BENCHMARKS.md) | 实测性能、Token 节流效果、测试覆盖率等量化数据（简历素材沉淀） |
| [`PROBE_REPORT.md`](./PROBE_REPORT.md) | iPhone / Apple Watch 真机联调与实测记录 |
| [`AGENTS.md`](./AGENTS.md) | AI 协作工程约定（新开对话时自动生效） |

## 阶段进度

- [x] **阶段一**：工程骨架与 `AreyouokCore`（纯 Swift 核心逻辑 + 单元测试）
- [x] **阶段二**：HealthKit 数据层 + DeepSeek 集成 + iPhone 端完整体验
- [x] **阶段三**：Apple Watch 端 + 30s/60s 即时检测 + 双端同步 + 表盘复杂功能
- [ ] **阶段四**：真机联调、性能优化与量化数据沉淀

## 开发与运行

在仓库根目录执行核心包测试。测试使用固定样本，在 Mac 上离线运行。

```sh
swift test --package-path Packages/AreyouokCore
```

用 Xcode 打开 `Areyouok.xcodeproj`，运行 `AreyouokApp`。在 iPhone 模拟器中打开「设置 → 模拟数据调试」，选择「恢复良好」或其他场景，即可查看分数、评分依据、趋势和自查记录。模拟模式可以离线使用。iPhone Scheme 会一起构建嵌入的 Watch App 和组件，请在 Xcode 中安装 iOS 和 watchOS 平台支持。

```sh
xcodebuild -project Areyouok.xcodeproj -scheme AreyouokApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Areyouok.xcodeproj -scheme AreyouokWatchApp -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Areyouok.xcodeproj -scheme AreyouokWatchWidgets -destination 'generic/platform=watchOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

### 在真机上配置 Signing 和 HealthKit

1. 在 Xcode 的 `Settings → Accounts` 登录 Apple ID。打开工程，选择 `AreyouokApp` Target 的 `Signing & Capabilities`，勾选 `Automatically manage signing`，并选择支持 HealthKit 的开发团队。若 `Personal Team` 无法签出 HealthKit，请选有该能力的 Apple Developer Program 团队。
2. `AreyouokWatchApp` 和 `AreyouokWatchWidgets` 是嵌入目标，为它们选择同一团队。若 Xcode 提示 Bundle Identifier 已占用，给三个目标设置同一套独有前缀，例如 `com.yourname.areyouok`、`com.yourname.areyouok.watchkitapp`、`com.yourname.areyouok.watchkitapp.widgets`。在 Watch App 的 Info 或 Build Settings 中，把 `WKCompanionAppBundleIdentifier` 同步为 iPhone 的 ID。
3. 在 `AreyouokApp → Signing & Capabilities` 确认有 **HealthKit**，并查看 **Background Delivery** 与 **Background Modes → Background fetch**。项目已带对应 entitlement、读取用途说明和后台任务标识。若工程中缺少某项，到 `+ Capability` 添加并刷新签名，使描述文件包含对应能力。
4. 连接并解锁 iPhone，按系统提示信任这台 Mac。若需要，在 iPhone 的「设置 → 隐私与安全性 → 开发者模式」开启 Developer Mode，重启后确认。在 Xcode 选 `AreyouokApp` Scheme、选择你的 iPhone，点击 Run。
5. 在 App 主屏点「连接苹果健康」，按需授权睡眠、心率、静息心率、HRV、呼吸、血氧及睡眠手腕温度。也可在 App 的「设置 → HealthKit 诊断」重新请求，并在苹果「健康 → 个人头像 → App 和服务」查看读取权限。数据是否齐全取决于设备和实际采样。可下拉主屏刷新，或查看诊断中的上次读取时间。

### 在真表上启用即时检测和表盘

1. 在 `AreyouokWatchApp → Signing & Capabilities` 核对 **HealthKit**、**Background Modes → Workout processing** 和 **App Groups**。在 `AreyouokWatchWidgets` 中启用同一个 App Group，工程默认值为 `group.org.areyouok.app.watch`。如果该 ID 在你的团队不可用，到 Apple Developer 的 Identifiers 注册专属 App Group，并在两个 entitlement 和 `WidgetSnapshotStore.group` 中同步更新。刷新描述文件后核对三个目标都已签名。
2. 保持 iPhone 和 Watch 配对。首次打开 Watch App 后点「连接苹果健康」授予所需读取权限。首次点「即时检测 → 开始检测」时，系统会另外询问临时 Workout 会话权限。拒绝时仍可以查看已有评分并提交体感。
3. 长按 Watch 表盘并编辑复杂功能，在支持的槽位选择「身体活力」。使用支持圆形、角落或矩形槽位的表盘核对显示。测量及同步步骤见 [真机验证清单](./PROBE_REPORT.md#阶段三真机步骤)。

### 启用 DeepSeek

在 App 的「设置 → AI 解读」填入 API Key，打开「允许发送健康摘要」并保存。默认地址是 `https://api.deepseek.com`，默认模型是 `deepseek-chat`。自定义服务需提供 HTTPS 的 OpenAI 兼容 Chat Completions 接口，模型名称可按服务端配置调整。切回真实健康数据后，完成一次即时自查即可触发解读。Key 只在本机 Keychain 保存，按服务地址存取。使用模拟数据或关闭发送授权时，只会看到本地建议。

7／14 天趋势来自本机运行时逐日记录，安装后从第一条有效分数开始积累。苹果健康的已有样本会用于计算个人基线。

## 读懂一次评估

引擎先与自己的历史比较，再按睡眠 35%、夜间生命体征 35%、日内状态 30% 合成总分。例如三项分别是 80、60、100，且都能按完整权重计入时，结果是 79。缺日内数据时，两项各占一半，结果是 70。所有维度都缺乏可用依据时显示“数据不足”。

选择“明显不适”会立即触发本地安全提示，要求停止活动、先休息，必要时就医。即使读数很好或已有 AI 建议，最终建议也由护栏决定。活力评估仅供日常参考。
