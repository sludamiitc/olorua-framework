
# 推理器 ⇄ 父进程 信道标准 v1

> 状态：已实现（olorua-sim 0.2.0，src/channel）。
> 适用：olorua-sim（推理器，持有一局状态）与任意父进程（评测器、未来的世界系统）之间的通信。

## 0. 一句话

父进程通过 stdio 上的 JSON Lines 向推理器发送**语义操作**（open / step / inject / state / goto / save / close），
推理器返回结果与逐系统进度。父进程永远拿不到内部指针，也改不了内部状态，只能看见值。

## 1. 边界：谁在两边

| 角色 | 持有 | 负责 |
|---|---|---|
| **推理器**（子进程 olorua-sim.exe） | Sim（Snapshot + Log + Trace）、LLM 会话、线程池、curl handle | 跑一轮、落库命令、回放、存盘 |
| **父进程**（评测器 / GUI / 世界系统） | 任务、施测策略、报告、界面 | 决定何时开一局、何时施加刺激、何时收局 |

关键约束：**推理器不知道"一局"是什么**。它只有 open（建立 Log）→ step（推进）→ close（销毁）。
终止条件、报告、判据全部属于父进程。这与 sim 现有的语义一致（Q18 已定）。

## 2. 传输层

| 项 | 决定 | 理由 |
|---|---|---|
| 载体 | stdin / stdout | 无端口、无防火墙、进程生死与管道绑定 |
| 分帧 | 一行一条 JSON，\n 结尾 | 与现有 Log 的 jsonl 同构；cat 出来就能读；不依赖长度前缀对账 |
| 编码 | UTF-8（Odin 的 marshal 会把非 ASCII 转 \uXXXX，天然 ASCII 安全） | 无 BOM、无 locale 依赖 |
| 单条上限 | 16 MiB | 完整框架 63 KB、完整状态 63 KB，留足余量 |
| stdout | **只跑协议** | 诊断信息一律走 stderr 或 resource/app_logs/，否则一行日志就能把信道冲垮 |
| 换行 | 只用 \n，不用 \r\n | 读取端仍然要容忍并剥掉行尾 \r |
| 缓冲 | 每条写完立即 flush | 父进程可能在等 |

被否决的方案：u32 长度 + 二进制体。快，但不可读、不能 cat、调试要写工具。等真的出现吞吐瓶颈再升级（信封里的 v 就是为那天留的）。

## 3. 信封

~~~json
{"v":1,"id":17,"type":"step","payload":{ ... }}
~~~

| 字段 | 类型 | 说明 |
|---|---|---|
| v | int | 协议版本，当前 1 |
| id | u64，可省 | 请求编号；**响应必须回填同一个 id**；通知没有 id |
| type | string | 消息类型，点号分层（step / step.result / step.progress） |
| payload | object | 类型相关 |

规则：
- 未知字段**忽略**（Odin 的 json.unmarshal 默认行为），保证向前兼容。
- 未知 type → 回 error{code:"unknown_type"}，**连接不断**。
- 响应类型统一是「请求类型 + .result」，错误统一是 error。

## 4. 消息集

### 4.1 握手

~~~json
{"v":1,"id":1,"type":"hello","payload":{"protocol":1,"client":"olorua-eval/0.2"}}
{"v":1,"id":1,"type":"hello.result","payload":{
  "protocol":1,"server":"olorua-sim/0.2","build":"dev-2026-07",
  "capabilities":["progress","cancel","goto","inject"]
}}
~~~

版本不一致 → error{code:"version_mismatch"}，父进程应拒绝继续。

### 4.2 开局

~~~json
{"v":1,"id":2,"type":"open","payload":{
  "framework": { "name":"...", "framework_param":{...}, "systems":[...] },
  "run": {"model":"deepseek-flash","base_url":"https://api.deepseek.com/chat/completions",
          "api_key":"...","reasoning_effort":"high","max_tokens":12000},
  "header": {"tool_round_limit":24,"temperature":0.0}
}}
~~~

