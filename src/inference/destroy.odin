package inference

import "../agent"
import "../framework"
import "../history"

destroy_param :: proc(param: ^Param, allocator := context.allocator) {
	delete(param.param, allocator)
}

destroy_params :: proc(params: []Param, allocator := context.allocator) {
	for &param in params {
		destroy_param(&param, allocator)
	}
	delete(params, allocator)
}

destroy_human_system_event :: proc(event: ^SystemEvent, allocator := context.allocator) {
	destroy_params(event.delta_parameters, allocator)
	delete(event.event_description, allocator)
}

destroy_inference :: proc(ctx : ^Context, allocator := context.allocator) {
	for &session in ctx.sessions {
		agent.destroy_session(&session, allocator)
	}
	delete(ctx.sessions)
	history.destroy_log(&ctx.log)
	framework.destroy_framework(&ctx.framework)
	agent.destroy_agent(&ctx.agent_config, allocator)
	ctx^ = {}
}
