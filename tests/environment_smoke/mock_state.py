import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = "127.0.0.1"
PORT = 8770
CAPTURE = sys.argv[1] if len(sys.argv) > 1 else "build/state_capture.json"

LOCK = threading.Lock()
SEEN = []


def usage():
    return {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}


def body_final():
    return {
        "id": "mock-state",
        "object": "chat.completion",
        "created": 1,
        "model": "deepseek-flash",
        "choices": [{
            "index": 0,
            "message": {"role": "assistant", "content": "done"},
            "finish_reason": "stop",
        }],
        "usage": usage(),
    }


def record(state):
    with LOCK:
        SEEN.append(state)
        with open(CAPTURE, "w", encoding="utf-8") as handle:
            json.dump({"count": len(SEEN), "states": SEEN}, handle, ensure_ascii=False, indent=2)


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw.decode("utf-8"))
        except Exception:
            payload = {}
        messages = payload.get("messages") or []
        state = messages[1].get("content", "") if len(messages) > 1 else ""
        record(state)
        data = json.dumps(body_final()).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


ThreadingHTTPServer((HOST, PORT), Handler).serve_forever()
