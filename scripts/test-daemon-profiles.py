#!/usr/bin/env python3
"""Start a private daemon and list profiles before any tab exists; it must stay up."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import urllib.request

binary = Path(sys.argv[1]).resolve()
assert binary.is_file(), f"Missing vapor-browser executable: {binary}"

with socket.socket() as probe:
    probe.bind(("127.0.0.1", 0))
    port = probe.getsockname()[1]
base = f"http://127.0.0.1:{port}"


def get(path):
    with urllib.request.urlopen(f"{base}{path}", timeout=10) as response:
        return response.status, json.loads(response.read())


with tempfile.TemporaryDirectory(prefix="vapor-browser-profiles-") as home:
    environment = dict(os.environ, HOME=home, XDG_STATE_HOME=f"{home}/state")
    environment.pop("VAPOR_BROWSER_URL", None)
    daemon = subprocess.Popen(
        [str(binary), "serve", "--listen", f"127.0.0.1:{port}"],
        env=environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    try:
        deadline = time.monotonic() + 20
        while True:
            assert daemon.poll() is None, f"daemon exited early ({daemon.returncode}): {daemon.stdout.read()}"
            try:
                status, health = get("/health")
                break
            except OSError:
                assert time.monotonic() < deadline, "daemon never answered /health"
                time.sleep(0.2)
        assert status == 200 and health["status"] == "ok", health

        status, body = get("/profiles")
        assert status == 200 and body["ok"], body
        profiles = body["data"]["profiles"]
        assert [entry["profile"] for entry in profiles] == ["default"], profiles
        assert profiles[0]["openTabs"] == 0, profiles

        time.sleep(1)
        assert daemon.poll() is None, f"daemon crashed after /profiles ({daemon.returncode})"
        status, health = get("/health")
        assert status == 200 and health["status"] == "ok", health
        print("PASS: a fresh daemon lists profiles with zero tabs open and stays up")
    finally:
        daemon.terminate()
        try:
            daemon.wait(timeout=10)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait()
