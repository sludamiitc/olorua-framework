package eval

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "../sim"

TASK_DIR :: "resource/tasks"
REPORT_DIR :: "resource/reports"

Task :: struct {
	task_id : string `json:"task_id"`,
	manual : string `json:"manual"`,
	goal : string `json:"goal"`,
	stop_when : string `json:"stop_when"`,
	max_rounds : int `json:"max_rounds"`,
	notes : string `json:"notes"`,
}

Task_File :: struct {
	task_id : string `json:"task_id"`,
	manual : string `json:"manual"`,
	goal : string `json:"goal"`,
	stop_when : string `json:"stop_when"`,
	max_rounds : int `json:"max_rounds"`,
	notes : string `json:"notes"`,
}

last_error : string

get_error :: proc() -> string {
	return last_error
}

set_error :: proc(format : string, args : ..any) {
	delete(last_error)
	last_error = fmt.aprintf(format, ..args)
}

clear_error :: proc() {
	delete(last_error)
	last_error = ""
}

load_task :: proc(path : string) -> (Task, bool) {
	clear_error()
	data, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {
		set_error("无法读取任务文件: %s", path)
		return {}, false
	}
	defer delete(data)

	file : Task_File
	if json.unmarshal(data, &file, spec = .JSON) != nil {
		set_error("任务文件 JSON 解析失败: %s", path)
		return {}, false
	}

	if file.task_id == "" {
		set_error("任务文件缺少 task_id")
		return {}, false
	}
	if file.manual == "" {
		set_error("任务文件缺少 manual")
		return {}, false
	}
	if file.max_rounds <= 0 {
		set_error("任务文件 max_rounds 必须大于 0")
		return {}, false
	}
	stop_when := file.stop_when
	if stop_when == "" {
		stop_when = "max_rounds"
	}
	if stop_when != "max_rounds" && stop_when != "first_death" && stop_when != "all_failed" {
		set_error("任务文件 stop_when 非法: %s", stop_when)
		return {}, false
	}

	return Task{
		task_id = strings.clone(file.task_id),
		manual = strings.clone(file.manual),
		goal = strings.clone(file.goal),
		stop_when = strings.clone(stop_when),
		max_rounds = file.max_rounds,
		notes = strings.clone(file.notes),
	}, true
}

destroy_task :: proc(task : ^Task) {
	delete(task.task_id)
	delete(task.manual)
	delete(task.goal)
	delete(task.stop_when)
	delete(task.notes)
	task^ = {}
}

load_manual :: proc(name : string) -> (string, bool) {
	clear_error()
	path := fmt.aprintf("%s/%s.md", TASK_DIR, name)
	defer delete(path)
	data, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {
		set_error("无法读取说明书: %s", path)
		return "", false
	}
	text := strings.clone_from_bytes(data)
	delete(data)
	return text, true
}