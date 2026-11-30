package command

import "core:strings"
import "../framework"
import "../model"

Kind :: enum {
	ChangeStatement,
	ChangeRule,
	SetTimeClock,
	ChangeSystemID,
	AddParam,
	ChangeParam,
	RemoveParam,
	AddEvent,
	RemoveEvent,
	ChangeEventDescription,
	AddDeltaParam,
	ChangeDeltaParam,
	RemoveDeltaParam,
	AssignEvent,
	ConsumeEvent,
	AddSystem,
	RemoveSystem,
	SetFrameworkParameter,
}

Indexed_Param :: struct {
	index : i32 `json:"index"`,
	param : model.Param `json:"param"`,
}

Indexed_Event :: struct {
	index : i32 `json:"index"`,
	event : model.SystemEvent `json:"event"`,
}

Command :: struct {
	kind : Kind `json:"kind"`,
	system_index : i32 `json:"system_index"`,
	target_index : i32 `json:"target_index"`,
	event_index : i32 `json:"event_index"`,
	delta_index : i32 `json:"delta_index"`,

	statement : string `json:"statement,omitempty"`,
	rule : string `json:"rule,omitempty"`,
	time_clock : f64 `json:"time_clock"`,
	system_id : string `json:"system_id,omitempty"`,
	description : string `json:"description,omitempty"`,
	params : []model.Param `json:"params,omitempty"`,
	remove_names : []string `json:"remove_names,omitempty"`,
	assigned_events : []model.SystemEvent `json:"assigned_events,omitempty"`,
	event : model.SystemEvent `json:"event"`,
	delta_param : model.Param `json:"delta_param"`,
	system : framework.System `json:"system"`,
	framework_param : model.FrameworkParameter `json:"framework_param"`,

	old_statement : string `json:"old_statement,omitempty"`,
	old_rule : string `json:"old_rule,omitempty"`,
	old_description : string `json:"old_description,omitempty"`,
	old_system_id : string `json:"old_system_id,omitempty"`,
	old_time_clock : f64 `json:"old_time_clock"`,
	old_params : [dynamic]model.Param `json:"old_params,omitempty"`,
	added_params : [dynamic]string `json:"added_params,omitempty"`,
	removed_params : [dynamic]Indexed_Param `json:"removed_params,omitempty"`,
	removed_events : [dynamic]Indexed_Event `json:"removed_events,omitempty"`,
	old_delta_param : model.Param `json:"old_delta_param"`,
	added_delta_name : string `json:"added_delta_name,omitempty"`,
	removed_system : framework.System `json:"removed_system"`,
	old_framework_param : model.FrameworkParameter `json:"old_framework_param"`,

	applied : bool `json:"-"`,
}

clone_param :: proc(param : model.Param, allocator := context.allocator) -> model.Param {
	return model.Param{param = strings.clone(param.param, allocator), value = param.value}
}

clone_params :: proc(params : []model.Param, allocator := context.allocator) -> []model.Param {
	if len(params) == 0 {
		return nil
	}
	cloned := make([]model.Param, len(params), allocator)
	for param, index in params {
		cloned[index] = clone_param(param, allocator)
	}
	return cloned
}

destroy_params :: proc(params : []model.Param, allocator := context.allocator) {
	for &param in params {
		delete(param.param, allocator)
	}
	delete(params, allocator)
}

clone_event :: proc(event : model.SystemEvent, allocator := context.allocator) -> model.SystemEvent {
	return model.SystemEvent{
		delta_parameters = clone_params(event.delta_parameters, allocator),
		event_description = strings.clone(event.event_description, allocator),
	}
}

destroy_event :: proc(event : ^model.SystemEvent, allocator := context.allocator) {
	destroy_params(event.delta_parameters, allocator)
	delete(event.event_description, allocator)
	event^ = {}
}

clone_event_list :: proc(events : []model.SystemEvent, allocator := context.allocator) -> []model.SystemEvent {
	if len(events) == 0 {
		return nil
	}
	cloned := make([]model.SystemEvent, len(events), allocator)
	for event, index in events {
		cloned[index] = clone_event(event, allocator)
	}
	return cloned
}