~~~json
{"v":1,"id":2,"type":"open.result","payload":{
  "seq":0,"max_seq":0,
  "systems":["external","thermoregulation","cardiovascular","..."],
  "framework_hash":"18296274522095481189"
}}
~~~

- framework 内联；也接受 framework_path（二选一，内联优先）。
- 已 open 再 open → error{code:"already_open"}。
- run.api_key 走管道（本地 stdio，不落盘、不打日志）。这是父进程按局换模型的唯一途径。

### 4.3 推进一轮

~~~json
{"v":1,"id":3,"type":"step","payload":{
  "delta":5.0,"real_time_delta":0.0,"round":1,"include":"trace"
}}
~~~

过程中子进程可以推通知（无 id）：

~~~json
{"v":1,"type":"step.progress","payload":{"id":3,"phase":"started","round":1,"seq_before":0}}
{"v":1,"type":"step.progress","payload":{"id":3,"phase":"system","system_id":"thermoregulation","index":1,"total":10,"elapsed":3.2}}
{"v":1,"type":"step.progress","payload":{"id":3,"phase":"committed","seq_after":31}}
~~~

最终响应：

~~~json
{"v":1,"id":3,"type":"step.result","payload":{
  "outcome":"committed_death",
  "seq_before":0,"seq_after":31,
  "death":{"system_id":"cardiovascular","reason":"收缩压 30 mmHg","seq":30},
  "round":1,"ok":true,"elapsed":18.9,
  "systems":[{"system_id":"external","status":"ok","http_status":200,
              "tool_rounds":9,"prompt_tokens":0,"completion_tokens":0,"total_tokens":0,"elapsed":17.1}],
  "commands":[{"agent":"cardiovascular","command":"add_param","params":[{"param":"score","value":1}]}],
  "failures":[]
}}
~~~

outcome 取值：committed / committed_death / rejected / skipped。

include 决定 systems[] 的详略：

| 值 | 内容 | 体积（10 系统） |
|---|---|---|
| "summary" | 只有 system_id/status/tool_rounds/elapsed | ~1 KB |
| "trace"（默认） | 加 tokens、http_status、error | ~4 KB |
| "full" | 再加 tool_calls[]、final_content、final_reasoning | 50 KB – 500 KB |

### 4.4 施加外部刺激

~~~json
{"v":1,"id":4,"type":"inject","payload":{
  "seq":31,
  "system_id":"external",
  "description":"环境温度再降 3℃",
  "delta_parameters":[{"param":"ambient_temp_c","value":-3.0}]
}}
{"v":1,"id":4,"type":"inject.result","payload":{"seq":32}}
~~~

语义（与 sim.inject_event 一致）：
- seq > max_seq → error{code:"out_of_range"}，Log 一字不动。
- seq < pos → 先 goto(seq)（分支：尾部作废）。
- 落库为 Kind.InjectEvent，Source = Test，round 由父进程给（可选，默认当前轮）。

**这是唯一能改状态的入口**。信道不暴露「设参数」，也不暴露裸 Command——外部只能递增量，由系统自己消化（这条是数据模型的核心不变量）。

### 4.5 读状态

~~~json
{"v":1,"id":5,"type":"state","payload":{"view":"summary"}}
{"v":1,"id":5,"type":"state.result","payload":{
  "seq":32,"max_seq":32,
  "framework":{ "name":"...", "systems":[{"system_id":"...","time_clock":300.0,
    "statement":"...","failed":false,"failure_reason":"",
    "parameters":[{"param":"core_temp_c","value":35.6}]}]}
}}
~~~

| view | 内容 | 体积 |
|---|---|---|
| "summary"（默认） | 去掉 rule 与 events | ~8 KB |
| "full" | 原样 Framework | 63 KB |

### 4.6 跳转与回放

~~~json
{"v":1,"id":6,"type":"goto","payload":{"seq":10}}
{"v":1,"id":6,"type":"goto.result","payload":{"seq":10,"max_seq":32}}
~~~

