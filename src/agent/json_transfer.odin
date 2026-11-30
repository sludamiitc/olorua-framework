package agent

import "core:encoding/json"
import "core:strings"

ApiErrorKind :: enum {
	None,
	InvalidFormat,
	Auth,
	InsufficientBalance,
	InvalidParameters,
	RateLimit,
	ServerError,
	Overloaded,
	Unknown,
}

ApiError :: struct {
	status:  int,
	kind:    ApiErrorKind,
	message: string,
}

ErrorDetail :: struct {
	message:    string `json:"message"`,
	error_type: string `json:"type"`,
	code:       string `json:"code"`,
}

ErrorBody :: struct {
	error: ErrorDetail `json:"error"`,
}

parse_api_error :: proc(status: int, body: []byte) -> ApiError {
	err := ApiError{
		status = status,
		kind = api_error_kind(status),
	}
	if len(body) == 0 {
		return err
	}

	eb: ErrorBody
	if json.unmarshal(body, &eb, spec = .JSON, allocator = context.temp_allocator) == nil &&
	   eb.error.message != "" {
		err.message = strings.clone(eb.error.message)
		return err
	}

	err.message = strings.clone(string(body))
	return err
}

destroy_api_error :: proc(e: ^ApiError) {
	delete(e.message)
}

api_error_kind :: proc(status: int) -> ApiErrorKind {
	switch status {
	case 400: return .InvalidFormat
	case 401: return .Auth
	case 402: return .InsufficientBalance
	case 422: return .InvalidParameters
	case 429: return .RateLimit
	case 500: return .ServerError
	case 503: return .Overloaded
	}
	return .Unknown
}

reasoning_effort_string :: proc(e: ReasoningEffort) -> string {
	switch e {
	case .None: return "none"
	case .Low:  return "low"
	case .High: return "high"
	case .Max:  return "max"
	}
	return "high"
}

session_to_json :: proc(s: ^Session) -> ([]byte, bool) {
	if s == nil || s.agent == nil || s.model == "" {
		return nil, false
	}

	msgs: [dynamic]Message
	defer delete(msgs)
	append(&msgs, ..s.messages[:])
	if len(msgs) == 0 {
		return nil, false
	}

	req := ChatRequest{
		model = s.model,
		messages = msgs[:],
		tools = s.tools,
	}
	if s.max_tokens > 0 {
		req.max_tokens = int(s.max_tokens)
	}
	if s.reasoning_effort == .None {
		req.thinking = Thinking{type = "disabled"}
	} else {
		req.thinking = Thinking{type = "enabled"}
		req.reasoning_effort = reasoning_effort_string(s.reasoning_effort)
	}

	payload, err := json.marshal(req)
	if err != nil {
		return nil, false
	}
	return payload, true
}



destroy_response_message :: proc(msg: ^ResponseMessage, allocator := context.allocator) {
	delete(msg.role, allocator)
	if content, ok := msg.content.?; ok {
		delete(content, allocator)
	}
	if reasoning, ok := msg.reasoning_content.?; ok {
		delete(reasoning, allocator)
	}
	for &call in msg.tool_calls {
		delete(call.id, allocator)
		delete(call.type, allocator)
		delete(call.function.name, allocator)
		delete(call.function.arguments, allocator)
	}
	delete(msg.tool_calls, allocator)
}

destroy_chat_response :: proc(resp: ^ChatResponse, allocator := context.allocator) {
	delete(resp.id, allocator)
	delete(resp.object, allocator)
	delete(resp.model, allocator)
	delete(resp.system_fingerprint, allocator)
	for &choice in resp.choices {
		delete(choice.finish_reason, allocator)
		destroy_response_message(&choice.message, allocator)
	}
	delete(resp.choices, allocator)
}

json_to_chat_response :: proc(data: []byte, allocator := context.allocator) -> (ChatResponse, bool) {
	resp: ChatResponse
	if len(data) == 0 {
		return {}, false
	}
	err := json.unmarshal(data, &resp, spec = .JSON, allocator = allocator)
	if err != nil {
		destroy_chat_response(&resp, allocator)
		return {}, false
	}
	if len(resp.choices) == 0 {
		destroy_chat_response(&resp, allocator)
		return {}, false
	}
	return resp, true
}
