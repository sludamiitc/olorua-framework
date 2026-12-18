package config

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "../agent"

CONFIG_PATH :: "resource/config.json"

Run_Config :: struct {
	api_key : string `json:"api_key"`,
	base_url : string `json:"base_url"`,
	model_name : string `json:"model_name"`,
	reasoning_effort : string `json:"reasoning_effort"`,
	max_tokens : u32 `json:"max_tokens"`,
	max_concurrency : int `json:"max_concurrency"`,
}

config : Run_Config
config_loaded : bool
last_error : string

get_config :: proc() -> ^Run_Config {
	return &config
}

get_error :: proc() -> string {
	return last_error
}

clear_error :: proc() {
	delete(last_error)
	last_error = ""
}

set_error :: proc(format : string, args : ..any) {
	delete(last_error)
	last_error = fmt.aprintf(format, ..args)
}

load_config :: proc(path := CONFIG_PATH) -> bool {
	clear_error()

	data, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {
		set_error("无法读取运行配置文件: %s", path)
		return false
	}
	defer delete(data)

	loaded : Run_Config
	unmarshal_error := json.unmarshal(data, &loaded, spec = .JSON, allocator = context.allocator)
	if unmarshal_error != nil {
		destroy_config_values(&loaded)
		set_error("运行配置文件 JSON 解析失败: %s", path)
		return false
	}

	if !validate_config(&loaded) {
		destroy_config_values(&loaded)
		return false
	}
	apply_defaults(&loaded)

	destroy_config()
	config = loaded
	config_loaded = true
	return true
}

save_config :: proc(path := CONFIG_PATH) -> bool {
	clear_error()
	if !validate_config(&config) {
		return false
	}

	data, marshal_error := json.marshal(config, {pretty = true, use_spaces = true, spaces = 2})
	if marshal_error != nil {
		set_error("运行配置 JSON 序列化失败")
		return false
	}
	defer delete(data)

	if os.write_entire_file(path, data) != nil {
		set_error("无法写入运行配置文件: %s", path)
		return false
	}
	return true
}

destroy_config :: proc() {
	destroy_config_values(&config)
	config_loaded = false
}

validate_config :: proc(loaded : ^Run_Config) -> bool {
	clear_error()
	if loaded.api_key == "" {
		set_error("api_key 不能为空")
		return false
	}
	if loaded.base_url == "" {
		set_error("base_url 不能为空")
		return false
	}
	if loaded.model_name == "" {
		set_error("model_name 不能为空")
		return false
	}
	_, effort_ok := reasoning_effort_from_string(loaded.reasoning_effort)
	if !effort_ok {
		set_error("reasoning_effort 必须是 none / low / high / max")
		return false
	}
	return true
}

apply_defaults :: proc(loaded : ^Run_Config) {
	if loaded.reasoning_effort == "" {
		loaded.reasoning_effort = strings.clone("high")
	}
	if loaded.max_tokens == 0 {
		loaded.max_tokens = 1024
	}
}

destroy_config_values :: proc(loaded : ^Run_Config) {
	delete(loaded.api_key)
	delete(loaded.base_url)
	delete(loaded.model_name)
	delete(loaded.reasoning_effort)
	loaded^ = {}
}

reasoning_effort_from_string :: proc(value : string) -> (agent.ReasoningEffort, bool) {
	switch value {
	case "", "high":
		return .High, true
	case "none":
		return .None, true
	case "low":
		return .Low, true
	case "max":
		return .Max, true
	}
	return .None, false
}
