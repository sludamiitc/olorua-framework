package sim

import "core:strings"

Trace_Status :: enum {
	Ok,
	Request_Failed,
	Round_Limit,
}

Trace_Error :: enum {
	None,
	Invalid_Format,
	Auth,
	Insufficient_Balance,
	Invalid_Parameters,
	Rate_Limit,
	Server_Error,
	Overloaded,
	Unknown,
}

Tool_Trace :: struct {
	name : string,
	arguments : string,
	result : string,
}

System_Trace :: struct {
	system_id : string,
	status : Trace_Status,
	http_status : int,
	error : Trace_Error,
	tool_rounds : int,
	prompt_tokens : int,
	completion_tokens : int,
	total_tokens : int,
	reasoning_tokens : int,
	elapsed : f64,
	tool_calls : []Tool_Trace,
	final_content : string,
	final_reasoning : string,
}

System_Failure :: struct {
	system_id : string,
	status : Trace_Status,
	http_status : int,
	error : Trace_Error,
}

Death :: struct {
	system_id : string,
	reason : string,
	seq : u64,
}

Step_Trace :: struct {
	seq : u64,
	round : u64,
	ok : bool,
	elapsed : f64,
	systems : []System_Trace,
	commands : []Command_Log,
	failures : []System_Failure,
	death : Death,
}

Trace :: struct {
	steps : [dynamic]Step_Trace,
}

destroy_tool_trace :: proc(trace : ^Tool_Trace, allocator := context.allocator) {
	delete(trace.name, allocator)
	delete(trace.arguments, allocator)
	delete(trace.result, allocator)
	trace^ = {}
}

destroy_system_trace :: proc(trace : ^System_Trace, allocator := context.allocator) {
	delete(trace.system_id, allocator)
	for &call in trace.tool_calls {
		destroy_tool_trace(&call, allocator)
	}
	delete(trace.tool_calls, allocator)
	delete(trace.final_content, allocator)
	delete(trace.final_reasoning, allocator)
	trace^ = {}
}

destroy_system_failure :: proc(failure : ^System_Failure, allocator := context.allocator) {
	delete(failure.system_id, allocator)
	failure^ = {}
}

destroy_step_trace :: proc(trace : ^Step_Trace, allocator := context.allocator) {
	if trace == nil {
		return
	}
	for &system in trace.systems {
		destroy_system_trace(&system, allocator)
	}
	delete(trace.systems, allocator)
	destroy_command_logs(trace.commands, allocator)
	trace.commands = nil
	for &failure in trace.failures {
		destroy_system_failure(&failure, allocator)
	}
	delete(trace.failures, allocator)
	delete(trace.death.system_id, allocator)
	delete(trace.death.reason, allocator)
	trace^ = {}
}

clone_tool_trace :: proc(trace : Tool_Trace, allocator := context.allocator) -> Tool_Trace {
	return Tool_Trace{
		name = strings.clone(trace.name, allocator),
		arguments = strings.clone(trace.arguments, allocator),
		result = strings.clone(trace.result, allocator),
	}
}

clone_system_trace :: proc(trace : System_Trace, allocator := context.allocator) -> System_Trace {
	result := trace
	result.system_id = strings.clone(trace.system_id, allocator)
	result.final_content = strings.clone(trace.final_content, allocator)
	result.final_reasoning = strings.clone(trace.final_reasoning, allocator)
	result.tool_calls = nil
	if len(trace.tool_calls) > 0 {
		result.tool_calls = make([]Tool_Trace, len(trace.tool_calls), allocator)
		for call, index in trace.tool_calls {
			result.tool_calls[index] = clone_tool_trace(call, allocator)
		}
	}
	return result
}

clone_system_failure :: proc(failure : System_Failure, allocator := context.allocator) -> System_Failure {
	result := failure
	result.system_id = strings.clone(failure.system_id, allocator)
	return result
}

clone_step_trace :: proc(trace : Step_Trace, allocator := context.allocator) -> Step_Trace {
	result := trace
	result.systems = nil
	result.commands = nil
	result.failures = nil
	result.death = Death{
		system_id = strings.clone(trace.death.system_id, allocator),
		reason = strings.clone(trace.death.reason, allocator),
		seq = trace.death.seq,
	}
	if len(trace.systems) > 0 {
		result.systems = make([]System_Trace, len(trace.systems), allocator)
		for &system, index in trace.systems {
			result.systems[index] = clone_system_trace(system, allocator)
		}
	}
	if len(trace.commands) > 0 {
		result.commands = make([]Command_Log, len(trace.commands), allocator)
		for command, index in trace.commands {
			result.commands[index] = clone_command_log(command, allocator)
		}
	}
	if len(trace.failures) > 0 {
		result.failures = make([]System_Failure, len(trace.failures), allocator)
		for failure, index in trace.failures {
			result.failures[index] = clone_system_failure(failure, allocator)
		}
	}
	return result
}