destroy_event_list :: proc(events : []model.SystemEvent, allocator := context.allocator) {
	for &event in events {
		destroy_event(&event, allocator)
	}
	delete(events, allocator)
}

clone_system :: proc(system : framework.System, allocator := context.allocator) -> framework.System {
	return framework.System{
		system_id = strings.clone(system.system_id, allocator),
		rule = strings.clone(system.rule, allocator),
		time_clock = system.time_clock,
		parameters = clone_params(system.parameters, allocator),
		statement = strings.clone(system.statement, allocator),
		events = clone_event_list(system.events, allocator),
	}
}

destroy_system :: proc(system : ^framework.System, allocator := context.allocator) {
	delete(system.system_id, allocator)
	delete(system.rule, allocator)
	delete(system.statement, allocator)
	destroy_params(system.parameters, allocator)
	destroy_event_list(system.events, allocator)
	system^ = {}
}

clone_command :: proc(cmd : Command, allocator := context.allocator) -> Command {
	result := Command{
		kind = cmd.kind,
		system_index = cmd.system_index,
		target_index = cmd.target_index,
		event_index = cmd.event_index,
		delta_index = cmd.delta_index,
		statement = strings.clone(cmd.statement, allocator),
		rule = strings.clone(cmd.rule, allocator),
		time_clock = cmd.time_clock,
		system_id = strings.clone(cmd.system_id, allocator),
		description = strings.clone(cmd.description, allocator),
		params = clone_params(cmd.params, allocator),
		remove_names = nil,
		assigned_events = clone_event_list(cmd.assigned_events, allocator),
		event = clone_event(cmd.event, allocator),
		delta_param = clone_param(cmd.delta_param, allocator),
		system = clone_system(cmd.system, allocator),
		framework_param = cmd.framework_param,
		old_statement = strings.clone(cmd.old_statement, allocator),
		old_rule = strings.clone(cmd.old_rule, allocator),
		old_description = strings.clone(cmd.old_description, allocator),
		old_system_id = strings.clone(cmd.old_system_id, allocator),
		old_time_clock = cmd.old_time_clock,
		old_delta_param = clone_param(cmd.old_delta_param, allocator),
		removed_system = clone_system(cmd.removed_system, allocator),
		old_framework_param = cmd.old_framework_param,
		applied = cmd.applied,
	}
	if len(cmd.remove_names) > 0 {
		result.remove_names = make([]string, len(cmd.remove_names), allocator)
		for name, index in cmd.remove_names {
			result.remove_names[index] = strings.clone(name, allocator)
		}
	}
	for param in cmd.old_params {
		append(&result.old_params, clone_param(param, allocator))
	}
	if len(cmd.added_params) > 0 {
		for name in cmd.added_params {
			append(&result.added_params, strings.clone(name, allocator))
		}
	}
	if len(cmd.removed_params) > 0 {
		for item in cmd.removed_params {
			append(&result.removed_params, Indexed_Param{
				index = item.index,
				param = clone_param(item.param, allocator),
			})
		}
	}
	if len(cmd.removed_events) > 0 {
		for item in cmd.removed_events {
			append(&result.removed_events, Indexed_Event{
				index = item.index,
				event = clone_event(item.event, allocator),
			})
		}
	}
	result.added_delta_name = strings.clone(cmd.added_delta_name, allocator)
	return result
}

