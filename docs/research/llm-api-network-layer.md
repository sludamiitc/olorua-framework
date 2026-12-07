# LLM API 网络交互层调研笔记（Odin + libcurl + DeepSeek）

- 调研日期：2026-10-27
- 环境：Windows / Odin `dev-2026-07-nightly:819fdc7` / Odin 自带 `vendor:curl`（绑定 libcurl `8.17.0`）/ Python 3.13（仅用于本地探针服务器）
- 版本对齐：curl.se 现行官方手册对应 libcurl 8.23.0，本仓库绑定是 8.17.0。本文使用的 API 在两者之间没有破坏性变化；唯一相关差异是 8.23.0 把 `CURL_GLOBAL_WIN32` 改名为 `CURL_GLOBAL_WINSOCK`（绑定里仍是旧名），用 `CURL_GLOBAL_DEFAULT` 即可完全规避。
- 来源约束：libcurl 事实只取 `curl.se` 官方手册与官方示例；DeepSeek 事实只取 `api-docs.deepseek.com`；Odin/FFI 与流式行为用 `probe/` 下的本地探针实测补足。
- 本文不改 `src/`，只是文档汇编 + 实测记录。

---

## 0. TL;DR（八条会决定实现的因素）

1. **Odin 不需要手写 FFI**：仓库环境里的 Odin 自带 `vendor:curl`（`package vendor_curl`），绑定的头文件版本是 libcurl **8.17.0**，Windows 下随包提供静态 `lib/libcurl.lib`，已实测可编译、可链接、可运行。
2. **这个 libcurl 构建是 Schannel + 无 HTTP/2**：实测 `curl_version_info` 返回 `ssl=Schannel`、`features` 里 `HTTP2=false`、`THREADSAFE=true`、`ASYNCHDNS=true`、`IDN=true`，`cainfo/capath` 为空。DeepSeek 的 SSE 走 HTTP/1.1 完全够用；**不要**显式设 `CURLOPT_HTTP_VERSION = 2TLS` 去期待 h2。
3. **流式传输的写回调粒度是不可控的**（已实测）：服务端每次发一个 SSE 帧，客户端回调可以一次收到整帧、也可以收到半帧（探针里出现 17 字节、不以 `\n` 结尾的回调）。所以 SSE 解析器必须自己做 **字节级行缓冲**，绝不能把“一次回调”当成“一条事件”。
4. **libcurl 的全局状态只有初始化**：`curl_global_init` 全进程一次，`curl_global_cleanup` 退出时一次；**easy handle 不允许跨线程同时使用**；每个并发请求一个 handle（或每线程一个 handle 复用）。
5. **DeepSeek 的模型名已经换代**：现行官方枚举只有 `deepseek-flash`（DeepSeek-V4.1-Flash-1017）和 `deepseek-v4-pro`（DeepSeek-V4-Pro-0813）；`deepseek-chat` / `deepseek-reasoner` 已于 2026-07-24 停用。硬编码旧名字会 400。
6. **“reasoner” 不是模型，是参数**：`thinking: {"type": "enabled"|"disabled"}`，**默认 enabled**；`reasoning_effort: none|low|high|max`，默认 `high`。思考模式会静默忽略 `temperature`/`presence_penalty`/`frequency_penalty`。
7. **DeepSeek 的流式 usage 语义和 OpenAI 不一样**：没有“只有 usage 的独立帧”；usage 挂在 `[DONE]` 之前最后一个内容帧上，而该帧的 `choices` 恰好 1 个元素、无新内容、`finish_reason` 非 null。照抄 OpenAI 的 “choices 为空才取 usage” 会丢 usage。
8. **超时/重试/取消要分三层**：libcurl `CURLcode`（传输层）→ HTTP 状态码 → DeepSeek 错误体。官方只对 429/500/503 说 “brief wait”，没有退避算法和 `Retry-After` 的承诺；402/422/400/401 重试没有意义。`CURLOPT_TIMEOUT_MS` 管的是**整次传输**，流式长请求不能用它。

---

## 1. libcurl 官方文档地图

| 主题 | 官方入口 | 用途 |
| --- | --- | --- |
| API 总览 | https://curl.se/libcurl/c/ | 所有函数索引 |
| easy 接口总览 | https://curl.se/libcurl/c/libcurl-easy.html | 同步一问一答模型 |
| multi 接口总览 | https://curl.se/libcurl/c/libcurl-multi.html | 单线程并发/事件循环 |
| 线程安全 | https://curl.se/libcurl/c/threadsafe.html | handle/全局函数/信号规则 |
| 错误码 | https://curl.se/libcurl/c/libcurl-errors.html | `CURLcode` / `CURLMcode` |
| 教程 | https://curl.se/libcurl/c/libcurl-tutorial.html | 全流程教程 |
| 所有 setopt 选项 | https://curl.se/libcurl/c/easy_setopt_options.html | 选项索引 |
| 所有 getinfo 项 | https://curl.se/libcurl/c/easy_getinfo_options.html | 取响应元信息 |
| 官方示例索引 | https://curl.se/libcurl/c/example.html | 40+ 可编译示例 |
| 全局初始化 | https://curl.se/libcurl/c/curl_global_init.html | 生命周期 |
| 环境变量（代理等） | https://curl.se/libcurl/c/libcurl-env.html | 代理/证书等隐式行为 |

本例最相关的官方示例（都能直接看源码）：

| 示例 | 链接 | 对应我们的哪一步 |
| --- | --- | --- |
| `postinmemory` | https://curl.se/libcurl/c/postinmemory.html | 内存里的 JSON POST + 内存收响应 |
| `getinmemory` | https://curl.se/libcurl/c/getinmemory.html | 写回调把响应收进内存 |
| `http-post` | https://curl.se/libcurl/c/http-post.html | 最小 POST |
| `httpcustomheader` | https://curl.se/libcurl/c/httpcustomheader.html | 自定义/删除/替换请求头 |
| `getinfo` | https://curl.se/libcurl/c/getinfo.html | 传输后取 `Content-Type` 等 |
| `persistent` | https://curl.se/libcurl/c/persistent.html | 复用 handle 保持连接 |
| `multi-app` | https://curl.se/libcurl/c/multi-app.html | multi 接口并行两个传输 |
| `multi-single` | https://curl.se/libcurl/c/multi-single.html | 最小 multi 循环 |
| `10-at-a-time` | https://curl.se/libcurl/c/10-at-a-time.html | 单线程 10 并发 |
| `threaded` | https://curl.se/libcurl/c/threaded.html | 每线程一个 handle 的模型 |

---

## 2. libcurl 关键语义（按 API 分组）

### 2.1 全局状态：`curl_global_init` / `curl_global_cleanup`

- `curl_global_init(long flags)` **必须在调用任何其他 libcurl 函数之前至少调用一次**；它初始化的环境在整个进程生命周期内保持不变，重复调用等价于一次。正常用 `CURL_GLOBAL_DEFAULT`（= `CURL_GLOBAL_ALL`）。（https://curl.se/libcurl/c/curl_global_init.html）
- 是否线程安全取决于 `curl_version_info` 的 `CURL_VERSION_THREADSAFE` 位（7.84.0+）。**本项目的构建实测该位为 true**，所以即使多线程同时首次使用也安全；但工程上仍建议在程序启动、创建任何网络线程之前显式调用一次。
- 如果该位不置位，则必须保证调用 `curl_global_init` 时进程里没有其他线程在跑（不止是 libcurl 线程）。（https://curl.se/libcurl/c/threadsafe.html）
- Windows DLL 场景不得从 `DllMain` 或静态初始化里调用（loader lock 死锁风险）。（https://curl.se/libcurl/c/curl_global_init.html）
- `curl_global_cleanup()` 退出时调用一次；必须先清理所有 easy/multi handle。

