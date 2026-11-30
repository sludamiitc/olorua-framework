package gui

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import im "vendor:imgui"
import "../command"
import "../config"
import "../engine"
import "../framework"
import "../history"
import "../inference"
import "../model"

clear_buffer :: proc(buf : []u8) {
	for i in 0 ..< len(buf) {
		buf[i] = 0
	}
}

buffer_text :: proc(buf : []u8) -> string {
	return strings.clone_from_cstring(cstring(raw_data(buf)))
}

set_buffer :: proc(buf : []u8, text : string) {
	for i in 0 ..< len(buf) {
		buf[i] = 0
	}
	count := min(len(text), len(buf) - 1)
	for i in 0 ..< count {
		buf[i] = text[i]
	}
}

replace_string_from_buffer :: proc(dst : ^string, buf : []u8) {
	text := strings.clone_from_cstring(cstring(raw_data(buf)))
	delete(dst^)
	dst^ = text
}

refresh_libraries :: proc() {
	snapshots, snapshot_ok := framework.list_entries(
		framework.FRAMEWORK_DIR,
		framework.FRAMEWORK_SUFFIX,
	)
	if snapshot_ok {
		framework.destroy_entries(state.snapshot_entries)
		state.snapshot_entries = snapshots
		state.snapshot_selected = -1
	} else {
		log_line("读取快照库失败：%s", framework.get_error())
	}

	logs, log_ok := framework.list_entries(history.LOG_DIR, history.LOG_SUFFIX)
	if log_ok {
		framework.destroy_entries(state.log_entries)
		state.log_entries = logs
		state.log_selected = -1
	} else {
		log_line("读取日志库失败：%s", framework.get_error())
	}
}

refresh_runtimes :: proc() {
	engine.copy_runtime_infos(&state.runtimes)
	found := false
	for &info in state.runtimes {
		if info.id == state.selected_runtime_id {
			found = true
			state.fw_phase = info.phase
			state.fw_round = info.round
			break
		}
	}
	if !found {
		state.selected_runtime_id = 0
		state.fw_loaded = false
		state.fw_phase = .Idle
		state.fw_round = 0
	}
}

selected_runtime :: proc() -> ^engine.Runtime {
	if state.selected_runtime_id == 0 {
		return nil
	}
	return engine.find_runtime(state.selected_runtime_id)
}

selected_info :: proc() -> ^engine.Runtime_Info {
	for &info in state.runtimes {
		if info.id == state.selected_runtime_id {
			return &info
		}
	}
	return nil
}

select_runtime_view :: proc() {
	runtime := selected_runtime()
	if runtime == nil {
		state.fw_loaded = false
		return
	}
	version := engine.runtime_snapshot_version(runtime)
	engine.copy_runtime_snapshot(runtime, &state.snapshot)
	state.snapshot_version = version
	state.selected_system = 0
	captured, captured_ok := engine.capture_runtime(runtime)
	if captured_ok {
		framework.destroy_framework(&state.fw)
		state.fw = captured
		state.fw_loaded = true
	} else {
		build_framework_from_snapshot()
	}
	refresh_system_buffers()
}

sync_selected_framework :: proc(force_buffers : bool = false) {
	runtime := selected_runtime()
	if runtime == nil {
		state.fw_loaded = false
		return
	}
	captured, captured_ok := engine.capture_runtime(runtime)
	if captured_ok {
		framework.destroy_framework(&state.fw)
		state.fw = captured
		state.fw_loaded = true
		if force_buffers || !im.IsAnyItemActive() {
			refresh_system_buffers()
		}
	}
}

build_framework_from_snapshot :: proc() {
	framework.destroy_framework(&state.fw)
	state.fw = framework.Framework{name = strings.clone(state.snapshot.framework_name)}
	if len(state.snapshot.systems) > 0 {
		state.fw.systems = make([]framework.System, len(state.snapshot.systems))
		for &source, index in state.snapshot.systems {
			state.fw.systems[index] = framework.System{
				system_id = strings.clone(source.system_id),
				rule = strings.clone(""),
				time_clock = source.time_clock,
				parameters = framework.clone_params(source.parameters),
				statement = strings.clone(source.statement),
				events = engine.clone_system_events(source.events),
			}
		}
	}
	state.fw_loaded = true
}

apply_snapshot_state :: proc() {
	if !state.fw_loaded {
		return
	}
	if len(state.snapshot.systems) != len(state.fw.systems) {
		return
	}
	for &system, index in state.fw.systems {
		source := &state.snapshot.systems[index]
		if system.system_id != source.system_id {
			return
		}
		delete(system.statement)
		system.statement = strings.clone(source.statement)
		system.time_clock = source.time_clock
		inference.destroy_params(system.parameters)
		system.parameters = framework.clone_params(source.parameters)
		for &event in system.events {
			inference.destroy_human_system_event(&event)
		}
		delete(system.events)
		system.events = engine.clone_system_events(source.events)
	}
	if !im.IsAnyItemActive() {
		refresh_system_buffers()
	}
}

