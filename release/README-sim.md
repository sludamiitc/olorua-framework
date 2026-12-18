# Olorua 应用框架 0.2.0

推理器（子进程）。由主框架经 stdio 上的 JSON Lines 拉起，按控制信道协议 v1 通信。

## 内容

| 路径 | 说明 |
|---|---|
| olorua-sim.exe | 推理器 |
| frameworks/ | 三份固化框架（v0.2 数据包）：基线、轻中度寒冷、重度寒冷 |
| docs/channel-protocol.md | 控制信道协议 v1 |
| resource/config.example.json | 配置模板 |

## 启动

    olorua-sim.exe [--generator llm|scripted] [--config resource/config.json]

stdin / stdout 只走协议，诊断信息走 stderr。`--generator scripted` 用脚本化生成器替代 LLM，离线自测用。

## 协议速查

- 信封：`{"v":1,"id":N,"type":"...","payload":{...}}`
- 请求：hello / open / step / inject / state / goto / undo / redo / save / cancel / close / ping
- 响应：`<type>.result` 或 `error{code,message}`；step 期间推 `step.progress` 通知（无 id）
- open 的 run 字段可传 model / base_url / api_key / reasoning_effort / max_tokens；缺省读 `--config` 指定的文件（默认 resource/config.json）
- 完整说明见 docs/channel-protocol.md
