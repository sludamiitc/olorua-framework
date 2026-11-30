package agent

import "core:strings"

clone_tool_call :: proc(call: ToolCall) -> ToolCall {
	return ToolCall{
		id = strings.clone(call.id),
		type = strings.clone(call.type),
		function = {
			name = strings.clone(call.function.name),
			arguments = strings.clone(call.function.arguments),
		},
	}
}

append_response_as_message :: proc(session: ^Session, message: ResponseMessage) {
	result := Message{
		role = strings.clone(message.role),
		tool_calls = make([]ToolCall, len(message.tool_calls)),
	}
	if content, ok := message.content.?; ok {
		result.content = strings.clone(content)
	}
	if reasoning, ok := message.reasoning_content.?; ok {
		result.reasoning_content = strings.clone(reasoning)
	}
	for call, i in message.tool_calls {
		result.tool_calls[i] = clone_tool_call(call)
	}
	append(&session.messages, result)
}

append_tool_result :: proc(session: ^Session, tool_call_id: string, content: string) {
	append(&session.messages, Message{
		role = strings.clone("tool"),
		tool_call_id = strings.clone(tool_call_id),
		content = strings.clone(content),
	})
}

clone_message :: proc(message: Message, allocator := context.allocator) -> Message {
	result := Message{
		role = strings.clone(message.role, allocator),
		content = strings.clone(message.content, allocator),
		reasoning_content = strings.clone(message.reasoning_content, allocator),
		tool_call_id = strings.clone(message.tool_call_id, allocator),
	}
	if len(message.tool_calls) > 0 {
		result.tool_calls = make([]ToolCall, len(message.tool_calls), allocator)
		for call, index in message.tool_calls {
			result.tool_calls[index] = ToolCall{
				id = strings.clone(call.id, allocator),
				type = strings.clone(call.type, allocator),
				function = FunctionCall{
					name = strings.clone(call.function.name, allocator),
					arguments = strings.clone(call.function.arguments, allocator),
				},
			}
		}
	}
	return result
}

clone_messages :: proc(messages : []Message, allocator := context.allocator) -> []Message {
	if len(messages) == 0 {
		return nil
	}
	cloned := make([]Message, len(messages), allocator)
	for message, index in messages {
		cloned[index] = clone_message(message, allocator)
	}
	return cloned
}
