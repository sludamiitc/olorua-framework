package eval

import "core:encoding/json"
import "core:os"
import "../sim"

Issue :: struct {
	severity : string `json:"severity"`,
	rounds : []int `json:"rounds"`,
	systems : []string `json:"systems"`,
	symptom : string `json:"symptom"`,
	expected : string `json:"expected"`,
	prompt_hint : string `json:"prompt_hint"`,
}

Report_Body :: struct {
	summary : string `json:"summary"`,
	issues : []Issue `json:"issues"`,
}

Stimulus_Row :: struct {
	round : u64 `json:"round"`,
	seq : u64 `json:"seq"`,
	system_id : string `json:"system_id"`,
	description : string `json:"description"`,
	deltas : []sim.Param `json:"delta_parameters"`,
}

Death_Row :: struct {
	system_id : string `json:"system_id"`,
	reason : string `json:"reason"`,
	round : u64 `json:"round"`,
	seq : u64 `json:"seq"`,
}

Report :: struct {
	schema : int `json:"schema"`,
	framework : string `json:"framework"`,
	task_id : string `json:"task_id"`,
	manual : string `json:"manual"`,
	end_reason : string `json:"end_reason"`,
	rounds : int `json:"rounds"`,
	summary : string `json:"summary"`,
	issues : []Issue `json:"issues"`,
	stimuli : []Stimulus_Row `json:"stimuli"`,
	death : sim.Death `json:"death"`,
	log : string `json:"log"`,
	snapshot : string `json:"snapshot"`,
	trace : string `json:"trace"`,
	report_ok : bool `json:"report_ok"`,
}

write_report :: proc(report : ^Report, path : string) -> bool {
	data, marshal_error := json.marshal(report^, {pretty = true, use_spaces = true, spaces = 2})
	if marshal_error != nil {
		set_error("报告序列化失败")
		return false
	}
	defer delete(data)
	if os.write_entire_file(path, data) != nil {
		set_error("无法写入报告: %s", path)
		return false
	}
	return true
}