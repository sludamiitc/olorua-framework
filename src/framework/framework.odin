package framework

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:time/timezone"
import "../model"

FRAMEWORK_DIR :: "resource/snapshots"

FRAMEWORK_SUFFIX :: ".json"

Framework :: struct {
	name : string `json:"name"`,
	framework_param : model.FrameworkParameter `json:"framework_param"`,
	systems : []System `json:"systems"`,
}

System :: struct {
	system_id : string `json:"system_id"`,
	rule : string `json:"rule"`,
	time_clock : f64 `json:"time_clock"`,
	parameters : []model.Param `json:"parameters"`,
	statement : string `json:"statement"`,
	events : []model.SystemEvent `json:"events"`,
}

Snapshot :: Framework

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

empty_framework :: proc() -> Framework {
	return Framework{
		name = strings.clone("新建框架"),
		framework_param = model.FrameworkParameter{time_delta = 1.0, real_time_delta = 0.0},
	}
}

create_system :: proc(system_id : string) -> System {
	return System{
		system_id = strings.clone(system_id),
		rule = strings.clone(""),
		statement = strings.clone(""),
	}
}

validate_framework :: proc(fw : ^Framework) -> bool {
	clear_error()
	if fw == nil {
		set_error("框架为空")
		return false
	}
	if math.is_nan(fw.framework_param.time_delta) || math.is_inf(fw.framework_param.time_delta) ||
	   fw.framework_param.time_delta < 0.0 {
		set_error("framework_param.time_delta 必须是不小于 0 的有限数值")
		return false
	}
	if math.is_nan(fw.framework_param.real_time_delta) || math.is_inf(fw.framework_param.real_time_delta) ||
	   fw.framework_param.real_time_delta < 0.0 {
		set_error("framework_param.real_time_delta 必须是不小于 0 的有限数值")
		return false
	}
	if len(fw.systems) == 0 {
		set_error("框架至少需要一个系统")
		return false
	}
	for &system, index in fw.systems {
		if system.system_id == "" {
			set_error("systems[%d].system_id 不能为空", index)
			return false
		}
		if system.rule == "" {
			set_error("systems[%d].rule 不能为空", index)
			return false
		}
		for &param, param_index in system.parameters {
			if param.param == "" {
				set_error("systems[%d].parameters[%d].param 不能为空", index, param_index)
				return false
			}
			if math.is_nan(param.value) || math.is_inf(param.value) {
				set_error("systems[%d].parameters[%d].value 必须是有限数值", index, param_index)
				return false
			}
		}
		for &event, event_index in system.events {
			if event.event_description == "" {
				set_error("systems[%d].events[%d].event_description 不能为空", index, event_index)
				return false
			}
			for &param, param_index in event.delta_parameters {
				if param.param == "" {
					set_error("systems[%d].events[%d].delta_parameters[%d].param 不能为空",
						index, event_index, param_index)
					return false
				}
				if math.is_nan(param.value) || math.is_inf(param.value) {
					set_error("systems[%d].events[%d].delta_parameters[%d].value 必须是有限数值",
						index, event_index, param_index)
					return false
				}
			}
		}
		for &previous in fw.systems[:index] {
			if previous.system_id == system.system_id {
				set_error("systems[%d].system_id 与前面的系统重复: %s", index, system.system_id)
				return false
			}
		}
	}
	return true
}

load_framework :: proc(path : string) -> (Snapshot, bool) {
	clear_error()

	data, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {
		set_error("无法读取快照文件: %s", path)
		return {}, false
	}
	defer delete(data)

	loaded : Snapshot
	unmarshal_error := json.unmarshal(data, &loaded, spec = .JSON, allocator = context.allocator)
	if unmarshal_error != nil {
		destroy_framework(&loaded)
		set_error("快照文件 JSON 解析失败: %s", path)
		return {}, false
	}
	if !validate_framework(&loaded) {
		destroy_framework(&loaded)
		return {}, false
	}
	return loaded, true
}

save_framework :: proc(fw : ^Framework, path : string) -> bool {
	clear_error()
	if !validate_framework(fw) {
		return false
	}

	data, marshal_error := json.marshal(fw^, {pretty = true, use_spaces = true, spaces = 2})
	if marshal_error != nil {
		set_error("框架 JSON 序列化失败")
		return false
	}
	defer delete(data)

	if os.write_entire_file(path, data) != nil {
		set_error("无法写入框架文件: %s", path)
		return false
	}
	return true
}

destroy_framework :: proc(fw : ^Framework) {
	if fw == nil {
		return
	}
	delete(fw.name)
	for &system in fw.systems {
		destroy_system(&system)
	}
	delete(fw.systems)
	fw^ = {}
}

