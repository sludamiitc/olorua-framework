package channel

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "../config"
import "../sim"

Server :: struct {
	episode : ^sim.Sim,
	ctx : sim.Context,
	opened : bool,
	generator : string,
	write_mutex : sync.Mutex,
	queue_mutex : sync.Mutex,
	queue_cond : sync.Cond,
	queue : [dynamic][]byte,
	shutdown : bool,
	progress_id : u64,
	worker : ^thread.Thread,
	default_run : Run_Params,
}

server_init :: proc(server : ^Server, generator : string) -> bool {
	server.generator = generator
	server.worker = thread.create_and_start_with_data(server, server_worker)
	return server.worker != nil
}

serve :: proc(server : ^Server) {
	reader := Line_Reader{}
	for {
		line, ok := read_line(&reader)
		if !ok {
			break
		}
		head : Head
		if json.unmarshal(line, &head) != nil {
			write_error(&server.write_mutex, 0, "bad_json", "line is not valid JSON")
			delete(line)
			continue
		}
		if head.v != PROTOCOL_VERSION {
			write_error(&server.write_mutex, head.id, "version_mismatch", "unsupported protocol version")
			delete(line)
			continue
		}
		switch head.type {
		case "ping":
			write_envelope(&server.write_mutex, head.id, "pong", to_value(Empty_Payload{}))
			delete(line)
		case "cancel":
			handle_cancel(server, line, head.id)
			delete(line)
		case:
			sync.mutex_lock(&server.queue_mutex)
			append(&server.queue, line)
			sync.cond_signal(&server.queue_cond)
			sync.mutex_unlock(&server.queue_mutex)
		}
	}
	sync.mutex_lock(&server.queue_mutex)
	server.shutdown = true
	sync.cond_signal(&server.queue_cond)
	sync.mutex_unlock(&server.queue_mutex)
	if server.worker != nil {
		thread.destroy(server.worker)
		server.worker = nil
	}
}

server_worker :: proc(data : rawptr) {
	server := cast(^Server)data
	for {
		sync.mutex_lock(&server.queue_mutex)
		for len(server.queue) == 0 && !server.shutdown {
			sync.cond_wait(&server.queue_cond, &server.queue_mutex)
		}
		if len(server.queue) == 0 && server.shutdown {
			sync.mutex_unlock(&server.queue_mutex)
			return
		}
		line := server.queue[0]
		copy(server.queue[:], server.queue[1:])
		resize(&server.queue, len(server.queue) - 1)
		sync.mutex_unlock(&server.queue_mutex)
		dispatch(server, line)
		delete(line)
	}
}

dispatch :: proc(server : ^Server, line : []byte) {
	head : Head
	if json.unmarshal(line, &head) != nil {
		write_error(&server.write_mutex, 0, "bad_json", "line is not valid JSON")
		return
	}
	switch head.type {
	case "hello":
		handle_hello(server, line, head.id)
	case "open":
		handle_open(server, line, head.id)
	case "step":
		handle_step(server, line, head.id)
	case "inject":
		handle_inject(server, line, head.id)
	case "state":
		handle_state(server, line, head.id)
	case "goto":
		handle_goto(server, line, head.id)
	case "undo":
		handle_undo_redo(server, head.id, false)
	case "redo":
		handle_undo_redo(server, head.id, true)
	case "save":
		handle_save(server, line, head.id)
	case "close":
		handle_close(server, head.id)
	case "ping":
		write_envelope(&server.write_mutex, head.id, "pong", to_value(Empty_Payload{}))
	case:
		write_error(&server.write_mutex, head.id, "unknown_type", head.type)
	}
}

handle_hello :: proc(server : ^Server, line : []byte, id : u64) {
	message : struct {
		payload : Hello_Payload `json:"payload"`,
	}
	if json.unmarshal(line, &message) == nil && message.payload.protocol != 0 && message.payload.protocol != PROTOCOL_VERSION {
		write_error(&server.write_mutex, id, "version_mismatch", "client protocol unsupported")
		return
	}
	capabilities := make([]string, 4)
	capabilities[0] = "progress"
	capabilities[1] = "cancel"
	capabilities[2] = "goto"
	capabilities[3] = "inject"
	write_envelope(&server.write_mutex, id, "hello.result", to_value(Hello_Result{
		protocol = PROTOCOL_VERSION,
		server = "olorua-sim/0.2.0",
		build = "dev-2026-07",
		capabilities = capabilities,
	}))
	delete(capabilities)
}

