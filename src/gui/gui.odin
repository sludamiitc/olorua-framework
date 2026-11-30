package gui

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import gl "vendor:OpenGL"
import im "vendor:imgui"
import im_gl3 "vendor:imgui/backends/opengl3"
import im_sdl3 "vendor:imgui/backends/sdl3"
import s3 "vendor:sdl3"
import "../command"
import "../config"
import "../engine"
import "../framework"
import "../history"
import "../inference"
import "../model"

MAX_PATH :: 512
MAX_SYSTEM_ID :: 128
MAX_RULE :: 8192
MAX_STATEMENT :: 8192
MAX_PARAM_NAME :: 128
MAX_EVENT_DESC :: 1024
MAX_API_KEY :: 256
MAX_BASE_URL :: 512
MAX_MODEL_NAME :: 128
LOG_LIMIT :: 300

EFFORT_NAMES := [4]string{"none", "low", "high", "max"}

Export_Kind :: enum {
	None,
	Snapshot,
	Log,
}

Document_Kind :: enum {
	System_Editor,
	Log,
}

Document :: struct {
	kind : Document_Kind,
	file : string,
	open : bool,
	select_requested : bool,
}

Layout_State :: struct {
	left_width : f32,
	right_width : f32,
	left_rows : [4]f32,
	center_rows : [2]f32,
	right_rows : [3]f32,
}

Layout_Geometry :: struct {
	panels_top : f32,
	total_height : f32,
	left_x : f32,
	center_x : f32,
	right_x : f32,
	left_width : f32,
	center_width : f32,
	right_width : f32,
	left_heights : [4]f32,
	center_heights : [2]f32,
	right_heights : [3]f32,
}

Param_Buffer :: struct {
	name : [MAX_PARAM_NAME]u8,
}

Event_Buffer :: struct {
	description : [MAX_EVENT_DESC]u8,
	delta_names : [dynamic][MAX_PARAM_NAME]u8,
	new_delta_name : [MAX_PARAM_NAME]u8,
	new_delta_value : f64,
}

Run_Config_Buffers :: struct {
	api_key : [MAX_API_KEY]u8,
	base_url : [MAX_BASE_URL]u8,
	model_name : [MAX_MODEL_NAME]u8,
	max_tokens : i32,
	effort_index : i32,
}

GUI_State :: struct {
	snapshot_entries : []framework.Entry,
	snapshot_selected : int,
	log_entries : []framework.Entry,
	log_selected : int,

	documents : [dynamic]Document,
	active_document : int,
	log : history.Log,
	log_loaded : bool,
	log_file : string,
	log_step : int,
	log_state : framework.Snapshot,
	log_state_step : int,

	runtimes : [dynamic]engine.Runtime_Info,
	selected_runtime_id : u64,

	fw : framework.Framework,
	fw_loaded : bool,
	fw_phase : engine.Phase,
	fw_round : u64,

	selected_system : int,
	system_id_buf : [MAX_SYSTEM_ID]u8,
	rule_buf : [MAX_RULE]u8,
	statement_buf : [MAX_STATEMENT]u8,

	param_buffers : [dynamic]Param_Buffer,
	event_buffers : [dynamic]Event_Buffer,
	new_param_name : [MAX_PARAM_NAME]u8,
	new_param_value : f64,

	run_buffers : Run_Config_Buffers,

	snapshot : engine.Snapshot,
	snapshot_version : u64,
	last_round : u64,
	last_phase : engine.Phase,

	log_lines : [dynamic]string,
	log_shown : int,
	layout_frames : int,
	layout : Layout_State,

	export_requested : bool,
	export_kind : Export_Kind,
	export_filename : string,
	delete_requested : bool,
	delete_kind : Export_Kind,
	delete_file : string,
}

BASE_FONT_SIZE :: 18.0
UI_SCALE_PATH :: "resource/ui_scale.txt"
LAYOUT_PATH :: "resource/ui_layout.txt"
SPLITTER_HIT :: 8.0
LAYOUT_MIN_ROW :: 80.0
LAYOUT_MIN_LEFT :: 260.0
LAYOUT_MIN_RIGHT :: 300.0
LAYOUT_MIN_CENTER :: 360.0

ui_scale : f32 = 1.0
ui_scale_pending : f32 = 0.0
ICON_FOLDER :: "\uE8B7"
ICON_LIST :: "\uE8FD"
ICON_EDIT :: "\uE70F"
ICON_DEBUG :: "\uE9D9"
ICON_PLAY :: "\uE768"
ICON_SETTINGS :: "\uE713"
ICON_VIEW :: "\uE890"

panel_gap : f32 = 1.0
panel_header_height : f32 = 30.0
status_bar_height : f32 = 30.0
toolbar_height : f32 = 40.0
tab_strip_height : f32 = 30.0

state : GUI_State
gui_window : ^s3.Window
icon_font : ^im.Font
quit_requested : bool

push_icon_font :: proc() {
	if icon_font == nil {
		return
	}
	im.PushFontFloat(icon_font, BASE_FONT_SIZE * ui_scale)
}

pop_icon_font :: proc() {
	if icon_font == nil {
		return
	}
	im.PopFont()
}

icon_button :: proc(glyph : cstring, tooltip : cstring) -> bool {
	if icon_font == nil {
		return im.Button(tooltip)
	}
	push_icon_font()
	clicked := im.Button(glyph)
	pop_icon_font()
	if im.IsItemHovered() {
		im.SetItemTooltip(tooltip)
	}
	return clicked
}

cstring_from_temp :: proc(text : string) -> cstring {
	result, _ := strings.clone_to_cstring(text, context.temp_allocator)
	return result
}

fmt_cstring :: proc(format : string, args : ..any) -> cstring {
	text := fmt.aprintf(format, ..args, allocator = context.temp_allocator)
	return cstring_from_temp(text)
}

buf_cstring :: proc(buf : []u8) -> cstring {
	return cstring(raw_data(buf))
}

replace_string :: proc(dst : ^string, text : string) {
	delete(dst^)
	dst^ = strings.clone(text)
}

log_line :: proc(format : string, args : ..any) {
	line := fmt.aprintf(format, ..args)
	append(&state.log_lines, line)
	if len(state.log_lines) > LOG_LIMIT {
		delete(state.log_lines[0])
		copy(state.log_lines[:], state.log_lines[1:])
		resize(&state.log_lines, len(state.log_lines) - 1)
	}
}

