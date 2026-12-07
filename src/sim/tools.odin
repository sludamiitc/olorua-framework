package sim
import "base:runtime"
import "core:c"
import "core:encoding/json"
import "core:strings"
import "core:sync"
import "core:time"
import "../agent"
import "../matheval"
MAX_TOOL_ROUNDS :: 24

Run_Status :: enum {
	Ok,
	Request_Failed,
	Round_Limit,
}

Run_Result :: struct {
	status : Run_Status,
	http_status : int,
	api_kind : agent.ApiErrorKind,
}

TOOLS_JSON :: `[
{"type":"function","function":{"name":"list_systems","description":"List all body systems with system_id, one-line statement, and parameter names.","parameters":{"type":"object","properties":{},"additionalProperties":false}}},
{"type":"function","function":{"name":"read_system","description":"Read one system's committed state: statement, parameters, events and time_clock. The world is not implemented yet.","parameters":{"type":"object","properties":{"system_id":{"type":"string"}},"required":["system_id"],"additionalProperties":false}}},
{"type":"function","function":{"name":"edit_parameters","description":"Queue parameter edits for the system you control. op=add adds or updates a parameter, op=change updates an existing one, op=remove deletes it. Applied after this inference round.","parameters":{"type":"object","properties":{"ops":{"type":"array","items":{"type":"object","properties":{"op":{"type":"string","enum":["add","change","remove"]},"name":{"type":"string"},"value":{"type":"number"}},"required":["op","name","value"],"additionalProperties":false}}},"required":["ops"],"additionalProperties":false}}},
{"type":"function","function":{"name":"deliver_event","description":"Queue an event for another system: matter or influence with delta parameters. Delivered after this inference round.","parameters":{"type":"object","properties":{"target_system_id":{"type":"string"},"event_description":{"type":"string"},"delta_parameters":{"type":"array","items":{"type":"object","properties":{"name":{"type":"string"},"value":{"type":"number"}},"required":["name","value"],"additionalProperties":false}}},"required":["target_system_id","event_description","delta_parameters"],"additionalProperties":false}}},
{"type":"function","function":{"name":"consume_events","description":"Consume and clear all events of the system you control after this inference round.","parameters":{"type":"object","properties":{},"additionalProperties":false}}},
{"type":"function","function":{"name":"set_statement","description":"Queue a new language state (statement) for the system you control. Applied after this inference round.","parameters":{"type":"object","properties":{"statement":{"type":"string"}},"required":["statement"],"additionalProperties":false}}},
{"type":"function","function":{"name":"math_eval","description":"Evaluate a libmatheval expression with the supplied variables and return the numeric value.","parameters":{"type":"object","properties":{"expression":{"type":"string"},"variables":{"type":"array","items":{"type":"object","properties":{"name":{"type":"string"},"value":{"type":"number"}},"required":["name","value"],"additionalProperties":false}}},"required":["expression","variables"],"additionalProperties":false}}},
{"type":"function","function":{"name":"mark_failure","description":"Declare that the system you control has failed. The flag is recorded for later interpretation; the system keeps running. Applied after this inference round.","parameters":{"type":"object","properties":{"reason":{"type":"string"}},"required":["reason"],"additionalProperties":false}}}
]`

tool_defs : []agent.Tool
math_eval_mutex : sync.Mutex

init_tools :: proc() {
	if tool_defs != nil {
		return
	}
	json_text := TOOLS_JSON
	err := json.unmarshal(transmute([]byte)json_text, &tool_defs, spec = .JSON)
	assert(err == nil)
}

deinit_tools :: proc() {
	for &tool in tool_defs {
		delete(tool.type)
		delete(tool.function.name)
		delete(tool.function.description)
		json.destroy_value(tool.function.parameters)
	}
	delete(tool_defs)
	tool_defs = nil
}

Tool_Error :: struct {
	ok: bool `json:"ok"`,
	error: string `json:"error"`,
}

Tool_Queued :: struct {
	ok: bool `json:"ok"`,
	queued: bool `json:"queued"`,
}

Tool_Param :: struct {
	name: string `json:"name"`,
	value: f64 `json:"value"`,
}

Set_Statement_Args :: struct {
	statement: string `json:"statement"`,
}

Edit_Parameter :: struct {
	op: string `json:"op"`,
	name: string `json:"name"`,
	value: f64 `json:"value"`,
}

Edit_Parameters_Args :: struct {
	ops: []Edit_Parameter `json:"ops"`,
}