### 2.2 easy handle 生命周期

- `curl_easy_init()` → `curl_easy_setopt()` 若干次 → `curl_easy_perform()`（**阻塞到整次传输结束，不管成功失败**）→ 要么 `curl_easy_setopt` 改选项继续下一次传输，要么 `curl_easy_cleanup()`。
- **想复用连接就不要每次 cleanup**：在同一个 easy handle 上连续 perform 会复用持久连接（persistent connections）。（https://curl.se/libcurl/c/libcurl-easy.html）
- `curl_easy_reset()` 把 handle 恢复默认选项，但保留活连接、DNS cache、cookie；`curl_easy_duphandle()` 克隆选项，但**不克隆内部状态和持久连接**；被“指向而非复制”的选项（如 `POSTFIELDS`、slist）两个 handle 共享，必须保证数据活到两个 handle 都 cleanup。（https://curl.se/libcurl/c/libcurl-easy.html）
- **`curl_easy_cleanup()` 可能在关闭连接时回调用户函数**（官方文档明确提到可能调用 progress/header 回调），所以 `WRITEDATA`/`HEADERDATA` 指向的状态必须活到 cleanup 返回之后，不能是即将出栈的局部变量。（https://curl.se/libcurl/c/curl_easy_cleanup.html）
- 每次 `perform` 都是“整次传输”语义，没有“读一部分就返回”的 easy 模式；要让调用线程不被阻塞，得用 multi 接口，或者把 easy 放到独立工作线程里。

### 2.3 写回调契约（本项目的核心）

`CURLOPT_WRITEFUNCTION` 的官方契约（https://curl.se/libcurl/c/CURLOPT_WRITEFUNCTION.html）：

- 签名：`size_t write_callback(char *ptr, size_t size, size_t nmemb, void *userdata)`；`userdata` 来自 `CURLOPT_WRITEDATA`。
- **数据一到就会被调用**，一次传输通常会被调用很多次；`size` 恒为 1，`nmemb` 是本次字节数。
- “每次回调给尽可能多的数据，但**不能做任何假设**”：可能 1 字节，可能几千字节；单次上限是 header 里的 `CURL_MAX_WRITE_SIZE`（默认 16K）；若开了 `CURLOPT_HEADER`，头数据最多 `CURL_MAX_HTTP_HEADER`（通常 100K）。
- 数据**不是 NUL 结尾**的。
- 回调必须返回“实际处理的字节数”；返回值与传入量不一致 = 错误信号，传输被中止，`perform` 返回 `CURLE_WRITE_ERROR`（23）。也可以直接返回 `CURL_WRITEFUNC_ERROR`（7.87.0+）来中止。
- 返回 `CURL_WRITEFUNC_PAUSE` 会暂停传输（配合 `curl_easy_pause`）。
- 空文件时可能以 0 字节调用。
- 把该选项设回 `NULL` 会恢复默认的 `fwrite` 行为。

对我们的含义：**解析 SSE 必须把回调当作“任意切的字节流”**，自己维护行缓冲；探针里 17 字节的半帧回调就是证据。

### 2.4 请求构造（JSON POST + 头）

| 选项 | 关键事实 | 来源 |
| --- | --- | --- |
| `CURLOPT_URL` | 唯一必须设置的选项 | https://curl.se/libcurl/c/CURLOPT_URL.html |
| `CURLOPT_POSTFIELDS` | 指向的 buffer **不会被复制**，必须活到传输结束；设置它隐含 `CURLOPT_POST=1`；默认会覆盖成 `Content-Type: application/x-www-form-urlencoded` | https://curl.se/libcurl/c/CURLOPT_POSTFIELDS.html |
| `CURLOPT_POSTFIELDSIZE` | 不设时按 NUL 结尾算长度（strlen）；**JSON 里有 `\u0000` 就必须设**；用读回调等“长度未知”的场景，libcurl 会对大 POST 自动加 `Expect: 100-continue`，显式给长度可避开这条路径 | https://curl.se/libcurl/c/CURLOPT_POSTFIELDS.html |
| `CURLOPT_COPYPOSTFIELDS` | 让 libcurl 复制 body（绑定里也有），复制发生在 setopt 时 | https://curl.se/libcurl/c/CURLOPT_POSTFIELDS.html |
| `CURLOPT_HTTPHEADER` | 传入 `curl_slist`，**列表不会被复制**，必须活到不再用该 handle 做传输为止；每行**不要**带 CRLF（libcurl 自己加）；`Authorization:` 默认不会随重定向发到别的 host | https://curl.se/libcurl/c/CURLOPT_HTTPHEADER.html |
| `CURLOPT_CUSTOMREQUEST` | 改请求方法行（比如 PUT/PATCH）；普通 POST 不需要 | https://curl.se/libcurl/c/CURLOPT_CUSTOMREQUEST.html |
| `CURLOPT_ACCEPT_ENCODING` | `""` 表示接受构建里支持的所有编码；本构建无 zlib，实际意义有限 | https://curl.se/libcurl/c/CURLOPT_ACCEPT_ENCODING.html |
| `CURLOPT_HTTP_VERSION` | 默认值从 8.13.0 起是 `NONE`（让 libcurl 自己选）；`2TLS` 在协商不到 h2 时会回退 1.1；本构建无 h2，保持默认即可 | https://curl.se/libcurl/c/CURLOPT_HTTP_VERSION.html |

`curl_slist` 的创建/释放：`curl_slist_append` 返回新头（失败返回 NULL），用完 `curl_slist_free_all`。

**哪些字符串选项会被复制**（决定 Odin 侧的生命周期管理）：

- **会被复制**（setopt 返回后即可释放）：`CURLOPT_URL`、`USERAGENT`、`CUSTOMREQUEST`、`ACCEPT_ENCODING`、`CAINFO`、`PROXY`、`NOPROXY`、`ERRORBUFFER` 以外的多数 string 选项。
- **不会被复制**（必须活到传输结束）：`CURLOPT_POSTFIELDS`、`CURLOPT_HTTPHEADER` 的 slist、`CURLOPT_RESOLVE` 的 slist、`CURLOPT_ERRORBUFFER` 的 buffer。（https://curl.se/libcurl/c/curl_easy_setopt.html、各选项 man page）

### 2.5 响应元信息：`curl_easy_getinfo`

- `CURLINFO_RESPONSE_CODE`（long）：HTTP 状态码。只有 `perform` 完成后才可靠。（https://curl.se/libcurl/c/curl_easy_getinfo.html）
- `CURLINFO_CONTENT_TYPE`（char*）：响应的 `Content-Type`。
- `CURLINFO_EFFECTIVE_URL`、`CURLINFO_TOTAL_TIME`、`CURLINFO_HEADER_SIZE`、`CURLINFO_PRIVATE` 等。
- 原则：**`getinfo` 的结果在传输完成前是未定义的**，只能在 `perform` 返回后读。
- **HTTP 4xx/5xx 不是 `CURLcode` 错误**：默认 `perform` 仍返回 `CURLE_OK`（除非设了 `CURLOPT_FAILONERROR`，此时 ≥400 返回 `CURLE_HTTP_RETURNED_ERROR(22)`）。所以“请求失败”必须自己用 `CURLINFO_RESPONSE_CODE` 判断。（https://curl.se/libcurl/c/libcurl-errors.html）
- 字符串类 getinfo（`CONTENT_TYPE`、`EFFECTIVE_URL`、`PRIVATE`）指向 handle 内部内存，`curl_easy_cleanup` 后失效，要留存必须先复制。