begin_panel :: proc(id : cstring, pos : im.Vec2, size : im.Vec2, title : cstring, icon : cstring) {
	im.SetCursorPos(pos)
	im.BeginChild(id, size, {.Borders})
	if state.layout_frames < 5 {
		im.SetScrollY(0)
	}

	draw_list := im.GetWindowDrawList()
	window_pos := im.GetWindowPos()
	window_size := im.GetWindowSize()
	header_min := im.Vec2{window_pos.x + 1, window_pos.y + 1}
	header_max := im.Vec2{window_pos.x + window_size.x - 1, window_pos.y + panel_header_height}
	im.DrawList_AddRectFilled(draw_list, header_min, header_max, im.GetColorU32Vec4(rgb(0x2D2D30)))
	im.DrawList_AddLine(
		draw_list,
		im.Vec2{header_min.x, header_max.y},
		im.Vec2{header_max.x, header_max.y},
		im.GetColorU32Vec4(rgb(VS_BORDER)),
	)

	text_color := im.GetColorU32Vec4(rgb(0xE6E6E6))
	text_x := header_min.x + 10 * ui_scale
	text_y := header_min.y + 4 * ui_scale
	if icon_font != nil && icon != "" {
		push_icon_font()
		icon_size := im.CalcTextSize(icon)
		pop_icon_font()
		im.DrawList_AddTextFontPtr(draw_list, icon_font, BASE_FONT_SIZE * ui_scale, im.Vec2{text_x, text_y}, text_color, icon)
		text_x += icon_size.x + 6 * ui_scale
	}
	im.DrawList_AddText(draw_list, im.Vec2{text_x, text_y}, text_color, title)
	im.SetCursorPos(im.Vec2{8 * ui_scale, panel_header_height + 8 * ui_scale})
}

end_panel :: proc() {
	im.EndChild()
}

update_ui_metrics :: proc(scale : f32) {
	panel_gap = 6.0 * scale
	panel_header_height = 30.0 * scale
	status_bar_height = 30.0 * scale
	toolbar_height = 40.0 * scale
	tab_strip_height = 30.0 * scale
}

load_ui_scale :: proc() -> f32 {
	data, read_error := os.read_entire_file(UI_SCALE_PATH, context.temp_allocator)
	if read_error != nil {
		return 1.0
	}
	text := strings.trim_space(string(data))
	if strings.has_prefix(text, "\xEF\xBB\xBF") {
		text = text[3:]
	}
	value, ok := strconv.parse_f32(text)
	if !ok {
		return 1.0
	}
	return clamp(value, 0.8, 1.75)
}

save_ui_scale :: proc() {
	text := fmt.aprintf("%.2f", ui_scale, allocator = context.temp_allocator)
	_ = os.write_entire_file(UI_SCALE_PATH, string(text))
}

default_layout :: proc() -> Layout_State {
	return Layout_State{
		left_width = 0.20,
		right_width = 0.235,
		left_rows = {0.28, 0.19, 0.27, 0.26},
		center_rows = {0.62, 0.38},
		right_rows = {0.43, 0.37, 0.20},
	}
}

load_layout :: proc() -> Layout_State {
	layout := default_layout()
	data, read_error := os.read_entire_file(LAYOUT_PATH, context.temp_allocator)
	if read_error != nil {
		return layout
	}
	fields, fields_error := strings.fields(string(data), context.temp_allocator)
	if fields_error != nil || len(fields) != 8 {
		return layout
	}
	values : [8]f32
	for field, index in fields {
		value, ok := strconv.parse_f32(field)
		if !ok {
			return layout
		}
		values[index] = value
	}

	snapshot := values[2]
	logs := values[3]
	memory := values[4]
	center := values[5]
	control := values[6]
	preview := values[7]

	if values[0] <= 0 || values[1] <= 0 {
		return layout
	}
	if snapshot <= 0.02 || logs <= 0.02 || memory <= 0.02 || snapshot + logs + memory > 0.96 {
		return layout
	}
	if center <= 0.05 || center >= 0.95 {
		return layout
	}
	if control <= 0.02 || preview <= 0.02 || control + preview > 0.96 {
		return layout
	}

	layout.left_width = clamp(values[0], 0.08, 0.7)
	layout.right_width = clamp(values[1], 0.08, 0.7)
	layout.left_rows = {snapshot, logs, memory, 1.0 - snapshot - logs - memory}
	layout.center_rows = {center, 1.0 - center}
	layout.right_rows = {control, preview, 1.0 - control - preview}
	return layout
}

save_layout :: proc() {
	text := fmt.aprintf(
		"%.4f %.4f %.4f %.4f %.4f %.4f %.4f %.4f\n",
		state.layout.left_width,
		state.layout.right_width,
		state.layout.left_rows[0],
		state.layout.left_rows[1],
		state.layout.left_rows[2],
		state.layout.center_rows[0],
		state.layout.right_rows[0],
		state.layout.right_rows[1],
		allocator = context.temp_allocator,
	)
	_ = os.write_entire_file(LAYOUT_PATH, string(text))
}

compute_layout :: proc(base : im.Vec2, available : im.Vec2) -> Layout_Geometry {
	gap := panel_gap
	width := max(available.x, 1.0)
	geometry : Layout_Geometry
	geometry.panels_top = base.y + toolbar_height + tab_strip_height + gap
	geometry.total_height = available.y - toolbar_height - tab_strip_height - status_bar_height - gap * 2.0

	left_min := LAYOUT_MIN_LEFT * ui_scale / width
	right_min := LAYOUT_MIN_RIGHT * ui_scale / width
	center_min := LAYOUT_MIN_CENTER * ui_scale / width
	min_sum := left_min + right_min + center_min
	if min_sum > 1.0 {
		factor := 1.0 / min_sum
		left_min *= factor
		right_min *= factor
		center_min *= factor
	}

	layout := &state.layout
	layout.left_width = clamp(layout.left_width, left_min, 1.0 - right_min - center_min)
	layout.right_width = clamp(layout.right_width, right_min, 1.0 - left_min - center_min)

	geometry.left_width = width * layout.left_width
	geometry.right_width = width * layout.right_width
	geometry.center_width = width - geometry.left_width - geometry.right_width - gap * 2.0
	geometry.left_x = base.x
	geometry.center_x = base.x + geometry.left_width + gap
	geometry.right_x = geometry.center_x + geometry.center_width + gap

	left_content := geometry.total_height - gap * 3.0
	center_content := geometry.total_height - gap
	right_content := geometry.total_height - gap * 2.0
	geometry.left_heights = {
		left_content * layout.left_rows[0],
		left_content * layout.left_rows[1],
		left_content * layout.left_rows[2],
		left_content * layout.left_rows[3],
	}
	geometry.center_heights = {
		center_content * layout.center_rows[0],
		center_content * layout.center_rows[1],
	}
	geometry.right_heights = {
		right_content * layout.right_rows[0],
		right_content * layout.right_rows[1],
		right_content * layout.right_rows[2],
	}
	return geometry
}