handle_open :: proc(server : ^Server, line : []byte, id : u64) {
	message : Open_Message
	if json.unmarshal(line, &message) != nil {
		write_error(&server.write_mutex, id, "invalid_arg", "invalid open payload")
		return
	}
	if server.opened {
		write_error(&server.write_mutex, id, "already_open", "episode already open")
		return
	}
	payload := message.payload
	framework : sim.Framework
	loaded_from_path := false
	if payload.framework_path != "" {
		loaded, loaded_ok := sim.load_framework(payload.framework_path)
		if !loaded_ok {
			write_error(&server.write_mutex, id, "invalid_arg", sim.get_error())
			return
		}
		framework = loaded
		loaded_from_path = true
	} else {
		framework = payload.framework
	}
	if len(framework.systems) == 0 {
		write_error(&server.write_mutex, id, "invalid_arg", "framework missing")
		return
	}
	if !sim.validate_framework(&framework) {
		write_error(&server.write_mutex, id, "invalid_arg", sim.get_error())
		sim.destroy_framework(&framework)
		return
	}
	run := payload.run
	if run.model == "" { run.model = server.default_run.model }
	if run.base_url == "" { run.base_url = server.default_run.base_url }
	if run.api_key == "" { run.api_key = server.default_run.api_key }
	if run.reasoning_effort == "" { run.reasoning_effort = server.default_run.reasoning_effort }
	if run.max_tokens <= 0 { run.max_tokens = server.default_run.max_tokens }
	if run.reasoning_effort == "" { run.reasoning_effort = "high" }
	if run.max_tokens <= 0 { run.max_tokens = 8192 }
	header := sim.Log_Header{
		model = run.model,
		base_url = run.base_url,
		reasoning_effort = run.reasoning_effort,
		max_tokens = run.max_tokens,
		temperature = payload.header.temperature,
		tool_round_limit = payload.header.tool_round_limit,
	}
	if header.tool_round_limit <= 0 {
		header.tool_round_limit = sim.MAX_TOOL_ROUNDS
	}
	hash := sim.framework_hash(&framework)
	server.episode = sim.open(&framework, header)
	sim.destroy_framework(&framework)
	if server.generator == "scripted" {
		sim.bind(server.episode, scripted_generate, &server.ctx)
	} else {
		effort, _ := config.reasoning_effort_from_string(run.reasoning_effort)
		if !sim.init_inference(&server.ctx, sim.snapshot_ptr(server.episode), run.model, run.api_key, run.base_url, effort, u32(header.max_tokens)) {
			write_error(&server.write_mutex, id, "invalid_arg", "inference init failed")
			sim.close(server.episode)
			server.episode = nil
			return
		}
		sim.bind(server.episode, sim.generate, &server.ctx)
	}
	server.ctx.progress_sink = progress_sink
	server.ctx.progress_user = server
	server.opened = true
	state := sim.snapshot_ptr(server.episode)
	systems := make([]string, len(state.systems))
	for &system, index in state.systems {
		systems[index] = system.system_id
	}
	write_envelope(&server.write_mutex, id, "open.result", to_value(Open_Result{
		seq = sim.position(server.episode),
		max_seq = sim.max_position(server.episode),
		systems = systems,
		framework_hash = fmt_u64(hash),
	}))
	delete(systems)
}

fmt_u64 :: proc(value : u64) -> string {
	buffer : [32]byte
	index := len(buffer)
	v := value
	if v == 0 {
		index -= 1
		buffer[index] = '0'
	}
	for v > 0 {
		index -= 1
		buffer[index] = byte('0' + v % 10)
		v /= 10
	}
	return strings.clone(string(buffer[index:]))
}

