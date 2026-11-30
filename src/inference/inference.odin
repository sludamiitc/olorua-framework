package inference

import "../agent"
import "../command"
import "../framework"
import "../history"
import "../model"
import "core:encoding/json"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

Param :: model.Param
SystemEvent :: model.SystemEvent
FrameworkParameter :: model.FrameworkParameter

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
	time_clock : f64 `json:"time_clock"`,
	parameters : []Param `json:"parameters"`,
	statement : string `json:"statement"`,
	events : []SystemEvent `json:"events"`,
}

Context :: struct {
	framework : framework.Framework,
	sessions : [dynamic]agent.Session,
	log : history.Log,
	agent_config : agent.Agent,
	wait_cancelled : i32,
}

System_Work :: struct {
	ctx : ^Context,
	index : i32,
	result : Run_Result,
	commands : [dynamic]command.Command,
	trace : System_Trace,
}

init_inference :: proc(
	ctx : ^Context,
	fw : ^framework.Framework,
	model : string,
	api_key : string,
	base_url : string,
	effort : agent.ReasoningEffort,
	max_tokens : u32,
) -> bool {
	ctx^ = Context{}
	ctx.framework = framework.clone_framework(fw)
	ctx.agent_config = agent.init_agent(model, api_key, base_url)

	for &system in ctx.framework.systems {
		session, session_ok := agent.init_session(&ctx.agent_config, effort, max_tokens)
		if !session_ok {
			destroy_inference(ctx)
			return false
		}
		session.tools = tool_defs
		append(&ctx.sessions, session)
	}

	ctx.log = history.init_log(&ctx.framework)
	return true
}

rebuild_sessions :: proc(ctx : ^Context, effort : agent.ReasoningEffort, max_tokens : u32) -> bool {
	for &session in ctx.sessions {
		agent.destroy_session(&session)
	}
	delete(ctx.sessions)
	ctx.sessions = nil

	for &system in ctx.framework.systems {
		session, session_ok := agent.init_session(&ctx.agent_config, effort, max_tokens)
		if !session_ok {
			return false
		}
		session.tools = tool_defs
		append(&ctx.sessions, session)
	}
	return true
}

prepare_session_messages :: proc(ctx : ^Context, system_index : i32) {
	session := &ctx.sessions[system_index]
	system := &ctx.framework.systems[system_index]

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
		content = model_state_json(ctx, system),
	}
	append(&session.messages, system_message, state_message)
}

model_state_json :: proc(ctx : ^Context, system : ^framework.System) -> string {
	model_state := Model_System_State{
		system_id = system.system_id,
		framework_param = Model_Framework_Parameter{
			time_delta = ctx.framework.framework_param.time_delta,
		},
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

forward_inference :: proc(
	ctx : ^Context,
	delta : f64,
	report : ^Round_Report = nil,
	real_time_delta : f64 = 0.0,
	round : u64 = 0,
) -> bool {
	start := time.tick_now()
	sync.atomic_store(&ctx.wait_cancelled, i32(0))
	ctx.framework.framework_param.time_delta = delta
	ctx.framework.framework_param.real_time_delta = real_time_delta

	works := make([]System_Work, len(ctx.sessions))
	defer delete(works)
	threads := make([]^thread.Thread, len(ctx.sessions))
	defer delete(threads)

	for &work, index in works {
		work.ctx = ctx
		work.index = i32(index)
		work.result = Run_Result{status = .Ok}
		threads[index] = thread.create_and_start_with_data(&work, system_worker)
		if threads[index] == nil {
			system_worker(&work)
		}
	}

	for worker_thread in threads {
		if worker_thread != nil {
			thread.destroy(worker_thread)
		}
	}

	round_commands : [dynamic]command.Command
	defer delete(round_commands)

	all_ok := true
	for &work in works {
		if work.result.status != .Ok {
			all_ok = false
		}
		for &round_command in work.commands {
			append(&round_commands, round_command)
		}
		delete(work.commands)
		work.commands = nil
	}

	if report != nil {
		report.commands = commands_to_log(ctx, round_commands[:])
	}

	if all_ok {
		for &round_command in round_commands {
			if !command.apply(&ctx.framework, &round_command) {
				command.destroy_command(&round_command)
				continue
			}
			history.append_command(&ctx.log, .Agent, round, round_command)
		}
		clear(&round_commands)
	}

	waited : f64
	if all_ok {
		waited = wait_round_remainder(ctx, start, real_time_delta)
	}

	if report != nil {
		report.systems = make([]System_Trace, len(works))
		for &work, index in works {
			report.systems[index] = work.trace
			work.trace = {}
		}
		report.ok = all_ok
		report.elapsed = time.duration_seconds(time.tick_since(start)) - waited
		report.wait_elapsed = waited
		report.round = round
	}

	for &round_command in round_commands {
		command.destroy_command(&round_command)
	}

	return all_ok

	system_worker :: proc(data : rawptr) {
		work := cast(^System_Work)data
		work.commands = make([dynamic]command.Command)
		prepare_session_messages(work.ctx, work.index)
		work.result = run_tool_loop(work.ctx, work.index, &work.commands, MAX_TOOL_ROUNDS, &work.trace)
	}
}
