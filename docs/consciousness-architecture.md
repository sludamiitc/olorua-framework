
# 意识 · 身体 · 环境 三层架构设计（v2）

> 状态：设计草案，未实现。配套：channel-protocol.md（控制信道）。
> v2 修订：按 5 条决策重写——意识独立、胶水是 LLM、意识输出是自由文本、一轮 4 次提交、环境两种形态都支持。

## 0. 一句话

**身体说参数，意识说人话。** 中间两个 LLM 胶水负责互译；环境是一个可以被换掉的外部对端。

## 1. 三层，以及为什么意识不能是 System

~~~text
父进程 ──控制信道──> 推理器
                       ├─ 感官化胶水（LLM）   参数 → 感觉
                       ├─ 意识（LLM）          感觉 → 一段话
                       ├─ 具身胶水（LLM）      话   → 身体事件
                       ├─ 身体（9 个 System）  参数 ⇄ 参数
                       └─ 环境镜像（纯数据）
                              ↕ 环境信道
                        环境（任意实现）
~~~

**意识必须是独立类型，不能是 System**，理由是能力集：

- 现在的 System 之间是**无障碍互通**的：任何系统都能 read_system 任何系统、deliver_event 给任何系统。
- 如果意识也是一个 System，它立刻获得这两把钥匙——它能直接读所有器官参数、直接给心脏投事件。
- 那就等于"意识绕过感觉直接指挥器官"，三层立刻塌回一层，这一层就白加了。

所以意识是一个**只有文本出口**的类型：

| | System（身体） | Consciousness（意识） |
|---|---|---|
| 读 | 自己的参数、别人的状态 | 只有感官文本 |
| 写 | 自己的参数、事件 | 只有一段话 |
| 工具 | edit_parameters / deliver_event / read_system / consume_events / math_eval / mark_failure | **无** |
| 记忆 | statement + parameters + events | history（最近 K 轮对话） |
| 失败 | failed 标志 | 无 |

## 2. 意识：一段文本

意识每轮的工作是：读感官包 → 说一段话。

**输入（感官包）**：

~~~json
{
  "time":300,
  "senses":["我冷得控制不住地发抖","手指已经没有知觉","心跳得很快","风把雪吹进领口"],
  "world":"刚才我说想看看周围，看到：左前方有一棵枯树，枝干干燥。",
  "history":["第 1 轮：我抱住自己，还是冷","第 2 轮：我跺脚，没有用"]
}
~~~

注意：**感官包里没有数字**。core_temp_c = 35.6 不会出现——它被感官化胶水翻译成"我冷得控制不住地发抖"。
数字属于身体，感觉属于意识。这是这一层存在的全部理由。

**输出：一段自由文本**，没有 JSON schema，没有工具调用：

~~~text
风太大了，再这样下去我会死。我得先看看附近有没有能烧的东西。
~~~

至于这句话是"想看看"还是"要行动"，**由环境判断**（见第 4 节）。意识自己不需要区分。

## 3. 胶水：两个 LLM agent

胶水是 LLM，各有自己的 rule，**每轮重置上下文**（不累积）。

### 3.1 感官化胶水

- 输入：身体参数（9 个系统的关键量）+ 环境信息 + 上一轮动作的结果
- 输出：3–6 条第一人称短句，按强度排序
- 职责：**把数字挡在意识之外**

~~~text
rule 要点：
  你是这个人的身体感受。把参数翻译成第一人称的感觉，不要出现任何数字。
  core_temp 低于 36.5 写"有点冷"，低于 35.5 写"很冷、手脚发凉"，
  低于 34 写"冷得发抖、手指不听使唤"，低于 33 写"意识开始模糊"。
  寒战超过 200 W 写"控制不住地打颤"。心率超过 100 写"心跳得厉害"。
  最多 6 句，按难受程度排序。
~~~

### 3.2 具身胶水

- 输入：意识这一轮说的话 + 当前身体状态
- 输出：一组身体事件（投给具体系统，带参数增量）
- 职责：**把"我想跑"翻译成肌肉、心脏、呼吸、代谢的具体变化**

~~~text
rule 要点：
  把这句话解释成对身体的影响，投给相应系统。
  "跑" → 运动系统乳酸 +0.6、心血管心率 +20、呼吸频率 +8、代谢 +300 W
  "生火" → 运动系统精细动作 -0.3、体温调节寒战 +30
  "抱住自己" → 体温调节皮肤血流 +0.1、运动系统寒战 +50
  说话没有身体后果时，投一条最小代谢事件。