undo / redo 是 goto(pos-1) / goto(pos+1) 的语法糖，同样返回 {seq,max_seq}。

### 4.7 存盘

~~~json
{"v":1,"id":7,"type":"save","payload":{"log":"resource/logs/x.jsonl","snapshot":"resource/snapshots/y.json"}}
{"v":1,"id":7,"type":"save.result","payload":{"log_bytes":12345,"snapshot_bytes":63004}}
~~~

两个路径都可省。路径由**父进程**决定，子进程只负责写。

### 4.8 取消

~~~json
{"v":1,"id":8,"type":"cancel","payload":{"id":3}}
~~~

被取消的 step 仍要返回 step.result，outcome 保持已发生的语义（通常是 rejected，failures 里带 status:"cancelled"）。取消是**协作式**的：wait_round_remainder 与各 worker 之间会检查标志。

### 4.9 关闭

~~~json
{"v":1,"id":9,"type":"close","payload":{}}
{"v":1,"id":9,"type":"close.result","payload":{}}
~~~

close 之后子进程退出（exit 0）。父进程直接关管道也算合法终止。

## 5. 并发模型

- **同一时刻只有一个「会改状态」的请求在飞**（open/step/inject/goto/close）。管道本身就是串行的，子进程主循环读一行、执行、回一行。
- step 要跑几十秒，所以子进程必须是 **读线程 + 执行线程**：
  - 读线程只处理 cancel 和 ping（立即响应，设置原子标志）；
  - 其余请求进队列，执行线程串行消费。
- 父进程侧：一个写者（序列化 + flush）、一个读者（解析 + 按 id 回填）、一个进度回调。
- ping → pong，用于父进程探活（step 期间的 step.progress 本身也是心跳）。

## 6. 错误分层

**协议错误**（连接级，父进程要处理）：

| code | 含义 |
|---|---|
| bad_json | 行不是合法 JSON |
| unknown_type | 未识别的 type |
| version_mismatch | 协议版本不兼容 |
| no_episode | 未 open 就 step |
| already_open | 重复 open |
| out_of_range | seq 越界 |
| replay_failed | 回放失败（Log 损坏） |
| io | 存盘失败 |
| invalid_arg | 参数缺失/非法 |
| cancelled | 请求被取消 |
| internal | 兜底 |

**业务失败**（不是错误，是数据）：一轮里某个系统 HTTP 500 或超工具轮次 → outcome:"rejected" + failures[]。
父进程必须能区分这两种：前者意味着信道坏了，后者意味着「这一轮模型没跑完」，报告里要照常记录。

## 7. 不变量（信道禁止做的事）

1. **不暴露 Command**。父进程不能伪造 ChangeParam、不能改 rule、不能删系统。
2. **不暴露指针**。^CURL、Mutex、Cond、线程句柄一律不过线。
3. **不替父进程判断结局**。没有「局结束」消息，没有 verdict。
4. **不改时钟**。time_clock 由 step 内的 AdvanceClock 推进，inject 不碰它。
5. **seq 不连续是正常的**。step 会追加 1 条 AdvanceClock + N 条 agent 命令，所以 seq_after - seq_before = N+1。父进程不能假设 seq = round。
6. **goto 之后的 step 是分支**：尾部记录被销毁，redo 栈作废。要保留旧历史，先 save。
7. **state 是只读快照**，改它不影响推理器。

## 8. 进程与打包

~~~
olorua-sim.exe       推理器：只链 sim + agent + curl，无 SDL3、无 ImGui、无 GL
olorua-test.exe      父进程之一：评测器
（原 GUI 入口 olorua.exe 已在 0.2.0 移除，等待重构）
~~~

src/channel 只依赖 sim（为了复用 Framework / Step_Trace / Command_Log 这些类型），
sim **不依赖** channel。依赖方向单向，保证推理器仍能被直接链接（评测器的 InProc 快路径）。

