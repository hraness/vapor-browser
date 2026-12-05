#!/usr/bin/env python3
"""Real CLI login against owned HTTP fixtures; never touch an existing daemon."""
import http.server
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys
import threading

binary = Path(sys.argv[1]).resolve()
assert binary.is_file(), f"Missing vapor-browser executable: {binary}"

root = Path(__file__).resolve().parent.parent
lifecycle = (root / "Sources/VaporBrowserCore/Lifecycle.swift").read_text(encoding="utf-8")
expected_version = re.search(r'current\s*=\s*"([^"]+)"', lifecycle).group(1)
version_out = subprocess.run([str(binary), "--version"], capture_output=True, text=True, timeout=5, check=True)
assert expected_version in version_out.stdout, (expected_version, version_out.stdout)

default_requests = []
target_requests = []
completion = "done"


class TargetServer(http.server.ThreadingHTTPServer):
    daemon_ready = False

    def verify_request(self, request, client_address):
        if not self.daemon_ready:
            # Keep the port owned while returning an immediate TCP RST so macOS
            # URLSession fails fast instead of waiting on non-listening SYN drops.
            request.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
            return False
        return True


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
        if self.server is not target:
            default_requests.append(self.path)
        self.send_json({"status": "ok"})

    def do_POST(self):
        if self.server is not target:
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


env_default = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
env_default_thread = threading.Thread(target=env_default.serve_forever, daemon=True)
env_default_thread.start()

port_7846_default = None
port_7846_thread = None
try:
    port_7846_default = http.server.ThreadingHTTPServer(("127.0.0.1", 7846), Fixture)
    port_7846_thread = threading.Thread(target=port_7846_default.serve_forever, daemon=True)
    port_7846_thread.start()
except OSError:
    # On a workstation with VaporBrowser running on 7846, VAPOR_BROWSER_URL isolates
    # defaultDaemonURL to env_default so the live daemon is never contacted.
    port_7846_default = None

target = TargetServer(("127.0.0.1", 0), Fixture)
port = target.server_address[1]
assert port not in (7846, env_default.server_address[1])
target_thread = threading.Thread(target=target.serve_forever, daemon=True)
target_thread.start()

environment = dict(os.environ)
if port_7846_default is not None:
    environment.pop("VAPOR_BROWSER_URL", None)
else:
    environment["VAPOR_BROWSER_URL"] = f"http://127.0.0.1:{env_default.server_address[1]}"

arguments = [str(binary), "login", "fixture-handoff", "https://example.invalid/login",
             "--url", f"http://127.0.0.1:{port}", "--message", "Complete synthetic verification"]
try:
    missing = subprocess.run(arguments, env=environment, capture_output=True, text=True, timeout=15)
    assert missing.returncode == 1, (missing.stdout, missing.stderr)
    assert "vapor-browser serve" in missing.stderr and "vapor-browser service install" in missing.stderr
    assert not missing.stdout.strip() and not default_requests

    target.daemon_ready = True
    for completion in ("done", "cancelled"):
        result = subprocess.run(arguments, env=environment, capture_output=True, text=True, timeout=15)
        assert result.returncode == 0, (result.stdout, result.stderr)
        response = json.loads(result.stdout)
        assert response["status"] == completion and response["tabId"] == "tab_fixture"

    # Legacy `vapor-browser login <profile> --url https://...` routes to defaultDaemonURL
    # instead of posting /rpc to the login website.
    legacy_env = dict(os.environ)
    legacy_env["VAPOR_BROWSER_URL"] = f"http://127.0.0.1:{port}"
    completion = "done"
    legacy = subprocess.run(
        [str(binary), "login", "fixture-handoff", "--url", "https://example.invalid/login",
         "--message", "Complete synthetic verification"],
        env=legacy_env, capture_output=True, text=True, timeout=15,
    )
    assert legacy.returncode == 0, (legacy.stdout, legacy.stderr)
    assert json.loads(legacy.stdout)["status"] == "done"

    # Daemon URLs ending in /mcp/ normalize to /rpc without 404.
    mcp_suffix = subprocess.run(
        [str(binary), "login", "fixture-handoff", "https://example.invalid/login",
         "--url", f"http://127.0.0.1:{port}/mcp/", "--message", "Complete synthetic verification"],
        env=environment, capture_output=True, text=True, timeout=15,
    )
    assert mcp_suffix.returncode == 0, (mcp_suffix.stdout, mcp_suffix.stderr)
    assert json.loads(mcp_suffix.stdout)["status"] == "done"

    assert len(target_requests) == 8 and not default_requests
    print("PASS: explicit --url routes only to the private host; missing-daemon recovery, legacy --url page fallback, and done/cancelled results survive retry")
finally:
    target.shutdown()
    target.server_close()
    target_thread.join(timeout=2)
    env_default.shutdown()
    env_default.server_close()
    env_default_thread.join(timeout=2)
    if port_7846_default is not None and port_7846_thread is not None:
        port_7846_default.shutdown()
        port_7846_default.server_close()
        port_7846_thread.join(timeout=2)
