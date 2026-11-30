package engine

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import "../agent"
import "../command"
import "../config"
import "../framework"
import "../history"
import "../inference"

Phase :: enum {
	Idle,
	Running,
	Auto_Running,
}

MAX_TRANSCRIPT_MESSAGES :: 160

System_Snapshot :: struct {
	system_id : string,
	statement : string,
	time_clock : f64,
	parameters : []inference.Param,
	events : []inference.SystemEvent,
	messages : []agent.Message,
}

Snapshot :: struct {
	version : u64,
	phase : Phase,
	round : u64,
	last_ok : bool,
	error : string,
	framework_name : string,
	systems : []System_Snapshot,
	last_round : inference.Round_Report,
}

Command_Kind :: enum {
	Step,
	Start,
}

Command :: struct {
	kind : Command_Kind,
	delta : f64,
	real_time_delta : f64,
}

Runtime :: struct {
	id : u64,
	name : string,
	mutex : sync.Mutex,
	cond : sync.Cond,
	commands : [dynamic]Command,
	shutdown_requested : bool,
	stop_requested : bool,
	busy : bool,
	worker : ^thread.Thread,
	ctx : inference.Context,
	round : u64,
	effort : agent.ReasoningEffort,
	max_tokens : u32,
	snapshot_mutex : sync.Mutex,
	snapshot : Snapshot,
	snapshot_version : u64,
}

runtimes : [dynamic]^Runtime
runtimes_mutex : sync.Mutex
next_runtime_id : u64 = 1
default_runtime : ^Runtime
apply_error : string

Runtime_Info :: struct {
	id : u64,
	name : string,
	phase : Phase,
	round : u64,
	running : bool,
}

copy_runtime_infos :: proc(out : ^[dynamic]Runtime_Info, allocator := context.allocator) {
	sync.mutex_lock(&runtimes_mutex)
	defer sync.mutex_unlock(&runtimes_mutex)

	destroy_runtime_infos(out, allocator)
	for runtime in runtimes {
		info := Runtime_Info{id = runtime.id}
		info.name = strings.clone(runtime.name, allocator)
		sync.mutex_lock(&runtime.snapshot_mutex)
		info.phase = runtime.snapshot.phase
		info.round = runtime.snapshot.round
		sync.mutex_unlock(&runtime.snapshot_mutex)
		sync.mutex_lock(&runtime.mutex)
		info.running = runtime.busy
		sync.mutex_unlock(&runtime.mutex)
		append(out, info)
	}
}

destroy_runtime_infos :: proc(out : ^[dynamic]Runtime_Info, allocator := context.allocator) {
	for &info in out^ {
		delete(info.name, allocator)
	}
	clear(out)
}

runtime_busy :: proc(runtime : ^Runtime) -> bool {
	if runtime == nil {
		return false
	}
	sync.mutex_lock(&runtime.mutex)
	busy := runtime.shutdown_requested || runtime.busy || len(runtime.commands) > 0
	sync.mutex_unlock(&runtime.mutex)
	return busy
}

capture_runtime :: proc(runtime : ^Runtime) -> (framework.Snapshot, bool) {
	if runtime == nil {
		return {}, false
	}
	if runtime_busy(runtime) {
		return {}, false
	}
	return framework.clone_framework(&runtime.ctx.framework), true
}

apply_runtime_command :: proc(runtime : ^Runtime, cmd : ^command.Command) -> bool {
	if runtime == nil || cmd == nil {
		return false
	}
	sync.mutex_lock(&runtime.mutex)
	if runtime.shutdown_requested || runtime.busy || len(runtime.commands) > 0 {
		sync.mutex_unlock(&runtime.mutex)
		return false
	}
	if !command.apply(&runtime.ctx.framework, cmd) {
		sync.mutex_unlock(&runtime.mutex)
		return false
	}
	if cmd.kind == .AddSystem || cmd.kind == .RemoveSystem {
		_ = inference.rebuild_sessions(&runtime.ctx, runtime.effort, runtime.max_tokens)
	}
	round := runtime.round
	history.append_command(&runtime.ctx.log, .User, round, cmd^)
	cmd^ = {}
	sync.mutex_unlock(&runtime.mutex)

	publish_round(runtime, .Idle, true, "")
	return true
}

export_runtime_log :: proc(runtime : ^Runtime, path : string) -> bool {
	if runtime == nil {
		return false
	}
	if runtime_busy(runtime) {
		return false
	}
	return history.save_log(&runtime.ctx.log, path)
}

