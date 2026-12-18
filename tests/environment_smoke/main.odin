package main

import "core:fmt"
import "core:os"
import "core:strings"
import "vendor:curl"
import sim "../../src/sim"

fail :: proc(message : string) {
	fmt.eprintln("FAIL:", message)
	os.exit(1)
}

param_value :: proc(environment : sim.Environment, name : string) -> (value : f64, found : bool) {
	for &param in environment.parameters {
		if param.param == name {
			return param.value, true
		}
	}
	return 0.0, false
}

make_environment :: proc(description : string, ambient : f64, wind : f64) -> sim.Environment {
	parameters := make([]sim.Param, 2)
		parameters[0] = sim.Param{param = strings.clone("ambient_temp_c"), value = ambient}
		parameters[1] = sim.Param{param = strings.clone("air_velocity_m_s"), value = wind}
	return sim.Environment{description = strings.clone(description), parameters = parameters}
}

expect_value :: proc(tag : string, environment : sim.Environment, name : string, want : f64) {
	value, found := param_value(environment, name)
	if !found {
		fail(strings.concatenate({tag, " 缺少参数 ", name}))
	}
	if value != want {
		fail(fmt.aprintf("%s %s 期望 %.3f 实际 %.3f", tag, name, want, value))
	}
}

main :: proc() {
	if curl.global_init(curl.GLOBAL_DEFAULT) != .E_OK {
		fmt.eprintln("curl 初始化失败")
		os.exit(1)
	}
	defer curl.global_cleanup()

	fw, loaded := sim.load_framework("resource/snapshots/default.json")
	if !loaded {
		fail(sim.get_error())
	}
	defer sim.destroy_framework(&fw)

	if fw.environment.description != "" || len(fw.environment.parameters) != 0 {
		fail("默认框架不应携带环境块")
	}

	s := sim.open(&fw)
	defer sim.close(s)

	cmd := sim.Command{kind = .SetEnvironment, environment = make_environment("室内 22℃ 无风", 22.0, 0.0)}
	if sim.apply(s, &cmd, .Environment, 0) != .Ok {
		fail("第一次 SetEnvironment 提交失败")
	}
	cmd = {}
	expect_value("第一次", sim.snapshot_ptr(s).environment, "ambient_temp_c", 22.0)
	if sim.snapshot_ptr(s).environment.description != "室内 22℃ 无风" {
		fail("第一次描述未落地")
	}

	cmd = sim.Command{kind = .SetEnvironment, environment = make_environment("暴风雪 -30℃ 风速 4", -30.0, 4.0)}
	if sim.apply(s, &cmd, .Environment, 0) != .Ok {
		fail("第二次 SetEnvironment 提交失败")
	}
	cmd = {}
	expect_value("第二次", sim.snapshot_ptr(s).environment, "ambient_temp_c", -30.0)
	if len(sim.snapshot_ptr(s).environment.parameters) != 2 {
		fail("整体替换后参数数量不对")
	}

	if sim.undo(s) != .Ok {
		fail("undo 失败")
	}
	expect_value("undo 后", sim.snapshot_ptr(s).environment, "ambient_temp_c", 22.0)
	if sim.redo(s) != .Ok {
		fail("redo 失败")
	}
	expect_value("redo 后", sim.snapshot_ptr(s).environment, "ambient_temp_c", -30.0)
	if sim.goto(s, 0) != .Ok {
		fail("goto(0) 失败")
	}
	if sim.snapshot_ptr(s).environment.description != "" {
		fail("goto(0) 后环境块未清空")
	}
	if sim.goto(s, sim.max_position(s)) != .Ok {
		fail("goto(max) 失败")
	}
	expect_value("goto(max) 后", sim.snapshot_ptr(s).environment, "ambient_temp_c", -30.0)

	log_path := "build/environment_smoke.jsonl"
	if !sim.save_log(s, log_path) {
		fail(sim.get_log_error())
	}
	s2 := sim.open(&fw)
	defer sim.close(s2)
	if !sim.load_log(s2, log_path) {
		fail(sim.get_log_error())
	}
	expect_value("日志回放", sim.snapshot_ptr(s2).environment, "ambient_temp_c", -30.0)
	if sim.snapshot_ptr(s2).environment.description != "暴风雪 -30℃ 风速 4" {
		fail("日志回放的描述不一致")
	}

	saved := sim.state(s)
	defer sim.destroy_framework(&saved)
	snapshot_path := "build/environment_smoke.json"
	if !sim.save_framework(&saved, snapshot_path) {
		fail(sim.get_error())
	}
	reloaded, reloaded_ok := sim.load_framework(snapshot_path)
	if !reloaded_ok {
		fail(sim.get_error())
	}
	defer sim.destroy_framework(&reloaded)
	expect_value("快照往返", reloaded.environment, "air_velocity_m_s", 4.0)

	sim.init_tools()
	defer sim.deinit_tools()
	ctx : sim.Context
	if !sim.init_inference(&ctx, sim.snapshot_ptr(s), "deepseek-flash", "sk-test", "http://127.0.0.1:8770/chat/completions", .High, 1024) {
		fail("会话初始化失败")
	}
	defer sim.destroy_inference(&ctx)
	sim.bind(s, sim.generate, &ctx)

	report : sim.Step_Trace
	defer sim.destroy_step_trace(&report)
	result := sim.step(s, sim.Step_Request{delta = 0.5, round = 1}, &report)
	if result.outcome != .Committed {
		fail("对接 mock 的一轮推理失败")
	}
	fmt.printf("step outcome=%v seq=%d systems=%d\n", result.outcome, result.seq_after, len(report.systems))
	fmt.println("environment smoke ok")
}