### 2.6 响应头回调（`CURLOPT_HEADERFUNCTION`）：提前拿到状态码

`CURLINFO_RESPONSE_CODE` 要等 `perform` 结束才有，但流式场景下“body 该怎么处理”必须在收到 body **之前**决定（200 + `text/event-stream` 才喂 SSE；非 200 要收错误体）。这个早期判断只能靠 header 回调。（https://curl.se/libcurl/c/CURLOPT_HEADERFUNCTION.html）

- 每收到**完整一行** header 调用一次（HTTP 下包括状态行和 body 前的空行），`size` 恒为 1、`nitems` 是长度；数据不是 NUL 结尾，**不要修改 buffer**。
- 会收到**所有响应**的 header（1xx、认证协商、代理 CONNECT、重定向、chunked trailer），不只是最终响应；要拿最终响应必须自己按状态行切分。
- 单条完整 header 上限 `CURL_MAX_HTTP_HEADER`（约 100K，含行尾）。
- 返回值同样是“实际处理字节数”，不匹配则中止传输并返回 `CURLE_WRITE_ERROR`。
- 状态行格式：HTTP/1.1 是 `HTTP/1.1 200 OK`（本构建无 h2，实际只会见到 1.1）；换成带 h2 的构建时 libcurl 回调里给的是 `HTTP/2 200` 形式。

### 2.7 错误模型

- 每个 API 返回 `CURLcode`；`CURLE_OK` 是 0。常用码（Odin 枚举名是 `E_*`，例如 `curl.code.E_OK`）：
  - `CURLE_UNSUPPORTED_PROTOCOL(1)`、`CURLE_URL_MALFORMAT(3)`：配置错，不重试
  - `CURLE_COULDNT_RESOLVE_HOST(6)`、`CURLE_COULDNT_CONNECT(7)`：网络/DNS，可重试
  - `CURLE_OPERATION_TIMEDOUT(28)`：超时
  - `CURLE_WRITE_ERROR(23)`：写回调返回不匹配（通常是我们主动取消或 bug）
  - `CURLE_ABORTED_BY_CALLBACK(42)`：progress/xferinfo 回调返回非 0 主动中止
  - `CURLE_GOT_NOTHING(52)`、`CURLE_SEND_ERROR(55)`、`CURLE_RECV_ERROR(56)`、`CURLE_PARTIAL_FILE(18)`：连接中途断裂，可重试
  - `CURLE_SSL_CONNECT_ERROR(35)`、`CURLE_PEER_FAILED_VERIFICATION(60)`：TLS/证书，不重试
  - `CURLE_HTTP2(16)`：h2 帧层错误（本构建无 h2，基本不会遇到）
  - 完整表：https://curl.se/libcurl/c/libcurl-errors.html
- `curl_easy_strerror()` / `curl_multi_strerror()` 可拿可读文本（绑定里有 `multi_strerror`；easy 侧的 `easy_strerror` 在绑定里也存在）。
- `CURLOPT_ERRORBUFFER` 可以拿到更细的可读错误：缓冲区至少 `CURL_ERROR_SIZE`（256）字节，必须活到 `easy_cleanup` 或重新设置该选项；libcurl 每次传输前会清空它，**不要在回调里写它**。（https://curl.se/libcurl/c/CURLOPT_ERRORBUFFER.html）
- **主动取消的另一种方式**：设 `CURLOPT_NOPROGRESS = 0` 并注册 `CURLOPT_XFERINFOFUNCTION`，回调返回非 0 会中止传输并返回 `CURLE_ABORTED_BY_CALLBACK(42)`。传输期间它会被频繁调用，慢速/空闲期会降到**约每秒一次**（官方原文 “about one call per second”），适合做“首 token 很慢”场景下的自定义卡死检测。注意 `NOPROGRESS` **默认是 1**（关闭进度），不显式设 0 的话回调根本不会被调用。（https://curl.se/libcurl/c/CURLOPT_NOPROGRESS.html、https://curl.se/libcurl/c/CURLOPT_XFERINFOFUNCTION.html）
- 在 libcurl 回调里调用 libcurl API 会得到 `CURLE_RECURSIVE_API_CALL(93)`；`curl_easy_pause()` 是官方允许的例外。（https://curl.se/libcurl/c/libcurl-errors.html）

### 2.8 multi 接口：什么时候需要

easy 接口是**同步阻塞**的：`perform` 不返回就没法做别的事。若网络层要接进游戏/应用主循环（不能阻塞渲染帧），用 multi 接口（https://curl.se/libcurl/c/libcurl-multi.html）：

- 对象关系：一个 `CURLM *` 可以挂多个 easy handle，每个 handle 代表一次传输。
- 最小循环：`curl_multi_init` → 对每个 handle `setopt` → `curl_multi_add_handle` → 反复 `curl_multi_perform(multi, &still_running)` + `curl_multi_poll(multi, extra_fds, n, timeout_ms, &numfds)` → 用 `curl_multi_info_read` 查哪个 handle 完成了 → `curl_multi_remove_handle` → `curl_easy_cleanup` → 最后 `curl_multi_cleanup`。
- `curl_multi_poll` 比 `curl_multi_wait` 更适合：支持 `curl_multi_wakeup` 从别的线程唤醒、且没有 fd 时会按 timeout 睡眠；见 https://curl.se/libcurl/c/curl_multi_poll.html
- 一个 easy handle **同一时刻只能在 multi 栈里一个位置**；要复用它跑下一次传输，先 `remove` 再 `add`（可以中间改选项）。
- **注意**：文档说在 multi 接口下，某些环节仍可能阻塞（DNS 解析——除非线程化解析器/c-ares；本构建 `ASYNCHDNS=true`，这点没问题）。
- 若网络层采用“每个请求一个线程”的简单模型，则 easy 接口就够，不必上 multi。

### 2.9 线程规则（https://curl.se/libcurl/c/threadsafe.html）

- libcurl 本身线程安全，但**没有内部同步**：同一个 handle 不能同时被多个线程使用；可以传递 handle，但任何时刻只能一个线程用。
- 全局函数在 7.84.0+ 且 `THREADSAFE` 位为 true 时线程安全；本构建满足。
- 多线程场景每个 handle 都要设 `CURLOPT_NOSIGNAL = 1`（否则超时/信号处理可能与其他线程的 signal handler 竞争；设置后代价是 DNS 解析期间不能靠信号中断——本构建有异步 DNS，影响小）。注意：设置 NOSIGNAL 后，OpenSSL 后端可能触发 SIGPIPE，需要应用自行处理。
- 跨线程共享连接池要用 share 接口并自己加锁（本项目大概率不需要）。
- `curl_version_info()` 在初始化前不是线程安全的。

### 2.10 Windows / Schannel 事实（本构建实测）

- TLS 后端是 **Schannel**：证书校验走 Windows 证书存储，`cainfo/capath` 为空，不需要自己配 CA bundle。
- 系统代理：libcurl 默认会读环境变量（`http_proxy`/`https_proxy`/`no_proxy`，见 https://curl.se/libcurl/c/libcurl-env.html）；要绕过就设 `CURLOPT_PROXY` / `CURLOPT_NOPROXY`。
- 绑定里 Windows 的 `foreign import` 已带齐系统库：`Advapi32/Crypt32/Normaliz/Secur32/Wldap32/Ws2_32/iphlpapi`，并加了 `/NODEFAULTLIB:msvcrt` 链接标志。