destroy_system :: proc(system : ^System) {
	delete(system.system_id)
	delete(system.rule)
	delete(system.statement)
	for &param in system.parameters {
		delete(param.param)
	}
	delete(system.parameters)
	for &event in system.events {
		delete(event.event_description)
		for &param in event.delta_parameters {
			delete(param.param)
		}
		delete(event.delta_parameters)
	}
	delete(system.events)
	system^ = {}
}

clone_param :: proc(param : model.Param, allocator := context.allocator) -> model.Param {
	return model.Param{
		param = strings.clone(param.param, allocator),
		value = param.value,
	}
}

clone_params :: proc(params : []model.Param, allocator := context.allocator) -> []model.Param {
	if len(params) == 0 {
		return nil
	}
	cloned := make([]model.Param, len(params), allocator)
	for param, index in params {
		cloned[index] = clone_param(param, allocator)
	}
	return cloned
}

clone_event :: proc(event : model.SystemEvent, allocator := context.allocator) -> model.SystemEvent {
	return model.SystemEvent{
		event_description = strings.clone(event.event_description, allocator),
		delta_parameters = clone_params(event.delta_parameters, allocator),
	}
}

clone_events :: proc(events : []model.SystemEvent, allocator := context.allocator) -> []model.SystemEvent {
	if len(events) == 0 {
		return nil
	}
	cloned := make([]model.SystemEvent, len(events), allocator)
	for event, index in events {
		cloned[index] = clone_event(event, allocator)
	}
	return cloned
}

clone_system :: proc(system : System) -> System {
	return System{
		system_id = strings.clone(system.system_id),
		rule = strings.clone(system.rule),
		time_clock = system.time_clock,
		parameters = clone_params(system.parameters),
		statement = strings.clone(system.statement),
		events = clone_events(system.events),
	}
}

clone_framework :: proc(fw : ^Framework) -> Framework {
	result := Framework{
		name = strings.clone(fw.name),
		framework_param = fw.framework_param,
	}
	if len(fw.systems) > 0 {
		result.systems = make([]System, len(fw.systems))
		for &system, index in fw.systems {
			result.systems[index] = clone_system(system)
		}
	}
	return result
}

append_system :: proc(fw : ^Framework, system : System, index : int = -1) {
	at := index
	if at < 0 || at > len(fw.systems) {
		at = len(fw.systems)
	}
	systems := make([]System, len(fw.systems) + 1)
	copy(systems[:at], fw.systems[:at])
	systems[at] = system
	copy(systems[at + 1 :], fw.systems[at:])
	delete(fw.systems)
	fw.systems = systems
}

remove_system :: proc(fw : ^Framework, index : int) {
	if index < 0 || index >= len(fw.systems) {
		return
	}
	destroy_system(&fw.systems[index])
	systems := make([]System, len(fw.systems) - 1)
	copy(systems[:index], fw.systems[:index])
	copy(systems[index:], fw.systems[index + 1 :])
	delete(fw.systems)
	fw.systems = systems
	if len(fw.systems) == 0 {
		fw.systems = nil
	}
}

duplicate_system :: proc(fw : ^Framework, index : int) {
	if index < 0 || index >= len(fw.systems) {
		return
	}
	append_system(fw, clone_system(fw.systems[index]), index + 1)
}

append_param :: proc(system : ^System, param : model.Param) {
	parameters := make([]model.Param, len(system.parameters) + 1)
	copy(parameters, system.parameters)
	parameters[len(system.parameters)] = param
	delete(system.parameters)
	system.parameters = parameters
}

remove_param :: proc(system : ^System, index : int) {
	if index < 0 || index >= len(system.parameters) {
		return
	}
	delete(system.parameters[index].param)
	parameters := make([]model.Param, len(system.parameters) - 1)
	copy(parameters[:index], system.parameters[:index])
	copy(parameters[index:], system.parameters[index + 1 :])
	delete(system.parameters)
	system.parameters = parameters
	if len(system.parameters) == 0 {
		system.parameters = nil
	}
}

append_event :: proc(system : ^System, event : model.SystemEvent) {
	events := make([]model.SystemEvent, len(system.events) + 1)
	copy(events, system.events)
	events[len(system.events)] = event
	delete(system.events)
	system.events = events
}

remove_event :: proc(system : ^System, index : int) {
	if index < 0 || index >= len(system.events) {
		return
	}
	event := &system.events[index]
	delete(event.event_description)
	for &param in event.delta_parameters {
		delete(param.param)
	}
	delete(event.delta_parameters)
	events := make([]model.SystemEvent, len(system.events) - 1)
	copy(events[:index], system.events[:index])
	copy(events[index:], system.events[index + 1 :])
	delete(system.events)
	system.events = events
	if len(system.events) == 0 {
		system.events = nil
	}
}

