# Olorua · 人体推理框架

用 Odin + libcurl + SDL3/ImGui 写的**人体生理仿真推理框架**：把人体拆成若干系统（体温调节、心血管、呼吸、神经、代谢、肾脏、内分泌、血液、肌骨 + 一个环境系统），每个系统是一个带规则的 LLM 会话，每轮并行推理、通过工具提交命令，宿主统一落库、可回放。

## 仓库里有什么

| 路径 | 内容 |
|---|---|
| `src/sim/` | 仿真内核：Snapshot / Log / Trace 三个数据结构，apply/undo/goto/step，命令系统，运行时会话与工具循环 |
| `src/agent/` | LLM 传输层（libcurl + SSE + DeepSeek 兼容协议） |
| `src/eval/` | 评测器：施测者 agent、任务文件、报告生成、一局运行循环 |
| `src/runner/` | `olorua-test.exe` 的命令行入口 |
| `src/gui/` | ImGui 桌面界面（快照库、系统编辑器、运行控制、日志处理器） |
| `src/config/` `src/log/` `src/matheval/` | 运行配置、诊断日志、libmatheval 绑定 |
| `docs/` | 接口与规范文档（见下） |
| `tests/` | 可跑的回归探针（每个目录一个独立可执行） |
| `tools/` | 辅助脚本（提示词合并等） |

## 文档

- `docs/人体系统格式化规范.md` —— 框架 JSON 的 schema、一轮推理的语义、工具清单、外在系统规范
- `docs/research/llm-api-network-layer.md` —— libcurl 与 DeepSeek API 的调研笔记（含实测结论）
- `docs/example_framework.json` —— 最小示例框架
- `docs/package_readme.md` —— 发行包说明

## 构建

需要 Odin（dev-2026-07 或更新）。

```powershell
# 桌面界面
odin build src -out:olorua.exe
# 评测 CLI
odin build src/runner -out:build/olorua-test.exe
# 类型检查
odin check src -no-entry-point
```

运行前把 `resource/config.example.json` 复制成 `resource/config.json` 并填入 `api_key`；程序启动后从 `resource/snapshots/` 读框架。

## 测试

```powershell
odin build tests/framework_smoke -out:tests/framework_smoke/probe.exe
tests/framework_smoke/probe.exe
```

`tests/` 下的目录互相独立：`framework_smoke`（框架载入/校验/克隆）、`config_smoke`、`history_smoke`（命令流回放）、`sim_step`（step/undo/redo/goto）、`engine_step`（运行时线程与快照发布）、`death_smoke`（衰竭标志与撤销）、`inject_smoke`（外部事件通道）。`eval_smoke/` 提供本地 mock 服务端，可离线跑完整评测链路。

## 什么不进仓库

数据与产物**刻意不入库**，全部由 `.gitignore` 拦截：

- `resource/snapshots/`、`resource/logs/`、`resource/reports/`、`resource/app_logs/` —— 框架数据、命令流、评测报告
- `packages/`、`olorua_18yo_male_package/` —— 人体数据包（走 release 分发）
- `dist/`、`build/`、`*.exe`、`*.dll` —— 构建产物
- `dep/` —— 第三方源码（libmatheval）
- `resource/config.json`、`keys.txt` —— 密钥
- `probe/` —— 历史探针，逐步迁移到 `tests/`

只有 `resource/config.example.json`（无密钥的模板）会入库。

## 许可证

暂未选择许可证；在决定之前，默认保留所有权利。