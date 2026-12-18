package eval

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "../channel"
import "../config"
import "../sim"

Backend_Kind :: enum {
	InProc,
	Channel,
}

Backend :: struct {
	kind : Backend_Kind,
	engine : ^sim.Sim,
	ctx : sim.Context,
	client : ^channel.Client,
	sim_exe : string,
	generator : string,
	max_seq : u64,
}

Channel_Tool_Call :: struct {
	name : string `json:"name"`,
	arguments : string `json:"arguments"`,
	result : string `json:"result"`,
}

Channel_System_Row :: struct {
	system_id : string `json:"system_id"`,
	status : string `json:"status"`,
	tool_rounds : int `json:"tool_rounds"`,
	elapsed : f64 `json:"elapsed"`,
	http_status : int `json:"http_status"`,
	error : string `json:"error"`,
	prompt_tokens : int `json:"prompt_tokens"`,
	completion_tokens : int `json:"completion_tokens"`,
	total_tokens : int `json:"total_tokens"`,
	reasoning_tokens : int `json:"reasoning_tokens"`,
	tool_calls : []Channel_Tool_Call `json:"tool_calls"`,
	final_content : string `json:"final_content"`,
	final_reasoning : string `json:"final_reasoning"`,
}

Channel_Failure_Row :: struct {
	system_id : string `json:"system_id"`,
	status : string `json:"status"`,
	http_status : int `json:"http_status"`,
	error : string `json:"error"`,
}

Channel_Death :: struct {
	system_id : string `json:"system_id"`,
	reason : string `json:"reason"`,
	seq : u64 `json:"seq"`,
}

Channel_Step_Payload :: struct {
	outcome : string `json:"outcome"`,
	seq_before : u64 `json:"seq_before"`,
	seq_after : u64 `json:"seq_after"`,
	death : Channel_Death `json:"death"`,
	round : u64 `json:"round"`,
	ok : bool `json:"ok"`,
	elapsed : f64 `json:"elapsed"`,
	systems : []Channel_System_Row `json:"systems"`,
	commands : []sim.Command_Log `json:"commands"`,
	failures : []Channel_Failure_Row `json:"failures"`,
}

Channel_Step_Response :: struct {
	id : u64 `json:"id"`,
	type : string `json:"type"`,
	payload : Channel_Step_Payload `json:"payload"`,
}

Channel_Error_Payload :: struct {
	code : string `json:"code"`,
	message : string `json:"message"`,
}

Channel_Error_Response :: struct {
	type : string `json:"type"`,
	payload : Channel_Error_Payload `json:"payload"`,
}

default_sim_exe :: proc() -> string {
	exe := os.args[0]
	separator := strings.last_index_byte(exe, '\\')
	slash := strings.last_index_byte(exe, '/')
	if slash > separator {
		separator = slash
	}
	if separator < 0 {
		return strings.clone("olorua-sim.exe")
	}
	return fmt.aprintf("%s/olorua-sim.exe", exe[:separator])
}

backend_open :: proc(backend : ^Backend, opts : Run_Options) -> bool {
	if strings.has_prefix(opts.backend, "channel") {
		backend.kind = .Channel
		backend.generator = opts.generator
		if opts.sim_exe != "" {
			backend.sim_exe = strings.clone(opts.sim_exe)
		} else {
			backend.sim_exe = default_sim_exe()
		}
		return backend_open_channel(backend, opts)
	}
	backend.kind = .InProc
	return backend_open_inproc(backend, opts)
}

backend_open_inproc :: proc(backend : ^Backend, opts : Run_Options) -> bool {
	framework, framework_ok := sim.load_framework(opts.framework_path)
	if !framework_ok {
		set_error("框架载入失败: %s", sim.get_error())
		return false
	}
	defer sim.destroy_framework(&framework)
	effort, _ := config.reasoning_effort_from_string(opts.reasoning_effort)
	header := sim.Log_Header{
		model = opts.model_name,
		base_url = opts.base_url,
		reasoning_effort = opts.reasoning_effort,
		max_tokens = int(opts.max_tokens),
		tool_round_limit = sim.MAX_TOOL_ROUNDS,
	}
	s := sim.open(&framework, header)
	if !sim.init_inference(&backend.ctx, sim.snapshot_ptr(s), opts.model_name, opts.api_key, opts.base_url, effort, opts.max_tokens) {
		sim.close(s)
		set_error("推理会话初始化失败")
		return false
	}
	sim.bind(s, sim.generate, &backend.ctx)
	backend.engine = s
	backend.max_seq = 0
	return true
}

