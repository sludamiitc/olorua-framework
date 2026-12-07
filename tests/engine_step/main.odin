package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "vendor:curl"
import config "../../src/config"
import sim "../../src/sim"

main :: proc() {
	if curl.global_init(curl.GLOBAL_DEFAULT) != .E_OK {
		fmt.eprintln("curl 初始化失败")
		os.exit(1)
	}
	defer curl.global_cleanup()

	if !sim.init_runtime() {
		fmt.eprintln("运行时初始化失败")
		os.exit(1)
	}
	defer sim.shutdown_runtime()

	fw, loaded := sim.load_framework("resource/snapshots/default.json")
	if !loaded {
		fmt.eprintln("框架载入失败:", sim.get_error())
		os.exit(1)
	}
	defer sim.destroy_framework(&fw)

	run_config := config.Run_Config{
		api_key = strings.clone("sk-test"),
		base_url = strings.clone("http://127.0.0.1:8770/chat/completions"),
		model_name = strings.clone("deepseek-flash"),
		reasoning_effort = strings.clone("high"),
		max_tokens = 1024,
	}
	defer {
		delete(run_config.api_key)
		delete(run_config.base_url)
		delete(run_config.model_name)
		delete(run_config.reasoning_effort)
	}

	runtime := sim.create_runtime(&fw, &run_config)
	if runtime == nil {
		fmt.eprintln("运行时创建失败:", sim.get_apply_error())
		os.exit(1)
	}

	sim.request_runtime_step(runtime, 0.5, 0.0)
	snapshot : sim.Runtime_Snapshot
	defer sim.destroy_snapshot(&snapshot)
	for _ in 0 ..< 100 {
		sim.copy_runtime_snapshot(runtime, &snapshot)
		if snapshot.round >= 1 && snapshot.phase == .Idle {
			break
		}
		time.sleep(100 * time.Millisecond)
	}
	fmt.printf("round=%d phase=%v last_ok=%v systems=%d error=%s\n", snapshot.round, snapshot.phase, snapshot.last_ok, len(snapshot.systems), snapshot.error)
	for &system in snapshot.systems {
		fmt.printf("  %s", system.system_id)
		for param in system.parameters {
			fmt.printf(" %s=%.1f", param.param, param.value)
		}
		fmt.printf(" messages=%d\n", len(system.messages))
	}
	fmt.printf("report_ok=%v commands=%d\n", snapshot.last_round.ok, len(snapshot.last_round.commands))

	if !sim.destroy_runtime(runtime.id) {
		fmt.eprintln("销毁运行时失败")
	}
	fmt.println("engine step smoke ok")
}