drag_row_pair :: proc(weights : []f32, index : int, delta : f32, content_height : f32) {
	if index < 0 || index + 1 >= len(weights) || content_height <= 0 {
		return
	}
	min_weight := LAYOUT_MIN_ROW * ui_scale / content_height
	sum := weights[index] + weights[index + 1]
	if sum < min_weight * 2.0 {
		return
	}
	moved := clamp(weights[index] + delta / content_height, min_weight, sum - min_weight)
	weights[index] = moved
	weights[index + 1] = sum - moved
}

vertical_splitter :: proc(id : cstring, center_x : f32, top : f32, height : f32) -> f32 {
	hit := SPLITTER_HIT * ui_scale
	im.SetCursorPos(im.Vec2{center_x - hit * 0.5, top})
	screen := im.GetCursorScreenPos()
	im.InvisibleButton(id, im.Vec2{hit, height})
	hovered := im.IsItemHovered()
	active := im.IsItemActive()
	if hovered || active {
		im.SetMouseCursor(.ResizeEW)
		im.DrawList_AddRectFilled(
			im.GetWindowDrawList(),
			im.Vec2{screen.x + hit * 0.5 - 1.0, screen.y},
			im.Vec2{screen.x + hit * 0.5 + 1.0, screen.y + height},
			im.GetColorU32Vec4(rgb(VS_ACCENT, active ? 0.9 : 0.55)),
		)
	}
	if im.IsItemDeactivated() {
		save_layout()
	}
	if active {
		return im.GetIO().MouseDelta.x
	}
	return 0
}

horizontal_splitter :: proc(id : cstring, center_y : f32, x : f32, width : f32) -> f32 {
	hit := SPLITTER_HIT * ui_scale
	im.SetCursorPos(im.Vec2{x, center_y - hit * 0.5})
	screen := im.GetCursorScreenPos()
	im.InvisibleButton(id, im.Vec2{width, hit})
	hovered := im.IsItemHovered()
	active := im.IsItemActive()
	if hovered || active {
		im.SetMouseCursor(.ResizeNS)
		im.DrawList_AddRectFilled(
			im.GetWindowDrawList(),
			im.Vec2{screen.x, screen.y + hit * 0.5 - 1.0},
			im.Vec2{screen.x + width, screen.y + hit * 0.5 + 1.0},
			im.GetColorU32Vec4(rgb(VS_ACCENT, active ? 0.9 : 0.55)),
		)
	}
	if im.IsItemDeactivated() {
		save_layout()
	}
	if active {
		return im.GetIO().MouseDelta.y
	}
	return 0
}

set_ui_scale :: proc(scale : f32) {
	ui_scale_pending = clamp(scale, 0.8, 1.75)
}

phase_text :: proc(phase : engine.Phase) -> string {
	switch phase {
	case .Idle:
		return "空闲"
	case .Running:
		return "单步推理中"
	case .Auto_Running:
		return "自动推理中"
	}
	return "未知"
}

run_status_text :: proc(status : inference.Run_Status) -> string {
	switch status {
	case .Ok:
		return "完成"
	case .Request_Failed:
		return "请求失败"
	case .Round_Limit:
		return "超出工具轮次上限"
	}
	return "未知"
}

draw_workspace_header :: proc(pos : im.Vec2, size : im.Vec2) {
	draw_list := im.GetWindowDrawList()
	im.DrawList_AddRectFilled(
		draw_list,
		pos,
		im.Vec2{pos.x + size.x, pos.y + size.y},
		im.GetColorU32Vec4(rgb(0x2D2D30)),
	)
	im.DrawList_AddLine(
		draw_list,
		im.Vec2{pos.x, pos.y + size.y},
		im.Vec2{pos.x + size.x, pos.y + size.y},
		im.GetColorU32Vec4(rgb(VS_BORDER)),
	)

	text := cstring("未选择内存实例")
	info := selected_info()
	if info != nil {
		text = fmt_cstring("实例 #%d  %s　|　%s　|　第 %d 轮", info.id, info.name,
			fmt_cstring(phase_text(info.phase)), info.round)
	}
	text_color := im.GetColorU32Vec4(rgb(0xE6E6E6))
	im.DrawList_AddText(draw_list, im.Vec2{pos.x + 12 * ui_scale, pos.y + 4 * ui_scale},
		text_color, text)

	disk_text := fmt_cstring("快照 %d 个　|　日志 %d 个", len(state.snapshot_entries), len(state.log_entries))
	text_size := im.CalcTextSize(disk_text)
	im.DrawList_AddText(
		draw_list,
		im.Vec2{pos.x + size.x - text_size.x - 12 * ui_scale, pos.y + 4 * ui_scale},
		im.GetColorU32Vec4(rgb(0xC8C8C8)),
		disk_text,
	)
}

toolbar_separator :: proc(height : f32) {
	im.SameLine()
	cursor := im.GetCursorScreenPos()
	im.DrawList_AddLine(
		im.GetWindowDrawList(),
		im.Vec2{cursor.x + 4, cursor.y + 2},
		im.Vec2{cursor.x + 4, cursor.y + height - 10},
		im.GetColorU32Vec4(rgb(VS_BORDER)),
	)
	im.Dummy(im.Vec2{9, 0})
	im.SameLine()
}