refresh_system_buffers :: proc() {
	if !state.fw_loaded || state.selected_system < 0 || state.selected_system >= len(state.fw.systems) {
		state.selected_system = -1
		clear_buffer(state.system_id_buf[:])
		clear_buffer(state.rule_buf[:])
		clear_buffer(state.statement_buf[:])
		refresh_param_buffers()
		refresh_event_buffers()
		return
	}
	system := &state.fw.systems[state.selected_system]
	set_buffer(state.system_id_buf[:], system.system_id)
	set_buffer(state.rule_buf[:], system.rule)
	set_buffer(state.statement_buf[:], system.statement)
	refresh_param_buffers()
	refresh_event_buffers()
}

refresh_param_buffers :: proc() {
	if !state.fw_loaded || state.selected_system < 0 || state.selected_system >= len(state.fw.systems) {
		resize(&state.param_buffers, 0)
		return
	}
	parameters := state.fw.systems[state.selected_system].parameters
	resize(&state.param_buffers, len(parameters))
	for index in 0 ..< len(parameters) {
		set_buffer(state.param_buffers[index].name[:], parameters[index].param)
	}
}

refresh_event_buffers :: proc() {
	if !state.fw_loaded || state.selected_system < 0 || state.selected_system >= len(state.fw.systems) {
		for &event_buffer in state.event_buffers {
			delete(event_buffer.delta_names)
		}
		resize(&state.event_buffers, 0)
		return
	}
	events := state.fw.systems[state.selected_system].events
	old_count := len(state.event_buffers)
	new_count := len(events)
	for index in new_count ..< old_count {
		delete(state.event_buffers[index].delta_names)
	}
	resize(&state.event_buffers, new_count)
	for index in 0 ..< new_count {
		event_buffer := &state.event_buffers[index]
		set_buffer(event_buffer.description[:], events[index].event_description)
		resize(&event_buffer.delta_names, len(events[index].delta_parameters))
		for delta_index in 0 ..< len(events[index].delta_parameters) {
			set_buffer(event_buffer.delta_names[delta_index][:],
				events[index].delta_parameters[delta_index].param)
		}
		clear_buffer(event_buffer.new_delta_name[:])
		event_buffer.new_delta_value = 0
	}
}

make_param :: proc(name : string, value : f64) -> model.Param {
	return model.Param{param = strings.clone(name), value = value}
}

make_param_list :: proc(name : string, value : f64) -> []model.Param {
	params := make([]model.Param, 1)
	params[0] = make_param(name, value)
	return params
}

make_event :: proc(description : string) -> model.SystemEvent {
	return model.SystemEvent{event_description = strings.clone(description)}
}

submit_command :: proc(cmd : command.Command) {
	runtime := selected_runtime()
	if runtime == nil {
		value := cmd
		command.destroy_command(&value)
		log_line("没有选中的内存实例")
		return
	}
	value := cmd
	if !engine.apply_runtime_command(runtime, &value) {
		command.destroy_command(&value)
		log_line("命令未执行：实例正在推理或状态不一致")
		return
	}
	sync_selected_framework(true)
}

runtime_is_idle :: proc() -> bool {
	return state.fw_loaded && state.fw_phase == .Idle && selected_runtime() != nil && !engine.runtime_busy(selected_runtime())
}

default_export_filename :: proc(kind : Export_Kind) -> string {
	info := selected_info()
	name := "runtime"
	round : u64 = 0
	if info != nil {
		name = info.name
		round = info.round
	}
	if kind == .Snapshot {
		return framework.snapshot_filename(name, round)
	}
	return history.log_filename(name, round)
}

export_dir :: proc(kind : Export_Kind) -> string {
	if kind == .Snapshot {
		return framework.FRAMEWORK_DIR
	}
	return history.LOG_DIR
}

do_export :: proc(kind : Export_Kind, path : string) -> bool {
	runtime := selected_runtime()
	if runtime == nil {
		log_line("没有选中的内存实例")
		return false
	}
	if kind == .Snapshot {
		snapshot, captured := engine.capture_runtime(runtime)
		if !captured {
			log_line("导出快照失败：实例正在推理")
			return false
		}
		defer framework.destroy_framework(&snapshot)
		if !framework.save_framework(&snapshot, path) {
			log_line("保存快照失败：%s", framework.get_error())
			return false
		}
		log_line("快照已导出：%s", path)
		refresh_libraries()
		return true
	}

	if !engine.export_runtime_log(runtime, path) {
		log_line("导出日志失败：实例正在推理或文件不可写")
		return false
	}
	log_line("日志已导出：%s", path)
	refresh_libraries()
	return true
}

open_export :: proc(kind : Export_Kind) {
	if selected_runtime() == nil {
		log_line("没有选中的内存实例")
		return
	}
	state.export_kind = kind
	delete(state.export_filename)
	state.export_filename = default_export_filename(kind)
	state.export_requested = true
}