runtime_snapshot_version :: proc(runtime : ^Runtime) -> u64 {
	if runtime == nil {
		return 0
	}
	return sync.atomic_load(&runtime.snapshot_version)
}

destroy_runtime :: proc(id : u64) -> bool {
	sync.mutex_lock(&runtimes_mutex)
	runtime : ^Runtime
	for candidate, index in runtimes {
		if candidate.id == id {
			runtime = candidate
			ordered_remove(&runtimes, index)
			break
		}
	}
	sync.mutex_unlock(&runtimes_mutex)

	if runtime == nil {
		return false
	}
	if default_runtime == runtime {
		default_runtime = nil
	}
	destroy_runtime_internal(runtime)
	return true
}

init_runtime :: proc() -> bool {
	sync.mutex_lock(&runtimes_mutex)
	for runtime in runtimes {
		destroy_runtime_internal(runtime)
	}
	delete(runtimes)
	runtimes = nil
	next_runtime_id = 1
	default_runtime = nil
	sync.mutex_unlock(&runtimes_mutex)

	delete(apply_error)
	apply_error = ""
	inference.init_tools()
	return true
}

shutdown_runtime :: proc() {
	sync.mutex_lock(&runtimes_mutex)
	for runtime in runtimes {
		destroy_runtime_internal(runtime)
	}
	delete(runtimes)
	runtimes = nil
	default_runtime = nil
	sync.mutex_unlock(&runtimes_mutex)

	inference.deinit_tools()
	delete(apply_error)
	apply_error = ""
}

is_applied :: proc() -> bool {
	return default_runtime != nil
}

get_apply_error :: proc() -> string {
	return apply_error
}

clear_apply_error :: proc() {
	delete(apply_error)
	apply_error = ""
}

set_apply_error :: proc(message : string) {
	delete(apply_error)
	apply_error = strings.clone(message)
}

create_runtime :: proc(fw : ^framework.Framework, run_config : ^config.Run_Config) -> ^Runtime {
	runtime := new(Runtime)
	runtime.snapshot = Snapshot{phase = .Idle}
	runtime.snapshot_version = 1
	runtime.name = strings.clone(fw.name)

	effort, _ := config.reasoning_effort_from_string(run_config.reasoning_effort)
	runtime.effort = effort
	runtime.max_tokens = u32(run_config.max_tokens)
	initialized := inference.init_inference(
		&runtime.ctx,
		fw,
		run_config.model_name,
		run_config.api_key,
		run_config.base_url,
		effort,
		u32(run_config.max_tokens),
	)
	if !initialized {
		delete(runtime.name)
		free(runtime)
		return nil
	}

	runtime.snapshot.framework_name = strings.clone(fw.name)
	runtime.worker = thread.create_and_start_with_data(runtime, runtime_worker)
	if runtime.worker == nil {
		destroy_runtime_internal(runtime)
		return nil
	}

	sync.mutex_lock(&runtimes_mutex)
	runtime.id = next_runtime_id
	next_runtime_id += 1
	append(&runtimes, runtime)
	sync.mutex_unlock(&runtimes_mutex)
	return runtime
}

destroy_runtime_internal :: proc(runtime : ^Runtime) {
	if runtime == nil {
		return
	}

	sync.mutex_lock(&runtime.mutex)
	runtime.shutdown_requested = true
	runtime.stop_requested = true
	sync.cond_broadcast(&runtime.cond)
	sync.mutex_unlock(&runtime.mutex)
	inference.cancel_wait(&runtime.ctx)

	if runtime.worker != nil {
		thread.destroy(runtime.worker)
		runtime.worker = nil
	}

	inference.destroy_inference(&runtime.ctx)

	sync.mutex_lock(&runtime.snapshot_mutex)
	destroy_snapshot_contents(&runtime.snapshot)
	sync.mutex_unlock(&runtime.snapshot_mutex)

	delete(runtime.name)
	delete(runtime.commands)
	free(runtime)
}

find_runtime :: proc(id : u64) -> ^Runtime {
	sync.mutex_lock(&runtimes_mutex)
	defer sync.mutex_unlock(&runtimes_mutex)
	for runtime in runtimes {
		if runtime.id == id {
			return runtime
		}
	}
	return nil
}

runtime_count :: proc() -> int {
	sync.mutex_lock(&runtimes_mutex)
	defer sync.mutex_unlock(&runtimes_mutex)
	return len(runtimes)
}

