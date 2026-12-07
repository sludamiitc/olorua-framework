package eval

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "../agent"
import "../config"
import "../sim"

Run_Options :: struct {
	framework_path : string,
	task_path : string,
	out_dir : string,
	api_key : string,
	base_url : string,
	model_name : string,
	reasoning_effort : string,
	max_tokens : u32,
	max_rounds : int,
	delta : f64,
}

Run_Result :: struct {
	report_path : string,
	end_reason : string,
	rounds : int,
}

System_View :: struct {
	system_id : string `json:"system_id"`,
	statement : string `json:"statement"`,
	time_clock : f64 `json:"time_clock"`,
	parameters : []sim.Param `json:"parameters"`,
	events : []sim.SystemEvent `json:"events"`,
	failed : bool `json:"failed"`,
	failure_reason : string `json:"failure_reason,omitempty"`,
}

Round_View :: struct {
	round : u64 `json:"round"`,
	ok : bool `json:"ok"`,
	elapsed : f64 `json:"elapsed"`,
	systems : []System_View `json:"systems"`,
	commands : []sim.Command_Log `json:"commands"`,
	failures : []sim.System_Failure `json:"failures"`,
	death : sim.Death `json:"death"`,
}

all_failed :: proc(s : ^sim.Sim) -> bool {
	systems := sim.snapshot_ptr(s).systems
	if len(systems) == 0 {
		return false
	}
	for &system in systems {
		if !system.failed {
			return false
		}
	}
	return true
}

round_message :: proc(s : ^sim.Sim, trace : ^sim.Step_Trace, round : u64) -> string {
	view := Round_View{
		round = round,
		ok = trace.ok,
		elapsed = trace.elapsed,
		commands = trace.commands,
		failures = trace.failures,
		death = trace.death,
	}
	systems := sim.snapshot_ptr(s).systems
	views := make([]System_View, len(systems), context.temp_allocator)
	for &system, index in systems {
		views[index] = System_View{
			system_id = system.system_id,
			statement = system.statement,
			time_clock = system.time_clock,
			parameters = system.parameters,
			events = system.events,
			failed = system.failed,
			failure_reason = system.failure_reason,
		}
	}
	view.systems = views
	data, marshal_error := json.marshal(view)
	if marshal_error != nil {
		return strings.clone("{}")
	}
	result := strings.clone_from_bytes(data)
	delete(data)
	return result
}

strip_fences :: proc(text : string) -> string {
	trimmed := strings.trim_space(text)
	if strings.has_prefix(trimmed, "```") {
		start := strings.index(trimmed, "\n")
		if start < 0 {
			return strings.clone(trimmed)
		}
		inner := trimmed[start + 1:]
		end := strings.last_index(inner, "```")
		if end >= 0 {
			inner = inner[:end]
		}
		return strings.clone(strings.trim_space(inner))
	}
	return strings.clone(trimmed)
}

apply_injections :: proc(
	s : ^sim.Sim,
	injections : ^[dynamic]Injection,
	stimuli : ^[dynamic]Stimulus_Row,
	round : u64,
) {
	for &injection in injections {
		index, found := system_index_by_id(sim.snapshot_ptr(s), injection.system_id)
		if !found {
			continue
		}
		event := sim.SystemEvent{
			delta_parameters = injection.deltas,
			event_description = injection.description,
		}
		seq := sim.max_position(s)
		if sim.inject_event(s, seq, index, event, round) != .Ok {
			sim.destroy_event(&event)
			continue
		}
		row := Stimulus_Row{
			round = round,
			seq = seq,
			system_id = strings.clone(injection.system_id),
			description = strings.clone(injection.description),
		}
		if len(injection.deltas) > 0 {
			row.deltas = make([]sim.Param, len(injection.deltas))
			for delta, delta_index in injection.deltas {
				row.deltas[delta_index] = sim.Param{
					param = strings.clone(delta.param),
					value = delta.value,
				}
			}
		}
		append(stimuli, row)
	}
}

destroy_injection :: proc(injection : ^Injection) {
	delete(injection.system_id)
	delete(injection.description)
	for &delta in injection.deltas {
		delete(delta.param)
	}
	delete(injection.deltas)
	injection^ = {}
}

truncate_utf8 :: proc(text : string, limit : int) -> string {
	if len(text) <= limit {
		return text
	}
	cut := limit
	for cut > 0 && (u8(text[cut]) & 0xC0) == 0x80 {
		cut -= 1
	}
	return text[:cut]
}

