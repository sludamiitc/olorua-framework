package gui

import im "vendor:imgui"

VS_BG :: 0x181818
VS_SURFACE :: 0x1F1F1F
VS_HEADER :: 0x2D2D30
VS_BORDER :: 0x333337
VS_INPUT :: 0x1E1E1E
VS_TEXT :: 0xFFFFFF
VS_TEXT_DIM :: 0xC8C8C8
VS_TEXT_DISABLED :: 0x9A9A9A
VS_ACCENT :: 0x9184EE
VS_ACCENT_HOVER :: 0xA99EF5
VS_ACCENT_ACTIVE :: 0x7365D6
VS_SELECTION :: 0x33305C
VS_TEXT_SELECTION :: 0x4A3F8F
VS_DANGER :: 0xC42B1C
VS_DANGER_HOVER :: 0xE81123
VS_DANGER_ACTIVE :: 0x8B1A10
VS_WARNING :: 0xD7BA7D

rgb :: proc(hex : u32, alpha : f32 = 1.0) -> im.Vec4 {
	return im.Vec4{
		f32((hex >> 16) & 0xFF) / 255.0,
		f32((hex >> 8) & 0xFF) / 255.0,
		f32(hex & 0xFF) / 255.0,
		alpha,
	}
}

push_color :: proc(idx : im.Col, hex : u32, alpha : f32 = 1.0) {
	im.PushStyleColorVec4(idx, rgb(hex, alpha))
}