---

## 3. Odin `vendor:curl` 实测记录

### 3.1 版本与特性

`probe/curl_ffi_smoke` 运行输出：

```text
binding VERSION=8.17.0 VERSION_NUM=0x81100
runtime version=8.17.0-DEV ssl=Schannel libz= host=Windows
features: ssl=true http2=false threadsafe=true asynchdns=true idn=true
cainfo= capath=
global_init -> E_OK (0)
```

结论：

- 头文件版本 8.17.0（`VERSION_NUM 0x081100`），运行时同版本（`8.17.0-DEV`）。
- **无 HTTP/2**、有 Schannel、有异步 DNS、有 IDN。
- `cainfo/capath` 为 NULL → 依赖 Schannel 系统证书库。

### 3.2 可直接编译链接

`odin build probe/curl_ffi_smoke` 一次通过，运行时不需要额外 DLL（静态 `libcurl.lib`）。绑定内部的 Windows 链接配置位于 `C:\Users\GroupTheory\Dev\odin\vendor\curl\curl.odin` 顶部（`foreign import lib { "lib/libcurl.lib", "system:..." }` + `/NODEFAULTLIB:msvcrt`）。

### 3.3 已验证的调用形式（Odin 侧）

```odin
import curl "vendor:curl"
import c "core:c/libc"

res := curl.global_init(curl.GLOBAL_DEFAULT)          // c.long flags
h := curl.easy_init()
defer curl.easy_cleanup(h)

curl.easy_setopt(h, curl.option.URL, cstring("https://api.deepseek.com/chat/completions"))
curl.easy_setopt(h, curl.option.WRITEDATA, rawptr(&state))
curl.easy_setopt(h, curl.option.WRITEFUNCTION, curl.write_callback(write_cb))
curl.easy_setopt(h, curl.option.TIMEOUT_MS, c.long(30000))
curl.easy_setopt(h, curl.option.NOSIGNAL, c.long(1))

code := curl.easy_perform(h)                         // curl.code.E_OK == 0

http_code: c.long
curl.easy_getinfo(h, curl.INFO.RESPONSE_CODE, &http_code)
ct: cstring
curl.easy_getinfo(h, curl.INFO.CONTENT_TYPE, &ct)
```

要点（均由编译/运行验证）：

- `easy_setopt` 是 `#c_vararg args: ..any`：**长整型选项必须显式 `c.long(...)`**，字符串必须 `cstring(...)`，指针用 `rawptr(...)`，回调用 `curl.write_callback(proc)` 转换。
- 回调类型是 `curl.write_callback :: #type proc "c" (buffer: [^]byte, size, nitems: c.size_t, userstream: rawptr) -> c.size_t`。
- **`proc "c"` 回调里没有 Odin 的隐式 `context`**：要 `append` 之类的操作必须 `context = runtime.default_context()`（`import "base:runtime"`；`core:runtime` 已弃用）。
- 返回值类型是 `curl.code`（`c.int` 枚举），判成功写 `code != .E_OK` 即可；日志可用 `i32(code)`。

### 3.4 四个探针与结果

| 探针 | 文件 | 验证点 | 结果 |
| --- | --- | --- | --- |
| FFI 冒烟 | `probe/curl_ffi_smoke/main.odin` | 绑定/链接/全局初始化/setopt/getinfo | 通过 |
| JSON POST | `probe/json_post/{client.odin,server.py}` | 本地 POST JSON、Bearer 头、Content-Type 覆盖、响应收集、Odin JSON 解析 | 通过 |
| 流式 SSE | `probe/sse_stream/{client.odin,sse_server.py}` | 写回调是否增量、粒度、半帧、元信息 | 通过（见下） |
| 会话 + 流式端到端 | `probe/session_smoke/{client.odin,mock_server.py}` | 两轮非流式历史累积、SSE 增量解析、reasoning/usage/`[DONE]` | 通过（见下） |

JSON POST 探针的实测请求（服务端日志）：

```text
request line: POST /chat/completions HTTP/1.1
header: Host: 127.0.0.1:8766
header: Content-Type: application/json
header: Authorization: Bearer sk-test
header: Accept: application/json
header: Content-Length: 88
body: {"model":"deepseek-flash","messages":[{"role":"user","content":"ping"}],"max_tokens":16}
```

服务端故意在 JSON 前加了 `\r\n\r\n`（模拟 DeepSeek 非流式等待期的空行），`core:encoding/json` 的 `json.unmarshal` 返回 `nil`，说明 **Odin 的 JSON 解析器容忍前导空白/空行**。

流式 SSE 探针（服务端 40ms 一帧、第 6 帧故意拆成两个 HTTP chunk）：

```text
easy_perform -> E_OK (0)
http_status=200 content_type=text/event-stream
callbacks=14 total_body=426 bytes
[00] +00001.95 ms  chunk=0034 bytes  ends_with_newline=true
[05] +00208.28 ms  chunk=0017 bytes  ends_with_newline=false
[06] +00249.64 ms  chunk=0017 bytes  ends_with_newline=true
...
chunks_not_ending_in_newline=1
events_in_body=13
```

读法：13 个 SSE 帧（12 个事件 + `[DONE]`）被分成了 **14 次回调**；回调间隔与服务端发送节奏（~41ms）一致 —— 证明 **libcurl 是边收边回调、不是收完再给**；同时证明 **一次回调 ≠ 一个完整帧**（第 5 个回调 17 字节、没有行尾）。

会话 + 流式端到端探针（DeepSeek 语义的本地 mock，SSE 用 `\r\n\r\n` 分帧并带 `: keep-alive` 注释）：

```text
round1 ok=true reply=round-1 seen_messages=2 history=3
round2 ok=true reply=round-2 seen_messages=4 history=5
--- streaming ---
[reasoning] Let me [reasoning] think.[content] Hello[content] , world
stream ok=true done=true finish=stop history=7
stream content=Hello, world
stream reasoning=Let me think.
stream usage prompt=12 completion=8 total=20
```

读法：第 2 轮请求里 `messages=4`（system + user + assistant + 新 user）—— 这验证了“会话 = 每次全量重发 messages 数组”；流式一轮里 `[DONE]`、`finish_reason`、reasoning 与 usage 都解析正确。服务端日志同时确认 3 个请求的 `model=deepseek-flash`、`last=user`。

### 3.5 Odin 侧特有的坑（全部来自实测）

