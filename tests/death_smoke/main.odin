package main

import "core:fmt"
import "core:os"
import "core:strings"
import agent "../../src/agent"
import sim "../../src/sim"

main :: proc() {
	fw, loaded := sim.load_framework("resource/snapshots/default.json")
	if !loaded {
		fmt.eprintln("框架载入失败:", sim.get_error())
		os.exit(1)
	}
	defer sim.destroy_framework(&fw)

	s := sim.open(&fw)
	defer sim.close(s)

	call := agent.ToolCall{
		id = strings.clone("call_1"),
		type = strings.clone("function"),
		function = agent.FunctionCall{
			name = strings.clone("mark_failure"),
			arguments = strings.clone(`{"reason":"心肌不可逆损伤"}`),
		},
	}
	defer {
		delete(call.id)
		delete(call.type)
		delete(call.function.name)
		delete(call.function.arguments)
	}

	commands : [dynamic]sim.Command
	defer delete(commands)
	result := sim.execute_tool(sim.snapshot_ptr(s), nil, 0, call, &commands)
	fmt.println("tool result:", result)
	delete(result)
	fmt.printf("queued=%d kind=%v\n", len(commands), commands[0].kind)

	status := sim.apply(s, &commands[0], .Agent, 1)
	live := sim.snapshot_ptr(s)
	fmt.printf("apply=%v failed=%v reason=%s pos=%d\n", status, live.systems[0].failed, live.systems[0].failure_reason, sim.position(s))

	fmt.printf("undo=%v failed=%v pos=%d\n", sim.undo(s), sim.snapshot_ptr(s).systems[0].failed, sim.position(s))
	fmt.printf("redo=%v failed=%v pos=%d\n", sim.redo(s), sim.snapshot_ptr(s).systems[0].failed, sim.position(s))

	copy := sim.state(s)
	fmt.printf("validate_failed_ok=%v\n", sim.validate_framework(&copy))
	copy.systems[0].failure_reason = ""
	fmt.printf("validate_empty_reason=%v error=%s\n", sim.validate_framework(&copy), sim.get_error())
	sim.destroy_framework(&copy)

	fmt.println("death smoke ok")
}