append_delta_param :: proc(event : ^model.SystemEvent, param : model.Param) {
	parameters := make([]model.Param, len(event.delta_parameters) + 1)
	copy(parameters, event.delta_parameters)
	parameters[len(event.delta_parameters)] = param
	delete(event.delta_parameters)
	event.delta_parameters = parameters
}

remove_delta_param :: proc(event : ^model.SystemEvent, index : int) {
	if index < 0 || index >= len(event.delta_parameters) {
		return
	}
	delete(event.delta_parameters[index].param)
	parameters := make([]model.Param, len(event.delta_parameters) - 1)
	copy(parameters[:index], event.delta_parameters[:index])
	copy(parameters[index:], event.delta_parameters[index + 1 :])
	delete(event.delta_parameters)
	event.delta_parameters = parameters
	if len(event.delta_parameters) == 0 {
		event.delta_parameters = nil
	}
}

list_files :: proc(dir : string, suffix : string) -> ([]string, bool) {
	clear_error()
	infos, read_error := os.read_all_directory_by_path(dir, context.allocator)
	if read_error != nil {
		set_error("无法读取目录: %s", dir)
		return nil, false
	}
	defer {
		for info in infos {
			os.file_info_delete(info, context.allocator)
		}
		delete(infos)
	}

	names : [dynamic]string
	defer delete(names)
	for info in infos {
		if info.type == .Regular && strings.has_suffix(info.name, suffix) {
			append(&names, strings.clone(info.name))
		}
	}

	files := names[:]
	slice.sort_by(files, proc(a, b : string) -> bool {
		return strings.compare(a, b) < 0
	})
	result := slice.clone(files, context.allocator)
	return result, true
}

Entry :: struct {
	file : string,
	name : string,
	round : u64,
	has_round : bool,
	stamp : string,
	size : i64,
}

list_entries :: proc(dir : string, suffix : string) -> ([]Entry, bool) {
	clear_error()
	infos, read_error := os.read_all_directory_by_path(dir, context.allocator)
	if read_error != nil {
		set_error("无法读取目录: %s", dir)
		return nil, false
	}
	defer {
		for info in infos {
			os.file_info_delete(info, context.allocator)
		}
		delete(infos)
	}

	entries : [dynamic]Entry
	defer delete(entries)
	for info in infos {
		if info.type != .Regular || !strings.has_suffix(info.name, suffix) {
			continue
		}
		entry := Entry{
			file = strings.clone(info.name),
			size = info.size,
		}
		parsed_name, round, has_round := parse_stamped_name(info.name, suffix)
		entry.name = parsed_name
		entry.round = round
		entry.has_round = has_round
		entry.stamp = stamped_text(info.name, suffix)
		append(&entries, entry)
	}

	result := slice.clone(entries[:], context.allocator)
	slice.sort_by(result, proc(a, b : Entry) -> bool {
		return strings.compare(a.stamp, b.stamp) > 0
	})
	return result, true
}

destroy_entries :: proc(entries : []Entry) {
	for &entry in entries {
		delete(entry.file)
		delete(entry.name)
		delete(entry.stamp)
	}
	delete(entries)
}

stamped_text :: proc(filename : string, suffix : string) -> string {
	stamp := ""
	if strings.has_suffix(filename, suffix) {
		stem := filename[:len(filename) - len(suffix)]
		sep := strings.last_index_byte(stem, '_')
		if sep >= 0 && stamp_valid(stem[sep + 1:]) {
			stamp = stem[sep + 1:]
		}
	}
	if len(stamp) != 15 {
		return strings.clone("")
	}
	return fmt.aprintf(
		"%s-%s-%s %s:%s:%s",
		stamp[0:4],
		stamp[4:6],
		stamp[6:8],
		stamp[9:11],
		stamp[11:13],
		stamp[13:15],
	)
}

list_framework_files :: proc(dir : string) -> ([]string, bool) {
	return list_files(dir, FRAMEWORK_SUFFIX)
}

destroy_file_list :: proc(files : []string) {
	for file in files {
		delete(file)
	}
	delete(files)
}

file_path :: proc(dir, filename : string, allocator := context.allocator) -> string {
	return fmt.aprintf("%s/%s", dir, filename, allocator = allocator)
}

