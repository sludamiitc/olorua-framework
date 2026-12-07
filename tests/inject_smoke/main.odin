package main

import "core:fmt"
import "core:os"
import "core:strings"
import "vendor:curl"
import sim "../../src/sim"

main :: proc() {
	if curl.global_init(curl.GLOBAL_DEFAULT) != .E_OK {
		fmt.eprintln("curl 初始化失败")
		os.exit(1)
	}
	defer curl.global_cleanup()

	fw, loaded := sim.load_framework("resource/snapshots/default.json")
	if !loaded {
		fmt.eprintln("框架载入失败:", sim.get_error())
		os.exit(1)
	}
	defer sim.destroy_framework(&fw)

	s := sim.open(&fw)
	defer sim.close(s)

	event := sim.SystemEvent{
		delta_parameters = make([]sim.Param, 1),
		event_description = strings.clone("环境温度骤降至 5 摄氏度"),
	}
	event.delta_parameters[0] = sim.Param{param = strings.clone("core_temperature"), value = -32.0}

	status := sim.inject_event(s, 0, 0, event, 0)
	fmt.printf("inject seq=0 -> %v events=%d pos=%d\n", status, len(sim.snapshot_ptr(s).systems[0].events), sim.position(s))

	beyond := sim.SystemEvent{event_description = strings.clone("越界刺激")}
	fmt.printf("inject seq=9 -> %v\n", sim.inject_event(s, 9, 1, beyond, 0))
	delete(beyond.event_description)

	fmt.printf("undo -> %v events=%d pos=%d\n", sim.undo(s), len(sim.snapshot_ptr(s).systems[0].events), sim.position(s))
	fmt.printf("redo -> %v events=%d pos=%d\n", sim.redo(s), len(sim.snapshot_ptr(s).systems[0].events), sim.position(s))

	sim.init_tools()
	defer sim.deinit_tools()
	ctx : sim.Context
	if !sim.init_inference(&ctx, sim.snapshot_ptr(s), "deepseek-flash", "sk-test", "http://127.0.0.1:8770/chat/completions", .High, 1024) {
		fmt.eprintln("会话初始化失败")
		os.exit(1)
	}
	defer sim.destroy_inference(&ctx)
	sim.bind(s, sim.generate, &ctx)

	report : sim.Step_Trace
	defer sim.destroy_step_trace(&report)
	result := sim.step(s, sim.Step_Request{delta = 0.5, round = 1}, &report)
	fmt.printf("step=%v pos=%d commands=%d\n", result.outcome, result.seq_after, len(report.commands))
	for command in report.commands {
		fmt.printf("  log agent=%s kind=%s target=%s\n", command.agent, command.command, command.target)
	}
	fmt.println("inject smoke ok")
}