package model

Param :: struct {
	param : string `json:"param"`,
	value : f64 `json:"value"`,
}

SystemEvent :: struct {
	delta_parameters : []Param `json:"delta_parameters"`,
	event_description : string `json:"event_description"`,
}

FrameworkParameter :: struct {
	time_delta : f64 `json:"time_delta"`,
	real_time_delta : f64 `json:"real_time_delta"`,
}
