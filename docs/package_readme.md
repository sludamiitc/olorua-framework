# Olorua 人体推理框架

Windows x64 发行包。

## 运行

1. 双击 `olorua.exe`。
2. 首次运行前，把 `resource\config.example.json` 复制为 `resource\config.json`，填入你的 `api_key`（base_url/model_name 等可保持不变）。

缺 `config.json` 时程序仍能启动，但无法发起推理。

## 目录

| 路径 | 用途 |
|---|---|
| `resource\snapshots\` | 框架定义与导出快照（`.json`），启动时自动扫描成表 |
| `resource\logs\` | 命令流日志（`.jsonl`），在左侧「日志」面板打开处理器 |
| `resource\app_logs\` | 运行诊断文本日志 |
| `docs\` | 系统资料格式化规范与示例框架 |
| `tools\` | 只读校验器 |

## 文档

- `docs\人体系统格式化规范.md`：推理原理、状态 JSON、工具语义、框架 JSON schema、外在系统规范
- `docs\example_framework.json`：示例框架（外在系统 + 体温调节 + 心血管 + 呼吸）

## 校验框架

```powershell
tools\validate_framework.exe 你的框架.json
```

输出 `OK` 表示能通过程序载入与校验；`FAIL` 后面是具体原因。

## 说明

- 本包**不含 API key**，也不含诊断日志。
- 界面中文字体使用系统的微软雅黑（`C:\Windows\Fonts\msyh.ttc`），需要 Windows 自带该字体。
- 框架文件放进 `resource\snapshots\` 后，在左侧「快照」面板点「刷新」即可看到。
