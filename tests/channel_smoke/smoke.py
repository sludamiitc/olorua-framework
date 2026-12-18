import json
import os
import subprocess
import sys
import threading
import time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
EXE = os.path.join(ROOT, "build", "olorua-sim.exe")
FRAMEWORK = os.path.join(ROOT, "packages", "人体数据包_v0.2", "frameworks", "human_male_18yo_v0.2.json")


class Client:
    def __init__(self):
        self.proc = subprocess.Popen(
            [EXE, "--generator", "scripted"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=ROOT,
        )
        self.messages = []
        self.cond = threading.Condition()
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()

    def _read(self):
        for raw in self.proc.stdout:
            line = raw.strip()
            if not line:
                continue
            try:
                message = json.loads(line.decode("utf-8"))
            except Exception:
                message = {"_raw": line.decode("utf-8", "replace")}
            with self.cond:
                self.messages.append(message)
                self.cond.notify_all()

    def send(self, message):
        self.proc.stdin.write(json.dumps(message, ensure_ascii=False).encode("utf-8") + b"\n")
        self.proc.stdin.flush()

    def send_raw(self, text):
        self.proc.stdin.write(text.encode("utf-8") + b"\n")
        self.proc.stdin.flush()

    def wait_for(self, request_id, timeout=15.0):
        deadline = time.time() + timeout
        with self.cond:
            while True:
                for message in self.messages:
                    if request_id is None:
                        if message.get("type") == "error" and message.get("id") in (None, 0):
                            return message
                        continue
                    if message.get("id") == request_id and "progress" not in message.get("type", ""):
                        return message
                remaining = deadline - time.time()
                if remaining <= 0:
                    raise AssertionError("timeout waiting for id %r" % (request_id,))
                self.cond.wait(remaining)

    def progress_for(self, request_id):
        with self.cond:
            return [m for m in self.messages if m.get("type") == "step.progress" and m.get("payload", {}).get("id") == request_id]


def check(condition, label):
    if not condition:
        raise AssertionError("FAIL: " + label)
    print("ok  " + label)


def main():
    c = Client()

    c.send({"v": 1, "id": 1, "type": "ping", "payload": {}})
    check(c.wait_for(1)["type"] == "pong", "ping -> pong")

    c.send({"v": 1, "id": 2, "type": "hello", "payload": {"protocol": 1, "client": "smoke"}})
    hello = c.wait_for(2)
    check(hello["type"] == "hello.result" and hello["payload"]["protocol"] == 1, "hello.result")
    check("progress" in hello["payload"]["capabilities"], "capabilities 含 progress")

    c.send({"v": 1, "id": 3, "type": "step", "payload": {"delta": 5.0, "round": 1}})
    check(c.wait_for(3)["payload"]["code"] == "no_episode", "未 open 就 step -> no_episode")

    c.send_raw("{not json")
    check(c.wait_for(None) is not None, 'bad_json -> error')

    c.send({"v": 1, "id": 4, "type": "state", "payload": {"view": "summary"}})
    check(c.wait_for(4)["payload"]["code"] == "no_episode", "未 open 就 state -> no_episode")

    c.send({"v": 1, "id": 5, "type": "nope", "payload": {}})
    check(c.wait_for(5)["payload"]["code"] == "unknown_type", "unknown_type -> error，连接仍活")

    with open(FRAMEWORK, "r", encoding="utf-8") as handle:
        framework = json.load(handle)
    c.send({"v": 1, "id": 6, "type": "open", "payload": {"framework": framework, "run": {}, "header": {"tool_round_limit": 24}}})
    opened = c.wait_for(6)
    check(opened["type"] == "open.result", "open.result")
    check(len(opened["payload"]["systems"]) == 9, "9 个系统")
    check(opened["payload"]["seq"] == 0 and opened["payload"]["max_seq"] == 0, "开局 seq=0")
    check(opened["payload"]["framework_hash"] != "0", "framework_hash 非零")

    c.send({"v": 1, "id": 7, "type": "open", "payload": {"framework": framework}})
    check(c.wait_for(7)["payload"]["code"] == "already_open", "重复 open -> already_open")

    c.send({"v": 1, "id": 8, "type": "state", "payload": {"view": "summary"}})
    summary = c.wait_for(8)
    check(summary["type"] == "state.result" and summary["payload"]["seq"] == 0, "state summary seq=0")
    systems = summary["payload"]["framework"]["systems"]
    check(len(systems) == 9, "summary 9 个系统")
    check("rule" not in systems[0] and "events" not in systems[0], "summary 不含 rule/events")
    check(len(summary["payload"]["framework"]["environment"]["parameters"]) == 9, "summary 含 environment")

    c.send({"v": 1, "id": 9, "type": "state", "payload": {"view": "full"}})
    full = c.wait_for(9)
    check(len(full["payload"]["framework"]["systems"][0]["rule"]) > 100, "full 带 rule")

    for round_index in (1, 2, 3):
        c.send({"v": 1, "id": 10 + round_index, "type": "step", "payload": {"delta": 5.0, "real_time_delta": 0.0, "round": round_index, "include": "trace"}})
        result = c.wait_for(10 + round_index)
        check(result["type"] == "step.result", "step.result round %d" % round_index)
        check(result["payload"]["outcome"] == "committed", "round %d committed" % round_index)
        check(result["payload"]["seq_after"] == round_index * 10, "round %d seq_after=%d" % (round_index, round_index * 10))
        check(len(result["payload"]["systems"]) == 9, "round %d 9 个系统轨迹" % round_index)
        check(len(result["payload"]["commands"]) == 9, "round %d 9 条命令" % round_index)

    progress = c.progress_for(11)
    phases = [p["payload"]["phase"] for p in progress]
    check(phases[0] == "started" and phases[-1] == "committed", "progress started/committed")
    check(phases.count("system") == 9, "progress 9 条 system 事件")

    c.send({"v": 1, "id": 14, "type": "state", "payload": {"view": "summary"}})
    after3 = c.wait_for(14)
    check(after3["payload"]["seq"] == 30 and after3["payload"]["max_seq"] == 30, "3 轮后 seq=30")
    check(after3["payload"]["framework"]["systems"][0]["parameters"][-1]["param"] == "tick", "脚本化命令已落库")

    c.send({"v": 1, "id": 15, "type": "inject", "payload": {"seq": 31, "system_id": "thermoregulation", "description": "越界", "delta_parameters": [{"param": "core_temp_c", "value": -0.5}]}})
    check(c.wait_for(15)["payload"]["code"] == "out_of_range", "inject 越界 -> out_of_range")
    c.send({"v": 1, "id": 16, "type": "state", "payload": {"view": "summary"}})
    check(c.wait_for(16)["payload"]["seq"] == 30, "越界后 state 不变")

    c.send({"v": 1, "id": 17, "type": "inject", "payload": {"seq": 30, "system_id": "thermoregulation", "description": "降温", "delta_parameters": [{"param": "core_temp_c", "value": -0.5}], "round": 3}})
    injected = c.wait_for(17)
    check(injected["type"] == "inject.result" and injected["payload"]["seq"] == 31, "inject 落在 seq=31")

    c.send({"v": 1, "id": 18, "type": "goto", "payload": {"seq": 10}})
    jumped = c.wait_for(18)
    check(jumped["payload"]["seq"] == 10, "goto(10) -> seq=10")

    c.send({"v": 1, "id": 19, "type": "step", "payload": {"delta": 5.0, "real_time_delta": 0.0, "round": 2, "include": "summary"}})
    branch = c.wait_for(19)
    check(branch["payload"]["seq_after"] == 20, "goto 后 step 是分支 -> seq=20")
    check("http_status" not in branch["payload"]["systems"][0], "summary 不含 http_status")
    c.send({"v": 1, "id": 20, "type": "state", "payload": {"view": "summary"}})
    check(c.wait_for(20)["payload"]["max_seq"] == 20, "max_seq 回落到 20")

    c.send({"v": 1, "id": 21, "type": "undo", "payload": {}})
    check(c.wait_for(21)["payload"]["seq"] == 19, "undo -> 19")
    c.send({"v": 1, "id": 22, "type": "redo", "payload": {}})
    check(c.wait_for(22)["payload"]["seq"] == 20, "redo -> 20")

    started = time.time()
    c.send({"v": 1, "id": 23, "type": "step", "payload": {"delta": 5.0, "real_time_delta": 5.0, "round": 3}})
    time.sleep(0.3)
    c.send({"v": 1, "id": 24, "type": "cancel", "payload": {"id": 23}})
    cancel_ack = c.wait_for(24)
    check(cancel_ack["type"] == "cancel.result" and cancel_ack["payload"]["cancelled"] == 23, "cancel.result")
    cancelled = c.wait_for(23, timeout=3.0)
    check(cancelled["payload"]["outcome"] == "rejected", "取消后 step.result = rejected")
    check(time.time() - started < 3.0, "取消后 step 提前返回")

    c.send({"v": 1, "id": 25, "type": "state", "payload": {"view": "summary"}})
    check(c.wait_for(25)["type"] == "state.result", "取消后 state 仍可用")

    log_path = os.path.join(ROOT, "build", "channel_smoke_log.jsonl")
    snapshot_path = os.path.join(ROOT, "build", "channel_smoke_snapshot.json")
    c.send({"v": 1, "id": 26, "type": "save", "payload": {"log": log_path, "snapshot": snapshot_path}})
    saved = c.wait_for(26)
    check(saved["type"] == "save.result" and saved["payload"]["log_bytes"] > 0, "save log")
    check(saved["payload"]["snapshot_bytes"] > 0 and os.path.exists(snapshot_path), "save snapshot")

    c.send({"v": 1, "id": 27, "type": "close", "payload": {}})
    check(c.wait_for(27)["type"] == "close.result", "close.result")
    code = c.proc.wait(timeout=5)
    check(code == 0, "close 后进程 exit 0")

    print("channel smoke ok")


if __name__ == "__main__":
    main()