timestamp_stamp :: proc(allocator := context.allocator) -> string {
	date_time, date_time_ok := time.time_to_datetime(time.now())
	if !date_time_ok {
		return strings.clone("00000000-000000", allocator)
	}

	year := int(date_time.year)
	month := int(date_time.month)
	day := int(date_time.day)
	hour := int(date_time.hour)
	minute := int(date_time.minute)
	second := int(date_time.second)

	region, region_ok := timezone.region_load("local")
	if region_ok {
		local_time, local_ok := timezone.datetime_to_tz(date_time, region)
		if local_ok {
			year = int(local_time.year)
			month = int(local_time.month)
			day = int(local_time.day)
			hour = int(local_time.hour)
			minute = int(local_time.minute)
			second = int(local_time.second)
		}
		timezone.region_destroy(region)
	}

	return fmt.aprintf("%04d%02d%02d-%02d%02d%02d", year, month, day, hour, minute, second,
		allocator = allocator)
}

sanitize_name :: proc(name : string, allocator := context.allocator) -> string {
	builder := strings.builder_make(allocator)
	defer strings.builder_destroy(&builder)
	for r in name {
		invalid := r < 32
		switch r {
		case '\\', '/', ':', '*', '?', '"', '<', '>', '|':
			invalid = true
		}
		if invalid {
			strings.write_rune(&builder, '_')
		} else {
			strings.write_rune(&builder, r)
		}
	}
	text := strings.trim_right(strings.to_string(builder), " .")
	if text == "" {
		return strings.clone("untitled", allocator)
	}
	return strings.clone(text, allocator)
}

snapshot_stem :: proc(name : string, round : u64, allocator := context.allocator) -> string {
	safe := sanitize_name(name, allocator)
	defer delete(safe, allocator)
	stamp := timestamp_stamp(allocator)
	defer delete(stamp, allocator)
	return fmt.aprintf("%s_r%d_%s", safe, round, stamp, allocator = allocator)
}

snapshot_filename :: proc(name : string, round : u64, allocator := context.allocator) -> string {
	stem := snapshot_stem(name, round, allocator)
	defer delete(stem, allocator)
	return fmt.aprintf("%s%s", stem, FRAMEWORK_SUFFIX, allocator = allocator)
}

stamp_valid :: proc(stamp : string) -> bool {
	if len(stamp) != 15 || stamp[8] != '-' {
		return false
	}
	for r, index in stamp {
		if index == 8 {
			continue
		}
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}

parse_stamped_name :: proc(filename : string, suffix : string) -> (name : string, round : u64, ok : bool) {
	if !strings.has_suffix(filename, suffix) {
		return strings.clone(filename), 0, false
	}
	stem := filename[:len(filename) - len(suffix)]
	stamp_sep := strings.last_index_byte(stem, '_')
	if stamp_sep < 0 {
		return strings.clone(stem), 0, false
	}
	if !stamp_valid(stem[stamp_sep + 1:]) {
		return strings.clone(stem), 0, false
	}

	prefix := stem[:stamp_sep]
	round_sep := strings.last_index_byte(prefix, '_')
	if round_sep < 0 {
		return strings.clone(stem), 0, false
	}
	round_text := prefix[round_sep + 1:]
	if len(round_text) < 2 || round_text[0] != 'r' {
		return strings.clone(stem), 0, false
	}
	value, value_ok := strconv.parse_u64(round_text[1:])
	if !value_ok {
		return strings.clone(stem), 0, false
	}
	return strings.clone(prefix[:round_sep]), value, true
}

parse_snapshot_name :: proc(filename : string) -> (name : string, round : u64, ok : bool) {
	return parse_stamped_name(filename, FRAMEWORK_SUFFIX)
}

unique_file_path :: proc(dir, filename : string, allocator := context.allocator) -> string {
	path := file_path(dir, filename, allocator)
	if !os.exists(path) {
		return path
	}
	delete(path, allocator)

	dot := strings.last_index_byte(filename, '.')
	stem := filename
	extension := ""
	if dot > 0 {
		stem = filename[:dot]
		extension = filename[dot:]
	}

	stamp_sep := strings.last_index_byte(stem, '_')
	round_sep := -1
	if stamp_sep > 0 && stamp_valid(stem[stamp_sep + 1:]) {
		prefix := stem[:stamp_sep]
		round_sep = strings.last_index_byte(prefix, '_')
	}

	for index in 2 ..= 999 {
		if round_sep > 0 {
			path = fmt.aprintf(
				"%s/%s_%d%s%s",
				dir,
				stem[:round_sep],
				index,
				stem[round_sep:],
				extension,
				allocator = allocator,
			)
		} else {
			path = fmt.aprintf("%s/%s_%d%s", dir, stem, index, extension, allocator = allocator)
		}
		if !os.exists(path) {
			return path
		}
		delete(path, allocator)
	}
	return file_path(dir, filename, allocator)
}
