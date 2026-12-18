package agent

import "vendor:curl"
import "core:encoding/json"
import "core:strings"
import "core:c"
import "core:sync"
import "base:runtime"

Message :: struct {
	role: string `json:"role"`,
	content: string `json:"content"`,
	reasoning_content: string `json:"reasoning_content,omitempty"`,
	tool_calls: []ToolCall `json:"tool_calls,omitempty"`,
	tool_call_id: string `json:"tool_call_id,omitempty"`,
}

Thinking :: struct {
	type: string `json:"type"`,
}

ChatRequest :: struct {
	model: string `json:"model"`,
	messages: []Message `json:"messages"`,
	stream: bool `json:"stream"`,
	max_tokens: Maybe(int) `json:"max_tokens,omitempty"`,
	thinking: Maybe(Thinking) `json:"thinking,omitempty"`,
	reasoning_effort: string `json:"reasoning_effort,omitempty"`,
	tools: []Tool `json:"tools,omitempty"`,
	tool_choice: string `json:"tool_choice,omitempty"`,
}

ToolCall :: struct {
	id: string `json:"id"`,
	type: string `json:"type"`,
	function: FunctionCall `json:"function"`,
}

FunctionCall :: struct {
	name: string `json:"name"`,
	arguments: string `json:"arguments"`,
}

Tool :: struct {
	type: string `json:"type"`,
	function: ToolFunction `json:"function"`,
}

ToolFunction :: struct {
	name: string `json:"name"`,
	description: string `json:"description"`,
	parameters: json.Value `json:"parameters"`,
	strict: bool `json:"strict,omitempty"`,
}

ResponseMessage :: struct {
	role: string `json:"role"`,
	content: Maybe(string) `json:"content"`,
	reasoning_content: Maybe(string) `json:"reasoning_content,omitempty"`,
	tool_calls: []ToolCall `json:"tool_calls,omitempty"`,
}

Choice :: struct {
	index: int `json:"index"`,
	message: ResponseMessage `json:"message"`,
	finish_reason: string `json:"finish_reason"`,
}

PromptTokensDetails :: struct {
	cached_tokens: int `json:"cached_tokens"`,
	prompt_cache_hit_tokens: int `json:"prompt_cache_hit_tokens"`,
	prompt_cache_miss_tokens: int `json:"prompt_cache_miss_tokens"`,
}

CompletionTokensDetails :: struct {
	reasoning_tokens: int `json:"reasoning_tokens"`,
}

Usage :: struct {
	prompt_tokens: int `json:"prompt_tokens"`,
	completion_tokens: int `json:"completion_tokens"`,
	total_tokens: int `json:"total_tokens"`,
	prompt_tokens_details: PromptTokensDetails `json:"prompt_tokens_details"`,
	completion_tokens_details: CompletionTokensDetails `json:"completion_tokens_details"`,
}

ChatResponse :: struct {
	id: string `json:"id"`,
	object: string `json:"object"`,
	created: i64 `json:"created"`,
	model: string `json:"model"`,
	system_fingerprint: string `json:"system_fingerprint"`,
	choices: []Choice `json:"choices"`,
	usage: Usage `json:"usage"`,
}

Agent :: struct {
	model : string,
	auth_header : string,
	base_url : string,
}

Session :: struct {
	using agent : ^Agent,
	handle : ^curl.CURL,
	messages : [dynamic]Message,
	tools : []Tool,
	reasoning_effort : ReasoningEffort,
	ca_info : string,
	max_tokens : u32,
}

ReasoningEffort :: enum {
	None,
	Low,
	High,
	Max,
}

CurlResult :: struct {
	status: int,
	code:   curl.code,
	error:  string,
}

Write_Sink :: struct {
	body: ^[dynamic]byte,
	ctx:  runtime.Context,
}

RequestResult :: enum {
	Success,
	FormatWrong,
	LicenseWrong,
	Insufficient,
	
}

init_session :: proc(agent : ^Agent, reasoning_effort : ReasoningEffort, max_tokens : u32) -> (Session, bool) {
	session := Session {
		max_tokens = max_tokens,
		agent = agent,
		reasoning_effort = reasoning_effort,
	}
	session.handle = curl.easy_init()
	return session, session.handle != nil
}

init_agent :: proc(model, api_key, base_url: string) -> Agent {
	s : Agent
	s.model = strings.clone(model)
	s.base_url = strings.clone(base_url)
	s.auth_header = strings.concatenate({"Authorization: Bearer ", api_key})
	return s
}