progress_sink :: proc(user : rawptr, system_id : string, index : int, total : int, elapsed : f64) {
	server := cast(^Server)user
	write_progress(server, Progress_Payload{
		id = server.progress_id,
		phase = "system",
		system_id = system_id,
		index = index,
		total = total,
		elapsed = elapsed,
	})
}

write_progress :: proc(server : ^Server, payload : Progress_Payload) {
	write_envelope(&server.write_mutex, 0, "step.progress", to_value(payload))
}

handle_step :: proc(server : ^Server, line : []byte, id : u64) {
	message : Step_Message
	if json.unmarshal(line, &message) != nil {
		write_error(&server.write_mutex, id, "invalid_arg", "invalid step payload")
		return
	}
	if !server.opened {
		write_error(&server.write_mutex, id, "no_episode", "open first")
		return
	}
	payload := message.payload
	include := payload.include
	if include == "" { include = "trace" }
	seq_before := sim.position(server.episode)
	write_progress(server, Progress_Payload{id = id, phase = "started", round = payload.round, seq_before = seq_before})
	server.progress_id = id
	trace : sim.Step_Trace
	result := sim.step(server.episode, sim.Step_Request{delta = payload.delta, real_time_delta = payload.real_time_delta, round = payload.round}, &trace)
	systems_value : json.Value
	if include == "summary" {
		rows := make([]System_Summary_Row, len(trace.systems))
		for &system, index in trace.systems {
			rows[index] = System_Summary_Row{
				system_id = system.system_id,
				status = trace_status_name(system.status),
				tool_rounds = system.tool_rounds,
				elapsed = system.elapsed,
			}
		}
		systems_value = to_value(rows)
		delete(rows)
	} else {
		rows := make([]System_Row, len(trace.systems))
		for &system, index in trace.systems {
			row := System_Row{
				system_id = system.system_id,
				status = trace_status_name(system.status),
				tool_rounds = system.tool_rounds,
				elapsed = system.elapsed,
				http_status = system.http_status,
				error = trace_error_name(system.error),
				prompt_tokens = system.prompt_tokens,
				completion_tokens = system.completion_tokens,
				total_tokens = system.total_tokens,
				reasoning_tokens = system.reasoning_tokens,
			}
			if include == "full" {
				calls := make([]Tool_Call_Row, len(system.tool_calls))
				for &call, call_index in system.tool_calls {
					calls[call_index] = Tool_Call_Row{name = call.name, arguments = call.arguments, result = call.result}
				}
				row.tool_calls = calls
				row.final_content = system.final_content
				row.final_reasoning = system.final_reasoning
			}
			rows[index] = row
		}
		systems_value = to_value(rows)
		for &row in rows {
			delete(row.tool_calls)
		}
		delete(rows)
	}
	failures := make([]Failure_Row, len(trace.failures))
	for &failure, index in trace.failures {
		failures[index] = Failure_Row{
			system_id = failure.system_id,
			status = trace_status_name(failure.status),
			http_status = failure.http_status,
			error = trace_error_name(failure.error),
		}
	}
	result_payload := Step_Result_Payload{
		outcome = outcome_name(result.outcome),
		seq_before = result.seq_before,
		seq_after = result.seq_after,
		death = Death_Row{system_id = trace.death.system_id, reason = trace.death.reason, seq = trace.death.seq},
		round = payload.round,
		ok = trace.ok,
		elapsed = trace.elapsed,
		systems = systems_value,
		commands = trace.commands,
		failures = failures,
	}
	write_envelope(&server.write_mutex, id, "step.result", to_value(result_payload))
	json.destroy_value(systems_value)
	write_progress(server, Progress_Payload{id = id, phase = "committed", seq_after = result.seq_after})
	delete(failures)
	sim.destroy_step_trace(&trace)
}

