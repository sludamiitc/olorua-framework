package channel

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:sync"

PROTOCOL_VERSION :: 1

MAX_MESSAGE :: 16 * 1024 * 1024

Head :: struct {
	v : int `json:"v"`,
	id : u64 `json:"id"`,
	type : string `json:"type"`,
}

Envelope :: struct {
	v : int `json:"v"`,
	id : u64 `json:"id,omitempty"`,
	type : string `json:"type"`,
	payload : json.Value `json:"payload"`,
}

Error_Payload :: struct {
	code : string `json:"code"`,
	message : string `json:"message"`,
}

Empty_Payload :: struct {
}

payload_value :: proc(payload : $T) -> json.Value {
	return to_value(payload)
}

to_value :: proc(payload : $T) -> json.Value {
	data, marshal_error := json.marshal(payload)
	if marshal_error != nil {
		return json.Null{}
	}
	defer delete(data)
	value : json.Value
	if json.unmarshal(data, &value) != nil {
		return json.Null{}
	}
	return value
}

write_raw :: proc(mutex : ^sync.Mutex, data : []byte) {
	sync.mutex_lock(mutex)
	os.write(os.stdout, data)
	newline := [1]byte{'\n'}
	os.write(os.stdout, newline[:])
	os.flush(os.stdout)
	sync.mutex_unlock(mutex)
}

write_envelope :: proc(mutex : ^sync.Mutex, id : u64, type : string, payload : json.Value) {
	defer json.destroy_value(payload)
	envelope := Envelope{v = PROTOCOL_VERSION, id = id, type = type, payload = payload}
	data, marshal_error := json.marshal(envelope)
	if marshal_error != nil {
		return
	}
	defer delete(data)
	write_raw(mutex, data)
}

write_error :: proc(mutex : ^sync.Mutex, id : u64, code : string, message : string) {
	write_envelope(mutex, id, "error", to_value(Error_Payload{code = code, message = message}))
}

Line_Reader :: struct {
	buffer : [dynamic]byte,
}

read_line :: proc(reader : ^Line_Reader) -> ([]byte, bool) {
	return read_line_from(reader, os.stdin)
}

read_line_from :: proc(reader : ^Line_Reader, file : ^os.File) -> ([]byte, bool) {
	chunk : [65536]byte
	for {
		newline_index := strings.index_byte(string(reader.buffer[:]), '\n')
		if newline_index >= 0 {
			length := newline_index
			if length > 0 && reader.buffer[length - 1] == '\r' {
				length -= 1
			}
			line := make([]byte, length)
			copy(line, reader.buffer[:length])
			copy(reader.buffer[:], reader.buffer[newline_index + 1:])
			resize(&reader.buffer, len(reader.buffer) - newline_index - 1)
			return line, true
		}
		if len(reader.buffer) > MAX_MESSAGE {
			resize(&reader.buffer, 0)
			return nil, false
		}
		n, read_error := os.read(file, chunk[:])
		if n > 0 {
			append(&reader.buffer, ..chunk[:n])
		}
		if read_error != nil || n == 0 {
			return nil, false
		}
	}
}