1. `c.long` 必须显式：`easy_setopt` 走 C 可变参，Odin `int` 在 Windows 上是 64 位，而 C `long` 是 32 位；不 cast 属于未定义行为（碰巧能用，但别依赖）。
2. 字符串/指针没有类型检查：把 Odin `string` 直接当 `cstring` 传会带出非 NUL 结尾指针；一律 `cstring(...)`/`rawptr(...)`。
3. C 回调里没有 `context`：见 3.3。
4. **`POSTFIELDS` 不会被拷贝**：请求体 buffer 必须在 `perform` 返回前保持有效；头 slist 同理，且 slist 里每行不带 CRLF。
5. 不要显式设 `HTTP_VERSION = 2TLS` 期待 h2：本构建没有 h2，`perform` 会回退 1.1（文档说 2TLS 会回退），但多此一举。
6. 绑定里的 `curl.CURL`/`curl.CURLM` 是不透明空 struct，只能指针传递，不能自己分配。
7. `getinfo` 的字符串类结果（`CONTENT_TYPE`、`EFFECTIVE_URL` 等）指向 handle 内部内存：**必须在 `curl_easy_cleanup` 之前拷走**，否则是悬垂指针。
8. **`easy_perform` 返回 `E_OK` 不等于 HTTP 成功**：4xx/5xx 仍是 `E_OK`，必须再查 `RESPONSE_CODE`（除非设 `FAILONERROR`）。
9. **`curl_easy_cleanup` 可能回调用户函数**：`WRITEDATA` 的状态必须在 cleanup 之后仍然有效（探针里状态变量与 cleanup 同作用域，靠 defer 顺序保证）。
10. **想用 `XFERINFOFUNCTION` 取消请求，必须先设 `NOPROGRESS=0`**，否则回调默认不会被调用。
11. **`core:encoding/json` 的 marshal 不支持普通指针字段**（源码里 `Type_Info_Pointer` 只放行 `Null`，其余返回 `Unsupported_Type`）→ 请求里的可选对象（`thinking`、`stream_options`）要用 `Maybe(T)`（union 支持），不能用 `^T`；而 unmarshal 遇到 `null` 会 `mem.zero`，字符串变空串，所以 DeepSeek 的 `finish_reason: null` 可以直接解析成 `""`。探针里这一条是实测踩出来的。
12. **枚举不要直接 marshal 成 API 字符串**：`core:encoding/json` 默认 (`use_enum_names=false`) 把枚举写成底层整数（`MessageRole.Assistant` → `1`）；即使开 `use_enum_names`，拿到的也是 `"Assistant"`，不是 API 要的 `"assistant"`。所以 `Message.role` 用 `string`，或在请求结构里显式映射。
13. `vendor_curl` 包里还带 URL API、WebSocket、multi_socket 等；本项目用不到。

### 3.6 Odin `core:encoding/json` 实测要点（请求/响应 JSON 的地基）

探针：`probe/json_facts/main.odin`（本地运行，无网络）。以下都是源码 + 实测双重确认：

- **默认 spec 是 JSON5**：`DEFAULT_SPECIFICATION :: Specification.JSON5`（`core/encoding/json/types.odin`），所以 `json.parse` / `json.unmarshal` 默认接受单引号、无引号 key、注释、尾随逗号等宽松语法。要收紧就显式 `spec = .JSON`；但**实测 `.JSON` 仍然接受尾随逗号**（`{"a":1,}` 解析成功），不要把它当完整校验器。
- `json.parse` 默认 `parse_integers = false` → 所有数字都变成 `json.Float`；传 `parse_integers = true` 后整数才是 `json.Integer`，小数仍是 `Float`。
- 错误类型不同：`json.parse` 返回 `(json.Value, json.Error)`，比较用 `e != .None`；`json.unmarshal` 返回 `Unmarshal_Error`（union），比较用 `err != nil`。
- `json.parse` 得到的 Object/Array/String 需要 `json.destroy_value(v, allocator)` 释放；typed `json.unmarshal` 没有 destroy，分配归传入 allocator（用 `context.temp_allocator` 就 `free_all`）。
- `omitempty` 只省略空字符串、nil 指针、nil Maybe/union、len=0 的 slice/dynamic array/map；**数字 0 和 `false` 不会被省略**（`max_tokens:0` 照样进 JSON）。
- 枚举默认 marshal 成底层整数（`ReasoningEffort.High` → `2`），开 `use_enum_names` 也只是 `"High"`；API 里的枚举一律手动映射成小写字符串（`"high"`）。
- `Maybe(T)` 的可选语义（`probe/json_facts` 实测 payload）：nil + `omitempty` → 字段省略；nil 不带 `omitempty` → 输出 `null`；非 nil 直接输出 T（即使 T 是 `0`/`""`/`false` 也会输出）。取值用 `v, ok := m.?`，nil 时 `ok=false`。
- `Maybe(T)` 是**内联 union（payload + tag），不是指针**：本机构建实测 `Maybe(int)` 16 字节、`Maybe(string)`/`Maybe(Thinking)` 24 字节；`v := m.?` 是值拷贝，`&m.?` 才能改 union 里的原值；`m = nil` 只清 tag，**不会释放 T 内部的堆内存**（string/slice 的字符数据要自己 `delete`）。（探针：`probe/maybe_layout`）
- struct tag 是反引号 raw string 里的 `json:"..."` 元数据，编译期存进 `Type_Info_Struct.tags`；**tag 拼错编译器不会报错**，会静默发出错误的 key（如把 `max_tokens` 写成 `max_token`），API 会忽略或 400。
- `json.unmarshal` 遇到 `null` 会清零目标（string 变 `""`），不报错——DeepSeek 的 `finish_reason: null` / `content: null` 可直接用 `string` 接。
- 指针字段不能 marshal（见上一节第 11 条）。
- **`Maybe(^T)`/指针变体的 Maybe 绝对不能进 JSON DTO**：单指针变体 union 在 Odin 里是 pointer-internally tagged（没有 tag），但 `json.marshal` 的 union 分支仍按 `Type_Info_Union.tag_offset` 去读 tag，于是越界。实测 `Maybe(^Thinking)` 在 **nil 和 non-nil 两种情况下都直接 panic**（`marshal.odin(564): Index 7 is out of range 0..<1`），不是返回 `Unsupported_Type`。可空对象一律用值类型 `Maybe(Thinking)`，不要用 `Maybe(^Thinking)`。（探针：`probe/maybe_ptr_json`）

---

## 4. DeepSeek API 官方文档地图

官方入口：https://api-docs.deepseek.com/ （中文版 `/zh-cn/...` 同路径）。
API 参考：https://api-docs.deepseek.com/api/create-chat-completion
更新日志：https://api-docs.deepseek.com/updates

### 4.1 基线

| 项 | 值 | 来源 |
| --- | --- | --- |
| OpenAI 兼容 base_url | `https://api.deepseek.com` | https://api-docs.deepseek.com/quick_start/pricing |
| Anthropic 格式 base_url | `https://api.deepseek.com/anthropic` | 同上 |
| Beta 功能 base_url | `https://api.deepseek.com/beta` | FIM/Prefix/Tool strict 文档 |
| 认证 | `Authorization: Bearer ${DEEPSEEK_API_KEY}` | https://api-docs.deepseek.com/ |
| Content-Type | `application/json` | https://api-docs.deepseek.com/ |
| API key 申请 | https://platform.deepseek.com/api_keys | https://api-docs.deepseek.com/ |
| `/v1` 后缀 | 现行文档不出现；官方示例 base_url 不带 `/v1` | https://api-docs.deepseek.com/ |

**注意**：现行文档只列 `deepseek-flash` 和 `deepseek-v4-pro` 两个模型（见 https://api-docs.deepseek.com/quick_start/pricing）。旧名 `deepseek-chat`/`deepseek-reasoner` 于 2026-07-24 停用（https://api-docs.deepseek.com/updates 的 2026-04-24 条目）。

模型能力（2026-10 官方定价页）：上下文 1M，最大输出 384K；`deepseek-flash` 支持 Vision，`deepseek-v4-pro` 不支持；两者都支持 JSON Output、Tool Calls、Responses API、Anthropic API、Chat Prefix Completion(Beta)，FIM 仅非思考模式。

