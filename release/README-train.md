# Olorua 训练框架 0.2.0

给提示词工程师 / 模型训练者：改 rule → 跑一局 → 读报告与轨迹 → 迭代。

## 内容

| 路径 | 说明 |
|---|---|
| olorua-test.exe | 评测器（CLI） |
| olorua-sim.exe | 推理器（`--backend channel` 时由评测器拉起；默认仍走 inproc） |
| data/人体数据包_v0.2/ | 框架、场景、施测手册、文档、校验报告 |
| docs/ | 三层架构、控制信道协议、系统格式化规范 |
| tools/ | migrate_environment.py、merge_prompts.py |
| resource/config.example.json | 配置模板 |

## 快速开始

1. 把 `resource/config.example.json` 复制为 `resource/config.json`，填 `api_key` / `base_url` / `model_name`。
2. 跑一局：

       olorua-test.exe --framework data/人体数据包_v0.2/frameworks/human_male_18yo_v0.2.json --task data/人体数据包_v0.2/tester/extreme_cold_death.json --rounds 5 --out reports

## 产物

| 文件 | 内容 |
|---|---|
| reports/<stem>.json | 报告：结束原因、轮数、施测者总结与问题列表、刺激、死亡 |
| resource/logs/<stem>.jsonl | 命令流：锚点 + 每条命令（唯一真相，可回放） |
| resource/snapshots/<stem>.json | 结束快照 |
| resource/traces/<stem>.jsonl | 训练轨迹：每轮每系统一条，含 tool_calls / final_content / final_reasoning / tokens |

## 配置字段

| 字段 | 说明 |
|---|---|
| api_key / base_url / model_name | 模型接入 |
| reasoning_effort | none / low / high / max |
| max_tokens | 单次回复上限 |
| max_concurrency | 同时在飞的 LLM 请求上限；0 = 不限。默认 3，适配并发限额为 3 的套餐 |

## 常用参数

`--framework --task --rounds --effort --max-tokens --model --base-url --api-key --out --delta`

`--backend inproc|channel`：默认 inproc（同进程直接调用 sim）；`channel` 时拉起 `olorua-sim.exe` 子进程，经 stdio 上的 JSON Lines 控制信道通信。
`--sim-exe <path>`：channel 后端的推理器路径（默认取 olorua-test.exe 同目录的 olorua-sim.exe）。
`--generator llm|scripted`：传给子进程的生成器，scripted 为离线自测用。