request_delete :: proc(kind : Export_Kind, file : string) {
	delete(state.delete_file)
	state.delete_file = strings.clone(file)
	state.delete_kind = kind
	state.delete_requested = true
}

confirm_delete :: proc() {
	if state.delete_file == "" {
		return
	}
	path := framework.file_path(export_dir(state.delete_kind), state.delete_file)
	if os.remove(path) != nil {
		log_line("删除失败：%s", state.delete_file)
	} else {
		log_line("已删除 %s", state.delete_file)
		if state.delete_kind == .Log {
			index := find_document(.Log, state.delete_file)
			if index >= 0 {
				close_document(index)
			}
		}
	}
	delete(path)
	delete(state.delete_file)
	state.delete_file = ""
	refresh_libraries()
}

open_library_directory :: proc(kind : Export_Kind) {
	process, process_error := os.process_start({command = []string{"explorer.exe", export_dir(kind)}})
	if process_error != nil {
		log_line("无法打开目录：%s", export_dir(kind))
		return
	}
	_, _ = os.process_wait(process, 50 * time.Millisecond)
}

instantiate_selected :: proc() {
	if state.snapshot_selected < 0 || state.snapshot_selected >= len(state.snapshot_entries) {
		log_line("未选择快照文件")
		return
	}
	entry := state.snapshot_entries[state.snapshot_selected]
	path := framework.file_path(framework.FRAMEWORK_DIR, entry.file)

	loaded, loaded_ok := framework.load_framework(path)
	if !loaded_ok {
		log_line("载入框架失败：%s", framework.get_error())
		delete(path)
		return
	}
	defer framework.destroy_framework(&loaded)

	if !config.validate_config(&config.config) {
		log_line("运行配置无效：%s", config.get_error())
		delete(path)
		return
	}

	runtime := engine.create_runtime(&loaded, &config.config)
	if runtime == nil {
		log_line("实例化失败：无法创建运行时")
		delete(path)
		return
	}

	refresh_runtimes()
	state.selected_runtime_id = runtime.id
	state.selected_system = 0
	select_runtime_view()
	log_line("已实例化 %s（实例 #%d）", entry.file, runtime.id)
	delete(path)
}

delete_selected_runtime :: proc() {
	runtime := selected_runtime()
	if runtime == nil {
		return
	}
	id := runtime.id
	name := strings.clone(runtime.name)
	if engine.destroy_runtime(id) {
		log_line("已删除实例 #%d %s", id, name)
	} else {
		log_line("删除实例失败：实例正在推理")
	}
	delete(name)
	state.selected_runtime_id = 0
	state.fw_loaded = false
	refresh_runtimes()
}

new_framework :: proc() {
	loaded := framework.empty_framework()
	defer framework.destroy_framework(&loaded)
	if !config.validate_config(&config.config) {
		log_line("运行配置无效：%s", config.get_error())
		return
	}
	runtime := engine.create_runtime(&loaded, &config.config)
	if runtime == nil {
		log_line("新建实例失败")
		return
	}
	refresh_runtimes()
	state.selected_runtime_id = runtime.id
	state.selected_system = 0
	select_runtime_view()
	log_line("已新建空实例 #%d", runtime.id)
}

add_system :: proc() {
	if !runtime_is_idle() || !state.fw_loaded {
		return
	}
	system := framework.System{
		system_id = strings.clone(fmt.aprintf("system_%d", len(state.fw.systems) + 1)),
		rule = strings.clone(""),
		statement = strings.clone(""),
	}
	submit_command(command.Command{
		kind = .AddSystem,
		system_index = i32(len(state.fw.systems)),
		system = system,
	})
	state.selected_system = len(state.fw.systems) - 1
	refresh_system_buffers()
	log_line("已新增系统")
}

duplicate_system :: proc() {
	if !runtime_is_idle() || !state.fw_loaded {
		return
	}
	if state.selected_system < 0 || state.selected_system >= len(state.fw.systems) {
		return
	}
	system := framework.clone_system(state.fw.systems[state.selected_system])
	submit_command(command.Command{
		kind = .AddSystem,
		system_index = i32(state.selected_system + 1),
		system = system,
	})
	state.selected_system += 1
	refresh_system_buffers()
	log_line("已复制系统")
}

delete_system :: proc() {
	if !runtime_is_idle() || !state.fw_loaded {
		return
	}
	if state.selected_system < 0 || state.selected_system >= len(state.fw.systems) {
		return
	}
	index := state.selected_system
	system_id := strings.clone(state.fw.systems[index].system_id)
	submit_command(command.Command{kind = .RemoveSystem, system_index = i32(index)})
	if state.selected_system >= len(state.fw.systems) {
		state.selected_system = len(state.fw.systems) - 1
	}
	refresh_system_buffers()
	log_line("已删除系统 %s", system_id)
	delete(system_id)
}

