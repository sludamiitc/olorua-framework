package main

import "core:fmt"
import "core:os"
import "core:strings"
import sim "../../src/sim"

main :: proc() {
	files, ok := sim.list_framework_files(sim.FRAMEWORK_DIR)
	if !ok {
		fmt.eprintln("列举失败:", sim.get_error())
		os.exit(1)
	}
	fmt.println("files=", len(files))
	for file in files {
		fmt.println("  ", file)
	}

	loaded, loaded_ok := sim.load_framework("resource/snapshots/default.json")
	if !loaded_ok {
		fmt.eprintln("载入失败:", sim.get_error())
		os.exit(1)
	}
	fmt.println("name=", loaded.name, " time_delta=", loaded.framework_param.time_delta,
		" systems=", len(loaded.systems))
	for &system in loaded.systems {
		fmt.println("  system=", system.system_id, " params=", len(system.parameters),
			" events=", len(system.events), " rule_len=", len(system.rule))
	}

	if !sim.validate_framework(&loaded) {
		fmt.eprintln("校验失败:", sim.get_error())
		os.exit(1)
	}

	out_path := "probe/framework_smoke/out.json"
	if !sim.save_framework(&loaded, out_path) {
		fmt.eprintln("保存失败:", sim.get_error())
		os.exit(1)
	}
	fmt.println("saved to", out_path)

	reloaded, reloaded_ok := sim.load_framework(out_path)
	if !reloaded_ok {
		fmt.eprintln("重新载入失败:", sim.get_error())
		os.exit(1)
	}
	fmt.println("reloaded systems=", len(reloaded.systems), " name=", reloaded.name)
	if reloaded.name != loaded.name || len(reloaded.systems) != len(loaded.systems) {
		fmt.eprintln("往返不一致")
		os.exit(1)
	}

	cloned := sim.clone_framework(&loaded)
	fmt.println("cloned systems=", len(cloned.systems), " first=", cloned.systems[0].system_id)
	sim.destroy_framework(&cloned)

	empty := sim.empty_framework()
	fmt.println("empty validated=", sim.validate_framework(&empty), " error=", sim.get_error())
	sim.destroy_framework(&empty)

	sim.destroy_framework(&reloaded)
	sim.destroy_framework(&loaded)
	sim.destroy_file_list(files)
	os.remove(out_path)
	fmt.println("ok")
}