draw_toolbar :: proc(pos : im.Vec2, size : im.Vec2) {
	push_color(im.Col.ChildBg, 0x1F1F1F)
	im.SetCursorPos(pos)
	im.PushStyleVarVec2(im.StyleVar.WindowPadding, im.Vec2{4 * ui_scale, 2 * ui_scale})
	im.BeginChild(cstring("##toolbar"), size, {})
	im.PushStyleVarVec2(im.StyleVar.FramePadding, im.Vec2{7 * ui_scale, 3 * ui_scale})
	im.PushStyleVar(im.StyleVar.FrameBorderSize, 0.0)
	push_color(im.Col.Button, 0x1F1F1F)
	push_color(im.Col.ButtonHovered, 0x333337)
	push_color(im.Col.ButtonActive, 0x4A3F8F)

	info := selected_info()
	has_runtime := info != nil
	idle := has_runtime && info.phase == .Idle

	im.BeginDisabled(state.snapshot_selected < 0)
	if icon_button(cstring("\uE8E5"), cstring("实例化选中的快照")) {
		instantiate_selected()
	}
	im.EndDisabled()
	im.SameLine()
	im.BeginDisabled(!has_runtime)
	if icon_button(cstring("\uE74E"), cstring("导出快照")) {
		open_export(.Snapshot)
	}
	im.EndDisabled()
	im.SameLine()
	im.BeginDisabled(!has_runtime)
	if icon_button(cstring("\uE7C3"), cstring("导出日志")) {
		open_export(.Log)
	}
	im.EndDisabled()

	toolbar_separator(size.y)

	im.BeginDisabled(!idle)
	if icon_button(cstring("\uE72A"), cstring("单步推理")) {
		runtime := selected_runtime()
		if runtime != nil {
			engine.request_runtime_step(runtime, state.fw.framework_param.time_delta,
				state.fw.framework_param.real_time_delta)
		}
	}
	im.EndDisabled()
	im.SameLine()
	im.BeginDisabled(!idle)
	if icon_button(cstring("\uE768"), cstring("开始自动推理")) {
		runtime := selected_runtime()
		if runtime != nil {
			engine.request_runtime_start(runtime, state.fw.framework_param.time_delta,
				state.fw.framework_param.real_time_delta)
		}
	}
	im.EndDisabled()
	im.SameLine()
	im.BeginDisabled(!has_runtime || idle)
	if icon_button(cstring("\uE71A"), cstring("停止")) {
		runtime := selected_runtime()
		if runtime != nil {
			engine.request_runtime_stop(runtime)
			log_line("请求停止实例 #%d", runtime.id)
		}
	}
	im.EndDisabled()

	im.SameLine()
	scale_text := fmt_cstring("%d%%", int(ui_scale * 100.0 + 0.5))
	im.SetCursorPosX(im.GetWindowWidth() - 170.0 * ui_scale)
	if im.Button(cstring("A-")) {
		set_ui_scale(ui_scale - 0.05)
	}
	im.SameLine()
	im.AlignTextToFramePadding()
	im.TextColored(rgb(0xC8C8C8), scale_text)
	im.SameLine()
	if im.Button(cstring("A+")) {
		set_ui_scale(ui_scale + 0.05)
	}

	im.PopStyleColor(3)
	im.PopStyleVar()
	im.PopStyleVar()
	im.EndChild()
	window_pos := im.GetWindowPos()
	screen_pos := im.Vec2{window_pos.x + pos.x, window_pos.y + pos.y}
	im.DrawList_AddLine(
		im.GetWindowDrawList(),
		im.Vec2{screen_pos.x, screen_pos.y + size.y},
		im.Vec2{screen_pos.x + size.x, screen_pos.y + size.y},
		im.GetColorU32Vec4(rgb(VS_BORDER)),
	)
	im.PopStyleVar()
	im.PopStyleColor()
}

draw_status_bar :: proc(pos : im.Vec2, size : im.Vec2) {
	draw_list := im.GetWindowDrawList()
	im.DrawList_AddRectFilled(
		draw_list,
		pos,
		im.Vec2{pos.x + size.x, pos.y + size.y},
		im.GetColorU32Vec4(rgb(0x1F1F1F)),
	)
	im.DrawList_AddLine(
		draw_list,
		pos,
		im.Vec2{pos.x + size.x, pos.y},
		im.GetColorU32Vec4(rgb(VS_BORDER)),
	)

	text_y := pos.y + 6 * ui_scale
	text_color := im.GetColorU32Vec4(rgb(0xE6E6E6))
	left_x := pos.x + 10 * ui_scale
	if icon_font != nil {
		push_icon_font()
		icon_width := im.CalcTextSize(cstring("\uE946")).x
		pop_icon_font()
		im.DrawList_AddTextFontPtr(
			draw_list,
			icon_font,
			BASE_FONT_SIZE * ui_scale,
			im.Vec2{left_x, text_y},
			text_color,
			cstring("\uE946"),
		)
		left_x += icon_width + 8 * ui_scale
	}
	left_text := fmt_cstring("就绪　|　快照 %d 个　|　日志 %d 个　|　内存 %d 个实例",
		len(state.snapshot_entries), len(state.log_entries), len(state.runtimes))
	im.DrawList_AddText(draw_list, im.Vec2{left_x, text_y}, text_color, left_text)

	info := selected_info()
	scale_text := fmt_cstring("%d%%", int(ui_scale * 100.0 + 0.5))
	right_text : cstring
	if info != nil {
		right_text = fmt_cstring(
			"%s #%d　|　%s　|　第 %d 轮　|　%s　|　%s",
			fmt_cstring("%s", info.name),
			info.id,
			fmt_cstring(phase_text(info.phase)),
			info.round,
			fmt_cstring("%s", config.config.model_name),
			scale_text,
		)
	} else {
		right_text = fmt_cstring(
			"未选择实例　|　空闲　|　第 0 轮　|　%s　|　%s",
			fmt_cstring("%s", config.config.model_name),
			scale_text,
		)
	}
	text_size := im.CalcTextSize(right_text)
	im.DrawList_AddText(
		draw_list,
		im.Vec2{pos.x + size.x - text_size.x - 10 * ui_scale, text_y},
		text_color,
		right_text,
	)
}

sync_workspace :: proc() {
	refresh_runtimes()

	runtime := selected_runtime()
	if runtime == nil {
		state.snapshot_version = 0
		return
	}

	version := engine.runtime_snapshot_version(runtime)
	if version == state.snapshot_version {
		return
	}
	engine.copy_runtime_snapshot(runtime, &state.snapshot)
	state.snapshot_version = version

	if state.fw_phase == .Idle {
		sync_selected_framework(false)
	} else {
		apply_snapshot_state()
	}

	if state.snapshot.round != state.last_round {
		if state.snapshot.round > 0 {
			if state.snapshot.last_ok {
				log_line("实例 #%d 第 %d 轮完成", state.selected_runtime_id, state.snapshot.round)
			} else if state.snapshot.error != "" {
				log_line("实例 #%d 第 %d 轮失败：%s", state.selected_runtime_id,
					state.snapshot.round, state.snapshot.error)
			}
		}
		state.last_round = state.snapshot.round
	}
	state.last_phase = state.snapshot.phase
}