destroy_command :: proc(cmd : ^Command, allocator := context.allocator) {
	delete(cmd.statement, allocator)
	delete(cmd.rule, allocator)
	delete(cmd.system_id, allocator)
	delete(cmd.description, allocator)
	destroy_params(cmd.params, allocator)
	for &name in cmd.remove_names {
		delete(name, allocator)
	}
	delete(cmd.remove_names, allocator)
	destroy_event_list(cmd.assigned_events, allocator)
	destroy_event(&cmd.event, allocator)
	delete(cmd.delta_param.param, allocator)
	destroy_system(&cmd.system, allocator)
	delete(cmd.old_statement, allocator)
	delete(cmd.old_rule, allocator)
	delete(cmd.old_description, allocator)
	delete(cmd.old_system_id, allocator)
	destroy_params(cmd.old_params[:], allocator)
	for &name in cmd.added_params {
		delete(name, allocator)
	}
	delete(cmd.added_params)
	for &item in cmd.removed_params {
		delete(item.param.param, allocator)
	}
	delete(cmd.removed_params)
	for &item in cmd.removed_events {
		destroy_event(&item.event, allocator)
	}
	delete(cmd.removed_events)
	delete(cmd.old_delta_param.param, allocator)
	destroy_system(&cmd.removed_system, allocator)
	delete(cmd.added_delta_name, allocator)
	cmd^ = {}
}

param_index :: proc(parameters : []model.Param, name : string) -> (index : int, found : bool) {
	for &param, i in parameters {
		if param.param == name {
			return i, true
		}
	}
	return 0, false
}

event_delta_index :: proc(event : ^model.SystemEvent, name : string) -> (index : int, found : bool) {
	for &param, i in event.delta_parameters {
		if param.param == name {
			return i, true
		}
	}
	return 0, false
}

valid_system :: proc(fw : ^framework.Framework, index : i32) -> bool {
	return index >= 0 && int(index) < len(fw.systems)
}

insert_param :: proc(system : ^framework.System, index : int, param : model.Param) {
	at := index
	if at < 0 {
		at = 0
	}
	if at > len(system.parameters) {
		at = len(system.parameters)
	}
	parameters := make([]model.Param, len(system.parameters) + 1)
	copy(parameters[:at], system.parameters[:at])
	parameters[at] = param
	copy(parameters[at + 1:], system.parameters[at:])
	delete(system.parameters)
	system.parameters = parameters
}

insert_event :: proc(system : ^framework.System, index : int, event : model.SystemEvent) {
	at := index
	if at < 0 {
		at = 0
	}
	if at > len(system.events) {
		at = len(system.events)
	}
	events := make([]model.SystemEvent, len(system.events) + 1)
	copy(events[:at], system.events[:at])
	events[at] = event
	copy(events[at + 1:], system.events[at:])
	delete(system.events)
	system.events = events
}

insert_delta_param :: proc(event : ^model.SystemEvent, index : int, param : model.Param) {
	at := index
	if at < 0 {
		at = 0
	}
	if at > len(event.delta_parameters) {
		at = len(event.delta_parameters)
	}
	parameters := make([]model.Param, len(event.delta_parameters) + 1)
	copy(parameters[:at], event.delta_parameters[:at])
	parameters[at] = param
	copy(parameters[at + 1:], event.delta_parameters[at:])
	delete(event.delta_parameters)
	event.delta_parameters = parameters
}