离线测试：olorua-sim.exe --generator scripted:<path>，用一个脚本化生成器替代 LLM，
让信道能在无网络、无 key 的情况下跑 CI。

## 9. 代码接缝

| 新增/改动 | 内容 |
|---|---|
| src/channel/envelope.odin | Envelope、read_message（按行读、剥 CR）、write_message（序列化 + 换行 + flush）、16 MiB 上限 |
| src/channel/payloads.odin | 上面所有请求/响应结构，字段带 json tag |
| src/channel/serve.odin | 子进程主循环：读线程 + 执行线程、cancel 原子标志、step 期间推进度 |
| src/channel/client.odin | 父进程侧：起子进程、按 id 关联、进度回调、超时 |
| src/simserver/main.odin | olorua-sim.exe 入口（--config、--generator、--max-message） |
| src/sim/inference.odin | Context 增加 progress : Progress_Sink；system_worker 结束时打点 |
| src/eval/backend.odin | Backend 接口 + InProc（现状）与 Channel 两个实现；默认仍是 InProc |
| tests/channel_smoke/ | 用 --generator scripted 跑 open→step×3→inject→goto→save→close，逐条断言 JSON 往返 |

sim.step 的签名不变，sim.generate 不变——信道只是把同样的调用搬到另一个进程里。

## 10. 版本与兼容

- 加字段、加消息类型 → 不改 v。
- 改字段语义、删字段、改分帧 → v += 1，hello 里协商，不支持就断开。
- 子进程应在 hello.result.capabilities 里声明自己支持的可选能力（progress / cancel / goto），父进程按能力降级。

## 11. 测试清单

1. 正常一局：open → step × 3 → close，seq 与命令数对得上。
2. inject 越界：seq = max_seq + 1 → out_of_range，随后 state 不变。
3. 分支：step × 3 → goto(1) → step，max_seq 回落到新位置。
4. 取消：长 step 期间发 cancel，step.result 必须返回，且 state 可用。
5. 坏输入：发半行、发非 JSON、发未知 type → 回 error，连接仍活。
6. 崩溃恢复：kill 子进程 → 父进程读到 EOF，报 child_exit，不留僵尸。
7. 大消息：state{view:"full"}（63 KB）与 step{include:"full"} 不截断。

## 12. 需要拍板的点

1. **分帧**：JSONL（推荐）还是长度前缀二进制？
2. **评测器走哪条路**：Backend 双实现、默认 InProc（推荐），还是评测器也一律走子进程？
3. **step.result 默认详略**：trace（推荐）还是 full？
4. **进度事件**：v1 就做（推荐，CLI/GUI 都需要）还是后置？
5. **api_key**：随 open 传（推荐，可按局换模型）还是子进程自己读 resource/config.json？

## 13. MVP 落地顺序

1. envelope.odin + payloads.odin + channel_smoke（先证明 JSON 往返与分帧）
2. serve.odin 的 open / step / close / error
3. inject / state / goto / save
4. progress + cancel
5. src/eval 接 Backend，默认仍走 InProc
6. olorua-sim.exe 独立构建，确认不拖 SDL3

## 14. 实现状态（0.2.0）

| 项 | 状态 |
|---|---|
| envelope / payloads / serve | 已实现（src/channel） |
| src/simserver（olorua-sim.exe） | 已实现：`--generator llm\|scripted`、`--config` |
| 消息 | hello / open / step / inject / state / goto / undo / redo / save / cancel / close / ping 全部可用 |
| 进度 | step.progress：started → system × N → committed |
| 取消 | 协作式：cancel 置 wait_cancelled；scripted 生成器与 wait_round_remainder 检查 |
| scripted 生成器 | 每系统每轮一条 AddParam(tick=round)；real_time_delta>0 时可按取消提前退出 |
| 评测器 Backend | 已实现：src/eval/backend.odin（InProc + Channel，默认 InProc）；olorua-test `--backend channel` 走子进程 |
| 客户端库 src/channel/client.odin | 已实现：起子进程、按 id 关联、进度回调、超时 |
