"""Minimal in-memory stand-in for the AAP controller API used by the deploy job
of container-image.yml. Usage: python3 mock_aap_api.py <port-file>

Accepts only user "deployer" with password 'p"a\\ss w0rd' and launches job 42.
POST /_test/scenario sets the scenario and resets the state:
  statuses       job status returned by the n-th status poll (the last one repeats)
  events         [{"counter", "stdout", "after"}]: visible once the job was polled "after" times
  processed      first poll from which event_processing_finished is true (default 1)
  events_status  HTTP status of the job_events endpoint (default 200)
  page_size      largest page of job_events (default 2)
  polls_ok       number of status polls answered before the job endpoint fails (default all)
GET /_test/state returns the launch request body and the number of job_events requests.
"""

import base64
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

LOCK = threading.Lock()
AUTH = "Basic " + base64.b64encode('deployer:p"a\\ss w0rd'.encode()).decode()
API = "/api/controller/v2/"
JOB = 42
STATE = {}


def reset(scenario):
    STATE.clear()
    STATE.update(scenario=scenario, polls=0, launch=None, event_requests=0)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        length = int(self.headers.get("Content-Length", 0))
        return json.loads(self.rfile.read(length) or b"{}")

    def authorized(self):
        if self.headers.get("Authorization") == AUTH:
            return True
        self.reply(401, {"detail": "Authentication credentials were not provided."})
        return False

    def do_GET(self):
        url = urlsplit(self.path)
        with LOCK:
            if url.path == "/_test/state":
                return self.reply(200, {k: STATE[k] for k in ("launch", "event_requests")})
            if not self.authorized():
                return
            scenario = STATE["scenario"]
            if url.path == f"{API}jobs/{JOB}/":
                STATE["polls"] += 1
                polls = STATE["polls"]
                if polls > scenario.get("polls_ok", polls):
                    return self.reply(500, {"detail": "Server Error"})
                statuses = scenario["statuses"]
                return self.reply(200, {
                    "id": JOB,
                    "status": statuses[min(polls, len(statuses)) - 1],
                    "event_processing_finished": polls >= scenario.get("processed", 1),
                })
            if url.path == f"{API}jobs/{JOB}/job_events/":
                STATE["event_requests"] += 1
                code = scenario.get("events_status", 200)
                if code != 200:
                    return self.reply(code, {"detail": "Server Error"})
                query = parse_qs(url.query)
                after = int(query.get("counter__gt", ["0"])[0])
                size = min(int(query.get("page_size", ["25"])[0]), scenario.get("page_size", 2))
                events = sorted((e for e in scenario.get("events", [])
                                 if e["after"] <= STATE["polls"] and e["counter"] > after),
                                key=lambda e: e["counter"])
                page = [{"counter": e["counter"], "stdout": e["stdout"]} for e in events[:size]]
                more = f"{url.path}?{url.query}&page=2" if len(events) > size else None
                return self.reply(200, {"count": len(events), "next": more, "results": page})
        self.reply(404, {"detail": "Not found."})

    def do_POST(self):
        path = urlsplit(self.path).path
        body = self.body()
        with LOCK:
            if path == "/_test/scenario":
                reset(body)
                return self.reply(201, {})
            if not self.authorized():
                return
            if path.startswith(f"{API}job_templates/") and path.endswith("/launch/"):
                STATE["launch"] = body
                return self.reply(201, {"job": JOB, "ignored_fields": {}})
        self.reply(404, {"detail": "Not found."})


reset({"statuses": ["successful"]})
server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w", encoding="utf-8") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
