package matheval

import "core:c"

foreign import lib "./matheval.lib"

Evaluator :: rawptr

foreign lib {
	evaluator_create         :: proc(expression: cstring) -> Evaluator ---
	evaluator_destroy        :: proc(evaluator: Evaluator) ---
	evaluator_evaluate       :: proc(evaluator: Evaluator, count: c.int, names: [^]cstring, values: [^]c.double) -> c.double ---
	evaluator_get_string     :: proc(evaluator: Evaluator) -> cstring ---
	evaluator_get_variables  :: proc(evaluator: Evaluator, names: ^[^]cstring, count: ^c.int) ---
	evaluator_derivative     :: proc(evaluator: Evaluator, name: cstring) -> Evaluator ---
	evaluator_evaluate_x     :: proc(evaluator: Evaluator, x: c.double) -> c.double ---
	evaluator_evaluate_x_y   :: proc(evaluator: Evaluator, x: c.double, y: c.double) -> c.double ---
	evaluator_evaluate_x_y_z :: proc(evaluator: Evaluator, x: c.double, y: c.double, z: c.double) -> c.double ---
	evaluator_derivative_x   :: proc(evaluator: Evaluator) -> Evaluator ---
	evaluator_derivative_y   :: proc(evaluator: Evaluator) -> Evaluator ---
	evaluator_derivative_z   :: proc(evaluator: Evaluator) -> Evaluator ---
}