backend_open_channel :: proc(backend : ^Backend, opts : Run_Options) -> bool {
	generator := opts.generator
	if generator == "" {
		generator = "llm"
	}
	args := make([]string, 2)
	args[0] = "--generator"
	args[1] = generator
	client, started := channel.client_start(backend.sim_exe, args, "")
	delete(args)
	if !started {
		set_error("无法启动推理器: %s", backend.sim_exe)
		return false
	}
	backend.client = client
	hello_raw, hello_ok := channel.client_request(client, "hello", channel.payload_value(channel.Hello_Payload{protocol = channel.PROTOCOL_VERSION, client = "olorua-eval/0.2.0"}), 15000)
	if !hello_ok {
		set_error("信道握手失败")
		return false
	}
	hello_response : struct {
		type : string `json:"type"`,
		payload : Channel_Error_Payload `json:"payload"`,
	}
	json.unmarshal(transmute([]byte)hello_raw, &hello_response)
	delete(hello_raw)
	if hello_response.type != "hello.result" {
		set_error("信道握手被拒绝: %s", hello_response.payload.code)
		return false
	}
	open_payload := channel.Open_Payload{
		framework_path = opts.framework_path,
		run = channel.Run_Params{
			model = opts.model_name,
			base_url = opts.base_url,
			api_key = opts.api_key,
			reasoning_effort = opts.reasoning_effort,
			max_tokens = int(opts.max_tokens),
		},
		header = channel.Header_Params{
			tool_round_limit = sim.MAX_TOOL_ROUNDS,
			temperature = 0,
		},
	}
	open_raw, open_ok := channel.client_request(client, "open", channel.payload_value(open_payload), 60000)
	if !open_ok {
		set_error("信道 open 失败")
		return false
	}
	defer delete(open_raw)
	open_response : struct {
		type : string `json:"type"`,
		payload : struct {
			seq : u64 `json:"seq"`,
			max_seq : u64 `json:"max_seq"`,
			systems : []string `json:"systems"`,
			framework_hash : string `json:"framework_hash"`,
		} `json:"payload"`,
	}
	if json.unmarshal(transmute([]byte)open_raw, &open_response) != nil || open_response.type != "open.result" {
		open_error : Channel_Error_Response
		json.unmarshal(transmute([]byte)open_raw, &open_error)
		set_error("信道 open 被拒绝: %s %s", open_error.payload.code, open_error.payload.message)
		return false
	}
	backend.max_seq = open_response.payload.max_seq
	return true
}

backend_close :: proc(backend : ^Backend) {
	if backend.kind == .Channel {
		if backend.client != nil {
			raw, ok := channel.client_request(backend.client, "close", channel.payload_value(channel.Empty_Payload{}), 5000)
			if ok {
				delete(raw)
			}
			channel.client_stop(backend.client)
			backend.client = nil
		}
		if backend.sim_exe != "" {
			delete(backend.sim_exe)
			backend.sim_exe = ""
		}
		return
	}
	if backend.engine != nil {
		sim.destroy_inference(&backend.ctx)
		sim.close(backend.engine)
		backend.engine = nil
	}
}

backend_state :: proc(backend : ^Backend) -> (sim.Framework, bool) {
	if backend.kind == .InProc {
		if backend.engine == nil {
			return {}, false
		}
		return sim.state(backend.engine), true
	}
	if backend.client == nil {
		return {}, false
	}
	raw, ok := channel.client_request(backend.client, "state", channel.payload_value(channel.State_Payload{view = "full"}), 60000)
	if !ok {
		return {}, false
	}
	defer delete(raw)
	response : struct {
		type : string `json:"type"`,
		payload : struct {
			seq : u64 `json:"seq"`,
			max_seq : u64 `json:"max_seq"`,
			framework : sim.Framework `json:"framework"`,
		} `json:"payload"`,
	}
	if json.unmarshal(transmute([]byte)raw, &response) != nil || response.type != "state.result" {
		return {}, false
	}
	backend.max_seq = response.payload.max_seq
	return response.payload.framework, true
}

