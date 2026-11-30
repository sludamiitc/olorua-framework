package inference

import "../command"
import "core:encoding/json"
import "core:fmt"
import "core:strings"

Command_Log :: struct {
	agent : string `json:"agent"`,
	command : string `json:"command"`,
	params : []Param `json:"params,omitempty"`,
	remove_list : []string `json:"remove_list,omitempty"`,
	target : string `json:"target,omitempty"`,
	assigned_events : []SystemEvent `json:"assigned_events,omitempty"`,
	new_statement : string `json:"new_statement,omitempty"`,
}

command_kind_name :: proc(kind : command.Kind) -> string {
	switch kind {
	case .AddParam:
		return "add_param"
	case .RemoveParam:
		return "remove_param"
	case .ChangeParam:
		return "change_param"
	case .AssignEvent:
		return "assign_event"
	case .ConsumeEvent:
		return "consume_event"
	case .ChangeStatement:
		return "change_statement"
	case .ChangeRule:
		return "change_rule"
	case .SetTimeClock:
		return "set_time_clock"
	case .ChangeSystemID:
		return "change_system_id"
	case .AddEvent:
		return "add_event"
	case .RemoveEvent:
		return "remove_event"
	case .ChangeEventDescription:
		return "change_event_description"
	case .AddDeltaParam:
		return "add_delta_param"
	case .ChangeDeltaParam:
		return "change_delta_param"
	case .RemoveDeltaParam:
		return "remove_delta_param"
	case .AddSystem:
		return "add_system"
	case .RemoveSystem:
		return "remove_system"
	case .SetFrameworkParameter:
		return "set_framework_parameter"
	}
	return "unknown"
}

system_label :: proc(ctx : ^Context, system_index : i32) -> string {
	if system_index >= 0 && int(system_index) < len(ctx.framework.systems) {
		return strings.clone(ctx.framework.systems[system_index].system_id)
	}
	return fmt.aprintf("#%d (invalid)", system_index)
}

command_to_log :: proc(ctx : ^Context, cmd : command.Command) -> Command_Log {
	result := Command_Log{
		agent = system_label(ctx, cmd.system_index),
		command = strings.clone(command_kind_name(cmd.kind)),
	}
	#partial switch cmd.kind {
	case .AddParam, .ChangeParam:
		result.params = command.clone_params(cmd.params)
	case .RemoveParam:
		result.remove_list = make([]string, len(cmd.remove_names))
		for name, index in cmd.remove_names {
			result.remove_list[index] = strings.clone(name)
		}
	case .AssignEvent:
		result.target = system_label(ctx, cmd.target_index)
		result.assigned_events = command.clone_event_list(cmd.assigned_events)
	case .ChangeStatement:
		result.new_statement = strings.clone(cmd.statement)
	case:
	}
	return result
}

destroy_command_log :: proc(command_log : ^Command_Log, allocator := context.allocator) {
	delete(command_log.agent, allocator)
	delete(command_log.command, allocator)
	destroy_params(command_log.params, allocator)
	for &name in command_log.remove_list {
		delete(name, allocator)
	}
	delete(command_log.remove_list, allocator)
	delete(command_log.target, allocator)
	for &event in command_log.assigned_events {
		destroy_human_system_event(&event, allocator)
	}
	delete(command_log.assigned_events, allocator)
	delete(command_log.new_statement, allocator)
}

commands_to_log :: proc(ctx : ^Context, commands : []command.Command) -> []Command_Log {
	if len(commands) == 0 {
		return nil
	}
	command_logs := make([]Command_Log, len(commands))
	for &cmd, index in commands {
		command_logs[index] = command_to_log(ctx, cmd)
	}
	return command_logs
}

destroy_command_logs :: proc(command_logs : []Command_Log, allocator := context.allocator) {
	for &command_log in command_logs {
		destroy_command_log(&command_log, allocator)
	}
	delete(command_logs, allocator)
}

command_to_json :: proc(ctx : ^Context, cmd : command.Command) -> string {
	command_log := command_to_log(ctx, cmd)
	defer destroy_command_log(&command_log)

	data, marshal_error := json.marshal(command_log, {pretty = true, use_spaces = true, spaces = 2})
	if marshal_error != nil {
		return strings.clone(`{"ok":false,"error":"command json marshal failed"}`)
	}
	result := strings.clone_from_bytes(data)
	delete(data)
	return result
}