### 4.2 端点

| 方法 | 路径 | 用途 | 来源 |
| --- | --- | --- | --- |
| POST | `/chat/completions` | 对话补全（本项目主接口） | https://api-docs.deepseek.com/api/create-chat-completion |
| POST | `/beta/completions` | FIM 补全（Beta） | https://api-docs.deepseek.com/api/create-completion |
| GET | `/models` | 模型列表 | https://api-docs.deepseek.com/api/list-models |
| GET | `/user/balance` | 余额（金额字段是字符串） | https://api-docs.deepseek.com/api/get-user-balance |
| POST | `/responses` | OpenAI Responses API 格式 | https://api-docs.deepseek.com/guides/responses_api |
| POST | `/anthropic/v1/messages` | Anthropic Messages 格式 | https://api-docs.deepseek.com/guides/anthropic_api |

### 4.3 `POST /chat/completions` 请求字段（官方 schema 摘要）

| 字段 | 类型 | 必填 | 默认 | 说明 |
| --- | --- | --- | --- | --- |
| `messages` | array | 是 | — | ≥1 条；role ∈ `system`/`user`/`assistant`/`tool` |
| `model` | string | 是 | — | 仅 `deepseek-flash` / `deepseek-v4-pro` |
| `thinking` | object\|null | 否 | `{"type":"enabled"}` | 思考模式开关 |
| `reasoning_effort` | string | 否 | `high` | `none`/`low`/`high`/`max`；`none` 等于关思考 |
| `max_tokens` | int\|null | 否 | 非思考 8K / 思考 64K（max 时 128K） | 1–393216 |
| `response_format` | object\|null | 否 | `{"type":"text"}` | `text` / `json_object` |
| `stop` | string\|string[] | 否 | — | 最多 16 个 |
| `stream` | bool\|null | 否 | false | `data:` SSE，`data: [DONE]` 结束 |
| `stream_options` | object\|null | 否 | — | `{"include_usage": bool}`；**不带 `stream:true` 会 400** |
| `temperature` | number\|null | 否 | 1 | ≤2；思考模式无效 |
| `top_p` | number\|null | 否 | 1 | 见 4.6 |
| `tools` | array\|null | 否 | — | 目前仅 `function` |
| `tool_choice` | string\|object | 否 | 无 tools 时 none，有 tools 时 auto | `none`/`auto`/`required`/具名；思考模式下 `required`/具名会 400 |
| `logprobs` / `top_logprobs` | bool / int | 否 | — | `top_logprobs` 0–20，需 `logprobs=true` |
| `user_id` | string | 否 | — | `[a-zA-Z0-9\-_]{0,512}`；**不是 OpenAI 的 `user`** |
| `frequency_penalty` / `presence_penalty` | — | 否 | — | **已废弃，传了也不生效** |

消息结构（官方 schema）：

- `system`：`content`(string, 必填)、`name`(可选)
- `user`：`content` 为 string，或 content block 数组（text/image_url/file；**图片只能在 user 消息**，放 system/assistant 会 400）
- `assistant`：`content`、`reasoning_content`（思考模式）、`tool_calls[]`、`prefix`（Beta）
- `tool`：`content`、`tool_call_id`

### 4.4 非流式响应

顶层：`id`、`object`(`chat.completion`)、`created`、`model`、`choices[]`、`usage`、`system_fingerprint`。

`choices` 是**候选回答列表**（对应 OpenAI 的 `n` 参数），每个元素有自己的 `index`、`message`/`delta`、`finish_reason`、`logprobs`；`usage` 是整个请求共享的顶层字段，不在 choice 里。DeepSeek 当前请求 schema 没有 `n`，实际只返回 1 个元素（`index=0`），但代码仍应按 `len(choices) > 0` 防御。

`choices[]`：`index`、`message{role, content, reasoning_content, tool_calls}`、`finish_reason`、`logprobs`。
`finish_reason` 共 6 值：`stop` / `length` / `content_filter` / `tool_calls` / `insufficient_system_resource`（推理资源不足被打断）/ `aborted`（生成被中断）。

`usage`：`prompt_tokens`、`completion_tokens`、`total_tokens`、`prompt_cache_hit_tokens`、`prompt_cache_miss_tokens`、`prompt_tokens_details.cached_tokens`（= hit）、`completion_tokens_details.reasoning_tokens`。**注意 `prompt_cache_hit_tokens` / `prompt_cache_miss_tokens` 是 usage 的顶层字段，不在 `prompt_tokens_details` 里**（后者只有 `cached_tokens`）。官方明文：

$$
\text{prompt\_tokens} = \text{prompt\_cache\_hit\_tokens} + \text{prompt\_cache\_miss\_tokens}
$$

（https://api-docs.deepseek.com/api/create-chat-completion）

### 4.5 流式（SSE）——与 OpenAI 的关键差异

官方原文（https://api-docs.deepseek.com/api/create-chat-completion）：

- `stream:true` 时 “tokens will be sent as **data-only server-sent events (SSE)** … terminated by a `data: [DONE]` message”。
- `stream_options.include_usage=true`：**所有** chunk 都带 `usage` 字段，除最后一个外都是 `null`；省略/false：除最后一个外**根本没有 `usage` 键**。
- **不会单独发 usage-only chunk**：`[DONE]` 之前最后一个 chunk 承担全量 usage，该 chunk 的 `choices` **恰有 1 个元素、无新内容、`finish_reason` 非 null**。
- `reasoning_content` 与 `content` 同级、按增量下发。
- 流内错误：官方**没有**规定 error 事件；只有 `finish_reason` 的 `aborted` / `insufficient_system_resource` 作为中断信号（⚠️ 未证实项）。
- 响应头 `Content-Type: text/event-stream`、chunked 传输：文档未明写（⚠️），但实践与 SSE 惯例一致。

Keep-alive（https://api-docs.deepseek.com/quick_start/rate_limit）：

- **非流式**：等待推理期间服务端会**持续返回空行**；自己解析 HTTP body 的客户端要能跳过前导空行（Odin 的 `json.unmarshal` 实测能跳过 `\r\n\r\n`）。
- **流式**：等待期间插入 SSE 注释行 `: keep-alive`；解析器必须跳过所有非 `data:` 行。
- **10 分钟内未开始推理，服务端关闭连接** → 客户端的“读超时”必须大于 10 分钟。

**SSE 分帧规则**（按 WHATWG 规范，DeepSeek 用的是 data-only 子集；https://html.spec.whatwg.org/multipage/server-sent-events.html）：

- 事件流按行组织；行分隔符可以是 `\r\n`、`\n`、`\r`。实现上按 `\n` 拆行、再去掉行尾 `\r` 最省事。
- **空行**表示一个事件结束。
- 行格式是 `field: value`；`data` 字段的值在事件派发时用 `\n` 拼接（DeepSeek 每个事件只有一行 `data:`）。
- 以 `:` 开头的行是注释，直接忽略（`: keep-alive` 就是这种）。
- `data: [DONE]` 不是 JSON，是 DeepSeek 的结束哨兵。
- **只有收到 `[DONE]` 才算正常结束**；连接提前关闭（即使 `CURLcode == E_OK`）应按“截断”处理（由官方“流以 `[DONE]` 结束”的表述推导）。
- 缓冲必须按字节做：一个 UTF-8 字符、一个 JSON 事件都可能被拆到两次回调里（探针实测过半个事件）。

### 4.6 思考模式（默认开启）