entry_size_text :: proc(size : i64) -> cstring {
	if size < 1024 * 1024 {
		return fmt_cstring("%.1f KB", f64(size) / 1024.0)
	}
	return fmt_cstring("%.1f MB", f64(size) / (1024.0 * 1024.0))
}

library_table :: proc(entries : []framework.Entry, selected : ^int, kind : Export_Kind) {
	flags := im.TableFlags{.RowBg, .BordersInnerV, .SizingStretchProp, .ScrollY}
	if im.BeginTable(cstring("##library_table"), 4, flags) {
		im.TableSetupColumn(cstring("名称"), {.WidthStretch}, 1.0)
		im.TableSetupColumn(cstring("轮次"), {.WidthFixed}, 52.0 * ui_scale)
		im.TableSetupColumn(cstring("时间"), {.WidthFixed}, 124.0 * ui_scale)
		im.TableSetupColumn(cstring("大小"), {.WidthFixed}, 58.0 * ui_scale)
		im.TableHeadersRow()
		for entry, index in entries {
			im.TableNextRow()
			im.TableSetColumnIndex(0)
			label := entry.name
			if label == "" {
				label = entry.file
			}
			if im.Selectable(fmt_cstring("%s##row%d", label, index), index == selected^, {.SpanAllColumns}) {
				selected^ = index
				if kind == .Log {
					open_log_document(entry.file)
				}
			}
			if im.BeginPopupContextItem(fmt_cstring("##ctx%d", index)) {
				selected^ = index
				if im.MenuItem(cstring("删除"), nil, false, true) {
					request_delete(kind, entry.file)
				}
				if im.MenuItem(cstring("在资源管理器中打开")) {
					open_library_directory(kind)
				}
				im.EndPopup()
			}
			im.TableSetColumnIndex(1)
			if entry.has_round {
				im.Text(cstring("%d"), entry.round)
			} else {
				im.TextDisabled(cstring("—"))
			}
			im.TableSetColumnIndex(2)
			if entry.stamp == "" {
				im.TextDisabled(cstring("—"))
			} else {
				im.TextUnformatted(fmt_cstring("%s", entry.stamp))
			}
			im.TableSetColumnIndex(3)
			im.TextUnformatted(entry_size_text(entry.size))
		}
		im.EndTable()
	}
}

draw_snapshot_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##snapshot_panel"), pos, size, cstring("快照"), ICON_FOLDER)
		im.BeginChild(cstring("##snapshot_table"), im.Vec2{0, -38 * ui_scale}, {.Borders})
		library_table(state.snapshot_entries, &state.snapshot_selected, .Snapshot)
		im.EndChild()

		if im.Button(cstring("刷新")) {
			refresh_libraries()
		}
		im.SameLine()
		im.BeginDisabled(state.snapshot_selected < 0)
		if im.Button(cstring("实例化")) {
			instantiate_selected()
		}
		im.EndDisabled()
		im.SameLine()
		if im.Button(cstring("新建实例")) {
			new_framework()
		}
	end_panel()
}

draw_log_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##log_panel"), pos, size, cstring("日志"), ICON_LIST)
		im.BeginChild(cstring("##log_table"), im.Vec2{0, -38 * ui_scale}, {.Borders})
		library_table(state.log_entries, &state.log_selected, .Log)
		im.EndChild()

		if im.Button(cstring("刷新")) {
			refresh_libraries()
		}
		im.SameLine()
		im.TextDisabled(cstring("第 N 步处理器将在中间打开"))
	end_panel()
}

draw_memory_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##memory_panel"), pos, size, cstring("内存实例"), ICON_LIST)
		im.BeginChild(cstring("##memory_list"), im.Vec2{0, -36}, {.Borders})
		for &info in state.runtimes {
			label := fmt_cstring("%s　#%d　%s　第%d轮", info.name, info.id,
				fmt_cstring(phase_text(info.phase)), info.round)
			if im.Selectable(fmt_cstring("%s##runtime%d", label, info.id), info.id == state.selected_runtime_id) {
				if info.id != state.selected_runtime_id {
					state.selected_runtime_id = info.id
					select_runtime_view()
				}
			}
		}
		im.EndChild()

		im.BeginDisabled(state.selected_runtime_id == 0)
		if im.Button(cstring("导出快照")) {
			open_export(.Snapshot)
		}
		im.SameLine()
		if im.Button(cstring("导出日志")) {
			open_export(.Log)
		}
		im.SameLine()
		if im.Button(cstring("删除")) {
			delete_selected_runtime()
		}
		im.EndDisabled()
	end_panel()
}

