package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import config "../../src/config"

BAD_PATH :: "probe/config_smoke/bad_config.json"
SAVE_PATH :: "probe/config_smoke/saved_config.json"

write_bad :: proc(text : string) -> bool {
	file, open_error := os.open(BAD_PATH, {.Write, .Create, .Trunc})
	if open_error != nil {
		return false
	}
	defer os.close(file)
	os.write_string(file, text)
	return true
}

main :: proc() {
	backing := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, backing)
	context.allocator = mem.tracking_allocator(&track)

	loaded := config.load_config()
	fmt.println("load_config:", loaded, " error:", config.get_error())
	if !loaded {
		context.allocator = backing
		mem.tracking_allocator_destroy(&track)
		os.exit(1)
	}
	fmt.println("  model_name:", config.config.model_name)
	fmt.println("  reasoning_effort:", config.config.reasoning_effort)
	fmt.println("  max_tokens:", config.config.max_tokens)
	fmt.println("  api_key_len:", len(config.config.api_key))

	empty_key :: `{"api_key":"","base_url":"http://127.0.0.1/x","model_name":"m"}`
	if !write_bad(empty_key) {
		os.exit(1)
	}
	empty_key_ok := config.load_config(BAD_PATH)
	fmt.println("empty api_key load:", empty_key_ok, " error:", config.get_error())
	os.remove(BAD_PATH)

	bad_effort :: `{"api_key":"k","base_url":"http://127.0.0.1/x","model_name":"m","reasoning_effort":"ultra"}`
	if !write_bad(bad_effort) {
		os.exit(1)
	}
	bad_effort_ok := config.load_config(BAD_PATH)
	fmt.println("bad reasoning_effort load:", bad_effort_ok, " error:", config.get_error())
	os.remove(BAD_PATH)

	empty_model :: `{"api_key":"k","base_url":"http://127.0.0.1/x","model_name":""}`
	if !write_bad(empty_model) {
		os.exit(1)
	}
	empty_model_ok := config.load_config(BAD_PATH)
	fmt.println("empty model_name load:", empty_model_ok, " error:", config.get_error())
	os.remove(BAD_PATH)

	if !config.save_config(SAVE_PATH) {
		fmt.eprintln("save_config failed:", config.get_error())
		os.exit(1)
	}
	fmt.println("saved:", SAVE_PATH)

	config.destroy_config()
	reloaded := config.load_config(SAVE_PATH)
	fmt.println("reload saved:", reloaded, " model:", config.config.model_name,
		" max_tokens:", config.config.max_tokens)
	os.remove(SAVE_PATH)

	config.destroy_config()

	leaks := len(track.allocation_map)
	bad_frees := len(track.bad_free_array)
	fmt.printf("leaks=%d bad_free=%d\n", leaks, bad_frees)

	context.allocator = backing
	mem.tracking_allocator_destroy(&track)
	if !reloaded || empty_key_ok || bad_effort_ok || empty_model_ok || leaks != 0 || bad_frees != 0 {
		os.exit(1)
	}
	fmt.println("ok")
}


