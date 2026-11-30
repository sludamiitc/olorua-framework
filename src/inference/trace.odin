package inference

import "core:strings"
import "../agent"

Tool_Trace :: struct {
	name : string,
	arguments : string,
	result : string,
}

System_Trace :: struct {
	system_id : string,
	status : Run_Status,
	http_status : int,
	api_kind : agent.ApiErrorKind,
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

Round_Report :: struct {
	round : u64,
	ok : bool,
	elapsed : f64,
	wait_elapsed : f64,
	systems : []System_Trace,
	commands : []Command_Log,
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

destroy_round_report :: proc(report : ^Round_Report, allocator := context.allocator) {
	if report == nil {
		return
	}
	for &system in report.systems {
		destroy_system_trace(&system, allocator)
	}
	delete(report.systems, allocator)
	destroy_command_logs(report.commands, allocator)
	report.commands = nil
	report^ = {}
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

clone_round_report :: proc(report : Round_Report, allocator := context.allocator) -> Round_Report {
	result := report
	result.systems = nil
	result.commands = nil
	if len(report.systems) > 0 {
		result.systems = make([]System_Trace, len(report.systems), allocator)
		for &system, index in report.systems {
			result.systems[index] = clone_system_trace(system, allocator)
		}
	}
	if len(report.commands) > 0 {
		result.commands = make([]Command_Log, len(report.commands), allocator)
		for &command, index in report.commands {
			result.commands[index] = clone_command_log(command, allocator)
		}
	}
	return result
}

clone_command_log :: proc(command : Command_Log, allocator := context.allocator) -> Command_Log {
	result := Command_Log{
		agent = strings.clone(command.agent, allocator),
		command = strings.clone(command.command, allocator),
		target = strings.clone(command.target, allocator),
		new_statement = strings.clone(command.new_statement, allocator),
	}
	if len(command.params) > 0 {
		result.params = make([]Param, len(command.params), allocator)
		for &param, index in command.params {
			result.params[index] = Param{param = strings.clone(param.param, allocator), value = param.value}
		}
	}
	if len(command.remove_list) > 0 {
		result.remove_list = make([]string, len(command.remove_list), allocator)
		for name, index in command.remove_list {
			result.remove_list[index] = strings.clone(name, allocator)
		}
	}
	if len(command.assigned_events) > 0 {
		result.assigned_events = make([]SystemEvent, len(command.assigned_events), allocator)
		for &event, index in command.assigned_events {
			delta_parameters := make([]Param, len(event.delta_parameters), allocator)
			for &param, param_index in event.delta_parameters {
				delta_parameters[param_index] = Param{
					param = strings.clone(param.param, allocator),
					value = param.value,
				}
			}
			result.assigned_events[index] = SystemEvent{
				delta_parameters = delta_parameters,
				event_description = strings.clone(event.event_description, allocator),
			}
		}
	}
	return result
}