draw_debug_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##debug_panel"), pos, size, cstring("运行调试"), ICON_DEBUG)
		if selected_runtime() == nil {
			im.TextDisabled(cstring("请选择内存实例"))
			end_panel()
			return
		}
		if im.BeginTabBar(cstring("##debug_tabs")) {
			if im.BeginTabItem(cstring("调试")) {
				report := &state.snapshot.last_round
				if len(report.systems) == 0 {
					im.TextDisabled(cstring("尚无推理记录"))
				} else {
					im.Text(cstring("第 %d 轮　推理 %.2fs　等待 %.2fs　%s"), report.round, report.elapsed,
						report.wait_elapsed, fmt_cstring(report.ok ? "成功" : "失败"))
					for &system in report.systems {
						im.PushID(fmt_cstring("trace_%s", system.system_id))
						im.SetNextItemOpen(true, .FirstUseEver)
						if im.CollapsingHeader(fmt_cstring("%s", system.system_id)) {
							im.Text(cstring("状态：%s　HTTP：%d　工具轮次：%d　耗时：%.2fs"),
								fmt_cstring(run_status_text(system.status)), system.http_status,
								system.tool_rounds, system.elapsed)
							im.Text(cstring("tokens：prompt=%d completion=%d total=%d reasoning=%d"),
								system.prompt_tokens, system.completion_tokens,
								system.total_tokens, system.reasoning_tokens)
							if len(system.tool_calls) > 0 {
								im.SeparatorText(cstring("工具调用"))
								for &call in system.tool_calls {
									im.TextColored(rgb(0xCE9178), cstring("%s"),
										fmt_cstring("%s", call.name))
									im.TextWrapped(cstring("参数：%s"), fmt_cstring("%s", call.arguments))
									im.TextWrapped(cstring("结果：%s"), fmt_cstring("%s", call.result))
								}
							}
							if system.final_reasoning != "" {
								im.SeparatorText(cstring("最终推理"))
								im.TextWrapped(cstring("%s"), fmt_cstring("%s", system.final_reasoning))
							}
							if system.final_content != "" {
								im.SeparatorText(cstring("最终回复"))
								im.TextWrapped(cstring("%s"), fmt_cstring("%s", system.final_content))
							}
						}
						im.PopID()
					}
					if len(report.commands) > 0 {
						im.SeparatorText(cstring("本轮命令"))
						for &command_log in report.commands {
							im.TextColored(rgb(0x9CDCFE), cstring("%s"), fmt_cstring("%s", command_log.agent))
							im.SameLine()
							im.Text(cstring("%s"), fmt_cstring("%s", command_log.command))
						}
					}
				}
				im.EndTabItem()
			}
			if im.BeginTabItem(cstring("日志")) {
				for line, index in state.log_lines {
					if index < state.log_shown {
						continue
					}
					im.TextUnformatted(fmt_cstring("%s", line))
				}
				state.log_shown = len(state.log_lines)
				if len(state.log_lines) == 0 {
					im.TextDisabled(cstring("尚无日志"))
				}
				im.EndTabItem()
			}
			im.EndTabBar()
		}
	end_panel()
}

draw_run_control_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##run_control"), pos, size, cstring("运行控制"), ICON_PLAY)
		info := selected_info()
		if info == nil {
			im.TextDisabled(cstring("请先在内存实例面板选择一个实例"))
			end_panel()
			return
		}

		im.Text(cstring("%s　#%d"), fmt_cstring("%s", info.name), info.id)
		im.Text(cstring("状态：%s　轮次：%d"), fmt_cstring(phase_text(info.phase)), info.round)

		im.SeparatorText(cstring("FrameworkParameter"))
		idle := state.fw_phase == .Idle
		im.BeginDisabled(!idle || !state.fw_loaded)
		time_delta := state.fw.framework_param.time_delta
		im.SetNextItemWidth(160)
		im.InputDouble(cstring("time_delta"), &time_delta, 0.1, 1.0, "%.2f")
		if im.IsItemDeactivatedAfterEdit() && time_delta != state.fw.framework_param.time_delta {
			submit_command(command.Command{
				kind = .SetFrameworkParameter,
				framework_param = model_framework_parameter(
					time_delta, state.fw.framework_param.real_time_delta),
			})
		}
		real_time_delta := state.fw.framework_param.real_time_delta
		im.SetNextItemWidth(160)
		im.InputDouble(cstring("real_time_delta"), &real_time_delta, 0.1, 1.0, "%.2f")
		if im.IsItemDeactivatedAfterEdit() &&
		   real_time_delta != state.fw.framework_param.real_time_delta {
			submit_command(command.Command{
				kind = .SetFrameworkParameter,
				framework_param = model_framework_parameter(
					state.fw.framework_param.time_delta, real_time_delta),
			})
		}
		im.TextDisabled(cstring("real_time_delta = 0 表示不等待"))
		im.EndDisabled()

		im.Spacing()
		runtime := selected_runtime()
		im.BeginDisabled(!idle)
		if button_primary(cstring("单步推理")) {
			engine.request_runtime_step(runtime, state.fw.framework_param.time_delta,
				state.fw.framework_param.real_time_delta)
		}
		im.EndDisabled()
		im.SameLine()
		im.BeginDisabled(!idle)
		if button_primary(cstring("开始自动推理")) {
			engine.request_runtime_start(runtime, state.fw.framework_param.time_delta,
				state.fw.framework_param.real_time_delta)
		}
		im.EndDisabled()
		im.SameLine()
		im.BeginDisabled(idle)
		if button_danger(cstring("停止")) {
			engine.request_runtime_stop(runtime)
			log_line("请求停止实例 #%d", runtime.id)
		}
		im.EndDisabled()

		if state.snapshot.error != "" {
			im.TextColored(rgb(0xF14C4C), cstring("最近错误：%s"), fmt_cstring("%s", state.snapshot.error))
		}
	end_panel()
}

model_framework_parameter :: proc(time_delta : f64, real_time_delta : f64) -> model.FrameworkParameter {
	return model.FrameworkParameter{time_delta = time_delta, real_time_delta = real_time_delta}
}

sync_run_config_buffers :: proc() {
	set_buffer(state.run_buffers.api_key[:], config.config.api_key)
	set_buffer(state.run_buffers.base_url[:], config.config.base_url)
	set_buffer(state.run_buffers.model_name[:], config.config.model_name)
	state.run_buffers.max_tokens = i32(config.config.max_tokens)
	if state.run_buffers.max_tokens <= 0 {
		state.run_buffers.max_tokens = 1024
	}
	switch config.config.reasoning_effort {
	case "none":
		state.run_buffers.effort_index = 0
	case "low":
		state.run_buffers.effort_index = 1
	case "max":
		state.run_buffers.effort_index = 3
	case:
		state.run_buffers.effort_index = 2
	}
}

