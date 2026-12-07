package main

import "core:fmt"
import "core:os"
import "core:strings"
import sim "../../src/sim"

LOG_PATH :: "probe/history_smoke/log_test.jsonl"

make_params :: proc(values : ..sim.Param) -> []sim.Param {
	result := make([]sim.Param, len(values))
	for value, index in values {
		result[index] = sim.Param{param = strings.clone(value.param), value = value.value}
	}
	return result
}

make_event :: proc(description : string, delta : []sim.Param) -> sim.SystemEvent {
	return sim.SystemEvent{
		event_description = strings.clone(description),
		delta_parameters = delta,
	}
}

make_events :: proc(values : ..sim.SystemEvent) -> []sim.SystemEvent {
	result := make([]sim.SystemEvent, len(values))
	copy(result, values[:])
	return result
}

make_names :: proc(values : ..string) -> []string {
	result := make([]string, len(values))
	for value, index in values {
		result[index] = strings.clone(value)
	}
	return result
}

equal_params :: proc(a, b : []sim.Param) -> bool {
	if len(a) != len(b) {
		return false
	}
	for param, index in a {
		if param.param != b[index].param || param.value != b[index].value {
			return false
		}
	}
	return true
}

equal_events :: proc(a, b : []sim.SystemEvent) -> bool {
	if len(a) != len(b) {
		return false
	}
	for event, index in a {
		if event.event_description != b[index].event_description {
			return false
		}
		if !equal_params(event.delta_parameters, b[index].delta_parameters) {
			return false
		}
	}
	return true
}

equal_system :: proc(a, b : ^sim.System) -> bool {
	if a.system_id != b.system_id || a.rule != b.rule || a.time_clock != b.time_clock {
		return false
	}
	if a.statement != b.statement {
		return false
	}
	if !equal_params(a.parameters, b.parameters) {
		return false
	}
	return equal_events(a.events, b.events)
}

framework_equal :: proc(a, b : ^sim.Framework) -> bool {
	if a.name != b.name {
		return false
	}
	if a.framework_param != b.framework_param {
		return false
	}
	if len(a.systems) != len(b.systems) {
		return false
	}
	for &system, index in a.systems {
		if !equal_system(&system, &b.systems[index]) {
			return false
		}
	}
	return true
}

record_step :: proc(
	log : ^sim.Log,
	states : ^[dynamic]sim.Framework,
	fw : ^sim.Framework,
	source : sim.Source,
	round : u64,
	cmd : sim.Command,
) {
	cmd := cmd
	if !sim.command_apply(fw, &cmd) {
		fmt.eprintln("apply failed for command kind", cmd.kind)
		os.exit(1)
	}
	sim.append_command(log, source, round, cmd)
	append(states, sim.clone_framework(fw))
}