apply_theme :: proc(scale : f32 = 1.0) {
	im.StyleColorsDark()
	style := im.GetStyle()

	style.Alpha = 1.0
	style.DisabledAlpha = 0.4
	style.WindowPadding = im.Vec2{8.0 * scale, 8.0 * scale}
	style.FramePadding = im.Vec2{8.0 * scale, 4.0 * scale}
	style.CellPadding = im.Vec2{6.0 * scale, 4.0 * scale}
	style.ItemSpacing = im.Vec2{8.0 * scale, 6.0 * scale}
	style.ItemInnerSpacing = im.Vec2{6.0 * scale, 5.0 * scale}
	style.IndentSpacing = 20.0 * scale
	style.ScrollbarSize = 14.0 * scale
	style.GrabMinSize = 12.0 * scale

	style.WindowRounding = 0.0
	style.ChildRounding = 0.0
	style.FrameRounding = 2.0
	style.PopupRounding = 0.0
	style.ScrollbarRounding = 0.0
	style.GrabRounding = 0.0
	style.TabRounding = 0.0

	style.WindowBorderSize = 1.0
	style.ChildBorderSize = 1.0
	style.PopupBorderSize = 1.0
	style.FrameBorderSize = 1.0
	style.TabBarBorderSize = 1.0
	style.WindowTitleAlign = im.Vec2{0.0, 0.5}
	style.WindowMinSize = im.Vec2{160.0 * scale, 60.0 * scale}
	style.FontSizeBase = BASE_FONT_SIZE * scale

	colors := &style.Colors
	colors[im.Col.Text] = rgb(VS_TEXT)
	colors[im.Col.TextDisabled] = rgb(VS_TEXT_DISABLED)
	colors[im.Col.WindowBg] = rgb(VS_BG)
	colors[im.Col.ChildBg] = rgb(VS_SURFACE)
	colors[im.Col.PopupBg] = rgb(VS_SURFACE)
	colors[im.Col.Border] = rgb(VS_BORDER)
	colors[im.Col.BorderShadow] = rgb(0x000000, 0.0)
	colors[im.Col.FrameBg] = rgb(VS_INPUT)
	colors[im.Col.FrameBgHovered] = rgb(0x2A2A36)
	colors[im.Col.FrameBgActive] = rgb(0x33305C)

	colors[im.Col.TitleBg] = rgb(0x2D2D30)
	colors[im.Col.TitleBgActive] = rgb(0x2D2D30)
	colors[im.Col.TitleBgCollapsed] = rgb(0x2D2D30)
	colors[im.Col.MenuBarBg] = rgb(VS_SURFACE)

	colors[im.Col.ScrollbarBg] = rgb(VS_BG)
	colors[im.Col.ScrollbarGrab] = rgb(0x686868)
	colors[im.Col.ScrollbarGrabHovered] = rgb(0x9E9E9E)
	colors[im.Col.ScrollbarGrabActive] = rgb(VS_ACCENT)

	colors[im.Col.CheckMark] = rgb(VS_TEXT)
	colors[im.Col.CheckboxSelectedBg] = rgb(VS_ACCENT)
	colors[im.Col.SliderGrab] = rgb(VS_ACCENT)
	colors[im.Col.SliderGrabActive] = rgb(VS_ACCENT_HOVER)
	colors[im.Col.Button] = rgb(0x333337)
	colors[im.Col.ButtonHovered] = rgb(0x3E3E42)
	colors[im.Col.ButtonActive] = rgb(0x2D2D30)
	colors[im.Col.Header] = rgb(VS_SELECTION)
	colors[im.Col.HeaderHovered] = rgb(0x2A2A36)
	colors[im.Col.HeaderActive] = rgb(VS_ACCENT)

	colors[im.Col.Separator] = rgb(VS_BORDER)
	colors[im.Col.SeparatorHovered] = rgb(VS_ACCENT)
	colors[im.Col.SeparatorActive] = rgb(VS_ACCENT_HOVER)
	colors[im.Col.ResizeGrip] = rgb(VS_ACCENT, 0.25)
	colors[im.Col.ResizeGripHovered] = rgb(VS_ACCENT, 0.65)
	colors[im.Col.ResizeGripActive] = rgb(VS_ACCENT)
	colors[im.Col.InputTextCursor] = rgb(VS_TEXT)

	colors[im.Col.Tab] = rgb(VS_SURFACE)
	colors[im.Col.TabHovered] = rgb(0x2A2D2E)
	colors[im.Col.TabSelected] = rgb(VS_BG)
	colors[im.Col.TabSelectedOverline] = rgb(VS_ACCENT)
	colors[im.Col.TabDimmed] = rgb(VS_SURFACE)
	colors[im.Col.TabDimmedSelected] = rgb(VS_BG)
	colors[im.Col.TabDimmedSelectedOverline] = rgb(VS_ACCENT, 0.5)
	colors[im.Col.DockingPreview] = rgb(VS_ACCENT, 0.7)
	colors[im.Col.DockingEmptyBg] = rgb(VS_BG)

	colors[im.Col.PlotLines] = rgb(0x4EC9B0)
	colors[im.Col.PlotLinesHovered] = rgb(0xCE9178)
	colors[im.Col.PlotHistogram] = rgb(0x569CD6)
	colors[im.Col.PlotHistogramHovered] = rgb(0x9CDCFE)

	colors[im.Col.TableHeaderBg] = rgb(0x2D2D30)
	colors[im.Col.TableBorderStrong] = rgb(VS_BORDER)
	colors[im.Col.TableBorderLight] = rgb(0x333337)
	colors[im.Col.TableRowBg] = rgb(0x000000, 0.0)
	colors[im.Col.TableRowBgAlt] = rgb(0xFFFFFF, 0.03)

	colors[im.Col.TextLink] = rgb(0xA99EF5)
	colors[im.Col.TextSelectedBg] = rgb(VS_TEXT_SELECTION)
	colors[im.Col.TreeLines] = rgb(0x4A4A4A)
	colors[im.Col.DragDropTarget] = rgb(VS_ACCENT)
	colors[im.Col.DragDropTargetBg] = rgb(VS_ACCENT, 0.15)
	colors[im.Col.UnsavedMarker] = rgb(VS_TEXT)
	colors[im.Col.NavCursor] = rgb(VS_ACCENT)
	colors[im.Col.NavWindowingHighlight] = rgb(VS_TEXT)
	colors[im.Col.NavWindowingDimBg] = rgb(0x000000, 0.6)
	colors[im.Col.ModalWindowDimBg] = rgb(0x000000, 0.6)
}

button_primary :: proc(label : cstring) -> bool {
	push_color(im.Col.Button, VS_ACCENT)
	push_color(im.Col.ButtonHovered, VS_ACCENT_HOVER)
	push_color(im.Col.ButtonActive, VS_ACCENT_ACTIVE)
	push_color(im.Col.Text, 0xFFFFFF)
	clicked := im.Button(label)
	im.PopStyleColor(4)
	return clicked
}

button_danger :: proc(label : cstring) -> bool {
	push_color(im.Col.Button, VS_DANGER)
	push_color(im.Col.ButtonHovered, VS_DANGER_HOVER)
	push_color(im.Col.ButtonActive, VS_DANGER_ACTIVE)
	push_color(im.Col.Text, 0xFFFFFF)
	clicked := im.Button(label)
	im.PopStyleColor(4)
	return clicked
}