default_runtime_busy :: proc() -> bool {
	if default_runtime == nil {
		return false
	}
	sync.mutex_lock(&default_runtime.mutex)
	busy := default_runtime.shutdown_requested || default_runtime.busy ||
		len(default_runtime.commands) > 0
	sync.mutex_unlock(&default_runtime.mutex)
	return busy
}

apply_framework :: proc(fw : ^framework.Framework, run_config : ^config.Run_Config) -> bool {
	clear_apply_error()
	if default_runtime_busy() {
		set_apply_error("推理正在进行，无法应用框架")
		return false
	}
	if !framework.validate_framework(fw) {
		set_apply_error(framework.get_error())
		return false
	}
	if !config.validate_config(run_config) {
		set_apply_error(config.get_error())
		return false
	}

	if default_runtime != nil {
		runtime := default_runtime
		default_runtime = nil
		sync.mutex_lock(&runtimes_mutex)
		remove_runtime(runtime)
		sync.mutex_unlock(&runtimes_mutex)
		destroy_runtime_internal(runtime)
	}

	runtime := create_runtime(fw, run_config)
	if runtime == nil {
		set_apply_error("无法创建运行时")
		return false
	}
	default_runtime = runtime
	return true
}

remove_runtime :: proc(runtime : ^Runtime) {
	for candidate, index in runtimes {
		if candidate == runtime {
			ordered_remove(&runtimes, index)
			return
		}
	}
}

capture_runtime_framework :: proc(out : ^framework.Framework) -> bool {
	clear_apply_error()
	if default_runtime == nil {
		set_apply_error("尚未创建运行时")
		return false
	}
	if default_runtime_busy() {
		set_apply_error("推理正在进行，无法读取运行实例")
		return false
	}

	framework.destroy_framework(out)
	out^ = framework.clone_framework(&default_runtime.ctx.framework)
	return true
}

apply_runtime_state :: proc(fw : ^framework.Framework) -> bool {
	clear_apply_error()
	if default_runtime == nil {
		set_apply_error("尚未创建运行时")
		return false
	}
	if default_runtime_busy() {
		set_apply_error("推理正在进行，无法修改运行实例")
		return false
	}
	runtime := default_runtime
	if len(fw.systems) != len(runtime.ctx.framework.systems) {
		set_apply_error("运行实例的系统数量不一致")
		return false
	}
	for &system, index in fw.systems {
		if system.system_id != runtime.ctx.framework.systems[index].system_id {
			set_apply_error(fmt.aprintf("运行实例系统顺序不一致: %s", system.system_id))
			return false
		}
	}

	framework.destroy_framework(&runtime.ctx.framework)
	runtime.ctx.framework = framework.clone_framework(fw)
	if len(runtime.ctx.sessions) != len(fw.systems) {
		set_apply_error("运行实例的会话数量不一致")
		return false
	}

	publish_round(runtime, .Idle, true, "")
	return true
}

request_step :: proc(delta : f64, real_time_delta : f64 = 0.0) {
	if default_runtime == nil {
		return
	}
	request_runtime_step(default_runtime, delta, real_time_delta)
}

request_start :: proc(delta : f64, real_time_delta : f64 = 0.0) {
	if default_runtime == nil {
		return
	}
	request_runtime_start(default_runtime, delta, real_time_delta)
}

request_stop :: proc() {
	if default_runtime == nil {
		return
	}
	request_runtime_stop(default_runtime)
}

request_runtime_step :: proc(runtime : ^Runtime, delta : f64, real_time_delta : f64 = 0.0) {
	sync.mutex_lock(&runtime.mutex)
	defer sync.mutex_unlock(&runtime.mutex)
	if runtime.shutdown_requested {
		return
	}
	append(&runtime.commands, Command{kind = .Step, delta = delta, real_time_delta = real_time_delta})
	sync.cond_signal(&runtime.cond)
}

request_runtime_start :: proc(runtime : ^Runtime, delta : f64, real_time_delta : f64 = 0.0) {
	sync.mutex_lock(&runtime.mutex)
	defer sync.mutex_unlock(&runtime.mutex)
	if runtime.shutdown_requested {
		return
	}
	append(&runtime.commands, Command{kind = .Start, delta = delta, real_time_delta = real_time_delta})
	sync.cond_signal(&runtime.cond)
}

request_runtime_stop :: proc(runtime : ^Runtime) {
	sync.mutex_lock(&runtime.mutex)
	if runtime.busy {
		runtime.stop_requested = true
	}
	sync.mutex_unlock(&runtime.mutex)
	inference.cancel_wait(&runtime.ctx)
}

