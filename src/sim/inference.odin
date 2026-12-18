package sim
import "../agent"
import "core:encoding/json"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

SystemState :: struct {
	system_id : string `json:"system_id"`,
	framework_param : FrameworkParameter `json:"framework_param"`,
	time_clock : f64 `json:"time_clock"`,
	parameters : []Param `json:"parameters"`,
	statement : string `json:"statement"`,
	events : []SystemEvent `json:"events"`,
}

Model_Framework_Parameter :: struct {
	time_delta : f64 `json:"time_delta"`,
}

Model_System_State :: struct {
	system_id : string `json:"system_id"`,
	framework_param : Model_Framework_Parameter `json:"framework_param"`,
	environment : Environment `json:"environment"`,
	time_clock : f64 `json:"time_clock"`,
	parameters : []Param `json:"parameters"`,
	statement : string `json:"statement"`,
	events : []SystemEvent `json:"events"`,
}

Context :: struct {
	sessions : [dynamic]agent.Session,
	agent_config : agent.Agent,
	wait_cancelled : i32,
	progress_sink : proc(user : rawptr, system_id : string, index : int, total : int, elapsed : f64),
	progress_user : rawptr,
}


System_Work :: struct {
	snapshot : ^Framework,
	ctx : ^Context,
	index : i32,
	result : Run_Result,
	commands : [dynamic]Command,
	trace : System_Trace,
}

init_inference :: proc(
	ctx : ^Context,
	fw : ^Framework,
	model : string,
	api_key : string,
	base_url : string,
	effort : agent.ReasoningEffort,
	max_tokens : u32,
) -> bool {
	ctx^ = Context{}
	ctx.agent_config = agent.init_agent(model, api_key, base_url)

	for &system in fw.systems {
		session, session_ok := agent.init_session(&ctx.agent_config, effort, max_tokens)
		if !session_ok {
			destroy_inference(ctx)
			return false
		}
		session.tools = tool_defs
		append(&ctx.sessions, session)
	}
	return true
}

rebuild_sessions :: proc(ctx : ^Context, fw : ^Framework, effort : agent.ReasoningEffort, max_tokens : u32) -> bool {
	for &session in ctx.sessions {
		agent.destroy_session(&session)
	}
	delete(ctx.sessions)
	ctx.sessions = nil

	for &system in fw.systems {
		session, session_ok := agent.init_session(&ctx.agent_config, effort, max_tokens)
		if !session_ok {
			return false
		}
		session.tools = tool_defs
		append(&ctx.sessions, session)
	}
	return true
}

prepare_session_messages :: proc(fw : ^Framework, ctx : ^Context, system_index : i32) {
	session := &ctx.sessions[system_index]
	system := &fw.systems[system_index]

	for &message in session.messages {
		agent.destroy_message(&message)
	}
	clear(&session.messages)

	system_message := agent.Message{
		role = strings.clone("system"),
		content = strings.clone(system.rule),
	}
	state_message := agent.Message{
		role = strings.clone("user"),
		content = model_state_json(fw, system),
	}
	append(&session.messages, system_message, state_message)
}

model_state_json :: proc(fw : ^Framework, system : ^System) -> string {
	model_state := Model_System_State{
		system_id = system.system_id,
		framework_param = Model_Framework_Parameter{
			time_delta = fw.framework_param.time_delta,
		},
		environment = fw.environment,
		time_clock = system.time_clock,
		parameters = system.parameters,
		statement = system.statement,
		events = system.events,
	}
	state_data, state_error := json.marshal(model_state)
	assert(state_error == nil)
	result := strings.clone_from_bytes(state_data)
	delete(state_data)
	return result
}

WAIT_SLICE_SECONDS :: 0.01

cancel_wait :: proc(ctx : ^Context) {
	sync.atomic_store(&ctx.wait_cancelled, i32(1))
}

wait_round_remainder :: proc(ctx : ^Context, start : time.Tick, real_time_delta : f64) -> f64 {
	if real_time_delta <= 0.0 {
		return 0.0
	}
	elapsed := time.duration_seconds(time.tick_since(start))
	if elapsed >= real_time_delta {
		return 0.0
	}
	for {
		if sync.atomic_load(&ctx.wait_cancelled) != 0 {
			break
		}
		remaining := real_time_delta - time.duration_seconds(time.tick_since(start))
		if remaining <= 0.0 {
			break
		}
		slice := min(remaining, WAIT_SLICE_SECONDS)
		time.sleep(time.Duration(slice * f64(time.Second)))
	}
	return time.duration_seconds(time.tick_since(start)) - elapsed
}

generate :: proc(snapshot : ^Framework, req : ^Step_Request, raw : rawptr) -> (commands : []Command, traces : []System_Trace, failures : []System_Failure, ok : bool) {
	start := time.tick_now()
	ctx := cast(^Context)raw
	if ctx == nil {
		return nil, nil, nil, false
	}
	sync.atomic_store(&ctx.wait_cancelled, i32(0))
	snapshot.framework_param.time_delta = req.delta
	snapshot.framework_param.real_time_delta = req.real_time_delta

	works := make([]System_Work, len(ctx.sessions))
	defer delete(works)
	threads := make([]^thread.Thread, len(ctx.sessions))
	defer delete(threads)

	for &work, index in works {
		work.snapshot = snapshot
		work.ctx = ctx
		work.index = i32(index)
		work.result = Run_Result{status = .Ok}
		threads[index] = thread.create_and_start_with_data(&work, system_worker)
		if threads[index] == nil {
			system_worker(&work)
		}
	}

	for worker_thread, index in threads {
		if worker_thread != nil {
			thread.destroy(worker_thread)
		}
		if ctx.progress_sink != nil {
			ctx.progress_sink(ctx.progress_user, snapshot.systems[index].system_id, index, len(threads), works[index].trace.elapsed)
		}
	}

	round_commands := make([dynamic]Command)
	all_ok := true
	failure_count := 0
	for &work in works {
		if work.result.status != .Ok {
			all_ok = false
			failure_count += 1
		}
		for &round_command in work.commands {
			append(&round_commands, round_command)
		}
		delete(work.commands)
		work.commands = nil
	}

	if all_ok {
		_ = wait_round_remainder(ctx, start, req.real_time_delta)
	}

	traces = make([]System_Trace, len(works))
	for &work, index in works {
		traces[index] = work.trace
		work.trace = {}
	}

	if failure_count > 0 {
		failures = make([]System_Failure, failure_count)
		position := 0
		for &work in works {
			if work.result.status == .Ok {
				continue
			}
			failures[position] = System_Failure{
				system_id = strings.clone(snapshot.systems[work.index].system_id),
				status = trace_status_of(work.result.status),
				http_status = work.result.http_status,
				error = trace_error_of(work.result.api_kind),
			}
			position += 1
		}
	}

	if !all_ok {
		for &round_command in round_commands {
			destroy_command(&round_command)
		}
		delete(round_commands)
		return nil, traces, failures, false
	}
	return round_commands[:], traces, failures, true
}
system_worker :: proc(data : rawptr) {
	work := cast(^System_Work)data
	work.commands = make([dynamic]Command)
	prepare_session_messages(work.snapshot, work.ctx, work.index)
	work.result = run_tool_loop(work.snapshot, work.ctx, work.index, &work.commands, MAX_TOOL_ROUNDS, &work.trace)
}