draw_run_config_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##run_config"), pos, size, cstring("运行配置"), ICON_SETTINGS)
		label_width := 140.0 * ui_scale
		im.AlignTextToFramePadding()
		im.TextUnformatted(cstring("api_key"))
		im.SameLine(label_width)
		im.SetNextItemWidth(-1)
		if im.InputText(cstring("##api_key"), buf_cstring(state.run_buffers.api_key[:]),
			len(state.run_buffers.api_key), {.Password}) {
			replace_string_from_buffer(&config.config.api_key, state.run_buffers.api_key[:])
		}

		im.AlignTextToFramePadding()
		im.TextUnformatted(cstring("base_url"))
		im.SameLine(label_width)
		im.SetNextItemWidth(-1)
		if im.InputText(cstring("##base_url"), buf_cstring(state.run_buffers.base_url[:]),
			len(state.run_buffers.base_url)) {
			replace_string_from_buffer(&config.config.base_url, state.run_buffers.base_url[:])
		}

		im.AlignTextToFramePadding()
		im.TextUnformatted(cstring("model_name"))
		im.SameLine(label_width)
		im.SetNextItemWidth(-1)
		if im.InputText(cstring("##model_name"), buf_cstring(state.run_buffers.model_name[:]),
			len(state.run_buffers.model_name)) {
			replace_string_from_buffer(&config.config.model_name, state.run_buffers.model_name[:])
		}

		im.AlignTextToFramePadding()
		im.TextUnformatted(cstring("reasoning_effort"))
		im.SameLine(label_width)
		im.SetNextItemWidth(-1)
		effort := EFFORT_NAMES[clamp(state.run_buffers.effort_index, 0, 3)]
		if im.BeginCombo(cstring("##reasoning_effort"), fmt_cstring("%s", effort)) {
			for name, index in EFFORT_NAMES {
				if im.Selectable(fmt_cstring("%s", name), i32(index) == state.run_buffers.effort_index) {
					state.run_buffers.effort_index = i32(index)
					replace_string(&config.config.reasoning_effort, name)
				}
			}
			im.EndCombo()
		}

		im.AlignTextToFramePadding()
		im.TextUnformatted(cstring("max_tokens"))
		im.SameLine(label_width)
		im.SetNextItemWidth(-1)
		if im.InputInt(cstring("##max_tokens"), &state.run_buffers.max_tokens) {
			if state.run_buffers.max_tokens <= 0 {
				state.run_buffers.max_tokens = 1024
			}
			config.config.max_tokens = u32(state.run_buffers.max_tokens)
		}

		im.Spacing()
		if im.Button(cstring("保存运行配置")) {
			config.config.max_tokens = u32(state.run_buffers.max_tokens)
			if config.save_config() {
				log_line("运行配置已保存到 %s", config.CONFIG_PATH)
			} else {
				log_line("保存运行配置失败：%s", config.get_error())
			}
		}
		im.SameLine()
		if im.Button(cstring("重新载入")) {
			if config.load_config() {
				sync_run_config_buffers()
				log_line("运行配置已重新载入")
			} else {
				log_line("重新载入运行配置失败：%s", config.get_error())
			}
		}
	end_panel()
}

