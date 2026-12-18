package sim
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
LOG_DIR :: "resource/logs"

LOG_SUFFIX :: ".jsonl"

log_last_error : string

get_log_error :: proc() -> string {
	return log_last_error
}

clear_log_error :: proc() {
	delete(log_last_error)
	log_last_error = ""
}

set_log_error :: proc(format : string, args : ..any) {
	delete(log_last_error)
	log_last_error = fmt.aprintf(format, ..args)
}

Source :: enum {
	User,
	Agent,
	Test,
	Framework,
	Environment,
}

Log_Header :: struct {
	model : string `json:"model"`,
	base_url : string `json:"base_url"`,
	reasoning_effort : string `json:"reasoning_effort"`,
	max_tokens : int `json:"max_tokens"`,
	temperature : f64 `json:"temperature"`,
	tool_round_limit : int `json:"tool_round_limit"`,
	framework_hash : u64 `json:"framework_hash"`,
	created_unix_nano : i64 `json:"created_unix_nano"`,
}

Record :: struct {
	seq : u64 `json:"seq"`,
	source : Source `json:"source"`,
	round : u64 `json:"round"`,
	unix_nano : i64 `json:"unix_nano"`,
	command : Command `json:"command"`,
}

Log :: struct {
	header : Log_Header,
	anchor : Framework,
	records : [dynamic]Record,
	next_seq : u64,
}

Header_Row :: struct {
	kind : string `json:"kind"`,
	header : Log_Header `json:"header"`,
}

clone_header :: proc(header : Log_Header, allocator := context.allocator) -> Log_Header {
	return Log_Header{
		model = strings.clone(header.model, allocator),
		base_url = strings.clone(header.base_url, allocator),
		reasoning_effort = strings.clone(header.reasoning_effort, allocator),
		max_tokens = header.max_tokens,
		temperature = header.temperature,
		tool_round_limit = header.tool_round_limit,
		framework_hash = header.framework_hash,
		created_unix_nano = header.created_unix_nano,
	}
}

destroy_header :: proc(header : ^Log_Header, allocator := context.allocator) {
	delete(header.model, allocator)
	delete(header.base_url, allocator)
	delete(header.reasoning_effort, allocator)
	header^ = {}
}

Anchor_Row :: struct {
	kind : string `json:"kind"`,
	framework : Framework `json:"framework"`,
}

Record_Row :: struct {
	kind : string `json:"kind"`,
	seq : u64 `json:"seq"`,
	source : Source `json:"source"`,
	round : u64 `json:"round"`,
	unix_nano : i64 `json:"unix_nano"`,
	command : Command `json:"command"`,
}

init_log :: proc(fw : ^Framework, header : Log_Header) -> Log {
	cloned := clone_header(header)
	if cloned.framework_hash == 0 {
		cloned.framework_hash = hash_framework(fw)
	}
	if cloned.created_unix_nano == 0 {
		cloned.created_unix_nano = time.time_to_unix_nano(time.now())
	}
	return Log{header = cloned, anchor = clone_framework(fw)}
}

destroy_log :: proc(log : ^Log) {
	destroy_header(&log.header)
	destroy_framework(&log.anchor)
	for &record in log.records {
		destroy_command(&record.command)
	}
	delete(log.records)
	log^ = {}
}

append_command :: proc(log : ^Log, source : Source, round : u64, cmd : Command) -> u64 {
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

state_at :: proc(log : ^Log, step : int) -> (Snapshot, bool) {
	result := clone_framework(&log.anchor)
	limit := clamp(step, 0, len(log.records))
	for record, index in log.records[:limit] {
		cloned := clone_command(record.command)
		cloned.applied = false
		applied := command_apply(&result, &cloned)
		destroy_command(&cloned)
		if !applied {
			destroy_framework(&result)
			set_log_error("命令 %d 回放失败: %v", index, record.command.kind)
			return {}, false
		}
	}
	return result, true
}

save_log_file :: proc(log : ^Log, path : string) -> bool {
	clear_log_error()
	builder := strings.builder_make()
	defer strings.builder_destroy(&builder)

	header_row := Header_Row{
		kind = "header",
		header = log.header,
	}
	header_data, header_error := json.marshal(header_row, {use_enum_names = true})
	if header_error != nil {
		set_log_error("头部 JSON 序列化失败")
		return false
	}
	strings.write_bytes(&builder, header_data)
	delete(header_data)
	strings.write_string(&builder, "\n")

	anchor_row := Anchor_Row{
		kind = "anchor",
		framework = log.anchor,
	}
	anchor_data, anchor_error := json.marshal(anchor_row, {use_enum_names = true})
	if anchor_error != nil {
		set_log_error("锚点 JSON 序列化失败")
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
			set_log_error("第 %d 条命令序列化失败", record.seq)
			return false
		}
		strings.write_string(&builder, "\n")
		strings.write_bytes(&builder, row_data)
		delete(row_data)
	}
	strings.write_string(&builder, "\n")

	if os.write_entire_file(path, strings.to_string(builder)) != nil {
		set_log_error("无法写入日志文件: %s", path)
		return false
	}
	return true
}

load_log_file :: proc(path : string) -> (Log, bool) {
	clear_log_error()
	data, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {
		set_log_error("无法读取日志文件: %s", path)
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
			probe : struct {
				kind : string `json:"kind"`,
			}
			if json.unmarshal(transmute([]byte)line, &probe) == nil && probe.kind == "header" {
				header_row : Header_Row
				if json.unmarshal(transmute([]byte)line, &header_row) != nil {
					set_log_error("日志头部解析失败: %s", path)
					return {}, false
				}
				log.header = clone_header(header_row.header)
				continue
			}
			anchor_row : Anchor_Row
			if json.unmarshal(transmute([]byte)line, &anchor_row) != nil {
				set_log_error("日志锚点解析失败: %s", path)
				return {}, false
			}
			if anchor_row.kind != "anchor" {
				destroy_framework(&anchor_row.framework)
				set_log_error("日志首行不是锚点: %s", path)
				return {}, false
			}
			log.anchor = anchor_row.framework
			started = true
			continue
		}

		row : Record_Row
		if json.unmarshal(transmute([]byte)line, &row) != nil {
			destroy_log(&log)
			set_log_error("日志第 %d 条命令解析失败: %s", len(log.records) + 1, path)
			return {}, false
		}
		if row.kind != "command" {
			destroy_command(&row.command)
			destroy_log(&log)
			set_log_error("日志行类型非法: %s", path)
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
		set_log_error("日志文件为空: %s", path)
		return {}, false
	}
	return log, true
}

log_filename :: proc(name : string, round : u64, allocator := context.allocator) -> string {
	stem := snapshot_stem(name, round, allocator)
	defer delete(stem, allocator)
	return fmt.aprintf("%s%s", stem, LOG_SUFFIX, allocator = allocator)
}

parse_log_name :: proc(filename : string) -> (name : string, round : u64, ok : bool) {
	return parse_stamped_name(filename, LOG_SUFFIX)
}

list_log_files :: proc(dir : string) -> ([]string, bool) {
	files, ok := list_files(dir, LOG_SUFFIX)
	if !ok {
		set_log_error("%s", get_log_error())
		return nil, false
	}
	return files, true
}