draw_system_list_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##system_list"), pos, size, cstring("系统列表"), ICON_EDIT)
		if !state.fw_loaded {
			im.TextDisabled(cstring("尚未选择内存实例"))
			end_panel()
			return
		}

		im.BeginChild(cstring("##systems"), im.Vec2{0, -36}, {.Borders})
		for &system, index in state.fw.systems {
			label := system.system_id
			if label == "" {
				label = "(未命名)"
			}
			if im.Selectable(fmt_cstring("%s##system%d", label, index), index == state.selected_system) {
				if index != state.selected_system {
					state.selected_system = index
					refresh_system_buffers()
				}
			}
		}
		im.EndChild()

		im.BeginDisabled(!runtime_is_idle())
		if im.Button(cstring("新增")) {
			add_system()
		}
		im.SameLine()
		if im.Button(cstring("复制")) {
			duplicate_system()
		}
		im.SameLine()
		if im.Button(cstring("删除")) {
			delete_system()
		}
		im.EndDisabled()
	end_panel()
}

draw_system_editor_content :: proc() {
	if !state.fw_loaded {
		im.TextDisabled(cstring("在内存实例面板选择一个实例，或先从快照面板实例化"))
		return
	}

		info := selected_info()
		if info != nil {
			im.Text(cstring("%s　#%d　%s　第 %d 轮"), fmt_cstring("%s", info.name), info.id,
				fmt_cstring(phase_text(info.phase)), info.round)
		}
		if state.fw_phase != .Idle {
			im.TextColored(rgb(0xD7BA7D), cstring("推理进行中：面板只读，结束后可编辑"))
		}

		if state.selected_system < 0 || state.selected_system >= len(state.fw.systems) {
			im.TextDisabled(cstring("请选择或新增一个系统"))
			end_panel()
			return
		}

		system := &state.fw.systems[state.selected_system]
		idle := runtime_is_idle()

		im.BeginDisabled(!idle)
		im.SetNextItemWidth(220)
		if im.InputText(cstring("system_id"), cstring(raw_data(state.system_id_buf[:])),
			len(state.system_id_buf)) {
		}
		if im.IsItemDeactivatedAfterEdit() {
			submit_command(command.Command{
				kind = .ChangeSystemID,
				system_index = i32(state.selected_system),
				system_id = buffer_text(state.system_id_buf[:]),
			})
		}
		im.SameLine()
		im.SetNextItemWidth(140)
		time_clock := system.time_clock
		im.InputDouble(cstring("time_clock"), &time_clock, 0.1, 1.0, "%.3f")
		if im.IsItemDeactivatedAfterEdit() && time_clock != system.time_clock {
			submit_command(command.Command{
				kind = .SetTimeClock,
				system_index = i32(state.selected_system),
				time_clock = time_clock,
			})
		}

		im.SeparatorText(cstring("规则 rule"))
		if im.InputTextMultiline(cstring("##rule"), cstring(raw_data(state.rule_buf[:])),
			len(state.rule_buf), im.Vec2{0, 100}) {
		}
		if im.IsItemDeactivatedAfterEdit() {
			submit_command(command.Command{
				kind = .ChangeRule,
				system_index = i32(state.selected_system),
				rule = buffer_text(state.rule_buf[:]),
			})
		}

		im.SeparatorText(cstring("状态 statement"))
		if im.InputTextMultiline(cstring("##statement"), cstring(raw_data(state.statement_buf[:])),
			len(state.statement_buf), im.Vec2{0, 80}) {
		}
		if im.IsItemDeactivatedAfterEdit() {
			submit_command(command.Command{
				kind = .ChangeStatement,
				system_index = i32(state.selected_system),
				statement = buffer_text(state.statement_buf[:]),
			})
		}

		im.SeparatorText(cstring("参数 parameters"))
		remove_param_index := -1
		for &param, index in system.parameters {
			im.PushIDInt(i32(index))
			im.SetNextItemWidth(200)
			im.InputText(cstring("##param_name"), cstring(raw_data(state.param_buffers[index].name[:])),
				len(state.param_buffers[index].name))
			if im.IsItemDeactivatedAfterEdit() {
				new_name := buffer_text(state.param_buffers[index].name[:])
				if new_name != param.param {
					old_name := strings.clone(param.param)
					value := param.value
					submit_command(command.Command{
						kind = .RemoveParam,
						system_index = i32(state.selected_system),
						remove_names = []string{old_name},
					})
					submit_command(command.Command{
						kind = .AddParam,
						system_index = i32(state.selected_system),
						params = make_param_list(new_name, value),
					})
				}
				delete(new_name)
			}
			im.SameLine()
			im.SetNextItemWidth(120)
			value := param.value
			im.InputDouble(cstring("##param_value"), &value, 0.1, 10.0, "%.4f")
			if im.IsItemDeactivatedAfterEdit() && value != param.value {
				submit_command(command.Command{
					kind = .ChangeParam,
					system_index = i32(state.selected_system),
					params = make_param_list(param.param, value),
				})
			}
			im.SameLine()
			if im.Button(cstring("删除")) {
				remove_param_index = index
			}
			im.PopID()
		}
		if remove_param_index >= 0 {
			name := strings.clone(system.parameters[remove_param_index].param)
			submit_command(command.Command{
				kind = .RemoveParam,
				system_index = i32(state.selected_system),
				remove_names = []string{name},
			})
		}

		im.SetNextItemWidth(200)
		im.InputText(cstring("##new_param_name"), cstring(raw_data(state.new_param_name[:])),
			len(state.new_param_name))
		im.SameLine()
		im.SetNextItemWidth(120)
		im.InputDouble(cstring("##new_param_value"), &state.new_param_value, 0.1, 10.0, "%.4f")
		im.SameLine()
		if im.Button(cstring("添加参数")) {
			name := buffer_text(state.new_param_name[:])
			if name != "" {
				submit_command(command.Command{
					kind = .AddParam,
					system_index = i32(state.selected_system),
					params = make_param_list(name, state.new_param_value),
				})
				clear_buffer(state.new_param_name[:])
				state.new_param_value = 0
			} else {
				log_line("参数名不能为空")
			}
			delete(name)
		}

		im.SeparatorText(cstring("事件 events"))
		remove_event_index := -1
		for &event, index in system.events {
			event_buffer := &state.event_buffers[index]
			im.PushIDInt(i32(1000 + index))
			if im.CollapsingHeader(fmt_cstring("事件 %d", index + 1)) {
				im.InputTextMultiline(cstring("##event_desc"),
					cstring(raw_data(event_buffer.description[:])),
					len(event_buffer.description), im.Vec2{0, 60})
				if im.IsItemDeactivatedAfterEdit() {
					submit_command(command.Command{
						kind = .ChangeEventDescription,
						system_index = i32(state.selected_system),
						event_index = i32(index),
						description = buffer_text(event_buffer.description[:]),
					})
				}

				remove_delta_index := -1
				for &param, delta_index in event.delta_parameters {
					im.PushIDInt(i32(delta_index))
					im.SetNextItemWidth(180)
					im.InputText(cstring("##delta_name"),
						cstring(raw_data(event_buffer.delta_names[delta_index][:])),
						len(event_buffer.delta_names[delta_index]))
					if im.IsItemDeactivatedAfterEdit() {
						new_name := buffer_text(event_buffer.delta_names[delta_index][:])
						if new_name != param.param {
							old_name := strings.clone(param.param)
							value := param.value
							submit_command(command.Command{
								kind = .RemoveDeltaParam,
								system_index = i32(state.selected_system),
								event_index = i32(index),
								delta_index = i32(delta_index),
							})
							submit_command(command.Command{
								kind = .AddDeltaParam,
								system_index = i32(state.selected_system),
								event_index = i32(index),
								delta_param = make_param(new_name, value),
							})
							delete(old_name)
						}
						delete(new_name)
					}
					im.SameLine()
					im.SetNextItemWidth(110)
					value := param.value
					im.InputDouble(cstring("##delta_value"), &value, 0.1, 10.0, "%.4f")
					if im.IsItemDeactivatedAfterEdit() && value != param.value {
						submit_command(command.Command{
							kind = .ChangeDeltaParam,
							system_index = i32(state.selected_system),
							event_index = i32(index),
							delta_param = make_param(param.param, value),
						})
					}
					im.SameLine()
					if im.Button(cstring("删除")) {
						remove_delta_index = delta_index
					}
					im.PopID()
				}
				if remove_delta_index >= 0 {
					submit_command(command.Command{
						kind = .RemoveDeltaParam,
						system_index = i32(state.selected_system),
						event_index = i32(index),
						delta_index = i32(remove_delta_index),
					})
				}

				im.SetNextItemWidth(180)
				im.InputText(cstring("##new_delta_name"),
					cstring(raw_data(event_buffer.new_delta_name[:])),
					len(event_buffer.new_delta_name))
				im.SameLine()
				im.SetNextItemWidth(110)
				im.InputDouble(cstring("##new_delta_value"), &event_buffer.new_delta_value, 0.1, 10.0, "%.4f")
				im.SameLine()
				if im.Button(cstring("添加 delta 参数")) {
					name := buffer_text(event_buffer.new_delta_name[:])
					if name != "" {
						submit_command(command.Command{
							kind = .AddDeltaParam,
							system_index = i32(state.selected_system),
							event_index = i32(index),
							delta_param = make_param(name, event_buffer.new_delta_value),
						})
						clear_buffer(event_buffer.new_delta_name[:])
						event_buffer.new_delta_value = 0
					}
					delete(name)
				}

				if im.Button(cstring("删除事件")) {
					remove_event_index = index
				}
			}
			im.PopID()
		}
		if remove_event_index >= 0 {
			submit_command(command.Command{
				kind = .RemoveEvent,
				system_index = i32(state.selected_system),
				event_index = i32(remove_event_index),
			})
		}
		if im.Button(cstring("添加事件")) {
			submit_command(command.Command{
				kind = .AddEvent,
				system_index = i32(state.selected_system),
				event = make_event("新事件"),
			})
		}
		im.EndDisabled()
}

