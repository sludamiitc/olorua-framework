package sim
import "../agent"
destroy_param :: proc(param: ^Param, allocator := context.allocator) {
	delete(param.param, allocator)
}

destroy_inference :: proc(ctx : ^Context, allocator := context.allocator) {
	for &session in ctx.sessions {
		agent.destroy_session(&session, allocator)
	}
	delete(ctx.sessions)
	agent.destroy_agent(&ctx.agent_config, allocator)
	ctx^ = {}
}