main :: proc() {
	framework_data, framework_ok := sim.load_framework("resource/snapshots/default.json")
	if !framework_ok {
		fmt.eprintln("载入框架失败:", sim.get_error())
		os.exit(1)
	}
	defer sim.destroy_framework(&framework_data)

	log := sim.init_log(&framework_data, {})
	defer sim.destroy_log(&log)

	states : [dynamic]sim.Framework
	defer {
		for &state in states {
			sim.destroy_framework(&state)
		}
		delete(states)
	}
	append(&states, sim.clone_framework(&framework_data))

	record_step(&log, &states, &framework_data, .User, 0, sim.Command{
		kind = .ChangeStatement,
		system_index = 0,
		statement = strings.clone("新的心血管状态"),
	})

	record_step(&log, &states, &framework_data, .User, 0, sim.Command{
		kind = .ChangeParam,
		system_index = 0,
		params = make_params(sim.Param{param = "heart_rate", value = 75}),
	})

	record_step(&log, &states, &framework_data, .User, 0, sim.Command{
		kind = .AddParam,
		system_index = 1,
		params = make_params(
			sim.Param{param = "sympathetic_tone", value = 0.5},
			sim.Param{param = "new_parameter", value = 1},
		),
	})

	record_step(&log, &states, &framework_data, .User, 0, sim.Command{
		kind = .RemoveParam,
		system_index = 1,
		remove_names = make_names("new_parameter"),
	})

	record_step(&log, &states, &framework_data, .User, 0, sim.Command{
		kind = .SetTimeClock,
		system_index = 0,
		time_clock = 3.5,
	})

	record_step(&log, &states, &framework_data, .User, 0, sim.Command{
		kind = .ChangeSystemID,
		system_index = 1,
		system_id = strings.clone("nervous_updated"),
	})

	record_step(&log, &states, &framework_data, .User, 0, sim.Command{
		kind = .ChangeRule,
		system_index = 0,
		rule = strings.clone("新的规则文本"),
	})

	record_step(&log, &states, &framework_data, .Agent, 1, sim.Command{
		kind = .AddEvent,
		system_index = 0,
		event = make_event("事件A", make_params(sim.Param{param = "heart_rate", value = 2})),
	})

	record_step(&log, &states, &framework_data, .Agent, 1, sim.Command{
		kind = .ChangeEventDescription,
		system_index = 0,
		event_index = 0,
		description = strings.clone("事件A修改后"),
	})

	record_step(&log, &states, &framework_data, .Agent, 1, sim.Command{
		kind = .AddDeltaParam,
		system_index = 0,
		event_index = 0,
		delta_param = sim.Param{param = strings.clone("resp_rate"), value = 3},
	})

	record_step(&log, &states, &framework_data, .Agent, 1, sim.Command{
		kind = .ChangeDeltaParam,
		system_index = 0,
		event_index = 0,
		delta_param = sim.Param{param = strings.clone("resp_rate"), value = 4},
	})

	record_step(&log, &states, &framework_data, .Agent, 1, sim.Command{
		kind = .RemoveDeltaParam,
		system_index = 0,
		event_index = 0,
		delta_index = 0,
	})

	record_step(&log, &states, &framework_data, .Agent, 2, sim.Command{
		kind = .AssignEvent,
		system_index = 1,
		target_index = 0,
		assigned_events = make_events(make_event("跨系统事件",
			make_params(sim.Param{param = "heart_rate", value = 1}))),
	})

	record_step(&log, &states, &framework_data, .Agent, 2, sim.Command{
		kind = .ConsumeEvent,
		system_index = 0,
	})

	record_step(&log, &states, &framework_data, .User, 2, sim.Command{
		kind = .AddSystem,
		system_index = 2,
		system = sim.System{
			system_id = strings.clone("renal"),
			rule = strings.clone("新的肾脏系统规则"),
			statement = strings.clone("肾脏初始状态"),
			parameters = make_params(sim.Param{param = "gfr", value = 120}),
		},
	})

	record_step(&log, &states, &framework_data, .User, 2, sim.Command{
		kind = .RemoveSystem,
		system_index = 0,
	})

	record_step(&log, &states, &framework_data, .User, 2, sim.Command{
		kind = .SetFrameworkParameter,
		framework_param = sim.FrameworkParameter{time_delta = 0.5, real_time_delta = 2.0},
	})

	total := sim.step_count(&log)
	fmt.println("steps=", total, " systems=", len(framework_data.systems))
	assert(total == len(states) - 1)

	for step in 0 ..= total {
		restored, ok := sim.state_at(&log, step)
		if !ok {
			fmt.eprintln("还原失败 step=", step)
			os.exit(1)
		}
		if !framework_equal(&restored, &states[step]) {
			fmt.eprintln("还原状态不一致 step=", step)
			os.exit(1)
		}
		sim.destroy_framework(&restored)
	}
	fmt.println("forward restore ok 0..", total)

	backward := sim.clone_framework(&framework_data)
	backward_ok := true
	for step := total; step >= 1; step -= 1 {
		record := &log.records[step - 1]
		cloned := sim.clone_command(record.command)
		undone := sim.command_undo(&backward, &cloned)
		sim.destroy_command(&cloned)
		if !undone {
			fmt.eprintln("撤销失败 step=", step)
			backward_ok = false
			break
		}
		if !framework_equal(&backward, &states[step - 1]) {
			fmt.eprintln("撤销状态不一致 step=", step)
			backward_ok = false
			break
		}
	}
	sim.destroy_framework(&backward)
	assert(backward_ok)
	fmt.println("backward undo ok ", total, "..1")

	if !sim.save_log_file(&log, LOG_PATH) {
		fmt.eprintln("导出日志失败:", sim.get_error())
		os.exit(1)
	}
	fmt.println("export ok")

	imported, import_ok := sim.load_log_file(LOG_PATH)
	if !import_ok {
		fmt.eprintln("导入日志失败:", sim.get_error())
		os.exit(1)
	}
	defer sim.destroy_log(&imported)
	fmt.println("import ok steps=", sim.step_count(&imported))
	assert(sim.step_count(&imported) == total)

	restored, restored_ok := sim.state_at(&imported, total)
	if !restored_ok || !framework_equal(&restored, &states[total]) {
		fmt.eprintln("导入后还原状态不一致")
		os.exit(1)
	}
	sim.destroy_framework(&restored)

	snapshot_path := "probe/history_smoke/restored_step.json"
	step := 10
	step_state, step_ok := sim.state_at(&imported, step)
	if !step_ok {
		fmt.eprintln("还原第", step, "步失败")
		os.exit(1)
	}
	if !framework_equal(&step_state, &states[step]) {
		fmt.eprintln("第", step, "步状态不一致")
		os.exit(1)
	}
	if !sim.save_framework(&step_state, snapshot_path) {
		fmt.eprintln("保存快照失败:", sim.get_error())
		os.exit(1)
	}
	sim.destroy_framework(&step_state)

	loaded_snapshot, loaded_ok := sim.load_framework(snapshot_path)
	if !loaded_ok {
		fmt.eprintln("载入快照失败:", sim.get_error())
		os.exit(1)
	}
	assert(framework_equal(&loaded_snapshot, &states[step]))
	sim.destroy_framework(&loaded_snapshot)
	_ = os.remove(snapshot_path)
	fmt.println("restore step ", step, " -> snapshot ok")

	exported_again := "probe/history_smoke/log_test_again.jsonl"
	if !sim.save_log_file(&imported, exported_again) {
		fmt.eprintln("二次导出失败:", sim.get_error())
		os.exit(1)
	}
	first_data, _ := os.read_entire_file(LOG_PATH, context.temp_allocator)
	second_data, _ := os.read_entire_file(exported_again, context.temp_allocator)
	assert(string(first_data) == string(second_data))

	_ = os.remove(LOG_PATH)
	_ = os.remove(exported_again)
	fmt.println("history smoke ok")
}