apply :: proc(fw : ^framework.Framework, cmd : ^Command) -> bool {
	if cmd == nil || cmd.applied {
		return false
	}

	if cmd.kind == .SetFrameworkParameter {
		cmd.old_framework_param = fw.framework_param
		fw.framework_param = cmd.framework_param
		cmd.applied = true
		return true
	}

	if cmd.kind == .AddSystem {
		at := int(cmd.system_index)
		if at < 0 || at > len(fw.systems) {
			at = len(fw.systems)
		}
		framework.append_system(fw, clone_system(cmd.system), at)
		cmd.system_index = i32(at)
		cmd.applied = true
		return true
	}

	if cmd.kind == .RemoveSystem {
		if !valid_system(fw, cmd.system_index) {
			return false
		}
		cmd.removed_system = clone_system(fw.systems[cmd.system_index])
		framework.remove_system(fw, int(cmd.system_index))
		cmd.applied = true
		return true
	}

	if !valid_system(fw, cmd.system_index) {
		return false
	}
	system := &fw.systems[cmd.system_index]

	#partial switch cmd.kind {
	case .ChangeStatement:
		cmd.old_statement = strings.clone(system.statement)
		delete(system.statement)
		system.statement = strings.clone(cmd.statement)
	case .ChangeRule:
		cmd.old_rule = strings.clone(system.rule)
		delete(system.rule)
		system.rule = strings.clone(cmd.rule)
	case .SetTimeClock:
		cmd.old_time_clock = system.time_clock
		system.time_clock = cmd.time_clock
	case .ChangeSystemID:
		cmd.old_system_id = strings.clone(system.system_id)
		delete(system.system_id)
		system.system_id = strings.clone(cmd.system_id)
	case .AddParam, .ChangeParam:
		if cmd.kind == .ChangeParam {
			for &param in cmd.params {
				index, found := param_index(system.parameters, param.param)
				if found {
					append(&cmd.old_params, model.Param{
						param = strings.clone(param.param),
						value = system.parameters[index].value,
					})
					system.parameters[index].value = param.value
				}
			}
		} else {
			for &param in cmd.params {
				index, found := param_index(system.parameters, param.param)
				if found {
					append(&cmd.old_params, model.Param{
						param = strings.clone(param.param),
						value = system.parameters[index].value,
					})
					system.parameters[index].value = param.value
				} else {
					append(&cmd.added_params, strings.clone(param.param))
					framework.append_param(system, clone_param(param))
				}
			}
		}
	case .RemoveParam:
		for name in cmd.remove_names {
			index, found := param_index(system.parameters, name)
			if found {
				append(&cmd.removed_params, Indexed_Param{
					index = i32(index),
					param = clone_param(system.parameters[index]),
				})
				framework.remove_param(system, index)
			}
		}
	case .AddEvent:
		framework.append_event(system, clone_event(cmd.event))
	case .RemoveEvent:
		if cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
			append(&cmd.removed_events, Indexed_Event{
				index = cmd.event_index,
				event = clone_event(system.events[cmd.event_index]),
			})
			framework.remove_event(system, int(cmd.event_index))
		}
	case .ChangeEventDescription:
		if cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
			event := &system.events[cmd.event_index]
			cmd.old_description = strings.clone(event.event_description)
			delete(event.event_description)
			event.event_description = strings.clone(cmd.description)
		}
	case .AddDeltaParam, .ChangeDeltaParam:
		if cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
			event := &system.events[cmd.event_index]
			if cmd.delta_param.param != "" {
				index, found := event_delta_index(event, cmd.delta_param.param)
				if found {
					cmd.old_delta_param = clone_param(event.delta_parameters[index])
					event.delta_parameters[index].value = cmd.delta_param.value
				} else if cmd.kind == .AddDeltaParam {
					cmd.added_delta_name = strings.clone(cmd.delta_param.param)
					framework.append_delta_param(event, clone_param(cmd.delta_param))
				}
			}
		}
	case .RemoveDeltaParam:
		if cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
			event := &system.events[cmd.event_index]
			if cmd.delta_index >= 0 && int(cmd.delta_index) < len(event.delta_parameters) {
				cmd.old_delta_param = clone_param(event.delta_parameters[cmd.delta_index])
				framework.remove_delta_param(event, int(cmd.delta_index))
			}
		}
	case .AssignEvent:
		if cmd.target_index >= 0 && int(cmd.target_index) < len(fw.systems) {
			target := &fw.systems[cmd.target_index]
			for &event in cmd.assigned_events {
				framework.append_event(target, clone_event(event))
			}
		}
	case .ConsumeEvent:
		for &event, index in system.events {
			append(&cmd.removed_events, Indexed_Event{
				index = i32(index),
				event = clone_event(event),
			})
		}
		for &event in system.events {
			destroy_event(&event)
		}
		delete(system.events)
		system.events = nil
	}

	cmd.applied = true
	return true
}

