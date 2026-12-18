package eval

import "core:encoding/json"
import "core:os"
import "../sim"

TRACE_DIR :: "resource/traces"

Trace_Call :: struct {
	name : string `json:"name"`,
	arguments : string `json:"arguments"`,
	result : string `json:"result"`,
}

Trace_Record :: struct {
	round : u64 `json:"round"`,
	seq_before : u64 `json:"seq_before"`,
	seq_after : u64 `json:"seq_after"`,
	system_id : string `json:"system_id"`,
	status : string `json:"status"`,
	tool_rounds : int `json:"tool_rounds"`,
	prompt_tokens : int `json:"prompt_tokens"`,
	completion_tokens : int `json:"completion_tokens"`,
	total_tokens : int `json:"total_tokens"`,
	reasoning_tokens : int `json:"reasoning_tokens"`,
	elapsed : f64 `json:"elapsed"`,
	final_content : string `json:"final_content"`,
	final_reasoning : string `json:"final_reasoning"`,
	tool_calls : []Trace_Call `json:"tool_calls"`,
}

trace_status_name :: proc(status : sim.Trace_Status) -> string {
	switch status {
	case .Ok:
		return "ok"
	case .Request_Failed:
		return "request_failed"
	case .Round_Limit:
		return "round_limit"
	}
	return "unknown"
}

append_trace_rows :: proc(buffer : ^[dynamic]byte, round : u64, seq_before : u64, seq_after : u64, trace : ^sim.Step_Trace) -> bool {
	for &system in trace.systems {
		calls : []Trace_Call
		if len(system.tool_calls) > 0 {
			calls = make([]Trace_Call, len(system.tool_calls))
			for &call, index in system.tool_calls {
				calls[index] = Trace_Call{name = call.name, arguments = call.arguments, result = call.result}
			}
		}
		row := Trace_Record{
			round = round,
			seq_before = seq_before,
			seq_after = seq_after,
			system_id = system.system_id,
			status = trace_status_name(system.status),
			tool_rounds = system.tool_rounds,
			prompt_tokens = system.prompt_tokens,
			completion_tokens = system.completion_tokens,
			total_tokens = system.total_tokens,
			reasoning_tokens = system.reasoning_tokens,
			elapsed = system.elapsed,
			final_content = system.final_content,
			final_reasoning = system.final_reasoning,
			tool_calls = calls,
		}
		data, marshal_error := json.marshal(row)
		if marshal_error != nil {
			delete(calls)
			return false
		}
		append(buffer, ..data)
		append(buffer, '\n')
		delete(data)
		delete(calls)
	}
	return true
}

flush_trace :: proc(path : string, buffer : ^[dynamic]byte) -> bool {
	if os.write_entire_file(path, buffer[:]) != nil {
		return false
	}
	return true
}