get_snapshot_version :: proc() -> u64 {
	if default_runtime == nil {
		return 0
	}
	return sync.atomic_load(&default_runtime.snapshot_version)
}

copy_snapshot :: proc(out : ^Snapshot, allocator := context.allocator) {
	if default_runtime == nil {
		return
	}
	copy_runtime_snapshot(default_runtime, out, allocator)
}

copy_runtime_snapshot :: proc(runtime : ^Runtime, out : ^Snapshot, allocator := context.allocator) {
	sync.mutex_lock(&runtime.snapshot_mutex)
	defer sync.mutex_unlock(&runtime.snapshot_mutex)

	snapshot := &runtime.snapshot
	out.version = snapshot.version
	out.phase = snapshot.phase
	out.round = snapshot.round
	out.last_ok = snapshot.last_ok
	delete(out.error, allocator)
	out.error = strings.clone(snapshot.error, allocator)
	delete(out.framework_name, allocator)
	out.framework_name = strings.clone(snapshot.framework_name, allocator)

	for &system in out.systems {
		destroy_system_snapshot(&system, allocator)
	}
	delete(out.systems, allocator)
	out.systems = nil
	if len(snapshot.systems) > 0 {
		out.systems = make([]System_Snapshot, len(snapshot.systems), allocator)
		for &source, index in snapshot.systems {
			target := &out.systems[index]
			target.system_id = strings.clone(source.system_id, allocator)
			target.statement = strings.clone(source.statement, allocator)
			target.time_clock = source.time_clock
			target.parameters = framework.clone_params(source.parameters, allocator)
			target.events = clone_system_events(source.events, allocator)
			target.messages = agent.clone_messages(source.messages, allocator)
		}
	}

	inference.destroy_round_report(&out.last_round, allocator)
	out.last_round = inference.clone_round_report(snapshot.last_round, allocator)
}

destroy_snapshot :: proc(out : ^Snapshot, allocator := context.allocator) {
	if out == nil {
		return
	}
	delete(out.error, allocator)
	delete(out.framework_name, allocator)
	for &system in out.systems {
		destroy_system_snapshot(&system, allocator)
	}
	delete(out.systems, allocator)
	inference.destroy_round_report(&out.last_round, allocator)
	out^ = {}
}

publish_phase :: proc(runtime : ^Runtime, phase : Phase) {
	sync.mutex_lock(&runtime.snapshot_mutex)
	runtime.snapshot.version += 1
	runtime.snapshot.phase = phase
	delete(runtime.snapshot.error)
	runtime.snapshot.error = ""
	sync.atomic_store(&runtime.snapshot_version, runtime.snapshot.version)
	sync.mutex_unlock(&runtime.snapshot_mutex)
}

publish_round :: proc(
	runtime : ^Runtime,
	phase : Phase,
	ok : bool,
	error_message : string,
	report : ^inference.Round_Report = nil,
) {
	sync.mutex_lock(&runtime.snapshot_mutex)
	snapshot := &runtime.snapshot
	snapshot.version += 1
	snapshot.phase = phase
	snapshot.round = runtime.round
	snapshot.last_ok = ok
	delete(snapshot.error)
	snapshot.error = strings.clone(error_message)

	for &system in snapshot.systems {
		destroy_system_snapshot(&system)
	}
	delete(snapshot.systems)
	snapshot.systems = nil
	systems := runtime.ctx.framework.systems
	if len(systems) > 0 {
		snapshot.systems = make([]System_Snapshot, len(systems))
		for &system, index in systems {
			target := &snapshot.systems[index]
			target.system_id = strings.clone(system.system_id)
			target.statement = strings.clone(system.statement)
			target.time_clock = system.time_clock
			target.parameters = framework.clone_params(system.parameters)
			target.events = clone_system_events(system.events)
			if index < len(runtime.ctx.sessions) {
				target.messages = clone_transcript(runtime.ctx.sessions[index].messages[:])
			}
		}
	}
	if report != nil {
		inference.destroy_round_report(&snapshot.last_round)
		snapshot.last_round = report^
		report^ = {}
	}
	sync.atomic_store(&runtime.snapshot_version, snapshot.version)
	sync.mutex_unlock(&runtime.snapshot_mutex)
}

