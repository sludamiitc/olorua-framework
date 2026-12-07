package main

import "core:fmt"
import "core:os"
import "core:strings"
import "vendor:curl"
import sim "../../src/sim"

print_state :: proc(tag : string, s : ^sim.Sim) {
	fw := sim.snapshot_ptr(s)
	fmt.printf("%s pos=%d max=%d\n", tag, sim.position(s), sim.max_position(s))
	for &system in fw.systems {
		fmt.printf("  %s", system.system_id)
		for param in system.parameters {
			fmt.printf(" %s=%.1f", param.param, param.value)
		}
		fmt.printf("\n")
	}
}

main :: proc() {
	if curl.global_init(curl.GLOBAL_DEFAULT) != .E_OK {
		fmt.eprintln("curl 初始化失败")
		os.exit(1)
	}
	defer curl.global_cleanup()

	sim.init_tools()
	defer sim.deinit_tools()

	fw, loaded := sim.load_framework("resource/snapshots/default.json")
	if !loaded {
		fmt.eprintln("框架载入失败:", sim.get_error())
		os.exit(1)
	}
	defer sim.destroy_framework(&fw)

	s := sim.open(&fw)
	defer sim.close(s)

	ctx : sim.Context
	if !sim.init_inference(&ctx, sim.snapshot_ptr(s), "deepseek-flash", "sk-test", "http://127.0.0.1:8770/chat/completions", .High, 1024) {
		fmt.eprintln("会话初始化失败")
		os.exit(1)
	}
	defer sim.destroy_inference(&ctx)

	report : sim.Step_Trace
	defer sim.destroy_step_trace(&report)
	sim.bind(s, sim.generate, &ctx)

	print_state("before", s)
	result := sim.step(s, sim.Step_Request{delta = 0.5, round = 1}, &report)
	fmt.printf("step outcome=%v seq=%d ok=%v commands=%d report_systems=%d elapsed=%.3f\n", result.outcome, result.seq_after, report.ok, len(report.commands), len(report.systems), report.elapsed)
	print_state("after step", s)

	status := sim.undo(s)
	fmt.printf("undo status=%v\n", status)
	print_state("after undo", s)

	status = sim.redo(s)
	fmt.printf("redo status=%v\n", status)
	print_state("after redo", s)

	status = sim.goto(s, 0)
	fmt.printf("goto(0) status=%v\n", status)
	print_state("after goto(0)", s)

	log_path := "probe/sim_step/out.jsonl"
	if sim.save_log(s, log_path) {
		fmt.println("save_log ok")
	} else {
		fmt.println("save_log failed:", sim.get_log_error())
	}
	s2 := sim.open(&fw)
	defer sim.close(s2)
	if sim.load_log(s2, log_path) {
		fmt.printf("load_log ok pos=%d max=%d systems=%d\n", sim.position(s2), sim.max_position(s2), len(sim.snapshot_ptr(s2).systems))
	} else {
		fmt.println("load_log failed:", sim.get_log_error())
	}

	fmt.println("sim step smoke ok")
}