draw_preview_panel :: proc(pos : im.Vec2, size : im.Vec2) {
	begin_panel(cstring("##preview_panel"), pos, size, cstring("模型预览"), ICON_VIEW)
		if selected_runtime() == nil {
			im.TextDisabled(cstring("请选择内存实例"))
			end_panel()
			return
		}
		if im.BeginTabBar(cstring("##preview_tabs")) {
			if im.BeginTabItem(cstring("状态")) {
				if len(state.snapshot.systems) == 0 {
					im.TextDisabled(cstring("尚无状态"))
				}
				for &system in state.snapshot.systems {
					im.PushID(fmt_cstring("state_%s", system.system_id))
					im.SetNextItemOpen(true, .FirstUseEver)
					if im.CollapsingHeader(fmt_cstring("%s", system.system_id)) {
						im.TextWrapped(cstring("状态：%s"), fmt_cstring("%s", system.statement))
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
				im.EndTabItem()
			}
			if im.BeginTabItem(cstring("对话")) {
				if len(state.snapshot.systems) == 0 {
					im.TextDisabled(cstring("尚无对话"))
				}
				for &system in state.snapshot.systems {
					im.PushID(fmt_cstring("chat_%s", system.system_id))
					im.SetNextItemOpen(true, .FirstUseEver)
					if im.CollapsingHeader(fmt_cstring("%s", system.system_id)) {
						for &message in system.messages {
							role_color := rgb(0xF2E7D3)
							switch message.role {
							case "system":
								role_color = rgb(0x4EC9B0)
							case "user":
								role_color = rgb(0x9CDCFE)
							case "assistant":
								role_color = rgb(0xDCDCAA)
							case "tool":
								role_color = rgb(0x808080)
							}
							im.TextColored(role_color, cstring("[%s]"), fmt_cstring("%s", message.role))
							if message.reasoning_content != "" {
								im.TextColored(rgb(0x6A9955), cstring("推理：%s"),
									fmt_cstring("%s", message.reasoning_content))
							}
							if message.content != "" {
								im.TextWrapped(cstring("%s"), fmt_cstring("%s", message.content))
							}
							for &call in message.tool_calls {
								im.TextColored(rgb(0xCE9178), cstring("工具调用 %s"),
									fmt_cstring("%s", call.function.name))
								im.TextWrapped(cstring("参数：%s"),
									fmt_cstring("%s", call.function.arguments))
							}
						}
					}
					im.PopID()
				}
				im.EndTabItem()
			}
			im.EndTabBar()
		}
	end_panel()
}

draw_export_modal :: proc() {
	if state.export_requested {
		im.OpenPopup(cstring("导出"))
		state.export_requested = false
	}
	if im.BeginPopupModal(cstring("导出"), nil, {.AlwaysAutoResize}) {
		title := "导出快照"
		if state.export_kind == .Log {
			title = "导出日志"
		}
		im.TextUnformatted(fmt_cstring("%s", title))
		im.Spacing()
		im.AlignTextToFramePadding()
		im.TextUnformatted(cstring("目录"))
		im.SameLine(70 * ui_scale)
		im.TextDisabled(fmt_cstring("%s", export_dir(state.export_kind)))
		im.AlignTextToFramePadding()
		im.TextUnformatted(cstring("文件名"))
		im.SameLine(70 * ui_scale)
		im.TextUnformatted(fmt_cstring("%s", state.export_filename))
		im.Spacing()
		if button_primary(cstring("保存")) {
			path := framework.unique_file_path(export_dir(state.export_kind), state.export_filename)
			do_export(state.export_kind, path)
			delete(path)
			im.CloseCurrentPopup()
		}
		im.SameLine()
		if im.Button(cstring("取消")) {
			im.CloseCurrentPopup()
		}
		im.EndPopup()
	}
}

draw_delete_modal :: proc() {
	if state.delete_requested {
		im.OpenPopup(cstring("删除文件"))
		state.delete_requested = false
	}
	if im.BeginPopupModal(cstring("删除文件"), nil, {.AlwaysAutoResize}) {
		im.TextUnformatted(cstring("将从库中删除该文件，操作不可撤销。"))
		im.Spacing()
		im.TextDisabled(fmt_cstring("%s/%s", export_dir(state.delete_kind), state.delete_file))
		im.Spacing()
		if button_danger(cstring("删除")) {
			confirm_delete()
			im.CloseCurrentPopup()
		}
		im.SameLine()
		if im.Button(cstring("取消")) {
			im.CloseCurrentPopup()
		}
		im.EndPopup()
	}
}

draw_main_layout :: proc() {
	viewport := im.GetMainViewport()
	im.SetNextWindowPos(viewport.WorkPos)
	im.SetNextWindowSize(viewport.WorkSize)
	workspace_flags := im.WindowFlags{
		.NoTitleBar,
		.NoResize,
		.NoMove,
		.NoCollapse,
		.NoScrollbar,
		.NoScrollWithMouse,
		.NoBringToFrontOnFocus,
		.NoSavedSettings,
	}
	if im.Begin(cstring("##workspace"), nil, workspace_flags) {
		base := im.GetCursorPos()
		screen_base := im.GetCursorScreenPos()
		available := im.GetContentRegionAvail()

		draw_toolbar({base.x, base.y}, {available.x, toolbar_height})
		draw_workspace_header(
			{screen_base.x, screen_base.y + toolbar_height},
			{available.x, tab_strip_height},
		)

		gap := panel_gap
		geometry := compute_layout(base, available)

		left_delta := vertical_splitter(
			cstring("##split_left"),
			geometry.left_x + geometry.left_width + gap * 0.5,
			geometry.panels_top,
			geometry.total_height,
		)
		right_delta := vertical_splitter(
			cstring("##split_right"),
			geometry.right_x - gap * 0.5,
			geometry.panels_top,
			geometry.total_height,
		)
		left_row_0 := horizontal_splitter(
			cstring("##split_left_0"),
			geometry.panels_top + geometry.left_heights[0] + gap * 0.5,
			geometry.left_x,
			geometry.left_width,
		)
		left_row_1 := horizontal_splitter(
			cstring("##split_left_1"),
			geometry.panels_top + geometry.left_heights[0] + geometry.left_heights[1] + gap * 1.5,
			geometry.left_x,
			geometry.left_width,
		)
		left_row_2 := horizontal_splitter(
			cstring("##split_left_2"),
			geometry.panels_top + geometry.left_heights[0] + geometry.left_heights[1] +
			geometry.left_heights[2] + gap * 2.5,
			geometry.left_x,
			geometry.left_width,
		)
		center_row := horizontal_splitter(
			cstring("##split_center_0"),
			geometry.panels_top + geometry.center_heights[0] + gap * 0.5,
			geometry.center_x,
			geometry.center_width,
		)
		right_row_0 := horizontal_splitter(
			cstring("##split_right_0"),
			geometry.panels_top + geometry.right_heights[0] + gap * 0.5,
			geometry.right_x,
			geometry.right_width,
		)
		right_row_1 := horizontal_splitter(
			cstring("##split_right_1"),
			geometry.panels_top + geometry.right_heights[0] + geometry.right_heights[1] + gap * 1.5,
			geometry.right_x,
			geometry.right_width,
		)

		layout := &state.layout
		if left_delta != 0 {
			layout.left_width = clamp(layout.left_width + left_delta / available.x, 0.08, 0.7)
		}
		if right_delta != 0 {
			layout.right_width = clamp(layout.right_width - right_delta / available.x, 0.08, 0.7)
		}
		if left_row_0 != 0 {
			drag_row_pair(layout.left_rows[:], 0, left_row_0, geometry.total_height - gap * 3.0)
		}
		if left_row_1 != 0 {
			drag_row_pair(layout.left_rows[:], 1, left_row_1, geometry.total_height - gap * 3.0)
		}
		if left_row_2 != 0 {
			drag_row_pair(layout.left_rows[:], 2, left_row_2, geometry.total_height - gap * 3.0)
		}
		if center_row != 0 {
			drag_row_pair(layout.center_rows[:], 0, center_row, geometry.total_height - gap)
		}
		if right_row_0 != 0 {
			drag_row_pair(layout.right_rows[:], 0, right_row_0, geometry.total_height - gap * 2.0)
		}
		if right_row_1 != 0 {
			drag_row_pair(layout.right_rows[:], 1, right_row_1, geometry.total_height - gap * 2.0)
		}
		geometry = compute_layout(base, available)

		panels_top := geometry.panels_top
		left_x := geometry.left_x
		right_x := geometry.right_x
		draw_snapshot_panel({left_x, panels_top}, {geometry.left_width, geometry.left_heights[0]})
		draw_log_panel(
			{left_x, panels_top + geometry.left_heights[0] + gap},
			{geometry.left_width, geometry.left_heights[1]},
		)
		draw_memory_panel(
			{left_x, panels_top + geometry.left_heights[0] + geometry.left_heights[1] + gap * 2.0},
			{geometry.left_width, geometry.left_heights[2]},
		)
		draw_system_list_panel(
			{left_x, panels_top + geometry.left_heights[0] + geometry.left_heights[1] +
			geometry.left_heights[2] + gap * 3.0},
			{geometry.left_width, geometry.left_heights[3]},
		)
		draw_document_panel(
			{geometry.center_x, panels_top},
			{geometry.center_width, geometry.center_heights[0]},
		)
		draw_debug_panel(
			{geometry.center_x, panels_top + geometry.center_heights[0] + gap},
			{geometry.center_width, geometry.center_heights[1]},
		)
		draw_run_control_panel(
			{right_x, panels_top},
			{geometry.right_width, geometry.right_heights[0]},
		)
		draw_run_config_panel(
			{right_x, panels_top + geometry.right_heights[0] + gap},
			{geometry.right_width, geometry.right_heights[1]},
		)
		draw_preview_panel(
			{right_x, panels_top + geometry.right_heights[0] + geometry.right_heights[1] + gap * 2.0},
			{geometry.right_width, geometry.right_heights[2]},
		)

		draw_status_bar(
			{screen_base.x, screen_base.y + available.y - status_bar_height},
			{available.x, status_bar_height},
		)
	}
	im.End()
}

draw_menu_bar :: proc() {
	if im.BeginMainMenuBar() {
		if im.BeginMenu(cstring("文件")) {
			if im.MenuItem(cstring("刷新库")) {
				refresh_libraries()
			}
			if im.MenuItem(cstring("实例化选中快照"), nil, false, state.snapshot_selected >= 0) {
				instantiate_selected()
			}
			if im.MenuItem(cstring("新建空实例")) {
				new_framework()
			}
			im.Separator()
			has_runtime := selected_runtime() != nil
			if im.MenuItem(cstring("导出快照"), nil, false, has_runtime) {
				open_export(.Snapshot)
			}
			if im.MenuItem(cstring("导出日志"), nil, false, has_runtime) {
				open_export(.Log)
			}
			im.Separator()
			if im.MenuItem(cstring("退出")) {
				quit_requested = true
			}
			im.EndMenu()
		}
		if im.BeginMenu(cstring("视图")) {
			if im.MenuItem(cstring("放大"), cstring("Ctrl+=")) {
				set_ui_scale(ui_scale + 0.05)
			}
			if im.MenuItem(cstring("缩小"), cstring("Ctrl+-")) {
				set_ui_scale(ui_scale - 0.05)
			}
			if im.MenuItem(cstring("恢复默认大小"), cstring("Ctrl+0")) {
				set_ui_scale(1.0)
			}
			im.Separator()
			im.TextDisabled(cstring("也可以 Ctrl+鼠标滚轮"))
			im.TextDisabled(cstring("当前：%d%%"), int(ui_scale * 100.0 + 0.5))
			im.EndMenu()
		}
		if im.BeginMenu(cstring("运行")) {
			info := selected_info()
			idle := info == nil || info.phase == .Idle
			has_runtime := info != nil
			if im.MenuItem(cstring("单步推理"), nil, false, has_runtime && idle) {
				engine.request_runtime_step(selected_runtime(), state.fw.framework_param.time_delta,
					state.fw.framework_param.real_time_delta)
			}
			if im.MenuItem(cstring("开始自动推理"), nil, false, has_runtime && idle) {
				engine.request_runtime_start(selected_runtime(), state.fw.framework_param.time_delta,
					state.fw.framework_param.real_time_delta)
			}
			if im.MenuItem(cstring("停止"), nil, false, has_runtime && !idle) {
				engine.request_runtime_stop(selected_runtime())
			}
			im.EndMenu()
		}
		im.EndMainMenuBar()
	}
}

init_state :: proc() {
	state = {}
	state.selected_system = -1
	state.snapshot_selected = -1
	state.log_selected = -1
	state.snapshot_version = 0
	state.layout = load_layout()
	state.log_state_step = -1
	append(&state.documents, Document{kind = .System_Editor, open = true})
	state.active_document = 0
	_ = os.make_directory_all(framework.FRAMEWORK_DIR)
	_ = os.make_directory_all(history.LOG_DIR)
	sync_run_config_buffers()
	refresh_libraries()
	log_line("Olorua 推理框架编辑器已启动")
}

init_gui :: proc(window : ^s3.Window, gl_context : s3.GLContext) -> bool {
	gui_window = window
	im.CHECKVERSION()
	im.CreateContext()

	io := im.GetIO()
	io.ConfigFlags = {.NavEnableKeyboard}
	io.IniFilename = cstring("resource/imgui.ini")

	ui_scale = load_ui_scale()
	update_ui_metrics(ui_scale)
	apply_theme(ui_scale)

	font := im.FontAtlas_AddFontFromFileTTF(
		io.Fonts,
		cstring("C:/Windows/Fonts/msyh.ttc"),
		BASE_FONT_SIZE,
	)
	if font == nil {
		font = im.FontAtlas_AddFontFromFileTTF(
			io.Fonts,
			cstring("resource/fonts/SourceHanSerif/SourceHanSerifSC-Regular.otf"),
			BASE_FONT_SIZE,
		)
	}
	if font != nil {
		io.FontDefault = font
	}
	icon_font = im.FontAtlas_AddFontFromFileTTF(
		io.Fonts,
		cstring("C:/Windows/Fonts/segmdl2.ttf"),
		BASE_FONT_SIZE,
	)

	if !im_sdl3.InitForOpenGL(window, rawptr(gl_context)) {
		return false
	}
	if !im_gl3.Init(cstring("#version 330 core")) {
		return false
	}

	init_state()
	return true
}

destroy_gui :: proc() {
	im_sdl3.Shutdown()
	im_gl3.Shutdown()
	im.DestroyContext()

	framework.destroy_framework(&state.fw)
	framework.destroy_entries(state.snapshot_entries)
	framework.destroy_entries(state.log_entries)
	for &document in state.documents {
		delete(document.file)
	}
	delete(state.documents)
	if state.log_loaded {
		history.destroy_log(&state.log)
	}
	framework.destroy_framework(&state.log_state)
	delete(state.log_file)
	delete(state.export_filename)
	delete(state.delete_file)
	engine.destroy_runtime_infos(&state.runtimes)
	delete(state.runtimes)
	for &event_buffer in state.event_buffers {
		delete(event_buffer.delta_names)
	}
	delete(state.event_buffers)
	delete(state.param_buffers)
	engine.destroy_snapshot(&state.snapshot)
	for line in state.log_lines {
		delete(line)
	}
	delete(state.log_lines)
}

GUI :: proc() {
	if ui_scale_pending != 0.0 {
		ui_scale = ui_scale_pending
		ui_scale_pending = 0.0
		update_ui_metrics(ui_scale)
		apply_theme(ui_scale)
		save_ui_scale()
	}

	im_gl3.NewFrame()
	im_sdl3.NewFrame()
	im.NewFrame()

	io := im.GetIO()
	if io.KeyCtrl && io.MouseWheel != 0.0 {
		set_ui_scale(ui_scale + 0.05 * io.MouseWheel)
	}
	if io.KeyCtrl {
		if im.IsKeyPressed(im.Key.Equal, false) || im.IsKeyPressed(im.Key.KeypadAdd, false) {
			set_ui_scale(ui_scale + 0.05)
		}
		if im.IsKeyPressed(im.Key.Minus, false) || im.IsKeyPressed(im.Key.KeypadSubtract, false) {
			set_ui_scale(ui_scale - 0.05)
		}
		if im.IsKeyPressed(im.Key._0, false) {
			set_ui_scale(1.0)
		}
	}

	state.layout_frames += 1
	sync_workspace()

	draw_menu_bar()
	draw_main_layout()
	draw_export_modal()
	draw_delete_modal()
}

RenderGUI :: proc() {
	im.Render()
	draw_data := im.GetDrawData()

	width, height : c.int
	s3.GetWindowSizeInPixels(gui_window, &width, &height)
	gl.Viewport(0, 0, width, height)
	gl.ClearColor(0.06, 0.09, 0.13, 1.0)
	gl.Clear(gl.COLOR_BUFFER_BIT)
	im_gl3.RenderDrawData(draw_data)
}

should_quit :: proc() -> bool {
	return quit_requested
}
