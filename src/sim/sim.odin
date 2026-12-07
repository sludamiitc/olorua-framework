package sim

import "core:strings"
import "core:time"

Status :: enum {
	Ok,
	Out_Of_Range,
	Invalid_Command,
	Replay_Failed,
	Io,
	No_Generator,
}

Step_Request :: struct {
	delta : f64,
	real_time_delta : f64,
	round : u64,
}

Step_Outcome :: enum {
	Committed,
	Committed_Death,
	Rejected,
	Skipped,
}

Step_Result :: struct {
	outcome : Step_Outcome,
	seq_before : u64,
	seq_after : u64,
	death : Death,
}

Generator :: #type proc(snapshot : ^Framework, req : ^Step_Request, ctx : rawptr) -> (commands : []Command, traces : []System_Trace, failures : []System_Failure, ok : bool)

Sim :: struct {
	snapshot : Framework,
	log : Log,
	trace : Trace,
	pos : u64,
	generator : Generator,
	generator_ctx : rawptr,
}

open :: proc(fw : ^Framework, header : Log_Header = Log_Header{}) -> ^Sim {
	s := new(Sim)
	s.snapshot = clone_framework(fw)
	s.log = init_log(fw, header)
	s.pos = 0
	return s
}

close :: proc(s : ^Sim) {
	if s == nil {
		return
	}
	destroy_framework(&s.snapshot)
	destroy_log(&s.log)
	for &step in s.trace.steps {
		destroy_step_trace(&step)
	}
	delete(s.trace.steps)
	free(s)
}

reset :: proc(s : ^Sim, fw : ^Framework) {
	header := clone_header(s.log.header)
	destroy_framework(&s.snapshot)
	destroy_log(&s.log)
	for &step in s.trace.steps {
		destroy_step_trace(&step)
	}
	clear(&s.trace.steps)
	s.snapshot = clone_framework(fw)
	s.log = init_log(fw, header)
	destroy_header(&header)
	s.pos = 0
}

bind :: proc(s : ^Sim, fn : Generator, ctx : rawptr) {
	s.generator = fn
	s.generator_ctx = ctx
}

snapshot_ptr :: proc(s : ^Sim) -> ^Framework {
	return &s.snapshot
}

log_ptr :: proc(s : ^Sim) -> ^Log {
	return &s.log
}

state :: proc(s : ^Sim) -> Framework {
	return clone_framework(&s.snapshot)
}

position :: proc(s : ^Sim) -> u64 {
	return s.pos
}

max_position :: proc(s : ^Sim) -> u64 {
	return u64(len(s.log.records))
}

truncate_tail :: proc(s : ^Sim) {
	if s.pos < u64(len(s.log.records)) {
		for index in int(s.pos) ..< len(s.log.records) {
			destroy_command(&s.log.records[index].command)
		}
		resize(&s.log.records, int(s.pos))
		s.log.next_seq = s.pos
	}
	if s.pos < u64(len(s.trace.steps)) {
		for index in int(s.pos) ..< len(s.trace.steps) {
			destroy_step_trace(&s.trace.steps[index])
		}
		resize(&s.trace.steps, int(s.pos))
	}
}

goto :: proc(s : ^Sim, seq : u64) -> Status {
	if seq > u64(len(s.log.records)) {
		return .Out_Of_Range
	}
	replayed, ok := state_at(&s.log, int(seq))
	if !ok {
		return .Replay_Failed
	}
	destroy_framework(&s.snapshot)
	s.snapshot = replayed
	s.pos = seq
	return .Ok
}

apply :: proc(s : ^Sim, cmd : ^Command, source : Source, round : u64) -> Status {
	if cmd == nil {
		return .Invalid_Command
	}
	truncate_tail(s)
	if !command_apply(&s.snapshot, cmd) {
		return .Invalid_Command
	}
	append_command(&s.log, source, round, cmd^)
	s.pos += 1
	return .Ok
}

