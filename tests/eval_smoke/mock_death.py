import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = "127.0.0.1"
PORT = 8770
LOCK = threading.Lock()
COUNT = 0


def usage():
    return {"prompt_tokens": 10, "completion_tokens": 10, "total_tokens": 20}


def reply(tool_calls=None, content=None):
    message = {"role": "assistant", "content": content}
    if tool_calls:
        message["tool_calls"] = tool_calls
    return {
        "id": "mock",
        "object": "chat.completion",
        "created": 1,
        "model": "deepseek-flash",
        "choices": [{"index": 0, "message": message, "finish_reason": "tool_calls" if tool_calls else "stop"}],
        "usage": usage(),
    }


def call(name, args):
    return {"id": "c_" + name, "type": "function",
            "function": {"name": name, "arguments": json.dumps(args, ensure_ascii=False)}}


def state_of(messages):
    for message in reversed(messages):
        if message.get("role") == "user":
            try:
                return json.loads(message["content"])
            except Exception:
                return None
    return None


def params_of(state):
    return {p["param"]: p["value"] for p in state.get("parameters", [])}


def body_agent(messages):
    if messages and messages[-1].get("role") == "tool":
        return reply(content="done")
    state = state_of(messages)
    if state is None:
        return reply(content="ok")
    sid = state.get("system_id")
    params = params_of(state)
    if sid == "thermoregulation":
        core = params.get("core_temperature", 37.0)
        if core <= 28.0:
            return reply([call("mark_failure", {"reason": f"核心体温 {core:.1f}℃，产热机制失效"})])
        return reply([call("edit_parameters", {"ops": [
            {"op": "change", "name": "core_temperature", "value": core - 3.5},
            {"op": "change", "name": "heat_production", "value": 1.6},
            {"op": "change", "name": "peripheral_vasoconstriction", "value": 0.8}]})])
    if sid == "cardiovascular":
        systolic = params.get("blood_pressure_systolic", 120.0)
        heart = params.get("heart_rate", 70.0)
        if systolic <= 55.0:
            return reply([call("mark_failure", {"reason": f"收缩压 {systolic:.0f} mmHg，循环衰竭"})])
        return reply([call("edit_parameters", {"ops": [
            {"op": "change", "name": "blood_pressure_systolic", "value": systolic - 30},
            {"op": "change", "name": "blood_pressure_diastolic", "value": 80 - 20},
            {"op": "change", "name": "heart_rate", "value": heart + 12}]})])
    if sid == "nervous":
        level = params.get("consciousness_level", 1.0)
        if level <= 0.2:
            return reply([call("mark_failure", {"reason": f"意识水平 {level:.2f}，脑功能衰竭"})])
        return reply([call("edit_parameters", {"ops": [
            {"op": "change", "name": "consciousness_level", "value": level - 0.25},
            {"op": "change", "name": "shivering_intensity", "value": 0.9}]})])
    return reply(content="ok")


def tester_agent(messages):
    last = messages[-1] if messages else {}
    content = last.get("content") or ""
    if "只输出一个 JSON 对象" in content:
        body = {
            "summary": "受试者在持续 -20℃ 暴露下，体温调节先代偿后失效；第 3 轮起收缩压快速下滑，第 4 轮判定循环衰竭，全系统随即停止推进。",
            "issues": [{
                "severity": "high",
                "rounds": [3, 4],
                "systems": ["cardiovascular"],
                "symptom": "收缩压每轮下降 30 mmHg 且无反弹，心率先升后降",
                "expected": "失温代偿期应维持收缩压并提高心率",
                "prompt_hint": "rule 未要求对核心体温下降做出分级响应，也未要求与体温调节系统协商复温",
            }],
        }
        return reply(content=json.dumps(body, ensure_ascii=False))
    if last.get("role") == "tool":
        return reply(content="本轮刺激已投递")
    return reply([call("inject_event", {
        "target_system_id": "thermoregulation",
        "event_description": "环境温度 -20℃，持续暴露一分钟",
        "delta_parameters": [{"name": "core_temperature", "value": -2.0}],
    })])


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        global COUNT
        length = int(self.headers.get("Content-Length", 0))
        request = json.loads(self.rfile.read(length).decode("utf-8"))
        messages = request.get("messages", [])
        tools = request.get("tools") or []
        names = [t.get("function", {}).get("name") for t in tools]
        response = tester_agent(messages) if "inject_event" in names else body_agent(messages)
        with LOCK:
            COUNT += 1
            index = COUNT
        print(f"{index}: tester={'inject_event' in names}", flush=True)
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