undo :: proc(fw : ^framework.Framework, cmd : ^Command) -> bool {
	if cmd == nil || !cmd.applied {
		return false
	}

	#partial switch cmd.kind {
	case .SetFrameworkParameter:
		fw.framework_param = cmd.old_framework_param
	case .AddSystem:
		if valid_system(fw, cmd.system_index) {
			framework.remove_system(fw, int(cmd.system_index))
		}
	case .RemoveSystem:
		at := int(cmd.system_index)
		if at < 0 || at > len(fw.systems) {
			at = len(fw.systems)
		}
		framework.append_system(fw, clone_system(cmd.removed_system), at)
	case:
		if !valid_system(fw, cmd.system_index) {
			return false
		}
		system := &fw.systems[cmd.system_index]
		#partial switch cmd.kind {
		case .ChangeStatement:
			delete(system.statement)
			system.statement = strings.clone(cmd.old_statement)
		case .ChangeRule:
			delete(system.rule)
			system.rule = strings.clone(cmd.old_rule)
		case .SetTimeClock:
			system.time_clock = cmd.old_time_clock
		case .ChangeSystemID:
			delete(system.system_id)
			system.system_id = strings.clone(cmd.old_system_id)
		case .AddParam:
			for i := len(cmd.old_params) - 1; i >= 0; i -= 1 {
				old := cmd.old_params[i]
				index, found := param_index(system.parameters, old.param)
				if found {
					system.parameters[index].value = old.value
				}
			}
			for i := len(cmd.added_params) - 1; i >= 0; i -= 1 {
				index, found := param_index(system.parameters, cmd.added_params[i])
				if found {
					framework.remove_param(system, index)
				}
			}
		case .ChangeParam:
			for i := len(cmd.old_params) - 1; i >= 0; i -= 1 {
				old := cmd.old_params[i]
				index, found := param_index(system.parameters, old.param)
				if found {
					system.parameters[index].value = old.value
				}
			}
		case .RemoveParam:
			for i := len(cmd.removed_params) - 1; i >= 0; i -= 1 {
				item := cmd.removed_params[i]
				insert_param(system, int(item.index), clone_param(item.param))
			}
		case .AddEvent:
			framework.remove_event(system, len(system.events) - 1)
		case .RemoveEvent:
			for i := len(cmd.removed_events) - 1; i >= 0; i -= 1 {
				item := cmd.removed_events[i]
				insert_event(system, int(item.index), clone_event(item.event))
			}
		case .ChangeEventDescription:
			if cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
				event := &system.events[cmd.event_index]
				delete(event.event_description)
				event.event_description = strings.clone(cmd.old_description)
			}
		case .AddDeltaParam:
			if cmd.old_delta_param.param != "" && cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
				event := &system.events[cmd.event_index]
				index, found := event_delta_index(event, cmd.old_delta_param.param)
				if found {
					event.delta_parameters[index].value = cmd.old_delta_param.value
				}
			}
			if cmd.added_delta_name != "" && cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
				event := &system.events[cmd.event_index]
				index, found := event_delta_index(event, cmd.added_delta_name)
				if found {
					framework.remove_delta_param(event, index)
				}
			}
		case .ChangeDeltaParam:
			if cmd.old_delta_param.param != "" && cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
				event := &system.events[cmd.event_index]
				index, found := event_delta_index(event, cmd.old_delta_param.param)
				if found {
					event.delta_parameters[index].value = cmd.old_delta_param.value
				}
			}
		case .RemoveDeltaParam:
			if cmd.old_delta_param.param != "" && cmd.event_index >= 0 && int(cmd.event_index) < len(system.events) {
				event := &system.events[cmd.event_index]
				insert_delta_param(event, int(cmd.delta_index), clone_param(cmd.old_delta_param))
			}
		case .AssignEvent:
			if cmd.target_index >= 0 && int(cmd.target_index) < len(fw.systems) {
				target := &fw.systems[cmd.target_index]
				for _ in 0 ..< len(cmd.assigned_events) {
					if len(target.events) == 0 {
						break
					}
					framework.remove_event(target, len(target.events) - 1)
				}
			}
		case .ConsumeEvent:
			for i := len(cmd.removed_events) - 1; i >= 0; i -= 1 {
				item := cmd.removed_events[i]
				insert_event(system, int(item.index), clone_event(item.event))
			}
		}
	}

	cmd.applied = false
	return true
}