Deliver_Event_Args :: struct {
	target_system_id: string `json:"target_system_id"`,
	event_description: string `json:"event_description"`,
	delta_parameters: []Tool_Param `json:"delta_parameters"`,
}

Read_System_Args :: struct {
	system_id: string `json:"system_id"`,
}

Math_Eval_Args :: struct {
	expression: string `json:"expression"`,
	variables: []Tool_Param `json:"variables"`,
}

Mark_Failure_Args :: struct {
	reason: string `json:"reason"`,
}

System_Summary :: struct {
	system_id: string `json:"system_id"`,
	statement: string `json:"statement"`,
	parameters: []string `json:"parameters"`,
}

List_Systems_Result :: struct {
	ok: bool `json:"ok"`,
	systems: []System_Summary `json:"systems"`,
}

Read_System_Result :: struct {
	ok: bool `json:"ok"`,
	system_id: string `json:"system_id"`,
	statement: string `json:"statement"`,
	parameters: []Param `json:"parameters"`,
	events: []SystemEvent `json:"events"`,
	time_clock: f64 `json:"time_clock"`,
	failed: bool `json:"failed"`,
	failure_reason: string `json:"failure_reason,omitempty"`,
}

Math_Eval_Result :: struct {
	ok: bool `json:"ok"`,
	value: f64 `json:"value"`,
}

tool_error :: proc(message: string) -> string {
	data, err := json.marshal(Tool_Error{ok = false, error = message})
	if err != nil {
		return strings.clone(`{"ok":false,"error":"marshal error"}`)
	}
	result := strings.clone(string(data))
	delete(data)
	return result
}

tool_marshal :: proc(value: $T) -> string {
	data, err := json.marshal(value)
	if err != nil {
		return tool_error("marshal error")
	}
	result := strings.clone(string(data))
	delete(data)
	return result
}

decode_tool_args :: proc(arguments: string, args: ^$T) -> bool {
	json_text := arguments
	err := json.unmarshal(transmute([]byte)json_text, args, spec = .JSON, allocator = context.temp_allocator)
	return err == nil
}

system_index_from_id :: proc(fw : ^Framework, system_id: string) -> (index: i32, ok: bool) {
	for &system, system_index in fw.systems {
		if system.system_id == system_id {
			return i32(system_index), true
		}
	}
	return -1, false
}

tool_list_systems :: proc(fw : ^Framework) -> string {
	systems := make([]System_Summary, len(fw.systems), context.temp_allocator)
	for &system, i in fw.systems {
		names := make([]string, len(system.parameters), context.temp_allocator)
		for param, j in system.parameters {
			names[j] = param.param
		}
		systems[i] = System_Summary{
			system_id = system.system_id,
			statement = system.statement,
			parameters = names,
		}
	}
	return tool_marshal(List_Systems_Result{ok = true, systems = systems})
}

tool_read_system :: proc(fw : ^Framework, arguments: string) -> string {
	args: Read_System_Args
	if !decode_tool_args(arguments, &args) {
		return tool_error("invalid arguments")
	}
	index, ok := system_index_from_id(fw, args.system_id)
	if !ok {
		return tool_error("unknown system_id")
	}
	system := &fw.systems[index]
	return tool_marshal(Read_System_Result{
		ok = true,
		system_id = system.system_id,
		statement = system.statement,
		parameters = system.parameters,
		events = system.events,
		time_clock = system.time_clock,
		failed = system.failed,
		failure_reason = system.failure_reason,
	})
}

tool_edit_parameters :: proc(ctx : ^Context, self: i32, arguments: string, commands: ^[dynamic]Command) -> string {
	args: Edit_Parameters_Args
	if !decode_tool_args(arguments, &args) {
		return tool_error("invalid arguments")
	}

	add_count := 0
	change_count := 0
	remove_count := 0
	for op in args.ops {
		switch op.op {
		case "add":
			add_count += 1
		case "change":
			change_count += 1
		case "remove":
			remove_count += 1
		case:
			return tool_error("invalid op")
		}
	}

	add_params: []Param
	change_params: []Param
	remove_names: []string
	if add_count > 0 {
		add_params = make([]Param, add_count)
	}
	if change_count > 0 {
		change_params = make([]Param, change_count)
	}
	if remove_count > 0 {
		remove_names = make([]string, remove_count)
	}

	add_index := 0
	change_index := 0
	remove_index := 0
	for op in args.ops {
		switch op.op {
		case "add":
			add_params[add_index] = Param{param = strings.clone(op.name), value = op.value}
			add_index += 1
		case "change":
			change_params[change_index] = Param{param = strings.clone(op.name), value = op.value}
			change_index += 1
		case "remove":
			remove_names[remove_index] = strings.clone(op.name)
			remove_index += 1
		}
	}

	if add_count > 0 {
		append(commands, Command{kind = .AddParam, system_index = self, params = add_params})
	}
	if change_count > 0 {
		append(commands, Command{kind = .ChangeParam, system_index = self, params = change_params})
	}
	if remove_count > 0 {
		append(commands, Command{kind = .RemoveParam, system_index = self, remove_names = remove_names})
	}
	return tool_marshal(Tool_Queued{ok = true, queued = true})
}

