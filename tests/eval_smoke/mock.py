import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = "127.0.0.1"
PORT = 8770

LOCK = threading.Lock()
COUNT = 0


def usage():
    return {"prompt_tokens": 10, "completion_tokens": 10, "total_tokens": 20}


def body_tool_call():
    return {
        "id": "mock-body",
        "object": "chat.completion",
        "created": 1,
        "model": "deepseek-flash",
        "choices": [{
            "index": 0,
            "message": {
                "role": "assistant",
                "content": None,
                "reasoning_content": "需要按寒冷刺激调整参数",
                "tool_calls": [{
                    "id": "call_edit",
                    "type": "function",
                    "function": {
                        "name": "edit_parameters",
                        "arguments": json.dumps({"ops": [{"op": "add", "name": "score", "value": 1}]}),
                    },
                }],
            },
            "finish_reason": "tool_calls",
        }],
        "usage": usage(),
    }


def body_final():
    return {
        "id": "mock-body-final",
        "object": "chat.completion",
        "created": 2,
        "model": "deepseek-flash",
        "choices": [{
            "index": 0,
            "message": {"role": "assistant", "content": "done", "reasoning_content": "完成"},
            "finish_reason": "stop",
        }],
        "usage": usage(),
    }


def tester_inject():
    return {
        "id": "mock-tester",
        "object": "chat.completion",
        "created": 3,
        "model": "deepseek-flash",
        "choices": [{
            "index": 0,
            "message": {
                "role": "assistant",
                "content": None,
                "reasoning_content": "施加寒冷刺激",
                "tool_calls": [{
                    "id": "call_inject",
                    "type": "function",
                    "function": {
                        "name": "inject_event",
                        "arguments": json.dumps({
                            "target_system_id": "cardiovascular",
                            "event_description": "环境温度骤降至 5 摄氏度",
                            "delta_parameters": [{"name": "heart_rate", "value": -5}],
                        }),
                    },
                }],
            },
            "finish_reason": "tool_calls",
        }],
        "usage": usage(),
    }


def tester_quiet():
    return {
        "id": "mock-tester-quiet",
        "object": "chat.completion",
        "created": 4,
        "model": "deepseek-flash",
        "choices": [{
            "index": 0,
            "message": {"role": "assistant", "content": "本轮观察完成"},
            "finish_reason": "stop",
        }],
        "usage": usage(),
    }


def tester_report():
    body = {
        "summary": "两轮寒冷暴露后，心血管系统仍按增量修改参数，未见明显代偿描述。",
        "issues": [{
            "severity": "high",
            "rounds": [1, 2],
            "systems": ["cardiovascular"],
            "symptom": "心率在寒冷刺激下没有上升趋势",
            "expected": "5℃ 环境下心率应上升",
            "prompt_hint": "rule 未要求对低温事件做出定向响应",
        }],
    }
    return {
        "id": "mock-report",
        "object": "chat.completion",
        "created": 5,
        "model": "deepseek-flash",
        "choices": [{
            "index": 0,
            "message": {"role": "assistant", "content": json.dumps(body, ensure_ascii=False)},
            "finish_reason": "stop",
        }],
        "usage": usage(),
    }


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        global COUNT
        length = int(self.headers.get("Content-Length", 0))
        request = json.loads(self.rfile.read(length).decode("utf-8"))
        messages = request.get("messages", [])
        tools = request.get("tools") or []
        names = [tool.get("function", {}).get("name") for tool in tools]
        roles = [message.get("role") for message in messages]
        last = messages[-1] if messages else {}
        last_content = last.get("content") or ""

        if "inject_event" in names:
            if "只输出一个 JSON 对象" in last_content:
                response = tester_report()
            elif roles and roles[-1] == "tool":
                response = tester_quiet()
            elif roles and roles[-1] == "user" and "测试任务" in last_content:
                response = tester_quiet()
            else:
                response = tester_inject()
        else:
            if roles and roles[-1] == "tool":
                response = body_final()
            else:
                response = body_tool_call()

        with LOCK:
            COUNT += 1
            index = COUNT
        print(f"{index}: tester={'inject_event' in names} last_role={roles[-1] if roles else None}", flush=True)
        data = json.dumps(response, ensure_ascii=False).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, fmt, *args):
        return


def main():
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"listening {HOST}:{PORT}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()