handle_inject :: proc(server : ^Server, line : []byte, id : u64) {
	message : Inject_Message
	if json.unmarshal(line, &message) != nil {
		write_error(&server.write_mutex, id, "invalid_arg", "invalid inject payload")
		return
	}
	if !server.opened {
		write_error(&server.write_mutex, id, "no_episode", "open first")
		return
	}
	payload := message.payload
	framework := sim.snapshot_ptr(server.episode)
	target := -1
	for &system, index in framework.systems {
		if system.system_id == payload.system_id {
			target = index
			break
		}
	}
	if target < 0 {
		write_error(&server.write_mutex, id, "invalid_arg", "unknown system_id")
		return
	}
	if payload.seq > sim.max_position(server.episode) {
		write_error(&server.write_mutex, id, "out_of_range", "seq beyond max_seq")
		return
	}
	event := sim.SystemEvent{
		delta_parameters = payload.delta_parameters,
		event_description = payload.description,
	}
	status := sim.inject_event(server.episode, payload.seq, i32(target), event, payload.round)
	if status != .Ok {
		code := "internal"
		if status == .Out_Of_Range { code = "out_of_range" }
		if status == .Replay_Failed { code = "replay_failed" }
		write_error(&server.write_mutex, id, code, "inject failed")
		return
	}
	write_envelope(&server.write_mutex, id, "inject.result", to_value(Inject_Result{seq = sim.position(server.episode)}))
}

handle_state :: proc(server : ^Server, line : []byte, id : u64) {
	message : State_Message
	if json.unmarshal(line, &message) != nil {
		write_error(&server.write_mutex, id, "invalid_arg", "invalid state payload")
		return
	}
	if !server.opened {
		write_error(&server.write_mutex, id, "no_episode", "open first")
		return
	}
	view := message.payload.view
	if view == "" { view = "summary" }
	framework := sim.state(server.episode)
	defer sim.destroy_framework(&framework)
	if view == "full" {
		write_envelope(&server.write_mutex, id, "state.result", to_value(State_Result_Full{
			seq = sim.position(server.episode),
			max_seq = sim.max_position(server.episode),
			framework = framework,
		}))
		return
	}
	systems := make([]State_System, len(framework.systems))
	for &system, index in framework.systems {
		systems[index] = State_System{
			system_id = system.system_id,
			time_clock = system.time_clock,
			statement = system.statement,
			failed = system.failed,
			failure_reason = system.failure_reason,
			parameters = system.parameters,
		}
	}
	summary := State_Framework{
		name = framework.name,
		framework_param = framework.framework_param,
		environment = framework.environment,
		systems = systems,
	}
	write_envelope(&server.write_mutex, id, "state.result", to_value(State_Result{
		seq = sim.position(server.episode),
		max_seq = sim.max_position(server.episode),
		framework = summary,
	}))
	delete(systems)
}

handle_goto :: proc(server : ^Server, line : []byte, id : u64) {
	message : Goto_Message
	if json.unmarshal(line, &message) != nil {
		write_error(&server.write_mutex, id, "invalid_arg", "invalid goto payload")
		return
	}
	if !server.opened {
		write_error(&server.write_mutex, id, "no_episode", "open first")
		return
	}
	status := sim.goto(server.episode, message.payload.seq)
	if status != .Ok {
		code := "replay_failed"
		if status == .Out_Of_Range { code = "out_of_range" }
		write_error(&server.write_mutex, id, code, "goto failed")
		return
	}
	write_envelope(&server.write_mutex, id, "goto.result", to_value(Goto_Result{
		seq = sim.position(server.episode),
		max_seq = sim.max_position(server.episode),
	}))
}

handle_undo_redo :: proc(server : ^Server, id : u64, redo : bool) {
	if !server.opened {
		write_error(&server.write_mutex, id, "no_episode", "open first")
		return
	}
	status : sim.Status
	if redo {
		status = sim.redo(server.episode)
	} else {
		status = sim.undo(server.episode)
	}
	if status != .Ok {
		write_error(&server.write_mutex, id, "out_of_range", "undo/redo failed")
		return
	}
	write_envelope(&server.write_mutex, id, "goto.result", to_value(Goto_Result{
		seq = sim.position(server.episode),
		max_seq = sim.max_position(server.episode),
	}))
}

