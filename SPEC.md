# Areyouok 产品与工程规范（SPEC）

## 1. 产品定位与核心目标

**Areyouok** 是一款极简、克制、具备情绪色彩反馈的个人身体状态评估应用（iPhone + Apple Watch）。

- **数据路径**：`Apple Watch 采集 → 写入苹果“健康（HealthKit）” → iPhone/Watch 授权读取 → 本地基线与活力分计算 + 大模型（DeepSeek）综合情景解读 → 双端呈现活力分与可执行建议`。
- **核心问题**：回答用户“我现在身体活力如何？是否还有足够精力继续手头上的事（工作、健身、户外等），还是应该放缓节奏或立刻休息？”
- **当前定位**：前期为个人自用版本，支持本地配置个人 DeepSeek API Key；架构预留后端代理、多模型切换与上架隐私合规扩展接口。

---

## 2. 技术栈与模块分层

- **平台与语言**：Swift 5.9+、SwiftUI、HealthKit、WatchConnectivity、WidgetKit、Observation / Combine。
- **目标系统**：iOS 17+（兼容 iOS 18 `MeshGradient`）、watchOS 10+（兼容 watchOS 11）。
- **四层解耦架构**：
  1. **`AreyouokCore`（纯 Swift Package，iOS 与 watchOS 共享，可脱离真机跑 `swift test`）**
     - 生理数据模型与数据新鲜度模型（Freshness）
     - 个人基线引擎（Personal Baseline Engine）
     - 本地确定性活力分引擎（Local Vitality Scoring Engine）
     - 主观不适安全护栏引擎（Safety Guardrail）
     - AI Prompt 构造器与结构化 JSON 响应解析/容错器
     - 多关键帧感知均匀色彩插值器（OKLCH 空间过渡）
  2. **`HealthDataLayer`（HealthKit 与 Watch 即时检测）**
     - HealthKit 读写授权、样本拉取、锁屏不可读容错与延迟补偿重试
     - `HKObserverQuery` 变更监听与轻量后台刷新调度
     - Watch 端 30s / 60s 轻量即时心率与呼吸引导检测
  3. **`AIAnalysisLayer`（可插拔 AI 服务层）**
     - `VitalityAdvisorProvider` 协议
     - 默认实现 `DeepSeekDirectProvider`（OpenAI 兼容协议，支持自定义 BaseURL / Model，API Key 存 Keychain）
     - 预留 `RemoteProxyAdvisorProvider` 占位接口（便于未来接入后端中转）
  4. **`SyncLayer`（双端通信）**
     - 基于 `WatchConnectivity`（`updateApplicationContext` + `sendMessage`）同步 AI 解读、体感标签、即时检测结果与配置状态
     - Watch 端支持离线独立读取本地 HealthKit 计算基础分

---

## 3. 数据层规范

### 3.1 读取的 HealthKit 维度
1. **睡眠（Sleep）**：昨晚总睡眠时长、睡眠阶段分布（如可用）、夜间觉醒时长。
2. **心率与 HRV**。读取心率、日级静息心率、SDNN 及可用的逐跳序列。夜间优先用实际睡眠窗口内有效片段的 RMSSD，缺失时自动用夜间 SDNN。日内 SDNN、夜间 SDNN 和夜间 RMSSD 各自建基线。
3. **生命体征（Vitals）**：夜间/静息心率、呼吸频率、血氧饱和度、睡眠手腕温度（`appleSleepingWristTemperature`）。
- 任意单项缺失均需优雅降级，不得崩溃或导致分数剧烈失真。

### 3.2 个人基线引擎（本地计算）
- 回溯过去 **14–30 天**。夜间指标以醒来日为单位，先取夜内中位数，再计算跨日中位数和 1.4826 × MAD。HRV 在自然对数域执行两层汇总和偏离计算。排除正在评分的参考日。
- 将当前指标转化为**相对个人基线的偏离度**；手腕温度严格按相对自身基线的偏差值计算。
- **冷启动兜底**：历史数据不足（如 < 5 天）时平滑回退保守通用范围，并明确标注“个人基线建立中（已收集 X/14 天）”。

### 3.3 数据新鲜度（Freshness）强制标记
- 每项证据携带最后采样时间和新鲜度。日内采用 `realtime`、`recent`、`stale`，昨夜采用 `overnight`，日级静息心率采用 `daily`，缺测采用 `missing`。日级记录优先当天、其次前一天，24 小时内满权，36 小时时权重归零。
- 严禁将数小时前的旧数据伪装成“当前实时状态”，UI 与 AI Prompt 均需明确标注距今时间。

### 3.4 “实时不适”场景的数据补齐（双轨并行）
1. **新鲜度标注 + 体感/场景输入 + 苹果正念呼吸引导**：
   - 用户主动点击「我现在怎么样？」时，可一键选择场景（工作 / 健身 / 户外 / 休息 / 其他）与主观体感（状态正常 / 有点疲惫 / 明显不适）。
   - 若 HRV 过旧（如 > 2 小时），给出轻量引导提示使用苹果自带「正念 → 呼吸（1 分钟）」生成最新 HRV。
2. **Watch 端 30s / 60s 轻量即时检测**：
   - 使用 `HKWorkoutSession` + `HKLiveWorkoutBuilder`（静息/正念配置）搭配呼吸引导动画采集 30–60 秒高频心率流，计算均值、峰值、波动平稳度及趋势。
   - 结束后提取统计特征保存至应用状态，并调用 `discardWorkout()` 丢弃临时会话，**绝不污染苹果“健身”记录与活动圆环**。

