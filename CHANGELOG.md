# 更新日志（CHANGELOG）

格式参考 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)。每次完成阶段或修复重要 Bug 后追加记录。

---

## [Unreleased]

### Added

- iPhone 接入只读 HealthKit，支持睡眠分期、夜间样本整理、缺项显示、后台刷新和解锁补读。
- 集成 DeepSeek 直连、按服务地址保存 API Key、摘要发送授权、晨间解读、前台节流和本地降级。
- 完成 iPhone 主屏、三维基线详情、即时自查、7／14 天趋势、自查记录、健康权限诊断和六种模拟场景。

### Verified

- 38 项核心包 XCTest 全部通过，包含两项新增的解读来源与护栏测试。
- `AreyouokApp` 的 iOS Simulator 和 iOS 真机平台无签名构建通过，模拟器成功显示「恢复不足」场景。HealthKit 真实样本、后台投递与 DeepSeek 实网联调待真机验证。

## [0.1.0] - 2026-11-27

### Added

- 完成 iPhone、Watch、表盘组件工程骨架和本地核心包依赖，三个模拟器 Scheme 均构建通过。
- 实现个人基线、样本新鲜度、三维评分、主观不适护栏、脱敏 Prompt、解读解析与本地降级、OKLCH 配色。
- 新增 36 项通过的 XCTest，覆盖算法边界、脱敏、危险建议拦截及性能。测量口径和结果见 `BENCHMARKS.md`。

## [0.0.0] - 2026-11-27

### Added
- 完成仓库 Git 初始化与工程协作基线文档（`SPEC.md`、`ARCHITECTURE.md`、`DECISIONS.md`、`BENCHMARKS.md`、`PROBE_REPORT.md`、`AGENTS.md`、`.gitignore`）。