~~~

**产出是事件，不是参数直改。** 身体系统照旧自己决定怎么响应——这样"意识说想跑"和"环境说降温"走同一条通道。

### 3.3 为什么这两个必须是 LLM 而不是表

因为意识输出是自由文本，具身胶水必须**理解**它，不可能穷举。
感官化胶水同理：把 9 个系统的参数组合成"人话"，规则写死会僵硬到无法维护。

代价是每轮多两次 LLM 调用，换来的是这一层真正能表达"人"。

## 4. 环境信道

与控制信道同一套信封（JSONL over stdio）。推理器是客户端，环境是服务端。
支持两种形态：独立进程/端口，或进程内静态环境（--environment none）。

### 4.1 推理器 → 环境

~~~json
{"v":1,"id":11,"type":"say","payload":{
  "round":1,"turn":0,
  "utterance":"风太大了，我得先看看附近有没有能烧的东西。",
  "body":{"core_temp_c":35.6,"skin_temp_c":20.9,"heart_rate_bpm":66.3,
          "shivering_heat_w":112.6,"posture":"站立","activity":"静息",
          "clothing":{"clo":0.2,"wetness":0.0}},
  "environment":{"ambient_temp_c":-20.0,"air_velocity_m_s":4.0}
}}
~~~

一条消息带三样东西，对应最初说的三件事：

| 字段 | 是什么 |
|---|---|
| utterance | **交互 + 采样申请**：意识说的话，环境自己解析它是在看、在摸、还是在动手 |
| body | **快照**：身体的物理状态，环境算热交换、判断可行性都要用 |
| environment | 当前环境镜像，供环境自查一致性 |

### 4.2 环境 → 推理器

~~~json
{"v":1,"id":11,"type":"reply","payload":{
  "acted":false,
  "percepts":["风雪很大，能见度不足十米。左前方有一棵枯树，枝干干燥。"],
  "env_events":[],
  "env_info":{"description":"户外暴风雪，夜间","ambient_temp_c":-20.0,
              "air_velocity_m_s":4.0,"operative_temp_c":-34.0,"light_level":0.05}
}}
~~~

| 字段 | 是什么 |
|---|---|
| percepts | **采样结果**：环境认为这句话让它"看到了/听到了/感觉到了"什么 |
| acted | **这句话是不是一个动作**。环境说了算 |
| env_events | **环境主动插入的事件**：直接给某个系统投增量 |
| env_info | **环境基本信息**：免费的背景，每轮更新 |

环境也可以**无请求主动推**：

~~~json
{"v":1,"type":"env_event","payload":{
  "system_id":"thermoregulation","description":"一阵强风灌进领口",
  "delta_parameters":[{"param":"operative_temp_c","value":-4.0}]}}
{"v":1,"type":"env_info","payload":{"description":"天开始下雪","ambient_temp_c":-24.0}}
~~~

### 4.3 一轮内可以往返多次

意识说一句 → 环境回一句 → 意识再说一句……直到环境回 `acted: true`（认为它动手了），或达到上限 K（默认 3）。

这就实现了"**在这一段文本里，Agent 想怎么采样就怎么采样**"：它可以说"我看看左边""我摸摸地面""我闻一下"，环境逐条回，
最后一句话如果是动作，环境把 acted 置真，循环结束，那一句进入具身胶水。

### 4.4 静态环境

--environment none 时：`acted` 恒为 true、`percepts` 为空、只回 env_info。
于是循环只跑一次，行为与今天的纯生理实验完全一致。

## 5. 一轮的时序：4 次提交

~~~text
step(r):
  ① 环境同步   env_info（上一轮/主动推送）→ SetEnvironment           提交①
  ② 感官化     感官化胶水(身体参数, 环境, 上轮结果) → 感官文本
  ③④ 意识对话  循环 ≤K:
                 意识(感官包 + 已收到的 percepts) → utterance
                 → say{utterance, body, environment}
                 ← reply{percepts, acted, env_events, env_info}
              直到 acted 或 K 次
              → SetConsciousness{senses, utterance, history}        提交②
  ⑤ 具身+环境  具身胶水(utterance, 身体状态) → 身体事件 × N
              + 环境事件 × M + env_info
              → AssignEvent × (N+M) + SetEnvironment                 提交③
  ⑥ 身体推理   9 个系统并行 → 命令，全成或全不成                      提交④
~~~

一次 step，seq 前进 1 + 1 + (N+M+1) + P。