find_document :: proc(kind : Document_Kind, file : string) -> int {
	for &document, index in state.documents {
		if document.kind == kind && document.file == file {
			return index
		}
	}
	return -1
}

open_log_document :: proc(file : string) {
	index := find_document(.Log, file)
	if index < 0 {
		append(&state.documents, Document{
			kind = .Log,
			file = strings.clone(file),
			open = true,
			select_requested = true,
		})
		index = len(state.documents) - 1
	} else {
		state.documents[index].select_requested = true
	}
	state.active_document = index
}

close_document :: proc(index : int) {
	if index <= 0 || index >= len(state.documents) {
		return
	}
	if state.documents[index].kind == .Log {
		delete(state.documents[index].file)
	}
	ordered_remove(&state.documents, index)
	if state.active_document >= index {
		state.active_document -= 1
	}
	if state.active_document < 0 {
		state.active_document = 0
	}
}

draw_document_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	im.SetCursorPos(pos)
	im.BeginChild(cstring("##documents"), size, {.Borders})

	draw_list := im.GetWindowDrawList()
	window_pos := im.GetWindowPos()
	window_size := im.GetWindowSize()
	header_min := im.Vec2{window_pos.x + 1, window_pos.y + 1}
	header_max := im.Vec2{window_pos.x + window_size.x - 1, window_pos.y + panel_header_height}
	im.DrawList_AddRectFilled(draw_list, header_min, header_max, im.GetColorU32Vec4(rgb(VS_HEADER)))
	im.DrawList_AddLine(
		draw_list,
		im.Vec2{header_min.x, header_max.y},
		im.Vec2{header_max.x, header_max.y},
		im.GetColorU32Vec4(rgb(VS_BORDER)),
	)

	im.SetCursorPos(im.Vec2{4 * ui_scale, 2 * ui_scale})
	closed := -1
	if im.BeginTabBar(cstring("##document_tabs"), {.FittingPolicyScroll}) {
		for &document, index in state.documents {
			flags := im.TabItemFlags{}
			if document.select_requested {
				flags = {.SetSelected}
				document.select_requested = false
			}
			if document.kind == .System_Editor {
				if im.BeginTabItem(cstring("系统编辑器"), nil, flags) {
					state.active_document = index
					im.EndTabItem()
				}
				continue
			}
			name, round, _ := framework.parse_stamped_name(document.file, history.LOG_SUFFIX)
			label := fmt_cstring("日志 %s · 第%d轮##doc%d", name, round, index)
			delete(name)
			if im.BeginTabItem(label, &document.open, flags) {
				state.active_document = index
				im.EndTabItem()
			}
			if !document.open {
				closed = index
			}
		}
		im.EndTabBar()
	}
	if closed >= 0 {
		close_document(closed)
	}

	if state.active_document < 0 || state.active_document >= len(state.documents) {
		state.active_document = 0
	}
	im.SetCursorPos(im.Vec2{8 * ui_scale, panel_header_height + 8 * ui_scale})
	switch state.documents[state.active_document].kind {
	case .System_Editor:
		draw_system_editor_content()
	case .Log:
		draw_log_processor()
	}
	im.EndChild()
}