tool_deliver_event :: proc(fw : ^Framework, ctx : ^Context, self: i32, arguments: string, commands: ^[dynamic]Command) -> string {
	args: Deliver_Event_Args
	if !decode_tool_args(arguments, &args) {
		return tool_error("invalid arguments")
	}
	target, ok := system_index_from_id(fw, args.target_system_id)
	if !ok {
		return tool_error("unknown target_system_id")
	}

	events := make([]SystemEvent, 1)
	events[0].event_description = strings.clone(args.event_description)
	events[0].delta_parameters = make([]Param, len(args.delta_parameters))
	for param, i in args.delta_parameters {
		events[0].delta_parameters[i] = Param{param = strings.clone(param.name), value = param.value}
	}
	append(commands, Command{
		kind = .AssignEvent,
		system_index = self,
		target_index = target,
		assigned_events = events,
	})
	return tool_marshal(Tool_Queued{ok = true, queued = true})
}

tool_consume_events :: proc(ctx : ^Context, self: i32, commands: ^[dynamic]Command) -> string {
	append(commands, Command{kind = .ConsumeEvent, system_index = self})
	return tool_marshal(Tool_Queued{ok = true, queued = true})
}

tool_set_statement :: proc(ctx : ^Context, self: i32, arguments: string, commands: ^[dynamic]Command) -> string {
	args: Set_Statement_Args
	if !decode_tool_args(arguments, &args) {
		return tool_error("invalid arguments")
	}
	append(commands, Command{
		kind = .ChangeStatement,
		system_index = self,
		statement = strings.clone(args.statement),
	})
	return tool_marshal(Tool_Queued{ok = true, queued = true})
}

tool_math_eval :: proc(arguments: string) -> string {
	sync.mutex_lock(&math_eval_mutex)
	defer sync.mutex_unlock(&math_eval_mutex)

	args: Math_Eval_Args
	if !decode_tool_args(arguments, &args) {
		return tool_error("invalid arguments")
	}

	expression := strings.clone_to_cstring(args.expression, context.temp_allocator)
	evaluator := matheval.evaluator_create(expression)
	if evaluator == nil {
		return tool_error("expression syntax error")
	}
	defer matheval.evaluator_destroy(evaluator)

	names_ptr: [^]cstring
	count: c.int
	matheval.evaluator_get_variables(evaluator, &names_ptr, &count)

	names := make([]cstring, int(count), context.temp_allocator)
	values := make([]f64, int(count), context.temp_allocator)
	for i in 0 ..< int(count) {
		name := string(names_ptr[i])
		found := false
		for variable in args.variables {
			if variable.name == name {
				values[i] = variable.value
				found = true
				break
			}
		}
		if !found {
			message := strings.concatenate({"missing variable: ", name})
			result := tool_error(message)
			delete(message)
			return result
		}
		names[i] = strings.clone_to_cstring(name, context.temp_allocator)
	}

	value := f64(matheval.evaluator_evaluate(evaluator, count, raw_data(names), raw_data(values)))
	return tool_marshal(Math_Eval_Result{ok = true, value = value})
}

execute_tool :: proc(fw : ^Framework, ctx : ^Context, self: i32, call: agent.ToolCall, commands: ^[dynamic]Command) -> string {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	switch call.function.name {
	case "list_systems":
		return tool_list_systems(fw)
	case "read_system":
		return tool_read_system(fw, call.function.arguments)
	case "edit_parameters":
		return tool_edit_parameters(ctx, self, call.function.arguments, commands)
	case "deliver_event":
		return tool_deliver_event(fw, ctx, self, call.function.arguments, commands)
	case "consume_events":
		return tool_consume_events(ctx, self, commands)
	case "set_statement":
		return tool_set_statement(ctx, self, call.function.arguments, commands)
	case "math_eval":
		return tool_math_eval(call.function.arguments)
	case "mark_failure":
		return tool_mark_failure(self, call.function.arguments, commands)
	}
	return tool_error("unknown tool")
}