print_round :: proc(round : int, s : ^sim.Sim, trace : ^sim.Step_Trace, result : sim.Step_Result, stimuli : []Stimulus_Row) {
	fmt.printf("[%02d] %v  commands=%d  seq %d→%d  %.1fs\n", round, result.outcome, len(trace.commands), result.seq_before, result.seq_after, trace.elapsed)
	for &system in sim.snapshot_ptr(s).systems {
		fmt.printf("     %-18s t=%5.0f", system.system_id, system.time_clock)
		for param in system.parameters {
			fmt.printf(" %s=%.1f", param.param, param.value)
		}
		if system.failed {
			fmt.printf("  [衰竭] %s", system.failure_reason)
		}
		fmt.printf("\n")
		if system.statement != "" {
			fmt.printf("     %-18s ↳ %s\n", "", truncate_utf8(system.statement, 240))
		}
	}
	if len(stimuli) > 0 {
		fmt.printf("     刺激:")
		for &row in stimuli {
			for &delta in row.deltas {
				fmt.printf(" %s.%s=%+.1f", row.system_id, delta.param, delta.value)
			}
		}
		fmt.printf("\n")
	}
	for &failure in trace.failures {
		fmt.eprintf("     ! %s status=%v http=%d error=%v\n", failure.system_id, failure.status, failure.http_status, failure.error)
	}
	if trace.death.system_id != "" {
		fmt.printf("     ☠ %s 衰竭: %s\n", trace.death.system_id, trace.death.reason)
	}
}
run :: proc(opts : Run_Options) -> (Run_Result, bool) {
	clear_error()
	task, task_ok := load_task(opts.task_path)
	if !task_ok {
		return {}, false
	}
	defer destroy_task(&task)

	manual_text, manual_ok := load_manual(task.manual)
	if !manual_ok {
		return {}, false
	}
	defer delete(manual_text)

	fw, framework_ok := sim.load_framework(opts.framework_path)
	if !framework_ok {
		set_error("框架载入失败: %s", sim.get_error())
		return {}, false
	}
	defer sim.destroy_framework(&fw)

	effort, _ := config.reasoning_effort_from_string(opts.reasoning_effort)
	header := sim.Log_Header{
		model = opts.model_name,
		base_url = opts.base_url,
		reasoning_effort = opts.reasoning_effort,
		max_tokens = int(opts.max_tokens),
		tool_round_limit = sim.MAX_TOOL_ROUNDS,
	}
	s := sim.open(&fw, header)
	defer sim.close(s)

	ctx : sim.Context
	if !sim.init_inference(&ctx, sim.snapshot_ptr(s), opts.model_name, opts.api_key, opts.base_url, effort, opts.max_tokens) {
		set_error("推理会话初始化失败")
		return {}, false
	}
	defer sim.destroy_inference(&ctx)
	sim.bind(s, sim.generate, &ctx)

	tester_agent := agent.init_agent(opts.model_name, opts.api_key, opts.base_url)
	defer agent.destroy_agent(&tester_agent)
	tester : Tester
	if !init_tester(&tester, &tester_agent, effort, opts.max_tokens) {
		set_error("施测者会话初始化失败")
		return {}, false
	}
	defer destroy_tester(&tester)

	brief := fmt.aprintf("本局测试任务\n- task_id: %s\n- stop_when: %s\n- max_rounds: %d\n- goal: %s\n- notes: %s\n\n每一轮我会把全部系统的状态和本轮命令发给你。你可以调用工具施加外部刺激。", task.task_id, task.stop_when, task.max_rounds, task.goal, task.notes)
	add_message(&tester.session, "system", manual_text)
	add_message(&tester.session, "user", brief)
	delete(brief)

	delta := opts.delta
	if delta <= 0 {
		delta = fw.framework_param.time_delta
	}
	if delta <= 0 {
		delta = 1.0
	}

	max_rounds := task.max_rounds
	if opts.max_rounds > 0 {
		max_rounds = opts.max_rounds
	}

	stimuli : [dynamic]Stimulus_Row
	defer {
		for &row in stimuli {
			delete(row.system_id)
			delete(row.description)
			for &delta in row.deltas {
				delete(delta.param)
			}
			delete(row.deltas)
		}
		delete(stimuli)
	}

	end_reason := ""
	rounds := 0
	fmt.printf("=== 测试开始 ===\n框架: %s\n任务: %s   手册: %s   轮数上限: %d   步长: %.1f\n模型: %s\n------------------------------------------------------------\n", fw.name, task.task_id, task.manual, max_rounds, delta, opts.model_name)
	death := sim.Death{}
	death_round : u64

	for round in 1 ..= max_rounds {
		trace : sim.Step_Trace
		result := sim.step(s, sim.Step_Request{delta = delta, round = u64(round)}, &trace)
		rounds = round
		stimuli_before := len(stimuli)
		if result.outcome == .Rejected {
			print_round(round, s, &trace, result, nil)
			end_reason = strings.clone("round_failed")
			sim.destroy_step_trace(&trace)
			break
		}
		if result.outcome == .Committed_Death {
			delete(death.system_id)
			delete(death.reason)
			death = sim.Death{
				system_id = strings.clone(trace.death.system_id),
				reason = strings.clone(trace.death.reason),
				seq = trace.death.seq,
			}
			death_round = u64(round)
		}

		message := round_message(s, &trace, u64(round))
		add_message(&tester.session, "user", message)
		delete(message)

		injections : [dynamic]Injection
		_ = tester_tool_loop(&tester, sim.snapshot_ptr(s), &injections)
		apply_injections(s, &injections, &stimuli, u64(round))
		print_round(round, s, &trace, result, stimuli[stimuli_before:])
		for &injection in injections {
			destroy_injection(&injection)
		}
		delete(injections)
		sim.destroy_step_trace(&trace)

		if task.stop_when == "first_death" && result.outcome == .Committed_Death {
			end_reason = strings.clone("death")
			break
		}
		if task.stop_when == "all_failed" && all_failed(s) {
			end_reason = strings.clone("all_failed")
			break
		}
	}
	if end_reason == "" {
		end_reason = strings.clone("max_rounds")
	}

	if death.system_id != "" {
		fmt.printf("------------------------------------------------------------\n结束: %s (第 %d 轮)   总轮数: %d\n死亡: %s — %s\n", end_reason, death_round, rounds, death.system_id, death.reason)
	} else {
		fmt.printf("------------------------------------------------------------\n结束: %s   总轮数: %d\n", end_reason, rounds)
	}

	prompt := fmt.aprintf("本局结束，结束原因：%s，共 %d 轮。\n现在只输出一个 JSON 对象，不要输出其它任何文字。字段：summary（字符串，一两段人话）与 issues（数组，元素包含 severity=high/medium/low、rounds=整数数组、systems=字符串数组、symptom、expected、prompt_hint）。", end_reason, rounds)
	add_message(&tester.session, "user", prompt)
	delete(prompt)

	body : Report_Body
	report_ok := false
	raw := ""
	response, api_error, request_ok := agent.session_request(&tester.session)
	if request_ok && len(response.choices) > 0 {
		message := response.choices[0].message
		if content, has_content := message.content.?; has_content {
			raw = strip_fences(content)
			if json.unmarshal(transmute([]byte)raw, &body, spec = .JSON5) == nil {
				report_ok = true
			}
		}
	}
	if request_ok {
		agent.destroy_chat_response(&response)
	} else {
		agent.destroy_api_error(&api_error)
	}
	if !report_ok {
		body.summary = strings.clone(raw)
	}

	os.make_directory_all(opts.out_dir)
	os.make_directory_all(sim.LOG_DIR)
	os.make_directory_all(sim.FRAMEWORK_DIR)

	stamp := sim.timestamp_stamp()
	defer delete(stamp)
	clean_name := sim.sanitize_name(fw.name)
	defer delete(clean_name)
	stem := fmt.aprintf("%s_%s_%s", clean_name, task.task_id, stamp)
	defer delete(stem)

	log_path := fmt.aprintf("%s/%s.jsonl", sim.LOG_DIR, stem)
	defer delete(log_path)
	snapshot_path := fmt.aprintf("%s/%s.json", sim.FRAMEWORK_DIR, stem)
	defer delete(snapshot_path)
	report_path := fmt.aprintf("%s/%s.json", opts.out_dir, stem)

	_ = sim.save_log(s, log_path)
	_ = sim.save_snapshot(s, snapshot_path)

	report := Report{
		schema = 1,
		framework = fw.name,
		task_id = task.task_id,
		manual = task.manual,
		end_reason = end_reason,
		rounds = rounds,
		summary = body.summary,
		issues = body.issues,
		stimuli = stimuli[:],
		death = death,
		log = log_path,
		snapshot = snapshot_path,
		report_ok = report_ok,
	}
	if !write_report(&report, report_path) {
		delete(report_path)
		return {}, false
	}

	if len(death.system_id) > 0 {
		delete(death.system_id)
	}
	if len(death.reason) > 0 {
		delete(death.reason)
	}
	delete(raw)
	for &issue in body.issues {
		delete(issue.severity)
		delete(issue.symptom)
		delete(issue.expected)
		delete(issue.prompt_hint)
		for &system in issue.systems {
			delete(system)
		}
		delete(issue.systems)
		delete(issue.rounds)
	}
	delete(body.issues)
	delete(body.summary)

	fmt.printf("报告: %s\n日志: %s\n快照: %s\n", report_path, log_path, snapshot_path)
	return Run_Result{report_path = report_path, end_reason = end_reason, rounds = rounds}, true
}