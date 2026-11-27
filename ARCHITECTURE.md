# 架构说明（ARCHITECTURE）

> 本文档随每个开发阶段同步更新，作为跨对话理解项目结构与数据流的唯一入口。

## 1. 目录结构（规划）

```text
Areyouok/
├── Packages/
│   └── AreyouokCore/            # 纯 Swift 共享核心包（模型、基线、打分、护栏、Prompt、OKLCH 配色）
├── Areyouok.xcodeproj           # Xcode 工程（iOS + watchOS + Watch Widget）
├── AreyouokApp/                 # iPhone 端代码（UI、HealthKit、DeepSeek、同步、设置）
├── AreyouokWatchApp/            # Apple Watch 端代码（UI、30s/60s 即时检测、离线算分）
├── AreyouokWatchWidgets/        # 表盘复杂功能（WidgetKit）
├── SPEC.md                      # 产品与工程规范
├── ARCHITECTURE.md              # 架构与数据流说明（本文件）
├── DECISIONS.md                 # 关键架构决策记录
├── CHANGELOG.md                 # 版本更新日志
├── BENCHMARKS.md                # 性能与量化指标记录
└── PROBE_REPORT.md              # 真机测试记录
```

## 2. 模块依赖关系

```text
AreyouokApp (iOS) ─────────┐
                           ├──▶ AreyouokCore (纯 Swift，无 UIKit/HealthKit 硬依赖)
AreyouokWatchApp (watchOS) ┤
AreyouokWatchWidgets ──────┘
```

## 3. 核心数据流（待阶段一完成后按实际类名补全）

```text
HealthKit 原始样本 (+ Watch 30s/60s 即时心率)
   │
   ▼
PersonalBaselineEngine（14–30天中位数/MAD 基线 + 偏离度 + Freshness）
   │
   ▼
LocalVitalityEngine（本地毫秒级 0–100 分 + 三维子分 + 影响因子）
   │
   ├──▶ SafetyGuardrail（主观不适最高优先级拦截）
   ├──▶ OKLCHColorInterpolator（0–100 分动态情绪色彩）
   └──▶ VitalityAdvisorProvider（脱敏摘要 → DeepSeek 结构化解读 / 离线本地降级）
          │
          ▼
     WatchConnectivity 同步（iPhone ↔ Apple Watch）
```
