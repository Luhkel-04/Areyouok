# Areyouok 工程协作约定

每次新开对话开发或维护本项目时，请遵守以下规则：

1. **先读文档再动手**：开始改动前，优先阅读 `SPEC.md`、`ARCHITECTURE.md` 与 `DECISIONS.md`，保持模块边界和命名风格一致。
2. **小步修改，先对齐再写代码**：涉及跨文件或架构调整时，先给出变更计划（修改哪些文件、为什么改）再实施；严禁顺手重构无关模块。
3. **验证是硬门槛**：
   - 修改 `AreyouokCore` 后必须运行 `swift test` 并确认全绿。
   - 修改 iPhone 或 Watch 目标后必须验证对应 Xcode Target 构建通过。
4. **安全与隐私底线**：
   - 严禁将 API Key 硬编码或提交到 Git。
   - 发送给大模型的健康摘要必须严格去标识化。
   - 不得绕过主观不适安全护栏（`safetyAlert`）。
5. **文档与版本同步**：
   - 改动目录或核心类关系时，同步更新 `ARCHITECTURE.md`。
   - 做出重要技术取舍时，追加记录到 `DECISIONS.md`。
   - 完成一个功能里程碑或修复重要 Bug 后，更新 `CHANGELOG.md` 并提醒用户做一次清晰的 `git commit`。
   - 测出真实性能/测试数据时，如实登记到 `BENCHMARKS.md`；真机实测登记到 `PROBE_REPORT.md`。