refresh_log_state :: proc() {
	if !state.log_loaded {
		return
	}
	if state.log_state_step == state.log_step {
		return
	}
	framework.destroy_framework(&state.log_state)
	state.log_state = {}
	step := clamp(state.log_step, 0, history.step_count(&state.log))
	captured, ok := history.state_at(&state.log, step)
	if !ok {
		log_line("回放日志失败：%s", history.get_error())
		state.log_state_step = -1
		return
	}
	state.log_state = captured
	state.log_state_step = step
}

ensure_log :: proc() {
	index := state.active_document
	if index < 0 || index >= len(state.documents) {
		return
	}
	if state.documents[index].kind != .Log {
		return
	}
	file := state.documents[index].file
	if state.log_loaded && state.log_file == file {
		return
	}
	if state.log_loaded {
		history.destroy_log(&state.log)
		state.log_loaded = false
	}
	framework.destroy_framework(&state.log_state)
	state.log_state_step = -1
	delete(state.log_file)
	state.log_file = ""

	path := framework.file_path(history.LOG_DIR, file)
	loaded, ok := history.load_log(path)
	delete(path)
	if !ok {
		log_line("读取日志失败：%s", history.get_error())
		return
	}
	state.log = loaded
	state.log_loaded = true
	state.log_file = strings.clone(file)
	state.log_step = 0
	state.log_state_step = -1
	refresh_log_state()
}

log_source_text :: proc(source : history.Source) -> string {
	switch source {
	case .User:
		return "用户"
	case .Agent:
		return "代理"
	}
	return "未知"
}

