# Areyouok

极简、克制、具备情绪色彩反馈的个人身体活力评估应用（iPhone + Apple Watch）。

通过读取 Apple Watch 写入苹果“健康（HealthKit）”的睡眠、心率/HRV 与生命体征数据，结合**本地个人基线与确定性活力分引擎**以及**大模型（DeepSeek）情景化解读**，回答一个核心问题：**“我现在精力够不够？应该继续当前活动，还是放缓节奏/立即休息？”**

## 当前状态

- 当前阶段：`v0.0.0`（项目初始化与文档基线完成，准备进入阶段一）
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

- [ ] **阶段一**：工程骨架与 `AreyouokCore`（纯 Swift 核心逻辑 + 单元测试）
- [ ] **阶段二**：HealthKit 数据层 + DeepSeek 集成 + iPhone 端完整体验
- [ ] **阶段三**：Apple Watch 端 + 30s/60s 即时检测 + 双端同步 + 表盘复杂功能
- [ ] **阶段四**：真机联调、性能优化与量化数据沉淀

## 开发与运行（待阶段一完成后补充）

- 核心包单元测试：`swift test`
- Xcode 工程构建：待阶段一创建工程后补充具体 Scheme 与签名说明