clone_transcript :: proc(messages : []agent.Message) -> []agent.Message {
	if len(messages) == 0 {
		return nil
	}
	start := 0
	if len(messages) > MAX_TRANSCRIPT_MESSAGES {
		start = len(messages) - MAX_TRANSCRIPT_MESSAGES
	}
	return agent.clone_messages(messages[start:])
}

destroy_system_snapshot :: proc(system : ^System_Snapshot, allocator := context.allocator) {
	delete(system.system_id, allocator)
	delete(system.statement, allocator)
	for &param in system.parameters {
		delete(param.param, allocator)
	}
	delete(system.parameters, allocator)
	for &event in system.events {
		delete(event.event_description, allocator)
		for &param in event.delta_parameters {
			delete(param.param, allocator)
		}
		delete(event.delta_parameters, allocator)
	}
	delete(system.events, allocator)
	agent.destroy_messages(system.messages, allocator)
	system^ = {}
}

destroy_snapshot_contents :: proc(snapshot : ^Snapshot) {
	delete(snapshot.error)
	delete(snapshot.framework_name)
	for &system in snapshot.systems {
		destroy_system_snapshot(&system)
	}
	delete(snapshot.systems)
	snapshot.systems = nil
	inference.destroy_round_report(&snapshot.last_round)
}

clone_system_events :: proc(events : []inference.SystemEvent, allocator := context.allocator) -> []inference.SystemEvent {
	if len(events) == 0 {
		return nil
	}
	cloned := make([]inference.SystemEvent, len(events), allocator)
	for &event, index in events {
		cloned[index] = inference.SystemEvent{
			delta_parameters = framework.clone_params(event.delta_parameters, allocator),
			event_description = strings.clone(event.event_description, allocator),
		}
	}
	return cloned
}

run_step :: proc(runtime : ^Runtime, delta : f64, real_time_delta : f64) {
	report : inference.Round_Report
	defer inference.destroy_round_report(&report)
	publish_phase(runtime, .Running)
	runtime.round += 1
	ok := inference.forward_inference(&runtime.ctx, delta, &report, real_time_delta, runtime.round)
	error_message : string
	if !ok {
		error_message = fmt.aprintf("第 %d 轮推理失败", runtime.round)
	}
	defer delete(error_message)
	inference.log_round_summary(runtime.id, runtime.name, runtime.round, &report)
	publish_round(runtime, .Idle, ok, error_message, &report)
}

run_auto :: proc(runtime : ^Runtime, delta : f64, real_time_delta : f64) {
	last_ok := true
	last_error : string
	defer delete(last_error)

	for {
		sync.mutex_lock(&runtime.mutex)
		stop := runtime.stop_requested
		sync.mutex_unlock(&runtime.mutex)
		if stop {
			break
		}

		report : inference.Round_Report
		publish_phase(runtime, .Auto_Running)
		runtime.round += 1
		ok := inference.forward_inference(&runtime.ctx, delta, &report, real_time_delta, runtime.round)
		delete(last_error)
		last_error = ""
		if !ok {
			last_error = fmt.aprintf("第 %d 轮推理失败", runtime.round)
		}
		inference.log_round_summary(runtime.id, runtime.name, runtime.round, &report)
		publish_round(runtime, .Auto_Running, ok, last_error, &report)
		inference.destroy_round_report(&report)
		last_ok = ok
		if !ok {
			break
		}
	}

	sync.mutex_lock(&runtime.mutex)
	runtime.stop_requested = false
	sync.mutex_unlock(&runtime.mutex)
	publish_round(runtime, .Idle, last_ok, last_error)
}

runtime_worker :: proc(data : rawptr) {
	runtime := cast(^Runtime)data
	for {
		sync.mutex_lock(&runtime.mutex)
		for !runtime.shutdown_requested && len(runtime.commands) == 0 {
			sync.cond_wait(&runtime.cond, &runtime.mutex)
		}
		if runtime.shutdown_requested {
			runtime.busy = false
			sync.mutex_unlock(&runtime.mutex)
			return
		}
		command := runtime.commands[0]
		copy(runtime.commands[:], runtime.commands[1:])
		resize(&runtime.commands, len(runtime.commands) - 1)
		runtime.busy = true
		sync.mutex_unlock(&runtime.mutex)

		switch command.kind {
		case .Step:
			run_step(runtime, command.delta, command.real_time_delta)
		case .Start:
			run_auto(runtime, command.delta, command.real_time_delta)
		}

		sync.mutex_lock(&runtime.mutex)
		runtime.busy = false
		runtime.stop_requested = false
		sync.mutex_unlock(&runtime.mutex)
	}
}