---

## 4. 核心分析层规范（双引擎 + 安全护栏）

### 4.1 引擎 A：本地确定性活力分（0–100）
- 本地毫秒级运算、离线可用、稳定可复现。
- 平常水平为 84 分，普通指标在 ±0.5 个个人尺度内维持基线分。HRV 升高、适度较低的静息或夜间心率、充足睡眠均可加分。夜间按各指标可靠性加权，明显并发异常最多额外扣 6 分。参数见 ADR-012。
- 三维度加权模型（缺项自动重归一化）：
  - 睡眠恢复（默认 35%）
  - 夜间生命体征（默认 35%，多项同时异常时叠加衰减）
  - 日内实时恢复与心率负荷（默认 30%，结合数据新鲜度权重平滑）
- 输出 `VitalitySnapshot`：总分 `score`（0–100）、分级 `level`（`peak` 85–100 / `good` 65–84 / `moderate` 40–64 / `rest` 0–39）、三维子分及核心影响因子。

### 4.2 引擎 B：DeepSeek 综合解读
- **严格脱敏**：仅发送去标识化结构化数值摘要（总分、三维子分、相对基线偏离度、数据新鲜度、即时检测摘要、用户场景/体感），严禁包含姓名/账号/设备 ID。
- **结构化 JSON 输出**：`headline`、`summary`、`actionAdvice`、`keyDrivers`、`cautionLevel`（`normal` / `paceDown` / `restNow` / `safetyAlert`）、`dataConfidenceNote`。
- **降级机制**：无网、未配 Key、超时或 JSON 解析异常时立即平滑回退到本地规则解读。

### 4.3 安全护栏（代码层硬性约束）
- 主观不适具有最高优先级：勾选“明显不适”（头晕/胸闷/心悸/气促等）时，代码层直接触发 `safetyAlert`，UI 顶部呈现停止活动/休息/必要时就医提示，并在 AI Prompt 约束及响应后置校验中禁止输出“继续高强度运动”的建议。
- 内置非医疗诊断免责声明。

---

## 5. 更新与触发机制（三层触发）

1. **晨间基调总结（每日一次）**：早晨首次激活且检测到昨晚睡眠/生命体征更新时，自动拉取并调用一次 AI 生成今日基调。
2. **被动增量刷新（本地优先 + AI 节流）**：利用 `HKObserverQuery` + `BGAppRefreshTask` 更新本地分数与小组件（优雅处理锁屏加密不可读并在解锁/前台延迟补偿）；前台打开且满足「距上次 AI ≥ 60 分钟且关键指标变化超阈值」时自动静默刷新 AI。
3. **主动即时自查**：「我现在怎么样？」按钮触发，支持选体感/场景或结合 Watch 即时检测，立即请求 AI 评估。

---

## 6. UI/UX 与动态配色规范

- **风格**：极简、克制、充足留白、高呼吸感。
- **动态情绪色彩系统**：
  - 采用 **4 个自然低饱和色锚点 + OKLCH 感知均匀空间连续插值**，避免普通 RGB 线性插值发脏；iOS 18+ / watchOS 11+ 使用 `MeshGradient`，低版本平滑降级多层渐变。
  - **85–100（活力充沛）**：柔和暖琥珀橘 / 日出暖橘
  - **65–84（状态良好）**：暖鼠尾草绿 / 柔和橄榄绿
  - **40–64（精力一般 / 建议放缓）**：雾霾蓝灰 / 浅青灰
  - **0–39（亟需休息）**：冷浅灰 / 沉静石板灰
  - 根据背景相对亮度自适应前景文字对比度与玻璃卡片透明度。
- **双端界面**：
  - **iPhone**：主屏（动态背景 + 大号分数 + 一句话判断 + 1–2 条建议 + 即时自查按钮 + 更新时间）→ 上滑三维基线详情 → 7/14 天趋势与自查记录 → 设置页（API Key、Provider 预留切换、HealthKit 诊断、模拟数据调试器、免责声明）。
  - **Apple Watch**：主屏（动态背景 + 分数 + 状态词 + 短建议）→ 即时检测（30s/60s 呼吸引导心率）→ 快捷体感自查 + WidgetKit 表盘复杂功能。

---

## 7. 预留扩展接口

- `VitalityAdvisorProvider`：默认 `DeepSeekDirectProvider`，预留 `RemoteProxyAdvisorProvider`（后续接入后端中转）。
- `HealthDataPrivacyConsentManager`：预留健康摘要上云前的二次知情同意管理边界（后续上架合规）。

---

## 8. 四阶段交付标准

1. **阶段一**：工程骨架 + `AreyouokCore` 核心逻辑 + 全量单元测试（`swift test` 通过）。
2. **阶段二**：HealthKit 数据层 + DeepSeek 集成 + iPhone 完整体验与模拟数据调试器（iOS Target 构建通过）。
3. **阶段三**：Apple Watch 端 + 30s/60s 即时检测 + `WatchConnectivity` 同步 + 表盘复杂功能（watchOS Target 构建通过）。
4. **阶段四**：真机联调、性能与节流数据实测、文档与简历素材沉淀。