backend_step :: proc(backend : ^Backend, req : sim.Step_Request, trace : ^sim.Step_Trace) -> sim.Step_Result {
	if backend.kind == .InProc {
		result := sim.step(backend.engine, req, trace)
		backend.max_seq = sim.max_position(backend.engine)
		return result
	}
	if backend.client == nil {
		return sim.Step_Result{outcome = .Rejected}
	}
	payload := channel.Step_Payload{delta = req.delta, real_time_delta = req.real_time_delta, round = req.round, include = "full"}
	raw, ok := channel.client_request(backend.client, "step", channel.payload_value(payload), 0)
	if !ok {
		return sim.Step_Result{outcome = .Rejected}
	}
	defer delete(raw)
	response : Channel_Step_Response
	if json.unmarshal(transmute([]byte)raw, &response) != nil || response.type != "step.result" {
		return sim.Step_Result{outcome = .Rejected}
	}
	step_payload := response.payload
	systems := make([]sim.System_Trace, len(step_payload.systems))
	for &row, index in step_payload.systems {
		calls : []sim.Tool_Trace
		if len(row.tool_calls) > 0 {
			calls = make([]sim.Tool_Trace, len(row.tool_calls))
			for &call, call_index in row.tool_calls {
				calls[call_index] = sim.Tool_Trace{name = call.name, arguments = call.arguments, result = call.result}
			}
		}
		systems[index] = sim.System_Trace{
			system_id = row.system_id,
			status = trace_status_from_name(row.status),
			http_status = row.http_status,
			error = trace_error_from_name(row.error),
			tool_rounds = row.tool_rounds,
			prompt_tokens = row.prompt_tokens,
			completion_tokens = row.completion_tokens,
			total_tokens = row.total_tokens,
			reasoning_tokens = row.reasoning_tokens,
			elapsed = row.elapsed,
			tool_calls = calls,
			final_content = row.final_content,
			final_reasoning = row.final_reasoning,
		}
	}
	failures := make([]sim.System_Failure, len(step_payload.failures))
	for &row, index in step_payload.failures {
		failures[index] = sim.System_Failure{
			system_id = row.system_id,
			status = trace_status_from_name(row.status),
			http_status = row.http_status,
			error = trace_error_from_name(row.error),
		}
	}
	trace^ = sim.Step_Trace{
		seq = step_payload.seq_before,
		round = step_payload.round,
		ok = step_payload.ok,
		elapsed = step_payload.elapsed,
		systems = systems,
		commands = step_payload.commands,
		failures = failures,
		death = sim.Death{system_id = step_payload.death.system_id, reason = step_payload.death.reason, seq = step_payload.death.seq},
	}
	backend.max_seq = step_payload.seq_after
	return sim.Step_Result{
		outcome = outcome_from_name(step_payload.outcome),
		seq_before = step_payload.seq_before,
		seq_after = step_payload.seq_after,
		death = trace.death,
	}
}

backend_max_seq :: proc(backend : ^Backend) -> u64 {
	if backend.kind == .InProc {
		return sim.max_position(backend.engine)
	}
	return backend.max_seq
}

backend_inject :: proc(backend : ^Backend, seq : u64, system_id : string, description : string, deltas : []sim.Param, round : u64) -> (u64, bool) {
	if backend.kind == .InProc {
		fw := sim.snapshot_ptr(backend.engine)
		index, found := system_index_by_id(fw, system_id)
		if !found {
			return 0, false
		}
		event := sim.SystemEvent{delta_parameters = deltas, event_description = description}
		if sim.inject_event(backend.engine, seq, index, event, round) != .Ok {
			return 0, false
		}
		return sim.position(backend.engine), true
	}
	if backend.client == nil {
		return 0, false
	}
	payload := channel.Inject_Payload{seq = seq, system_id = system_id, description = description, delta_parameters = deltas, round = round}
	raw, ok := channel.client_request(backend.client, "inject", channel.payload_value(payload), 30000)
	if !ok {
		return 0, false
	}
	defer delete(raw)
	response : struct {
		type : string `json:"type"`,
		payload : struct {
			seq : u64 `json:"seq"`,
		} `json:"payload"`,
	}
	if json.unmarshal(transmute([]byte)raw, &response) != nil || response.type != "inject.result" {
		return 0, false
	}
	backend.max_seq = response.payload.seq
	return response.payload.seq, true
}

backend_save :: proc(backend : ^Backend, log_path : string, snapshot_path : string) -> bool {
	if backend.kind == .InProc {
		if log_path != "" && !sim.save_log(backend.engine, log_path) {
			return false
		}
		if snapshot_path != "" && !sim.save_snapshot(backend.engine, snapshot_path) {
			return false
		}
		return true
	}
	if backend.client == nil {
		return false
	}
	payload := channel.Save_Payload{log = log_path, snapshot = snapshot_path}
	raw, ok := channel.client_request(backend.client, "save", channel.payload_value(payload), 60000)
	if !ok {
		return false
	}
	defer delete(raw)
	response : struct {
		type : string `json:"type"`,
	}
	if json.unmarshal(transmute([]byte)raw, &response) != nil {
		return false
	}
	return response.type == "save.result"
}

trace_status_from_name :: proc(name : string) -> sim.Trace_Status {
	switch name {
	case "ok":
		return .Ok
	case "request_failed":
		return .Request_Failed
	case "round_limit":
		return .Round_Limit
	}
	return .Ok
}

trace_error_from_name :: proc(name : string) -> sim.Trace_Error {
	switch name {
	case "none":
		return .None
	case "invalid_format":
		return .Invalid_Format
	case "auth":
		return .Auth
	case "insufficient_balance":
		return .Insufficient_Balance
	case "invalid_parameters":
		return .Invalid_Parameters
	case "rate_limit":
		return .Rate_Limit
	case "server_error":
		return .Server_Error
	case "overloaded":
		return .Overloaded
	}
	return .Unknown
}

outcome_from_name :: proc(name : string) -> sim.Step_Outcome {
	switch name {
	case "committed":
		return .Committed
	case "committed_death":
		return .Committed_Death
	case "rejected":
		return .Rejected
	case "skipped":
		return .Skipped
	}
	return .Rejected
}
