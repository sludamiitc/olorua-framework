package main

import "core:fmt"
import "core:os"
import "core:strings"
import "vendor:curl"
import config "../config"
import eval "../eval"
import log "../log"
import "../agent"
import "../sim"

usage :: proc() {
	fmt.eprintln("用法: olorua-test --task <task.json> [选项]")
	fmt.eprintln("  --framework <path>   框架快照，默认 resource/snapshots/default.json")
	fmt.eprintln("  --task <path>        测试任务 JSON（必填）")
	fmt.eprintln("  --out <dir>          报告目录，默认 resource/reports")
	fmt.eprintln("  --model <name>       模型，默认取 resource/config.json")
	fmt.eprintln("  --api-key <key>      覆盖 api_key")
	fmt.eprintln("  --base-url <url>     覆盖 base_url")
	fmt.eprintln("  --effort <none|low|high|max>")
	fmt.eprintln("  --max-tokens <n>")
	fmt.eprintln("  --rounds <n>         覆盖任务里的 max_rounds")
	fmt.eprintln("  --delta <f64>        每轮仿真步长，默认沿用框架的 time_delta")
	fmt.eprintln("  --backend <inproc|channel>  推理器后端，默认 inproc")
	fmt.eprintln("  --sim-exe <path>     channel 后端的 olorua-sim.exe 路径，默认取可执行文件同目录")
	fmt.eprintln("  --generator <llm|scripted>  channel 子进程的生成器，默认 llm")
}

main :: proc() {
	opts := eval.Run_Options{
		framework_path = "resource/snapshots/default.json",
		out_dir = eval.REPORT_DIR,
	}

	args := os.args
	index := 1
	for index < len(args) {
		flag := args[index]
		value := ""
		if index + 1 < len(args) {
			value = args[index + 1]
		}
		switch flag {
		case "--framework":
			opts.framework_path = value
			index += 2
		case "--task":
			opts.task_path = value
			index += 2
		case "--out":
			opts.out_dir = value
			index += 2
		case "--model":
			opts.model_name = value
			index += 2
		case "--api-key":
			opts.api_key = value
			index += 2
		case "--base-url":
			opts.base_url = value
			index += 2
		case "--effort":
			opts.reasoning_effort = value
			index += 1
		case "--max-tokens":
			if parsed, ok := parse_int(value); ok {
				opts.max_tokens = u32(parsed)
			}
			index += 2
		case "--rounds":
			if parsed, ok := parse_int(value); ok {
				opts.max_rounds = parsed
			}
			index += 2
		case "--delta":
			if parsed, ok := parse_float(value); ok {
				opts.delta = parsed
			}
			index += 2
		case "--backend":
			opts.backend = value
			index += 2
		case "--sim-exe":
			opts.sim_exe = value
			index += 2
		case "--generator":
			opts.generator = value
			index += 2
		case "--help":
			usage()
			return
		case:
			index += 1
		}
	}

	if opts.task_path == "" {
		usage()
		os.exit(1)
	}

	if config.load_config() {
		loaded := config.get_config()
		if opts.api_key == "" { opts.api_key = loaded.api_key }
		if opts.base_url == "" { opts.base_url = loaded.base_url }
		if opts.model_name == "" { opts.model_name = loaded.model_name }
		if opts.reasoning_effort == "" { opts.reasoning_effort = loaded.reasoning_effort }
		if opts.max_tokens == 0 { opts.max_tokens = loaded.max_tokens }
		agent.set_concurrency_limit(loaded.max_concurrency)
	} else {
		fmt.eprintln("运行配置载入失败:", config.get_error())
	}
	defer config.destroy_config()

	if opts.api_key == "" || opts.base_url == "" || opts.model_name == "" {
		fmt.eprintln("缺少 api_key / base_url / model_name")
		os.exit(1)
	}
	if opts.reasoning_effort == "" {
		opts.reasoning_effort = "high"
	}
	if opts.max_tokens == 0 {
		opts.max_tokens = 2048
	}

	if curl.global_init(curl.GLOBAL_DEFAULT) != .E_OK {
		fmt.eprintln("curl 全局初始化失败")
		os.exit(1)
	}
	defer curl.global_cleanup()

	_ = log.init_log()
	defer log.deinit_log()

	sim.init_tools()
	defer sim.deinit_tools()
	eval.init_tester_tools()
	defer eval.deinit_tester_tools()

	result, ok := eval.run(opts)
	if !ok {
		fmt.eprintln("测试失败:", eval.get_error())
		os.exit(1)
	}
	fmt.printf("结束原因: %s，轮数: %d\n", result.end_reason, result.rounds)
	fmt.println("报告:", result.report_path)
	delete(result.report_path)
	delete(result.end_reason)
}

parse_int :: proc(text : string) -> (int, bool) {
	value := 0
	if len(text) == 0 {
		return 0, false
	}
	for character in text {
		if character < '0' || character > '9' {
			return 0, false
		}
		value = value * 10 + int(character - '0')
	}
	return value, true
}

parse_float :: proc(text : string) -> (f64, bool) {
	if len(text) == 0 {
		return 0, false
	}
	value : f64 = 0
	scale : f64 = 0.1
	seen_dot := false
	for character in text {
		if character == '.' {
			if seen_dot {
				return 0, false
			}
			seen_dot = true
			continue
		}
		if character < '0' || character > '9' {
			return 0, false
		}
		digit := f64(character - '0')
		if seen_dot {
			value += digit * scale
			scale *= 0.1
		} else {
			value = value * 10 + digit
		}
	}
	return value, true
}