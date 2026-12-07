package eval

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "../agent"
import "../sim"

TESTER_MAX_TOOL_ROUNDS :: 4

TESTER_TOOLS_JSON :: `[
{"type":"function","function":{"name":"list_systems","description":"List the body systems with their system_id, one-line statement and parameter names.","parameters":{"type":"object","properties":{},"additionalProperties":false}}},
{"type":"function","function":{"name":"read_system","description":"Read one system\u0027s current state: statement, parameters, events, time_clock and failure flag.","parameters":{"type":"object","properties":{"system_id":{"type":"string"}},"required":["system_id"],"additionalProperties":false}}},
{"type":"function","function":{"name":"inject_event","description":"Queue an external stimulus for a system. It is delivered between rounds and becomes visible to that system from the next round.","parameters":{"type":"object","properties":{"target_system_id":{"type":"string"},"event_description":{"type":"string"},"delta_parameters":{"type":"array","items":{"type":"object","properties":{"name":{"type":"string"},"value":{"type":"number"}},"required":["name","value"],"additionalProperties":false}}},"required":["target_system_id","event_description","delta_parameters"],"additionalProperties":false}}}
]`

Injection :: struct {
	system_id : string,
	description : string,
	deltas : []sim.Param,
}

Inject_Args :: struct {
	target_system_id : string `json:"target_system_id"`,
	event_description : string `json:"event_description"`,
	delta_parameters : []struct {
		name : string `json:"name"`,
		value : f64 `json:"value"`,
	} `json:"delta_parameters"`,
}

Read_Args :: struct {
	system_id : string `json:"system_id"`,
}

Tester :: struct {
	session : agent.Session,
}

tester_tools : []agent.Tool

init_tester_tools :: proc() {
	if tester_tools != nil {
		return
	}
	json_text := TESTER_TOOLS_JSON
	err := json.unmarshal(transmute([]byte)json_text, &tester_tools, spec = .JSON)
	assert(err == nil)
}

deinit_tester_tools :: proc() {
	for &tool in tester_tools {
		delete(tool.type)
		delete(tool.function.name)
		delete(tool.function.description)
		json.destroy_value(tool.function.parameters)
	}
	delete(tester_tools)
	tester_tools = nil
}

add_message :: proc(session : ^agent.Session, role : string, content : string) {
	append(&session.messages, agent.Message{
		role = strings.clone(role),
		content = strings.clone(content),
	})
}

init_tester :: proc(t : ^Tester, agent_config : ^agent.Agent, effort : agent.ReasoningEffort, max_tokens : u32) -> bool {
	session, ok := agent.init_session(agent_config, effort, max_tokens)
	if !ok {
		return false
	}
	session.tools = tester_tools
	t.session = session
	return true
}

destroy_tester :: proc(t : ^Tester) {
	agent.destroy_session(&t.session)
	t^ = {}
}



system_index_by_id :: proc(fw : ^sim.Framework, system_id : string) -> (i32, bool) {
	for &system, index in fw.systems {
		if system.system_id == system_id {
			return i32(index), true
		}
	}
	return -1, false
}

tester_execute :: proc(fw : ^sim.Framework, call : agent.ToolCall, injections : ^[dynamic]Injection) -> string {
	switch call.function.name {
	case "list_systems":
		builder := strings.builder_make()
		defer strings.builder_destroy(&builder)
		strings.write_string(&builder, "[")
		for &system, index in fw.systems {
			if index > 0 {
				strings.write_string(&builder, ",")
			}
			fmt.sbprintf(&builder, "{\"system_id\":\"%s\",\"statement\":\"%s\",\"parameters\":[", system.system_id, system.statement)
			for param, param_index in system.parameters {
				if param_index > 0 {
					strings.write_string(&builder, ",")
				}
				fmt.sbprintf(&builder, "\"%s\"", param.param)
			}
			strings.write_string(&builder, "]}")
		}
		strings.write_string(&builder, "]")
		return strings.clone(strings.to_string(builder))
	case "read_system":
		args : Read_Args
		if json.unmarshal(transmute([]byte)call.function.arguments, &args, spec = .JSON) != nil {
			return strings.clone(`{"ok":false,"error":"invalid arguments"}`)
		}
		index, found := system_index_by_id(fw, args.system_id)
		if !found {
			return strings.clone(`{"ok":false,"error":"unknown system_id"}`)
		}
		system := &fw.systems[index]
		data, marshal_error := json.marshal(system)
		if marshal_error != nil {
			return strings.clone(`{"ok":false,"error":"marshal failed"}`)
		}
		result := strings.clone_from_bytes(data)
		delete(data)
		return result
	case "inject_event":
		args : Inject_Args
		if json.unmarshal(transmute([]byte)call.function.arguments, &args, spec = .JSON) != nil {
			return strings.clone(`{"ok":false,"error":"invalid arguments"}`)
		}
		index, found := system_index_by_id(fw, args.target_system_id)
		if !found {
			return strings.clone(`{"ok":false,"error":"unknown target_system_id"}`)
		}
		if args.event_description == "" {
			return strings.clone(`{"ok":false,"error":"event_description required"}`)
		}
		_ = index
		injection := Injection{
			system_id = strings.clone(args.target_system_id),
			description = strings.clone(args.event_description),
		}
		if len(args.delta_parameters) > 0 {
			injection.deltas = make([]sim.Param, len(args.delta_parameters))
			for delta, delta_index in args.delta_parameters {
				injection.deltas[delta_index] = sim.Param{
					param = strings.clone(delta.name),
					value = delta.value,
				}
			}
		}
		append(injections, injection)
		return strings.clone(`{"ok":true,"queued":true}`)
	}
	return strings.clone(`{"ok":false,"error":"unknown tool"}`)
}

tester_tool_loop :: proc(t : ^Tester, fw : ^sim.Framework, injections : ^[dynamic]Injection) -> bool {
	for _ in 0 ..< TESTER_MAX_TOOL_ROUNDS {
		response, api_error, ok := agent.session_request(&t.session)
		if !ok {
			agent.destroy_api_error(&api_error)
			return false
		}
		if len(response.choices) == 0 {
			agent.destroy_chat_response(&response)
			return false
		}
		message := response.choices[0].message
		agent.append_response_as_message(&t.session, message)
		if len(message.tool_calls) == 0 {
			agent.destroy_chat_response(&response)
			return true
		}
		for call in message.tool_calls {
			result := tester_execute(fw, call, injections)
			agent.append_tool_result(&t.session, call.id, result)
			delete(result)
		}
		agent.destroy_chat_response(&response)
	}
	return true
}