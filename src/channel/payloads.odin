package channel

import "core:encoding/json"
import "../sim"

Hello_Payload :: struct {
	protocol : int `json:"protocol"`,
	client : string `json:"client"`,
}

Hello_Result :: struct {
	protocol : int `json:"protocol"`,
	server : string `json:"server"`,
	build : string `json:"build"`,
	capabilities : []string `json:"capabilities"`,
}

Run_Params :: struct {
	model : string `json:"model"`,
	base_url : string `json:"base_url"`,
	api_key : string `json:"api_key"`,
	reasoning_effort : string `json:"reasoning_effort"`,
	max_tokens : int `json:"max_tokens"`,
}

Header_Params :: struct {
	tool_round_limit : int `json:"tool_round_limit"`,
	temperature : f64 `json:"temperature"`,
}

Open_Payload :: struct {
	framework : sim.Framework `json:"framework"`,
	framework_path : string `json:"framework_path"`,
	run : Run_Params `json:"run"`,
	header : Header_Params `json:"header"`,
}

Open_Message :: struct {
	payload : Open_Payload `json:"payload"`,
}

Open_Result :: struct {
	seq : u64 `json:"seq"`,
	max_seq : u64 `json:"max_seq"`,
	systems : []string `json:"systems"`,
	framework_hash : string `json:"framework_hash"`,
}

Step_Payload :: struct {
	delta : f64 `json:"delta"`,
	real_time_delta : f64 `json:"real_time_delta"`,
	round : u64 `json:"round"`,
	include : string `json:"include"`,
}

Step_Message :: struct {
	payload : Step_Payload `json:"payload"`,
}

Tool_Call_Row :: struct {
	name : string `json:"name"`,
	arguments : string `json:"arguments"`,
	result : string `json:"result"`,
}

System_Summary_Row :: struct {
	system_id : string `json:"system_id"`,
	status : string `json:"status"`,
	tool_rounds : int `json:"tool_rounds"`,
	elapsed : f64 `json:"elapsed"`,
}

System_Row :: struct {
	system_id : string `json:"system_id"`,
	status : string `json:"status"`,
	tool_rounds : int `json:"tool_rounds"`,
	elapsed : f64 `json:"elapsed"`,
	http_status : int `json:"http_status,omitempty"`,
	error : string `json:"error,omitempty"`,
	prompt_tokens : int `json:"prompt_tokens,omitempty"`,
	completion_tokens : int `json:"completion_tokens,omitempty"`,
	total_tokens : int `json:"total_tokens,omitempty"`,
	reasoning_tokens : int `json:"reasoning_tokens,omitempty"`,
	tool_calls : []Tool_Call_Row `json:"tool_calls,omitempty"`,
	final_content : string `json:"final_content,omitempty"`,
	final_reasoning : string `json:"final_reasoning,omitempty"`,
}

Failure_Row :: struct {
	system_id : string `json:"system_id"`,
	status : string `json:"status"`,
	http_status : int `json:"http_status"`,
	error : string `json:"error"`,
}

Death_Row :: struct {
	system_id : string `json:"system_id"`,
	reason : string `json:"reason"`,
	seq : u64 `json:"seq"`,
}

Step_Result_Payload :: struct {
	outcome : string `json:"outcome"`,
	seq_before : u64 `json:"seq_before"`,
	seq_after : u64 `json:"seq_after"`,
	death : Death_Row `json:"death"`,
	round : u64 `json:"round"`,
	ok : bool `json:"ok"`,
	elapsed : f64 `json:"elapsed"`,
	systems : json.Value `json:"systems"`,
	commands : []sim.Command_Log `json:"commands"`,
	failures : []Failure_Row `json:"failures"`,
}

Inject_Payload :: struct {
	seq : u64 `json:"seq"`,
	system_id : string `json:"system_id"`,
	description : string `json:"description"`,
	delta_parameters : []sim.Param `json:"delta_parameters"`,
	round : u64 `json:"round"`,
}

Inject_Message :: struct {
	payload : Inject_Payload `json:"payload"`,
}

Inject_Result :: struct {
	seq : u64 `json:"seq"`,
}

State_Payload :: struct {
	view : string `json:"view"`,
}

State_Message :: struct {
	payload : State_Payload `json:"payload"`,
}

State_System :: struct {
	system_id : string `json:"system_id"`,
	time_clock : f64 `json:"time_clock"`,
	statement : string `json:"statement"`,
	failed : bool `json:"failed"`,
	failure_reason : string `json:"failure_reason,omitempty"`,
	parameters : []sim.Param `json:"parameters"`,
}

State_Framework :: struct {
	name : string `json:"name"`,
	framework_param : sim.FrameworkParameter `json:"framework_param"`,
	environment : sim.Environment `json:"environment"`,
	systems : []State_System `json:"systems"`,
}

State_Result :: struct {
	seq : u64 `json:"seq"`,
	max_seq : u64 `json:"max_seq"`,
	framework : State_Framework `json:"framework"`,
}

State_Result_Full :: struct {
	seq : u64 `json:"seq"`,
	max_seq : u64 `json:"max_seq"`,
	framework : sim.Framework `json:"framework"`,
}

Goto_Payload :: struct {
	seq : u64 `json:"seq"`,
}

Goto_Message :: struct {
	payload : Goto_Payload `json:"payload"`,
}

Goto_Result :: struct {
	seq : u64 `json:"seq"`,
	max_seq : u64 `json:"max_seq"`,
}

Save_Payload :: struct {
	log : string `json:"log"`,
	snapshot : string `json:"snapshot"`,
}

Save_Message :: struct {
	payload : Save_Payload `json:"payload"`,
}

Save_Result :: struct {
	log_bytes : i64 `json:"log_bytes"`,
	snapshot_bytes : i64 `json:"snapshot_bytes"`,
}

Cancel_Payload :: struct {
	id : u64 `json:"id"`,
}

Cancel_Message :: struct {
	payload : Cancel_Payload `json:"payload"`,
}

Cancel_Result :: struct {
	cancelled : u64 `json:"cancelled"`,
}

Progress_Payload :: struct {
	id : u64 `json:"id"`,
	phase : string `json:"phase"`,
	round : u64 `json:"round,omitempty"`,
	seq_before : u64 `json:"seq_before,omitempty"`,
	seq_after : u64 `json:"seq_after,omitempty"`,
	system_id : string `json:"system_id,omitempty"`,
	index : int `json:"index,omitempty"`,
	total : int `json:"total,omitempty"`,
	elapsed : f64 `json:"elapsed,omitempty"`,
}