make_headers :: proc(auth_header, accept: string) -> ^curl.slist {
	headers: ^curl.slist
	headers = curl.slist_append(headers, cstring("Content-Type: application/json"))
	headers = curl.slist_append(headers, strings.clone_to_cstring(auth_header, context.temp_allocator))
	headers = curl.slist_append(headers, strings.clone_to_cstring(accept, context.temp_allocator))
	return headers
}


Concurrency_State :: struct {
	mutex : sync.Mutex,
	cond : sync.Cond,
	limit : int,
	active : int,
}

concurrency : Concurrency_State

set_concurrency_limit :: proc(limit : int) {
	sync.mutex_lock(&concurrency.mutex)
	concurrency.limit = limit
	sync.mutex_unlock(&concurrency.mutex)
	sync.cond_broadcast(&concurrency.cond)
}

acquire_concurrency :: proc() {
	sync.mutex_lock(&concurrency.mutex)
	for concurrency.limit > 0 && concurrency.active >= concurrency.limit {
		sync.cond_wait(&concurrency.cond, &concurrency.mutex)
	}
	concurrency.active += 1
	sync.mutex_unlock(&concurrency.mutex)
}

release_concurrency :: proc() {
	sync.mutex_lock(&concurrency.mutex)
	concurrency.active -= 1
	sync.cond_signal(&concurrency.cond)
	sync.mutex_unlock(&concurrency.mutex)
}

post_json :: proc(s: ^Session, payload: []byte, body: ^[dynamic]byte) -> CurlResult {
	h := s.handle
	if h == nil {
		return CurlResult{code = .E_FAILED_INIT}
	}
	acquire_concurrency()
	defer release_concurrency()
	curl.easy_reset(h)

	sink := Write_Sink{
		body = body,
		ctx = context,
	}

	headers := make_headers(s.auth_header, "Accept: application/json")
	defer {
		curl.easy_setopt(h, curl.option.HTTPHEADER, rawptr(nil))
		curl.slist_free_all(headers)
	}

	errbuf: [curl.ERROR_SIZE]byte

	curl.easy_setopt(h, curl.option.URL, strings.clone_to_cstring(s.base_url, context.temp_allocator))
	curl.easy_setopt(h, curl.option.HTTPHEADER, headers)
	curl.easy_setopt(h, curl.option.POSTFIELDS, cast(rawptr)raw_data(payload))
	curl.easy_setopt(h, curl.option.POSTFIELDSIZE, c.long(len(payload)))
	curl.easy_setopt(h, curl.option.WRITEDATA, rawptr(&sink))
	curl.easy_setopt(h, curl.option.WRITEFUNCTION, curl.write_callback(write_buffered))
	curl.easy_setopt(h, curl.option.ERRORBUFFER, rawptr(&errbuf[0]))
	curl.easy_setopt(h, curl.option.NOSIGNAL, c.long(1))
	curl.easy_setopt(h, curl.option.CONNECTTIMEOUT_MS, c.long(10000))
	curl.easy_setopt(h, curl.option.TIMEOUT_MS, c.long(300000))
	curl.easy_setopt(h, curl.option.SSL_VERIFYPEER, c.long(1))
	curl.easy_setopt(h, curl.option.SSL_VERIFYHOST, c.long(2))
	curl.easy_setopt(h, curl.option.USERAGENT, cstring("olorua/0.1"))
	if s.ca_info != "" {
		curl.easy_setopt(h, curl.option.CAINFO,
			strings.clone_to_cstring(s.ca_info, context.temp_allocator))
	}

	code := curl.easy_perform(h)

	res := CurlResult{code = code}
	http: c.long
	curl.easy_getinfo(h, curl.INFO.RESPONSE_CODE, &http)
	res.status = int(http)
	if code != .E_OK {
		res.error = strings.clone(string(cstring(&errbuf[0])))
	}
	return res
}

write_buffered :: proc "c" (buffer: [^]byte, size, nitems: c.size_t, userdata: rawptr) -> c.size_t {
	sink := cast(^Write_Sink)userdata
	context = sink.ctx

	total := size * nitems
	append(sink.body, ..buffer[:total])
	return total
}

session_request :: proc(s: ^Session) -> (ChatResponse, ApiError, bool) {
	payload, ok := session_to_json(s)
	if !ok {
		return {}, {}, false
	}
	defer delete(payload)

	body: [dynamic]byte
	defer delete(body)

	res := post_json(s, payload, &body)
	if res.code != .E_OK {
		delete(res.error)
		return {}, {}, false
	}
	if res.status != 200 {
		api_err := parse_api_error(res.status, body[:])
		return {}, api_err, false
	}

	response, _ok := json_to_chat_response(body[:])

	if !_ok {
		return {}, {}, false
	}

	return response, {}, true
}
