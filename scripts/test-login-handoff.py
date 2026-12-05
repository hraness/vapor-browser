#!/usr/bin/env python3
"""Real CLI login against owned HTTP fixtures; never touch an existing daemon."""
import http.server
import json
import os
from pathlib import Path
import subprocess
import sys
import threading

binary = Path(sys.argv[1]).resolve()
assert binary.is_file()
default_requests = []
target_requests = []
completion = "done"


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def send_json(self, value):
        payload = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        # Keep an incorrect default-target implementation from starting a helper.
        if self.server.server_address[1] == 7846:
            default_requests.append(self.path)
        self.send_json({"status": "ok"})

    def do_POST(self):
        if self.server.server_address[1] == 7846:
            default_requests.append(self.path)
            self.send_json({"ok": False, "error": "Unexpected default-daemon request"})
            return
        assert self.path == "/rpc"
        length = int(self.headers["Content-Length"])
        assert 0 < length < 16384
        command = json.loads(self.rfile.read(length))
        target_requests.append(command)
        if "openTab" in command:
            assert command["openTab"]["profile"] == "fixture-handoff"
            assert command["openTab"]["url"] == "https://example.invalid/login"
            data = {"tabId": "tab_fixture"}
        else:
            assert command["showWindow"] == {
                "tabId": "tab_fixture", "visible": True,
                "message": "Complete synthetic verification", "wait": True,
            }
            data = {"status": completion, "tabId": "tab_fixture",
                    "url": "https://example.invalid/account", "title": "Synthetic account"}
        self.send_json({"ok": True, "data": data})


try:
    default = http.server.ThreadingHTTPServer(("127.0.0.1", 7846), Fixture)
except OSError as error:
    raise SystemExit("Run in an isolated runner: port 7846 is occupied; no CLI process was started") from error
default_thread = threading.Thread(target=default.serve_forever, daemon=True)
default_thread.start()
target = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture, bind_and_activate=False)
target.server_bind()
port = target.server_address[1]
assert port != 7846
environment = dict(os.environ)
environment.pop("VAPOR_BROWSER_URL", None)
arguments = [str(binary), "login", "fixture-handoff", "https://example.invalid/login",
             "--url", f"http://127.0.0.1:{port}", "--message", "Complete synthetic verification"]
target_thread = None
try:
    # The selected target is bound but not listening: exercise startup recovery
    # without allowing another process to claim the fixture port.
    missing = subprocess.run(arguments, env=environment, capture_output=True, text=True, timeout=15)
    assert missing.returncode == 1, (missing.stdout, missing.stderr)
    assert "vapor-browser serve" in missing.stderr and "vapor-browser service install" in missing.stderr
    assert not missing.stdout.strip() and not default_requests

    target.server_activate()
    target_thread = threading.Thread(target=target.serve_forever, daemon=True)
    target_thread.start()
    for completion in ("done", "cancelled"):
        result = subprocess.run(arguments, env=environment, capture_output=True, text=True, timeout=15)
        assert result.returncode == 0, (result.stdout, result.stderr)
        response = json.loads(result.stdout)
        assert response["status"] == completion and response["tabId"] == "tab_fixture"
    assert len(target_requests) == 4 and not default_requests
    print("PASS: explicit --url routes only to the private host; missing-daemon recovery and done/cancelled results survive retry")
finally:
    if target_thread is not None:
        target.shutdown()
        target_thread.join(timeout=2)
    target.server_close()
    default.shutdown()
    default.server_close()
    default_thread.join(timeout=2)