run_tool_loop :: proc(
	fw : ^Framework,
	ctx : ^Context,
	system_index: i32,
	commands: ^[dynamic]Command,
	max_rounds := MAX_TOOL_ROUNDS,
	trace : ^System_Trace = nil,
) -> Run_Result {
	session := &ctx.sessions[system_index]
	start := time.tick_now()
	result := Run_Result{status = .Round_Limit}
	tool_calls : [dynamic]Tool_Trace
	defer delete(tool_calls)
	if trace != nil {
		trace.system_id = strings.clone(fw.systems[system_index].system_id)
	}

	for round in 0 ..< max_rounds {
		if trace != nil {
			trace.tool_rounds += 1
		}

		response, api_error, ok := agent.session_request(session)
		if !ok {
			result = Run_Result{
				status = .Request_Failed,
				http_status = api_error.status,
				api_kind = api_error.kind,
			}
			agent.destroy_api_error(&api_error)
			break
		}

		if trace != nil {
			trace.prompt_tokens += response.usage.prompt_tokens
			trace.completion_tokens += response.usage.completion_tokens
			trace.total_tokens += response.usage.total_tokens
			trace.reasoning_tokens += response.usage.completion_tokens_details.reasoning_tokens
		}

		message := response.choices[0].message
		agent.append_response_as_message(session, message)

		if len(message.tool_calls) == 0 {
			if trace != nil {
				if content, has_content := message.content.?; has_content {
					trace.final_content = strings.clone(content)
				}
				if reasoning, has_reasoning := message.reasoning_content.?; has_reasoning {
					trace.final_reasoning = strings.clone(reasoning)
				}
			}
			result = Run_Result{status = .Ok}
			agent.destroy_chat_response(&response)
			break
		}

		for call in message.tool_calls {
			tool_result := execute_tool(fw, ctx, system_index, call, commands)
			if trace != nil {
				append(&tool_calls, Tool_Trace{
					name = strings.clone(call.function.name),
					arguments = strings.clone(call.function.arguments),
					result = strings.clone(tool_result),
				})
			}
			agent.append_tool_result(session, call.id, tool_result)
			delete(tool_result)
		}

		agent.destroy_chat_response(&response)
	}

	if trace != nil {
		trace.status = trace_status_of(result.status)
		trace.http_status = result.http_status
		trace.error = trace_error_of(result.api_kind)
		trace.elapsed = time.duration_seconds(time.tick_since(start))
		if len(tool_calls) > 0 {
			trace.tool_calls = make([]Tool_Trace, len(tool_calls))
			copy(trace.tool_calls, tool_calls[:])
		}
	}
	return result
}
trace_status_of :: proc(status : Run_Status) -> Trace_Status {
	switch status {
	case .Ok:
		return .Ok
	case .Request_Failed:
		return .Request_Failed
	case .Round_Limit:
		return .Round_Limit
	}
	return .Ok
}

trace_error_of :: proc(kind : agent.ApiErrorKind) -> Trace_Error {
	switch kind {
	case .None:
		return .None
	case .InvalidFormat:
		return .Invalid_Format
	case .Auth:
		return .Auth
	case .InsufficientBalance:
		return .Insufficient_Balance
	case .InvalidParameters:
		return .Invalid_Parameters
	case .RateLimit:
		return .Rate_Limit
	case .ServerError:
		return .Server_Error
	case .Overloaded:
		return .Overloaded
	case .Unknown:
		return .Unknown
	}
	return .Unknown
}

tool_mark_failure :: proc(self: i32, arguments: string, commands: ^[dynamic]Command) -> string {
	args: Mark_Failure_Args
	if !decode_tool_args(arguments, &args) {
		return tool_error("invalid arguments")
	}
	if args.reason == "" {
		return tool_error("reason is required")
	}
	append(commands, Command{
		kind = .SetSystemFailure,
		system_index = self,
		failed = true,
		reason = strings.clone(args.reason),
	})
	return tool_marshal(Tool_Queued{ok = true, queued = true})
}