draw_log_state :: proc(snapshot : ^framework.Snapshot) {
	if len(snapshot.systems) == 0 {
		im.TextDisabled(cstring("没有可显示的状态"))
		return
	}
	for &system in snapshot.systems {
		im.PushID(fmt_cstring("log_system_%s", system.system_id))
		im.SetNextItemOpen(true, .FirstUseEver)
		if im.CollapsingHeader(fmt_cstring("%s", system.system_id)) {
			im.TextWrapped(cstring("%s"), fmt_cstring("%s", system.statement))
			im.Text(cstring("time_clock：%.2f"), system.time_clock)
			for &param in system.parameters {
				im.Text(cstring("  %s = %.3f"), fmt_cstring("%s", param.param), param.value)
			}
			for &event in system.events {
				im.TextWrapped(cstring("  事件：%s"), fmt_cstring("%s", event.event_description))
				for &param in event.delta_parameters {
					im.Text(cstring("    %s += %.3f"), fmt_cstring("%s", param.param), param.value)
				}
			}
		}
		im.PopID()
	}
}

export_log_snapshot :: proc() {
	if !state.log_loaded || state.log_state_step < 0 {
		return
	}
	active := state.active_document
	name, round, _ := framework.parse_stamped_name(state.documents[active].file, history.LOG_SUFFIX)
	defer delete(name)
	export_name := fmt.aprintf("%s_step%d", name, state.log_state_step)
	defer delete(export_name)
	filename := framework.snapshot_filename(export_name, round)
	defer delete(filename)
	path := framework.unique_file_path(framework.FRAMEWORK_DIR, filename)
	defer delete(path)
	if !framework.save_framework(&state.log_state, path) {
		log_line("导出快照失败：%s", framework.get_error())
		return
	}
	log_line("快照已导出：%s", path)
	refresh_libraries()
}

instantiate_log_state :: proc() {
	if !state.log_loaded || state.log_state_step < 0 {
		return
	}
	if !config.validate_config(&config.config) {
		log_line("运行配置无效：%s", config.get_error())
		return
	}
	snapshot := framework.clone_framework(&state.log_state)
	defer framework.destroy_framework(&snapshot)
	active := state.active_document
	name, _, _ := framework.parse_stamped_name(state.documents[active].file, history.LOG_SUFFIX)
	defer delete(name)
	delete(snapshot.name)
	snapshot.name = fmt.aprintf("%s 第%d步", name, state.log_state_step)

	runtime := engine.create_runtime(&snapshot, &config.config)
	if runtime == nil {
		log_line("实例化失败：无法创建运行时")
		return
	}
	refresh_runtimes()
	state.selected_runtime_id = runtime.id
	state.selected_system = 0
	select_runtime_view()
	log_line("已从日志第 %d 步创建实例 #%d", state.log_state_step, runtime.id)
}

draw_log_processor :: proc() {
	ensure_log()
	if !state.log_loaded {
		im.TextDisabled(cstring("日志载入失败"))
		return
	}

	steps := history.step_count(&state.log)
	active := state.active_document
	name, round, _ := framework.parse_stamped_name(state.documents[active].file, history.LOG_SUFFIX)
	defer delete(name)

	im.AlignTextToFramePadding()
	im.Text(cstring("%s　第 %d 轮　%d 步"), fmt_cstring("%s", name), round, steps)
	im.SameLine()
	im.SetNextItemWidth(260 * ui_scale)
	step := i32(state.log_step)
	if im.SliderInt(cstring("##log_step"), &step, 0, i32(steps), cstring("第 %d 步")) {
		state.log_step = clamp(int(step), 0, steps)
		refresh_log_state()
	}
	im.SameLine()
	im.BeginDisabled(state.log_state_step < 0)
	if im.Button(cstring("导出快照")) {
		export_log_snapshot()
	}
	im.SameLine()
	if im.Button(cstring("实例化")) {
		instantiate_log_state()
	}
	im.EndDisabled()
	im.Spacing()

	avail := im.GetContentRegionAvail()
	im.BeginChild(cstring("##log_commands"), im.Vec2{avail.x * 0.36, 0}, {.Borders})
		if len(state.log.records) == 0 {
			im.TextDisabled(cstring("日志没有命令"))
		}
		for &record, index in state.log.records {
			label := fmt_cstring("第 %d 步　%s　%v", index + 1, log_source_text(record.source), record.command.kind)
			if im.Selectable(fmt_cstring("%s##log_cmd%d", label, index), state.log_step == index + 1) {
				state.log_step = index + 1
				refresh_log_state()
			}
		}
	im.EndChild()
	im.SameLine()
	im.BeginChild(cstring("##log_state"), im.Vec2{0, 0}, {.Borders})
		im.Text(cstring("第 %d 步状态"), state.log_state_step)
		im.Separator()
		draw_log_state(&state.log_state)
	im.EndChild()
}