来源：https://api-docs.deepseek.com/guides/thinking_mode 与 API 参考页。

- `thinking: {"type":"enabled"|"disabled"}`，**默认 enabled**；`reasoning_effort: none|low|high|max`，默认 `high`。兼容映射：`minimal→low`、`medium/xhigh→high`、`ultra→max`。
- 思考模式下 `temperature`、`presence_penalty`、`frequency_penalty` **不报错但无效**（静默忽略）；`top_p` 行为按模型不同：`deepseek-flash` 只在思考模式生效（范围 0.95–1.0，低于按 0.95），非思考固定 1.0；`deepseek-v4-pro` 思考模式忽略，非思考生效。
- **`reasoning_content` 回传规则**（最容易实现错）：
  - 请求**带 `tools`**：之前所有轮的 `reasoning_content` 应回传，且会拼进上下文；不传 → **400**。
  - 请求**不带 `tools`**：不需要回传；传了也会被忽略、不拼进上下文。
- 多轮对话 API 是 **stateless**：每轮必须把完整历史带上（https://api-docs.deepseek.com/guides/multi_round_chat）。

### 4.7 Tool Calls

- 请求：`tools[{type:"function", function:{name, description, parameters, strict}}]`；`name` 满足 `[a-zA-Z0-9_-]` 且 ≤128；`parameters` 是 JSON Schema，省略=无参数。
- 响应：`message.tool_calls[{id, type, function{name, arguments}}]`，`finish_reason="tool_calls"`；**`arguments` 是字符串，官方明说模型不保证生成合法 JSON，调用前必须校验**。
- 流式：按 `index` 累积 `tool_calls[index].function.arguments` 片段（文档未逐条写拼装规则，属 OpenAI 兼容约定）。
- 限制：Chat Completions **不支持**对话中途插入 tool 消息（可以插 system）；`strict` 是 Beta，需 beta base_url。
- 来源：https://api-docs.deepseek.com/guides/tool_calls

### 4.8 JSON Output

- `response_format={"type":"json_object"}`；prompt（system 或 user）里**必须出现 "json"** 字样并给格式示例；建议设够 `max_tokens`；官方承认 **可能偶发返回空 content**。
- 未指示 JSON 时模型可能一直吐空白直到 token 上限（请求看起来“卡住”）；`finish_reason="length"` 时 JSON 可能被截断。
- 来源：https://api-docs.deepseek.com/guides/json_mode

### 4.9 上下文缓存与计费

- 自动开启，无需配置、无需 `prompt_cache_key`；命中要求“完整匹配一个 cache prefix unit”；best-effort（https://api-docs.deepseek.com/guides/kv_cache）。
- 计费看 `prompt_cache_hit_tokens` / `prompt_cache_miss_tokens`；价格（每 1M token，美元）见 https://api-docs.deepseek.com/quick_start/pricing ：

$$
\text{cost} = \frac{\text{hit}\cdot p_{\text{hit}} + \text{miss}\cdot p_{\text{miss}}}{10^{6}} + \frac{\text{completion}\cdot p_{\text{out}}}{10^{6}}
$$

其中 `deepseek-flash` 的 $(p_{\text{hit}},p_{\text{miss}},p_{\text{out}})$ 在空闲时段为 $(0.003, 0.15, 0.6)$、高峰时段为 $(0.006, 0.3, 1.2)$；`deepseek-v4-pro` 为 $(0.022,0.66,1.98)$ / $(0.044,1.32,3.96)$。高峰时段：UTC 周一至周五 01:00–04:00 与 06:00–10:00（中国公众假期除外），其余为空闲时段（空闲价是高峰的一半）。

### 4.10 错误码与重试依据

官方错误码（https://api-docs.deepseek.com/quick_start/error_codes）：

| HTTP | 名称 | 官方建议 |
| --- | --- | --- |
| 400 | Invalid Format | 改请求体 |
| 401 | Authentication Fails | 检查/重建 key |
| 402 | Insufficient Balance | 充值 |
| 422 | Invalid Parameters | 改参数 |
| 429 | Rate Limit Reached | “pace your requests reasonably” |
| 500 | Server Error | “retry after a brief wait” |
| 503 | Server Overloaded | “retry after a brief wait” |

- 429 来源是**账号级并发限制**（`deepseek-flash` 2500、`deepseek-v4-pro` 500，跨 API key 合并计算）或 `user_id` 超限；见 https://api-docs.deepseek.com/quick_start/rate_limit
- **没有**官方退避算法、重试次数、`Retry-After` 的记载；`{"error":{...}}` 错误响应体 schema 官方**未公布**（⚠️ 不要把 OpenAI 的 error 结构当契约）。
- 工程上的重试建议（**不是官方规定**）：仅对 429/500/503 和传输层瞬时错误重试；指数退避 + 抖动，例如

$$
t_i = \min\left(t_{\max},\ t_0 \cdot 2^{i}\right) \cdot \left(1 + U(-0.5, 0.5)\right)
$$

402/422/400/401 不重试；**已经开始接收流式数据后不要自动重试**（避免重复计费与重复工具调用）。

### 4.11 会打破朴素客户端的 15 条

1. `deepseek-chat`/`deepseek-reasoner` 已停用，硬编码即 400。
2. 非流式 body 前可能有空行 → JSON 解析前要先容忍空白（Odin 实测可容忍）。
3. 流里混 `: keep-alive` 注释行，必须跳过。
4. `data: [DONE]` 不是 JSON。
5. **没有 usage-only 帧**，usage 在最后内容帧上。
6. `include_usage=false` 时其他帧没有 `usage` 键（不是 null）。
7. thinking 默认开启：`temperature` 等静默失效。
8. 带 `tools` 必须回传 `reasoning_content`，否则 400；不带 tools 传了会被忽略。
9. `stream_options` 不带 `stream:true` → 400。
10. `stop` ≤16、`top_logprobs` ≤20。
11. 402/422 是 DeepSeek 特有；余额问题不是 429。
12. `user_id` 不是 `user`（OpenAI SDK 需 `extra_body`）。
13. 认证失败是 401。
14. `finish_reason` 多出 `insufficient_system_resource`、`aborted`。
15. 10 分钟未开始推理会断连；FIM 必须 `/beta` 且限 4K（指南口径）。

### 4.12 官方未证实项（不要当契约）

- 错误响应体 JSON 结构。
- 流中错误事件格式。
- `Accept` 是否必须、TLS 版本、HTTP/2、`Content-Type: text/event-stream` 是否显式返回。
- `n`/`seed`/`logit_bias` 究竟是不支持还是忽略。
- 官方 OpenAPI spec（未找到）。
- FIM 的 4K 上限与 pricing 的 384K 表述存在口径冲突。

---

## 5. 网络层必须满足的约束（从文档/实测推导，不含实现）

下面每个“需求”都对应 libcurl 的机制与文档出处；这是写代码前需要对齐的接口/全局状态清单。

