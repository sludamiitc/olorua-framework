package main

import "core:c"
import "core:fmt"
import "vendor:curl"
import gl "vendor:OpenGL"
import im_sdl3 "vendor:imgui/backends/sdl3"
import s3 "vendor:sdl3"
import "config"
import "engine"
import "gui"
import "log"

WINDOW_WIDTH :: 1920
WINDOW_HEIGHT :: 1080

main :: proc() {
	if !s3.Init({.VIDEO}) {
		fmt.eprintln("SDL3 初始化失败:", string(s3.GetError()))
		return
	}
	defer s3.Quit()

	s3.GL_SetAttribute(.CONTEXT_MAJOR_VERSION, 3)
	s3.GL_SetAttribute(.CONTEXT_MINOR_VERSION, 3)
	s3.GL_SetAttribute(.CONTEXT_PROFILE_MASK, c.int(s3.GL_CONTEXT_PROFILE_CORE))
	s3.GL_SetAttribute(.DOUBLEBUFFER, 1)

	window := s3.CreateWindow(cstring("Olorua Inference Framework"), WINDOW_WIDTH, WINDOW_HEIGHT,
		{.OPENGL, .RESIZABLE})
	if window == nil {
		fmt.eprintln("创建窗口失败:", string(s3.GetError()))
		return
	}
	gl_context := s3.GL_CreateContext(window)
	if gl_context == nil {
		fmt.eprintln("创建 OpenGL 上下文失败:", string(s3.GetError()))
		s3.DestroyWindow(window)
		return
	}
	s3.GL_MakeCurrent(window, gl_context)
	s3.GL_SetSwapInterval(1)
	s3.SetWindowPosition(window, 40, 40)
	gl.load_up_to(3, 3, s3.gl_set_proc_address)

	if curl.global_init(curl.GLOBAL_DEFAULT) != .E_OK {
		fmt.eprintln("curl 全局初始化失败")
	}
	defer curl.global_cleanup()

	if !log.init_log() {
		fmt.eprintln("日志初始化失败，继续运行")
	}
	if !config.load_config() {
		fmt.eprintln("运行配置载入失败:", config.get_error())
	}
	if !engine.init_runtime() {
		fmt.eprintln("推理运行时初始化失败")
		return
	}

	if !gui.init_gui(window, gl_context) {
		fmt.eprintln("GUI 初始化失败")
		engine.shutdown_runtime()
		config.destroy_config()
		log.deinit_log()
		s3.GL_DestroyContext(gl_context)
		s3.DestroyWindow(window)
		return
	}

	quit := false
	for !quit {
		event : s3.Event
		for s3.PollEvent(&event) {
			im_sdl3.ProcessEvent(&event)
			if event.type == .QUIT || event.type == .WINDOW_CLOSE_REQUESTED {
				quit = true
			}
		}
		if gui.should_quit() {
			quit = true
		}

		gui.GUI()
		gui.RenderGUI()
		s3.GL_SwapWindow(window)
	}

	gui.destroy_gui()
	engine.shutdown_runtime()
	config.destroy_config()
	log.deinit_log()
	s3.GL_DestroyContext(gl_context)
	s3.DestroyWindow(window)
}
