package channel

import "core:encoding/json"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

Client_Message :: struct {
	raw : string,
	id : u64,
	type : string,
}

Client :: struct {
	process : os.Process,
	stdin : ^os.File,
	stdout : ^os.File,
	stderr : ^os.File,
	reader : ^thread.Thread,
	write_mutex : sync.Mutex,
	mutex : sync.Mutex,
	cond : sync.Cond,
	messages : [dynamic]Client_Message,
	next_id : u64,
	finished : bool,
	on_progress : proc(user : rawptr, raw : string),
	progress_user : rawptr,
}

client_start :: proc(exe : string, args : []string, workdir : string = "") -> (^Client, bool) {
	in_r, in_w, in_error := os.pipe()
	if in_error != nil {
		return nil, false
	}
	out_r, out_w, out_error := os.pipe()
	if out_error != nil {
		os.close(in_r)
		os.close(in_w)
		return nil, false
	}
	err_r, err_w, err_error := os.pipe()
	if err_error != nil {
		os.close(in_r)
		os.close(in_w)
		os.close(out_r)
		os.close(out_w)
		return nil, false
	}
	command := make([]string, len(args) + 1)
	command[0] = exe
	copy(command[1:], args)
	desc := os.Process_Desc{
		working_dir = workdir,
		command = command,
		stdin = in_r,
		stdout = out_w,
		stderr = err_w,
	}
	process, start_error := os.process_start(desc)
	delete(command)
	if start_error != nil {
		os.close(in_r)
		os.close(in_w)
		os.close(out_r)
		os.close(out_w)
		os.close(err_r)
		os.close(err_w)
		return nil, false
	}
	os.close(in_r)
	os.close(out_w)
	os.close(err_w)
	client := new(Client)
	client.process = process
	client.stdin = in_w
	client.stdout = out_r
	client.stderr = err_r
	client.next_id = 1
	client.reader = thread.create_and_start_with_data(client, client_reader)
	if client.reader == nil {
		return nil, false
	}
	return client, true
}

client_reader :: proc(data : rawptr) {
	client := cast(^Client)data
	reader := Line_Reader{}
	for {
		line, ok := read_line_from(&reader, client.stdout)
		if !ok {
			break
		}
		head : Head
		if json.unmarshal(line, &head) != nil {
			delete(line)
			continue
		}
		message := Client_Message{
			raw = strings.clone_from_bytes(line),
			id = head.id,
			type = strings.clone(head.type),
		}
		delete(line)
		delete(head.type)
		if message.type == "step.progress" && client.on_progress != nil {
			client.on_progress(client.progress_user, message.raw)
		}
		sync.mutex_lock(&client.mutex)
		append(&client.messages, message)
		sync.cond_signal(&client.cond)
		sync.mutex_unlock(&client.mutex)
	}
	sync.mutex_lock(&client.mutex)
	client.finished = true
	sync.cond_signal(&client.cond)
	sync.mutex_unlock(&client.mutex)
}

client_set_progress :: proc(client : ^Client, callback : proc(user : rawptr, raw : string), user : rawptr) {
	client.on_progress = callback
	client.progress_user = user
}

client_request :: proc(client : ^Client, type : string, payload : json.Value, timeout_ms : int = 60000) -> (raw : string, ok : bool) {
	defer json.destroy_value(payload)
	sync.mutex_lock(&client.write_mutex)
	id := client.next_id
	client.next_id += 1
	envelope := Envelope{v = PROTOCOL_VERSION, id = id, type = type, payload = payload}
	data, marshal_error := json.marshal(envelope)
	sync.mutex_unlock(&client.write_mutex)
	if marshal_error != nil {
		return "", false
	}
	defer delete(data)
	line := make([]byte, len(data) + 1)
	copy(line, data)
	line[len(data)] = '\n'
	sync.mutex_lock(&client.write_mutex)
	n, write_error := os.write(client.stdin, line)
	sync.mutex_unlock(&client.write_mutex)
	delete(line)
	if write_error != nil || n != len(data) + 1 {
		return "", false
	}
	return client_wait(client, id, timeout_ms)
}

client_wait :: proc(client : ^Client, id : u64, timeout_ms : int) -> (string, bool) {
	start := time.tick_now()
	timeout := time.Duration(timeout_ms) * time.Millisecond
	sync.mutex_lock(&client.mutex)
	defer sync.mutex_unlock(&client.mutex)
	for {
		for index in 0 ..< len(client.messages) {
			message := client.messages[index]
			if message.id == id && message.type != "step.progress" {
				ordered_remove(&client.messages, index)
				return message.raw, true
			}
		}
		if client.finished {
			return "", false
		}
		if timeout_ms > 0 && time.tick_since(start) >= timeout {
			return "", false
		}
		if timeout_ms > 0 {
			sync.cond_wait_with_timeout(&client.cond, &client.mutex, 20 * time.Millisecond)
		} else {
			sync.cond_wait(&client.cond, &client.mutex)
		}
	}
}

client_stop :: proc(client : ^Client) {
	if client == nil {
		return
	}
	if client.stdin != nil {
		os.close(client.stdin)
		client.stdin = nil
	}
	if client.reader != nil {
		thread.destroy(client.reader)
		client.reader = nil
	}
	if client.stdout != nil {
		os.close(client.stdout)
		client.stdout = nil
	}
	if client.stderr != nil {
		os.close(client.stderr)
		client.stderr = nil
	}
	_, _ = os.process_wait(client.process, 3 * time.Second)
	for &message in client.messages {
		delete(message.raw)
		delete(message.type)
	}
	delete(client.messages)
	free(client)
}