| 需求（OpenAI SDK 类比） | libcurl 机制 | 关键约束 |
| --- | --- | --- |
| 进程级初始化 | `curl_global_init` / `cleanup` | 全进程一次；本构建可多线程安全，但仍应在启动时显式调用 |
| 一个请求 | 一个 easy handle + setopt + perform | handle 不可跨线程同时用；复用 handle 得到 keep-alive |
| 并发 N 个请求 | N 个 easy handle；或 1 个 multi + N handles | multi 用于单线程事件循环；easy 用于“每请求一线程” |
| JSON 请求体 | `POSTFIELDS(+SIZE)` 或 `COPYPOSTFIELDS` | 不拷贝 → 生命周期到 perform 结束；必须显式设 `Content-Type: application/json`（默认是 form-urlencoded） |
| 请求头 | `HTTPHEADER` + slist | 不拷贝；不带 CRLF；`Authorization` 随 handle 复用会一直发（注意换 host/换 key 时重置） |
| 收响应（非流式） | `WRITEFUNCTION` 累积 + `getinfo` | 回调可多次；完成后才能读 `RESPONSE_CODE`/`CONTENT_TYPE` |
| 收响应（流式） | 同上，但边收边解析 | 回调粒度任意（可半行/半 UTF-8）→ 自建行缓冲；`[DONE]` 终止；忽略 `: keep-alive` |
| 取消请求 | 写回调返回不匹配值/`CURL_WRITEFUNC_ERROR`，或 xferinfo 回调返回非 0 | 分别映射 `CURLE_WRITE_ERROR` / `CURLE_ABORTED_BY_CALLBACK`；不要在回调里对同一 handle 再调 libcurl（multi 有 `RECURSIVE_API_CALL` 错误码） |
| 连接/总超时 | `CONNECTTIMEOUT_MS` / `TIMEOUT_MS` | `TIMEOUT_MS` 是整次传输，流式长回答不要设或设很大；DeepSeek 10 分钟未开始推理会断连 → 读侧要 >10 分钟 |
| 低速/停滞检测 | `LOW_SPEED_LIMIT` + `LOW_SPEED_TIME` | 官方低俗检测；但 DeepSeek 的 keep-alive 空行/注释会刷新活动时间，不能只靠它判“卡死” |
| 传输错误分类 | `CURLcode` | 见 2.7；可重试集合与不可重试集合要分开 |
| HTTP 错误分类 | `CURLINFO_RESPONSE_CODE` | 400/401/402/422/429/500/503 分别映射到不同异常类型 |
| 边收边判定响应类型 | `CURLOPT_HEADERFUNCTION` + 状态行 | `getinfo` 只能 perform 之后读；要在 body 到达前决定“喂 SSE / 收错误体 / 普通缓冲”，必须用 header 回调并自己按状态行切分最终响应 |
| 错误体 | 累积 body + JSON 解析 | DeepSeek 错误体 schema 未公布 → 解析失败也要能降级成“原始文本 + 状态码” |
| 模型/余额查询 | `GET /models`、`GET /user/balance` | 余额金额是字符串 |
| 代理/TLS | libcurl 默认读环境变量；Schannel 用系统证书库 | 企业代理环境无需自己实现；`cainfo` 为空是正常的 |
| 线程 | 每线程独立 handle + `NOSIGNAL=1` | 全局 init 先于线程；共享 slist/body 需各自持有或加锁 |
| 调试 | `VERBOSE` / `DEBUGFUNCTION` / `ERRORBUFFER` | 出错时能拿到可读原因；生产默认关闭 |

调用顺序上，一次非流式请求的最小正确顺序是：

```text
curl_global_init (进程一次)
  └─ easy_init
      ├─ setopt: URL / HTTPHEADER / POSTFIELDS / POSTFIELDSIZE / WRITEFUNCTION / WRITEDATA
      ├─ setopt: CONNECTTIMEOUT_MS / TIMEOUT_MS / NOSIGNAL
      ├─ easy_perform  → CURLcode
      ├─ easy_getinfo: RESPONSE_CODE / CONTENT_TYPE
      ├─ 解析 body（JSON）
      └─ easy_cleanup（或保留 handle 复用）
```

流式请求把 `TIMEOUT_MS` 去掉/放大，写回调里跑 SSE 状态机；取消靠回调返回值。

---

## 6. 官方链接总表

**libcurl**

- 首页/API：https://curl.se/libcurl/c/
- easy 总览：https://curl.se/libcurl/c/libcurl-easy.html
- multi 总览：https://curl.se/libcurl/c/libcurl-multi.html
- 线程安全：https://curl.se/libcurl/c/threadsafe.html
- 错误：https://curl.se/libcurl/c/libcurl-errors.html
- 教程：https://curl.se/libcurl/c/libcurl-tutorial.html
- `curl_global_init`：https://curl.se/libcurl/c/curl_global_init.html
- `curl_multi_poll`：https://curl.se/libcurl/c/curl_multi_poll.html
- `CURLOPT_WRITEFUNCTION`：https://curl.se/libcurl/c/CURLOPT_WRITEFUNCTION.html
- `CURLOPT_HTTPHEADER`：https://curl.se/libcurl/c/CURLOPT_HTTPHEADER.html
- `CURLOPT_POSTFIELDS`：https://curl.se/libcurl/c/CURLOPT_POSTFIELDS.html
- `CURLOPT_HTTP_VERSION`：https://curl.se/libcurl/c/CURLOPT_HTTP_VERSION.html
- 示例索引：https://curl.se/libcurl/c/example.html
- 环境变量：https://curl.se/libcurl/c/libcurl-env.html

**DeepSeek**

- 文档首页：https://api-docs.deepseek.com/
- Chat Completions：https://api-docs.deepseek.com/api/create-chat-completion
- 模型与价格：https://api-docs.deepseek.com/quick_start/pricing
- 限速与隔离：https://api-docs.deepseek.com/quick_start/rate_limit
- 错误码：https://api-docs.deepseek.com/quick_start/error_codes
- 思考模式：https://api-docs.deepseek.com/guides/thinking_mode
- 多轮对话：https://api-docs.deepseek.com/guides/multi_round_chat
- Tool Calls：https://api-docs.deepseek.com/guides/tool_calls
- JSON Output：https://api-docs.deepseek.com/guides/json_mode
- 上下文缓存：https://api-docs.deepseek.com/guides/kv_cache
- 更新日志：https://api-docs.deepseek.com/updates

**Odin**

- `vendor:curl`：`C:\Users\GroupTheory\Dev\odin\vendor\curl\`
- 绑定入口：`curl.odin`、`curl_easy.odin`、`curl_multi.odin`、`curl_options.odin`
- 无官方在线文档；以绑定源码 + curl 官方 C 手册为准。

---

## 附录：探针位置与运行方式

| 探针 | 文件 | 运行 |
| --- | --- | --- |
| FFI 冒烟 | `probe/curl_ffi_smoke/main.odin` | `odin build probe/curl_ffi_smoke && probe/curl_ffi_smoke/smoke.exe` |
| JSON POST | `probe/json_post/client.odin` + `server.py` | 先起 `python probe/json_post/server.py`，再跑 client |
| 流式 SSE | `probe/sse_stream/client.odin` + `sse_server.py` | 先起 `python probe/sse_stream/sse_server.py`，再跑 client |
| 会话 + 流式端到端 | `probe/session_smoke/client.odin` + `mock_server.py` | 先起 `python probe/session_smoke/mock_server.py`，再跑 client（默认连 `http://127.0.0.1:8767`，可用 `ODIN_LLM_BASE_URL` 覆盖） |
| Odin JSON 事实 | `probe/json_facts/main.odin` | `odin build probe/json_facts && probe/json_facts/facts.exe`（无网络） |

会话探针默认连本地 mock，不访问外网；把 `ODIN_LLM_BASE_URL=https://api.deepseek.com` 和 `DEEPSEEK_API_KEY` 设好即可对真实 API 跑同一份代码。

探针只用于验证绑定与流式行为，不接入 `src/`，可按需删除。