四段各自原子。这比"一轮一提交"更诚实：意识决定、动作发生、身体响应本来就是三件事。
回放依然精确到任意 seq。

失败语义：

| 阶段 | 失败时 |
|---|---|
| ② 感官化 | 整轮 rejected，无副作用 |
| ③④ 意识 | 整轮 rejected，无副作用 |
| ⑤ 环境超时 | 整轮 rejected；意识已提交（可 goto 回退） |
| ⑥ 身体 | 整轮 rejected；前面已提交 |

## 6. 数据结构

### 6.1 Framework

~~~odin
Framework :: struct {
	name : string,
	framework_param : FrameworkParameter,
	environment : Environment,
	consciousness : Consciousness,
	glue : Glue,
	systems : []System,          // 9 个身体系统，不再含 external
}

Environment :: struct {
	description : string,
	ambient_temp_c, relative_humidity_pct, air_velocity_m_s : f64,
	operative_temp_c, h_conv_w_m2k, dry_loss_attenuation : f64,
	clothing_insulation_clo, clothing_wetness : f64,
	light_level : f64,
	terrain : string,
}

Consciousness :: struct {
	rule : string,          // 意识自己的提示词
	senses : string,        // 本轮感官文本（胶水产物）
	utterance : string,     // 本轮最后一句（被判为动作的那句）
	history : []string,     // 最近 K 轮：我说了什么 / 世界回了什么
}

Glue :: struct {
	senses_rule : string,
	embodiment_rule : string,
}
~~~

身体系统的状态 JSON 里多一个 environment 块（在 model_state_json 一处加），
于是 read_system("external") 全部改成读自己的 environment——不再需要跨系统读环境。

### 6.2 新增命令

| Kind | 用途 |
|---|---|
| SetEnvironment | 整体替换环境块（记旧值供 undo） |
| SetConsciousness | 替换 senses / utterance / history |

身体事件仍然用现有 AssignEvent；Source 增加 Consciousness、Environment、Glue。

## 7. 可复现性：靠落库，不靠确定性

胶水是 LLM，所以同一输入两次调用会给出不同输出。解决办法不是"让它确定"，而是：

> **所有 LLM 的产物在产生的那一刻就变成命令，写进 Log。**

- 感官文本 → SetConsciousness 的一部分
- 意识的话 → 同上
- 具身事件 → AssignEvent
- 环境回应 → AssignEvent / SetEnvironment

回放时只读 Log，**不重跑任何 LLM、不重问环境**。
环境的回答在落库那一刻被冻结成事实；重放不需要环境在线，也不需要 key。

这就是"不反复推理"原则在三层架构里的推广：**一次生成，永久固化**。

## 8. 成本

每轮 LLM 调用：9（身体）+ 1（感官化）+ 1~K（意识往返）+ 1（具身）= **12 ~ 14 次**。
一轮 5 分钟仿真，现实中几十秒到两分钟。可接受，但这是设计上要记住的数字。

## 9. 迁移路径

| 步 | 动作 | 风险 |
|---|---|---|
| 1 | Framework 加 environment 字段 + SetEnvironment；external 的 17 个参数搬过去 | 低 |
| 2 | model_state_json 加 environment 块；10 条 rule 里 read_system("external") 改成读自己的 environment | 中（改提示词） |
| 3 | 删掉 external 系统 | 低 |
| 4 | Consciousness + Glue 字段、SetConsciousness 命令、两个胶水的 rule | 中 |
| 5 | 意识与胶水的运行循环（先不接环境，用静态环境） | 中 |
| 6 | 环境信道 say / reply / env_event / env_info | 高（新进程） |

1–3 步做完，环境就不再是器官；4–5 步做完，"意识"能跑（世界是静态的）；
第 6 步才接真正的环境。

## 10. 还需确认的小点

1. **意识往返上限 K**：3 次够不够？（每次都是一次 LLM 调用 + 一次环境往返）
2. **history 长度**：最近几轮？太长会吃掉意识上下文。
3. **感官化胶水看哪些参数**：全部 9 个系统，还是每个系统只挑 2–3 个关键量？
4. **意识是否也每轮重置上下文**：按"胶水每轮重置"的口径，我默认它也重置，记忆全靠 history 字段。

## 11. 一句话

> 身体说参数，意识说人话；两个 LLM 胶水互译，环境是一个可以换掉的对端。
> 意识不能是 System——因为 System 之间互通，而意识必须只能说话。
> 可复现性不靠确定性，靠**一次生成、永久落库**。
