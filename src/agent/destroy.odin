package agent

import "vendor:curl"

destroy_function_call :: proc(function_call: ^FunctionCall, allocator := context.allocator) {
	delete(function_call.name, allocator)
	delete(function_call.arguments, allocator)
}

destroy_tool_call :: proc(tool_call: ^ToolCall, allocator := context.allocator) {
	delete(tool_call.id, allocator)
	delete(tool_call.type, allocator)
	destroy_function_call(&tool_call.function, allocator)
}

destroy_message :: proc(message: ^Message, allocator := context.allocator) {
	delete(message.role, allocator)
	delete(message.content, allocator)
	delete(message.reasoning_content, allocator)
	delete(message.tool_call_id, allocator)
	for &tool_call in message.tool_calls {
		destroy_tool_call(&tool_call, allocator)
	}
	delete(message.tool_calls, allocator)
}

destroy_session :: proc(session: ^Session, allocator := context.allocator) {
	if session.handle != nil {
		curl.easy_cleanup(session.handle)
		session.handle = nil
	}
	for &message in session.messages {
		destroy_message(&message, allocator)
	}
	delete(session.messages)
	delete(session.ca_info, allocator)
}

destroy_messages :: proc(messages : []Message, allocator := context.allocator) {
	for &message in messages {
		destroy_message(&message, allocator)
	}
	delete(messages, allocator)
}

destroy_agent :: proc(a: ^Agent, allocator := context.allocator) {
	delete(a.model, allocator)
	delete(a.base_url, allocator)
	delete(a.auth_header, allocator)
}
