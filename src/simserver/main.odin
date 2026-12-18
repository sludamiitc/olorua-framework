package main

import "core:fmt"
import "core:os"
import "core:strings"
import "../agent"
import "../channel"
import "../config"

usage :: proc() {
	fmt.eprintln("用法: olorua-sim [--generator llm|scripted] [--config resource/config.json]")
}

main :: proc() {
	generator := "llm"
	config_path := "resource/config.json"
	args := os.args
	index := 1
	for index < len(args) {
		flag := args[index]
		value := ""
		if index + 1 < len(args) {
			value = args[index + 1]
		}
		switch flag {
		case "--generator":
			generator = value
			index += 2
		case "--config":
			config_path = value
			index += 2
		case "--help":
			usage()
			return
		case:
			index += 1
		}
	}
	if strings.has_prefix(generator, "scripted") {
		generator = "scripted"
	}
	server : channel.Server
	if config.load_config(config_path) {
		loaded := config.get_config()
		server.default_run = channel.Run_Params{
			model = loaded.model_name,
			base_url = loaded.base_url,
			api_key = loaded.api_key,
			reasoning_effort = loaded.reasoning_effort,
			max_tokens = int(loaded.max_tokens),
		}
		agent.set_concurrency_limit(loaded.max_concurrency)
	}
	if !channel.server_init(&server, generator) {
		fmt.eprintln("worker start failed")
		os.exit(1)
	}
	channel.serve(&server)
}
