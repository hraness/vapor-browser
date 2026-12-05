#!/usr/bin/env python3
"""Hardening checks against a private daemon on a free port with a temporary HOME.

Covers page-initiated navigation to non-http(s) URLs, leaked tabs after a failed open,
server-side screenshot writes, HTTP body framing, the connection cap, and MCP edge cases.
Never touches the daemon on 7846 and only opens ephemeral, hidden tabs.
"""
import http.server
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

binary = Path(sys.argv[1]).resolve()
assert binary.is_file(), f"Missing vapor-browser executable: {binary}"


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


port = free_port()
base = f"http://127.0.0.1:{port}"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def request(method, path, body=None, headers=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(f"{base}{path}", data=data, method=method, headers=headers or {})
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with opener.open(req, timeout=40) as response:
            return response.status, response.headers, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.headers, error.read()


def rpc(command):
    status, _, raw = request("POST", "/rpc", command)
    assert status == 200, (status, raw)
    return json.loads(raw)


def raw_exchange(payload, timeout=10):
    with socket.create_connection(("127.0.0.1", port), timeout=timeout) as sock:
        sock.sendall(payload)
        chunks = []
        while True:
            try:
                chunk = sock.recv(65536)
            except ConnectionResetError:
                break
            if not chunk:
                break
            chunks.append(chunk)
    return b"".join(chunks)


def status_of(response):
    return int(response.split(b" ", 2)[1]) if response.startswith(b"HTTP/1.1 ") else None


# --- Fixture site: an http page that tries to send its tab to file:, data: and javascript: URLs.
fixture_port = free_port()
fixture_root = f"http://127.0.0.1:{fixture_port}"
with tempfile.TemporaryDirectory(prefix="vapor-browser-hardening-") as home:
    secret = Path(home) / "secret.txt"
    secret.write_text("VAPOR-SECRET-FILE-CONTENTS\n")
    pages = {
        "/index.html": f"""<html><head><title>A-page</title></head><body>
<button id="jsopen" onclick="window.open('javascript:document.title=\\'JSURL-RAN\\';void 0')">jsopen</button>
<button id="fileopen" onclick="window.open('file://{secret}')">fileopen</button>
<button id="dataopen" onclick="window.open('data:text/html,<title>DATA-POPUP</title>')">dataopen</button>
<button id="httpopen" onclick="window.open('{fixture_root}/second.html')">httpopen</button>
<a id="filelink" href="file://{secret}">file link</a>
<a id="redirfile" href="/redirect-file">redirect to file</a>
<a id="redirdata" href="/redirect-data">redirect to data</a>
</body></html>""",
        "/second.html": "<html><head><title>Second</title></head><body>second</body></html>",
        "/slow-subresource.html": "<html><head><title>Committed</title></head><body>committed<img src=\"/hang\"></body></html>",
    }

    class Fixture(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_args):
            pass

        def do_GET(self):
            redirects = {
                "/redirect-file": f"file://{secret}",
                "/redirect-data": "data:text/html,<title>REDIRECT-DATA</title>VAPOR-SECRET-REDIRECT",
            }
            if self.path in ("/hang", "/hang-document"):
                # Never answer within the daemon's 20 s load timeout.
                time.sleep(26)
                return
            if self.path in redirects:
                self.send_response(302)
                self.send_header("Location", redirects[self.path])
                self.send_header("Content-Length", "0")
                self.end_headers()
                return
            body = pages.get(self.path)
            if body is None:
                self.send_response(404)
                self.end_headers()
                return
            payload = body.encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    fixture = http.server.ThreadingHTTPServer(("127.0.0.1", fixture_port), Fixture)
    threading.Thread(target=fixture.serve_forever, daemon=True).start()

    environment = dict(os.environ, HOME=home, XDG_STATE_HOME=f"{home}/state")
    for key in ("VAPOR_BROWSER_URL", "VAPOR_BROWSER_SERVE_TOKEN", "VAPOR_BROWSER_TOKEN"):
        environment.pop(key, None)
    log_path = Path(home) / "daemon.log"
    log = log_path.open("w")
    daemon = subprocess.Popen(
        [str(binary), "serve", "--listen", f"127.0.0.1:{port}", "--idle-ttl", "0"],
        env=environment, stdout=log, stderr=subprocess.STDOUT,
    )
    try:
        deadline = time.monotonic() + 20
        while True:
            assert daemon.poll() is None, f"daemon exited early ({daemon.returncode}): {log_path.read_text()}"
            try:
                status, _, _ = request("GET", "/health")
                if status == 200:
                    break
            except OSError:
                pass
            assert time.monotonic() < deadline, "daemon never answered /health"
            time.sleep(0.2)

        # --- MCP: GET /mcp is 405, parse errors carry "id": null.
        status, headers, _ = request("GET", "/mcp")
        assert status == 405 and headers.get("Allow") == "POST", (status, dict(headers))
        reply = raw_exchange(
            f"POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\n"
            f"Content-Length: 9\r\nConnection: close\r\n\r\n{{not json".encode()
        )
        body = json.loads(reply.split(b"\r\n\r\n", 1)[1])
        assert "id" in body and body["id"] is None and body["error"]["code"] == -32700, body
        print("PASS: GET /mcp is 405 with Allow: POST; parse errors carry id null")

        # --- HTTP framing.
        health = json.dumps({"health": {}}).encode()
        chunked = b"".join(b"%x\r\n%s\r\n" % (1, health[i:i + 1]) for i in range(len(health))) + b"0\r\n\r\n"
        head = f"POST /rpc HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\nContent-Type: application/json\r\nConnection: close\r\n"
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\n\r\n").encode() + chunked)
        assert status_of(reply) == 200 and b'"ok":true' in reply, reply[:300]
        reply = raw_exchange((head + "Transfer-Encoding: gzip, chunked\r\n\r\n").encode() + chunked)
        assert status_of(reply) == 501, reply[:300]
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n").encode() + chunked)
        assert status_of(reply) == 400, reply[:300]
        bad = b"%x\r\n%sXX0\r\n\r\n" % (len(health), health)
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\n\r\n").encode() + bad)
        assert status_of(reply) == 400 and b"CRLF" in reply, reply[:300]
        # A large body in many small chunks finishes promptly (decoding is incremental).
        filler = json.dumps({"listTabs": {"profile": "x" * 200_000}}).encode()
        many = b"".join(b"%x\r\n%s\r\n" % (len(filler[i:i + 16]), filler[i:i + 16]) for i in range(0, len(filler), 16))
        started = time.monotonic()
        reply = raw_exchange((head + "Transfer-Encoding: chunked\r\n\r\n").encode() + many + b"0\r\n\r\n", timeout=30)
        assert status_of(reply) == 200, reply[:300]
        assert time.monotonic() - started < 10, time.monotonic() - started
        print("PASS: chunked bodies decode incrementally; other transfer codings, CL+TE and missing CRLF are refused")

        # --- A client that trickles its headers is cut off after about 5 seconds with a 408.
        with socket.create_connection(("127.0.0.1", port), timeout=15) as slow:
            started = time.monotonic()
            slow.sendall(f"GET /health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n".encode())
            reply = slow.recv(65536)
            elapsed = time.monotonic() - started
        assert status_of(reply) == 408, reply[:200]
        assert 3 < elapsed < 10, elapsed
        print("PASS: an incomplete request head gets 408 after about 5 seconds")

        # --- Connection cap: 64 idle connections, the next one gets 503, then capacity returns.
        idle = [socket.create_connection(("127.0.0.1", port), timeout=10) for _ in range(64)]
        try:
            time.sleep(0.5)
            reply = raw_exchange(f"GET /health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode())
            assert status_of(reply) == 503, reply[:200]
        finally:
            for sock in idle:
                sock.close()
        deadline = time.monotonic() + 10
        while True:
            reply = raw_exchange(f"GET /health HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode())
            if status_of(reply) == 200:
                break
            assert time.monotonic() < deadline, f"capacity never returned: {reply[:200]}"
            time.sleep(0.2)
        print("PASS: the 65th concurrent connection gets 503 and capacity returns when connections close")

        # --- A failed open leaves no tab behind.
        result = rpc({"openTab": {"url": "http://127.0.0.1:1/", "ephemeral": True}})
        assert not result["ok"], result
        tabs = rpc({"listTabs": {}})
        assert tabs["ok"] and tabs["data"] == [], tabs
        print("PASS: a failed open closes its tab")

        # A page that committed but is still loading a subresource at the timeout is kept, with a
        # warning; a document that never arrives is closed.
        kept = rpc({"openTab": {"url": f"{fixture_root}/slow-subresource.html", "ephemeral": True}})
        assert kept["ok"] and "timed out" in (kept["data"].get("warning") or ""), kept
        assert [t["tabId"] for t in rpc({"listTabs": {}})["data"]] == [kept["data"]["tabId"]]
        rpc({"closeTab": {"tabId": kept["data"]["tabId"]}})
        lost = rpc({"openTab": {"url": f"{fixture_root}/hang-document", "ephemeral": True}})
        assert not lost["ok"] and "timed out" in lost["error"], lost
        assert rpc({"listTabs": {}})["data"] == []
        print("PASS: a timeout after the page committed keeps the tab with a warning; before commit it closes it")

        # --- Pages cannot send the agent's tab to file:, data: or javascript: URLs.
        opened = rpc({"openTab": {"url": f"{fixture_root}/index.html", "ephemeral": True}})
        assert opened["ok"], opened
        tab = opened["data"]["tabId"]

        def tab_state():
            value = rpc({"eval": {"tabId": tab, "expression": "JSON.stringify([location.href, document.title, document.body ? document.body.innerText : ''])"}})
            assert value["ok"], value
            return json.loads(value["data"]["value"])

        for button in ("fileopen", "dataopen", "jsopen"):
            clicked = rpc({"eval": {"tabId": tab, "expression": f"document.getElementById('{button}').click(); true"}})
            assert clicked["ok"], clicked
            time.sleep(1.0)
            href, title, text = tab_state()
            assert href == f"{fixture_root}/index.html", (button, href)
            assert title == "A-page", (button, title)
            assert "VAPOR-SECRET" not in text, (button, text)
        moved = rpc({"eval": {"tabId": tab, "expression": "location.href = 'data:text/html,<title>DATA-NAV</title>'; true"}})
        assert moved["ok"], moved
        clicked = rpc({"eval": {"tabId": tab, "expression": "document.getElementById('filelink').click(); true"}})
        assert clicked["ok"], clicked
        time.sleep(1.0)
        href, title, text = tab_state()
        assert href == f"{fixture_root}/index.html" and title == "A-page", (href, title)
        # A page link that the server redirects to file: or data: does not leave the http page.
        for link in ("redirfile", "redirdata"):
            clicked = rpc({"eval": {"tabId": tab, "expression": f"document.getElementById('{link}').click(); true"}})
            assert clicked["ok"], clicked
            time.sleep(1.0)
            href, title, text = tab_state()
            assert href.startswith("http://"), (link, href)
            # A cancelled data: redirect can leave the tab on the (empty) http redirect response.
            if href != f"{fixture_root}/index.html":
                assert rpc({"navigate": {"tabId": tab, "url": f"{fixture_root}/index.html"}})["ok"]
            assert "VAPOR-SECRET" not in text and title not in ("REDIRECT-DATA",), (link, title, text)
        logs = rpc({"logs": {"tabId": tab, "clear": False}})
        blocked = [entry for entry in logs["data"] if "Blocked page" in entry["message"]]
        assert len(blocked) >= 4, logs

        # Positive control: an http(s) popup still loads into the same tab.
        clicked = rpc({"eval": {"tabId": tab, "expression": "document.getElementById('httpopen').click(); true"}})
        assert clicked["ok"], clicked
        deadline = time.monotonic() + 10
        while tab_state()[0] != f"{fixture_root}/second.html":
            assert time.monotonic() < deadline, tab_state()
            time.sleep(0.2)
        # The agent itself may still navigate to a data: URL.
        navigated = rpc({"navigate": {"tabId": tab, "url": "data:text/html,<title>AGENT-DATA</title>"}})
        assert navigated["ok"], navigated
        assert tab_state()[1] == "AGENT-DATA", tab_state()
        # ...and open a file: URL written with a single slash, which WebKit rewrites to file:///.
        agent_file = Path(home) / "agent file.html"
        agent_file.write_text("<html><head><title>AGENT-FILE</title></head><body>agent file</body></html>")
        single_slash = "file:" + str(agent_file).replace(" ", "%20")
        assert single_slash.startswith("file:/") and not single_slash.startswith("file://"), single_slash
        file_tab = rpc({"openTab": {"url": single_slash, "ephemeral": True}})
        assert file_tab["ok"], file_tab
        title = rpc({"eval": {"tabId": file_tab["data"]["tabId"], "expression": "document.title"}})
        assert title["ok"] and title["data"]["value"] == "AGENT-FILE", (single_slash, title)
        rpc({"closeTab": {"tabId": file_tab["data"]["tabId"]}})
        # An agent `open` of an http URL that redirects to file: or data: never lands there either:
        # the exemption covers only the exact URL the agent asked for.
        for path in ("/redirect-file", "/redirect-data"):
            result = rpc({"openTab": {"url": f"{fixture_root}{path}", "ephemeral": True}})
            if result["ok"]:
                other = result["data"]["tabId"]
                value = rpc({"eval": {"tabId": other, "expression": "JSON.stringify([location.href, document.body ? document.body.innerText : ''])"}})
                if value["ok"]:
                    other_href, other_text = json.loads(value["data"]["value"])
                    assert not other_href.startswith(("file:", "data:")), (path, other_href)
                    assert "VAPOR-SECRET" not in other_text, (path, other_text)
                rpc({"closeTab": {"tabId": other}})
            listed = [entry["tabId"] for entry in rpc({"listTabs": {}})["data"]]
            assert listed == [tab], (path, listed)
        print("PASS: pages cannot navigate, pop up or redirect to file:, data: or javascript:; http popups and agent data:/file: loads still work")

        # --- Screenshots: the daemon never writes a file, whatever path it is given.
        target = Path(home) / "written-by-daemon.png"
        shot = rpc({"screenshot": {"tabId": tab, "path": str(target), "annotate": False}})
        assert shot["ok"] and shot["data"]["base64Data"], shot
        assert shot["data"].get("savedPath") is None, shot["data"].get("savedPath")
        status, _, raw = request("POST", "/mcp", {
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": {"name": "browser_screenshot", "arguments": {"tabId": tab, "path": str(target)}},
        })
        assert status == 200, raw
        content = json.loads(raw)["result"]["content"]
        assert content[0]["type"] == "image" and content[-1]["text"].startswith("Not saved to"), content
        time.sleep(0.2)
        assert not target.exists(), "the daemon wrote a screenshot to a caller-chosen path"

        # The CLI's --out still writes locally.
        out = Path(home) / "cli-out.png"
        cli = subprocess.run(
            [str(binary), "screenshot", tab, "--out", str(out), "--url", base],
            env=environment, capture_output=True, text=True, timeout=60,
        )
        assert cli.returncode == 0 and out.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n", (cli.returncode, cli.stderr)
        # The stdio MCP bridge saves `path` on the agent's side.
        bridged = Path(home) / "bridge" / "shot.png"
        call = {"jsonrpc": "2.0", "id": 9, "method": "tools/call",
                "params": {"name": "browser_screenshot", "arguments": {"tabId": tab, "path": str(bridged)}}}
        bridge = subprocess.run(
            [str(binary), "mcp", "--url", base], input=json.dumps(call) + "\n",
            env=environment, capture_output=True, text=True, timeout=60,
        )
        reply = json.loads(bridge.stdout.strip().splitlines()[-1])
        texts = [block.get("text", "") for block in reply["result"]["content"]]
        assert texts[-1] == f"Saved screenshot to {bridged}", texts
        assert not any(text.startswith("Not saved to") for text in texts), texts
        assert bridged.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
        print("PASS: the daemon never writes screenshot paths; the CLI --out and the MCP bridge save locally")

        rpc({"closeTab": {"tabId": tab}})
    finally:
        fixture.shutdown()
        daemon.terminate()
        try:
            code = daemon.wait(timeout=15)
        except subprocess.TimeoutExpired:
            daemon.kill()
            daemon.wait()
            raise AssertionError("SIGTERM did not stop the daemon (termination must not be cancelled)")
        log.close()
    assert code == 0, f"daemon exited {code} after SIGTERM: {log_path.read_text()[-2000:]}"
    print("PASS: SIGTERM still stops the daemon cleanly")