inject_event :: proc(s : ^Sim, seq : u64, system_index : i32, event : SystemEvent, round : u64) -> Status {
	if seq > u64(len(s.log.records)) {
		return .Out_Of_Range
	}
	if seq != s.pos {
		status := goto(s, seq)
		if status != .Ok {
			return status
		}
	}
	cmd := Command{
		kind = .InjectEvent,
		system_index = -1,
		target_index = system_index,
		assigned_events = make([]SystemEvent, 1),
	}
	cmd.assigned_events[0] = clone_event(event)
	return apply(s, &cmd, .Test, round)
}

undo :: proc(s : ^Sim) -> Status {
	if s.pos == 0 {
		return .Out_Of_Range
	}
	return goto(s, s.pos - 1)
}

redo :: proc(s : ^Sim) -> Status {
	if s.pos >= u64(len(s.log.records)) {
		return .Out_Of_Range
	}
	return goto(s, s.pos + 1)
}

step :: proc(s : ^Sim, req : Step_Request, out : ^Step_Trace = nil) -> Step_Result {
	before := s.pos
	if s.generator == nil {
		return Step_Result{outcome = .Skipped, seq_before = before, seq_after = before}
	}

	request := req
	truncate_tail(s)
	if req.delta > 0.0 {
		clock := Command{kind = .AdvanceClock, time_clock = req.delta * 60.0}
		if command_apply(&s.snapshot, &clock) {
			append_command(&s.log, .Framework, req.round, clock)
			s.pos += 1
		}
	}
	start := time.tick_now()
	commands, traces, failures, ok := s.generator(&s.snapshot, &request, s.generator_ctx)
	elapsed := time.duration_seconds(time.tick_since(start))

	entry := Step_Trace{
		seq = before,
		round = req.round,
		ok = ok,
		elapsed = elapsed,
		systems = traces,
		failures = failures,
	}
	entry.commands = commands_to_log(&s.snapshot, commands[:])

	if !ok {
		for &cmd in commands {
			destroy_command(&cmd)
		}
		delete(commands)
		if out != nil {
			out^ = entry
		} else {
			destroy_step_trace(&entry)
		}
		return Step_Result{outcome = .Rejected, seq_before = before, seq_after = before}
	}

	truncate_tail(s)
	for &cmd in commands {
		if !command_apply(&s.snapshot, &cmd) {
			destroy_command(&cmd)
			continue
		}
		if cmd.kind == .SetSystemFailure && cmd.failed && cmd.system_index >= 0 && int(cmd.system_index) < len(s.snapshot.systems) {
			target := &s.snapshot.systems[cmd.system_index]
			delete(entry.death.system_id)
			delete(entry.death.reason)
			entry.death = Death{
				system_id = strings.clone(target.system_id),
				reason = strings.clone(target.failure_reason),
				seq = s.pos,
			}
		}
		append_command(&s.log, .Agent, req.round, cmd)
		s.pos += 1
	}
	delete(commands)

	outcome := Step_Outcome.Committed
	if entry.death.system_id != "" {
		outcome = .Committed_Death
	}
	reported := entry.death

	append(&s.trace.steps, clone_step_trace(entry))
	if out != nil {
		out^ = entry
	} else {
		destroy_step_trace(&entry)
	}

	return Step_Result{outcome = outcome, seq_before = before, seq_after = s.pos, death = reported}
}

save_log :: proc(s : ^Sim, path : string) -> bool {
	return save_log_file(&s.log, path)
}

load_log :: proc(s : ^Sim, path : string) -> bool {
	loaded, ok := load_log_file(path)
	if !ok {
		return false
	}
	destroy_log(&s.log)
	s.log = loaded
	replayed, replayed_ok := state_at(&s.log, len(s.log.records))
	if !replayed_ok {
		return false
	}
	destroy_framework(&s.snapshot)
	s.snapshot = replayed
	s.pos = u64(len(s.log.records))
	return true
}

save_snapshot :: proc(s : ^Sim, path : string) -> bool {
	return save_framework(&s.snapshot, path)
}