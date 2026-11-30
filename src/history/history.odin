package history

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../command"
import "../framework"

LOG_DIR :: "resource/logs"

LOG_SUFFIX :: ".jsonl"

last_error : string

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

Source :: enum {
	User,
	Agent,
}

Record :: struct {
	seq : u64 `json:"seq"`,
	source : Source `json:"source"`,
	round : u64 `json:"round"`,
	unix_nano : i64 `json:"unix_nano"`,
	command : command.Command `json:"command"`,
}

Log :: struct {
	anchor : framework.Framework,
	records : [dynamic]Record,
	next_seq : u64,
}

Anchor_Row :: struct {
	kind : string `json:"kind"`,
	framework : framework.Framework `json:"framework"`,
}

Record_Row :: struct {
	kind : string `json:"kind"`,
	seq : u64 `json:"seq"`,
	source : Source `json:"source"`,
	round : u64 `json:"round"`,
	unix_nano : i64 `json:"unix_nano"`,
	command : command.Command `json:"command"`,
}

init_log :: proc(fw : ^framework.Framework) -> Log {
	return Log{anchor = framework.clone_framework(fw)}
}

destroy_log :: proc(log : ^Log) {
	framework.destroy_framework(&log.anchor)
	for &record in log.records {
		command.destroy_command(&record.command)
	}
	delete(log.records)
	log^ = {}
}

append_command :: proc(log : ^Log, source : Source, round : u64, cmd : command.Command) -> u64 {
	seq := log.next_seq
	append(&log.records, Record{
		seq = seq,
		source = source,
		round = round,
		unix_nano = time.time_to_unix_nano(time.now()),
		command = cmd,
	})
	log.next_seq = seq + 1
	return seq
}

step_count :: proc(log : ^Log) -> int {
	return len(log.records)
}

record_at :: proc(log : ^Log, index : int) -> ^Record {
	if index < 0 || index >= len(log.records) {
		return nil
	}
	return &log.records[index]
}

state_at :: proc(log : ^Log, step : int) -> (framework.Snapshot, bool) {
	result := framework.clone_framework(&log.anchor)
	limit := clamp(step, 0, len(log.records))
	for record, index in log.records[:limit] {
		cloned := command.clone_command(record.command)
		cloned.applied = false
		applied := command.apply(&result, &cloned)
		command.destroy_command(&cloned)
		if !applied {
			framework.destroy_framework(&result)
			set_error("命令 %d 回放失败: %v", index, record.command.kind)
			return {}, false
		}
	}
	return result, true
}

save_log :: proc(log : ^Log, path : string) -> bool {
	clear_error()
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)

	anchor_row := Anchor_Row{
		kind = "anchor",
		framework = log.anchor,
	}
	anchor_data, anchor_error := json.marshal(anchor_row, {use_enum_names = true})
	if anchor_error != nil {
		set_error("锚点 JSON 序列化失败")
		return false
	}
	strings.write_bytes(&builder, anchor_data)
	delete(anchor_data)

	for record in log.records {
		row := Record_Row{
			kind = "command",
			seq = record.seq,
			source = record.source,
			round = record.round,
			unix_nano = record.unix_nano,
			command = record.command,
		}
		row_data, row_error := json.marshal(row, {use_enum_names = true})
		if row_error != nil {
			set_error("第 %d 条命令序列化失败", record.seq)
			return false
		}
		strings.write_string(&builder, "\n")
		strings.write_bytes(&builder, row_data)
		delete(row_data)
	}
	strings.write_string(&builder, "\n")

	if os.write_entire_file(path, strings.to_string(builder)) != nil {
		set_error("无法写入日志文件: %s", path)
		return false
	}
	return true
}

load_log :: proc(path : string) -> (Log, bool) {
	clear_error()
	data, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {
		set_error("无法读取日志文件: %s", path)
		return {}, false
	}
	defer delete(data)

	log : Log
	started := false
	line_start := 0

	for index in 0 ..= len(data) {
		if index < len(data) && data[index] != '\n' {
			continue
		}
		line := strings.trim_space(string(data[line_start:index]))
		line_start = index + 1
		if line == "" {
			continue
		}

		if !started {
			anchor_row : Anchor_Row
			if json.unmarshal(transmute([]byte)line, &anchor_row) != nil {
				set_error("日志锚点解析失败: %s", path)
				return {}, false
			}
			if anchor_row.kind != "anchor" {
				framework.destroy_framework(&anchor_row.framework)
				set_error("日志首行不是锚点: %s", path)
				return {}, false
			}
			log.anchor = anchor_row.framework
			started = true
			continue
		}

		row : Record_Row
		if json.unmarshal(transmute([]byte)line, &row) != nil {
			destroy_log(&log)
			set_error("日志第 %d 条命令解析失败: %s", len(log.records) + 1, path)
			return {}, false
		}
		if row.kind != "command" {
			command.destroy_command(&row.command)
			destroy_log(&log)
			set_error("日志行类型非法: %s", path)
			return {}, false
		}
		append(&log.records, Record{
			seq = row.seq,
			source = row.source,
			round = row.round,
			unix_nano = row.unix_nano,
			command = row.command,
		})
		log.next_seq = row.seq + 1
	}

	if !started {
		set_error("日志文件为空: %s", path)
		return {}, false
	}
	return log, true
}

log_filename :: proc(name : string, round : u64, allocator := context.allocator) -> string {
	stem := framework.snapshot_stem(name, round, allocator)
	defer delete(stem, allocator)
	return fmt.aprintf("%s%s", stem, LOG_SUFFIX, allocator = allocator)
}

parse_log_name :: proc(filename : string) -> (name : string, round : u64, ok : bool) {
	return framework.parse_stamped_name(filename, LOG_SUFFIX)
}

list_log_files :: proc(dir : string) -> ([]string, bool) {
	files, ok := framework.list_files(dir, LOG_SUFFIX)
	if !ok {
		set_error("%s", framework.get_error())
		return nil, false
	}
	return files, true
}