handle_save :: proc(server : ^Server, line : []byte, id : u64) {
	message : Save_Message
	if json.unmarshal(line, &message) != nil {
		write_error(&server.write_mutex, id, "invalid_arg", "invalid save payload")
		return
	}
	if !server.opened {
		write_error(&server.write_mutex, id, "no_episode", "open first")
		return
	}
	payload := message.payload
	log_bytes : i64 = 0
	snapshot_bytes : i64 = 0
	if payload.log != "" {
		if !sim.save_log(server.episode, payload.log) {
			write_error(&server.write_mutex, id, "io", sim.get_log_error())
			return
		}
		info, stat_error := os.stat(payload.log, context.allocator)
		if stat_error == nil {
			log_bytes = info.size
		}
	}
	if payload.snapshot != "" {
		if !sim.save_snapshot(server.episode, payload.snapshot) {
			write_error(&server.write_mutex, id, "io", sim.get_error())
			return
		}
		info, stat_error := os.stat(payload.snapshot, context.allocator)
		if stat_error == nil {
			snapshot_bytes = info.size
		}
	}
	write_envelope(&server.write_mutex, id, "save.result", to_value(Save_Result{log_bytes = log_bytes, snapshot_bytes = snapshot_bytes}))
}

handle_close :: proc(server : ^Server, id : u64) {
	write_envelope(&server.write_mutex, id, "close.result", to_value(Empty_Payload{}))
	os.flush(os.stdout)
	os.exit(0)
}

handle_cancel :: proc(server : ^Server, line : []byte, id : u64) {
	message : Cancel_Message
	if json.unmarshal(line, &message) != nil {
		write_error(&server.write_mutex, id, "invalid_arg", "invalid cancel payload")
		return
	}
	sim.cancel_wait(&server.ctx)
	write_envelope(&server.write_mutex, id, "cancel.result", to_value(Cancel_Result{cancelled = message.payload.id}))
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

trace_error_name :: proc(error : sim.Trace_Error) -> string {
	switch error {
	case .None:
		return "none"
	case .Invalid_Format:
		return "invalid_format"
	case .Auth:
		return "auth"
	case .Insufficient_Balance:
		return "insufficient_balance"
	case .Invalid_Parameters:
		return "invalid_parameters"
	case .Rate_Limit:
		return "rate_limit"
	case .Server_Error:
		return "server_error"
	case .Overloaded:
		return "overloaded"
	case .Unknown:
		return "unknown"
	}
	return "unknown"
}

outcome_name :: proc(outcome : sim.Step_Outcome) -> string {
	switch outcome {
	case .Committed:
		return "committed"
	case .Committed_Death:
		return "committed_death"
	case .Rejected:
		return "rejected"
	case .Skipped:
		return "skipped"
	}
	return "unknown"
}

scripted_generate :: proc(snapshot : ^sim.Framework, req : ^sim.Step_Request, raw : rawptr) -> (commands : []sim.Command, traces : []sim.System_Trace, failures : []sim.System_Failure, ok : bool) {
	ctx := cast(^sim.Context)raw
	if ctx != nil {
		sync.atomic_store(&ctx.wait_cancelled, i32(0))
		if req.real_time_delta > 0 {
			elapsed : f64 = 0
			for elapsed < req.real_time_delta {
				if sync.atomic_load(&ctx.wait_cancelled) != 0 {
					return nil, nil, nil, false
				}
				time.sleep(10 * time.Millisecond)
				elapsed += 0.01
			}
		}
	}
	count := len(snapshot.systems)
	commands = make([]sim.Command, count)
	traces = make([]sim.System_Trace, count)
	for &system, index in snapshot.systems {
		params := make([]sim.Param, 1)
		params[0] = sim.Param{param = strings.clone("tick"), value = f64(req.round)}
		commands[index] = sim.Command{kind = .AddParam, system_index = i32(index), params = params}
		traces[index] = sim.System_Trace{
			system_id = strings.clone(system.system_id),
			status = .Ok,
			tool_rounds = 1,
			elapsed = 0.01,
		}
		if ctx != nil && ctx.progress_sink != nil {
			ctx.progress_sink(ctx.progress_user, system.system_id, index, count, 0.01)
		}
	}
	return commands, traces, nil, true
}
