#!/usr/bin/env python3
"""Automated zero-hook egress, security, and adblock audit for CleanEngine.app.

Starts:
  1. A local HTTP test server on 127.0.0.1 serving an HTML/JS/WebGL/Permissions/
     Adblock self-test page (navigated with tracking params ?ok=1&utm_source=x&fbclid=y).
  2. A local capturing HTTP/CONNECT proxy on 127.0.0.1 that logs EVERY outbound
     request and rejects any non-localhost destination.

The test page intentionally attempts to load known ad/tracker URLs
(googlesyndication.com, google-analytics.com, doubleclick.net) AND a benign local
script (/ok.js). CleanEngine Shield (adblock-rust) MUST cancel all ad/tracker
requests before they ever reach the proxy or open a socket, strip tracking query
params on navigation, deny sensitive permissions, and render JS + WebGL cleanly.
"""

from __future__ import annotations

import argparse
import http.server
import json
import os
import signal
import socketserver
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse


TEST_PAGE_HTML = """<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>CleanEngine Shield &amp; Security Self-Test</title>
  <style>
    body { font-family: -apple-system, sans-serif; margin: 24px; background: #111; color: #eee; }
    pre { background: #1c1c1e; padding: 12px; border-radius: 8px; }
    canvas { border: 1px solid #444; display: block; margin-top: 12px; }
  </style>
</head>
<body>
  <h1>CleanEngine Shield &amp; Security Self-Test</h1>
  <pre id="results">Running...</pre>
  <canvas id="gl" width="240" height="120"></canvas>
  <script>
    function loadScript(src) {
      return new Promise((resolve) => {
        const s = document.createElement("script");
        s.src = src;
        s.onload = () => resolve("loaded");
        s.onerror = () => resolve("blocked");
        document.head.appendChild(s);
      });
    }

    (async () => {
      const report = {
        userAgent: navigator.userAgent,
        jsEvalOk: (2 + 2 === 4),
        webglOk: false,
        h264AacSupport: document.createElement("video").canPlayType('video/mp4; codecs="avc1.42E01E, mp4a.40.2"'),
        prefersDark: window.matchMedia("(prefers-color-scheme: dark)").matches,
        permissions: {},
        cameraMicDenied: false,
        adblock: {},
      };

      // Test WebGL rendering
      try {
        const canvas = document.getElementById("gl");
        const gl = canvas.getContext("webgl2") || canvas.getContext("webgl");
        if (gl) {
          gl.clearColor(0.1, 0.65, 0.35, 1.0);
          gl.clear(gl.COLOR_BUFFER_BIT);
          report.webglOk = true;
          report.webglRenderer = gl.getParameter(gl.RENDERER);
        }
      } catch (e) {
        report.webglError = String(e);
      }

      // Test ad/tracker blocking + in-memory surrogates via adblock-rust
      // (must NEVER reach the proxy or wire; surrogates load harmlessly in-memory)
      report.adblock.googlesyndication = await loadScript(
        "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"
      );
      report.adblock.googleAnalytics = await loadScript(
        "https://www.google-analytics.com/analytics.js"
      );
      report.adblock.gaSurrogateActive = (typeof window.ga === "function");
      report.adblock.doubleclick = await loadScript(
        "https://ad.doubleclick.net/ddm/activity/src=12345"
      );
      // Test HTTP 302 first-party -> tracker redirect chain blocking
      report.adblock.redirectTracker = await loadScript("/redirect-to-tracker");
      // Test WebSocket ad/tracker blocking
      report.adblock.trackerWebSocket = await new Promise((resolve) => {
        try {
          const ws = new WebSocket("wss://pagead2.googlesyndication.com/ws");
          ws.onopen = () => { ws.close(); resolve("opened"); };
          ws.onerror = () => resolve("blocked");
        } catch (e) {
          resolve("blocked");
        }
      });
      report.adblock.benignLocalScript = await loadScript("/ok.js");
      report.adblock.benignLocalExecuted = (window.__CLEAN_LOCAL_OK__ === true);

      // Test deny-by-default permissions
      for (const name of ["geolocation", "notifications", "microphone", "camera", "midi"]) {
        try {
          const st = await navigator.permissions.query({ name });
          report.permissions[name] = st.state;
        } catch (e) {
          report.permissions[name] = "error:" + e.name;
        }
      }

      // Trigger geolocation request to verify immediate denial
      report.geoDenied = await new Promise((resolve) => {
        if (!navigator.geolocation) return resolve(true);
        navigator.geolocation.getCurrentPosition(
          () => resolve(false),
          (err) => resolve(err.code === 1),
          { timeout: 3000 }
        );
      });

      // Verify camera/mic access is denied
      try {
        if (navigator.mediaDevices && navigator.mediaDevices.getUserMedia) {
          await navigator.mediaDevices.getUserMedia({ audio: true, video: true });
          report.cameraMicDenied = false;
        } else {
          report.cameraMicDenied = true;
        }
      } catch (e) {
        report.cameraMicDenied = true;
      }

      document.getElementById("results").textContent = JSON.stringify(report, null, 2);

      try {
        await fetch("/report", {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(report),
        });
      } catch (e) {}
    })();
  </script>
</body>
</html>
"""


class CapturingProxyHandler(http.server.BaseHTTPRequestHandler):
    external_requests: list[dict] = []
    local_requests: list[dict] = []
    lock = threading.Lock()

    def log_message(self, format: str, *args) -> None:
        return

    def _record(self, method: str, target: str) -> bool:
        parsed = urllib.parse.urlsplit(target if "://" in target else f"https://{target}")
        host = (parsed.hostname or "").lower()
        is_local = host in ("127.0.0.1", "localhost", "::1")
        entry = {
            "time": time.time(),
            "method": method,
            "target": target,
            "host": host,
        }
        with self.lock:
            if is_local:
                self.local_requests.append(entry)
            else:
                self.external_requests.append(entry)
        return is_local

    def do_CONNECT(self) -> None:
        is_local = self._record("CONNECT", self.path)
        if not is_local:
            self.send_error(403, "Blocked external egress during audit")
            return
        self.send_error(403, "Unexpected CONNECT to localhost")

    def _handle_http(self) -> None:
        is_local = self._record(self.command, self.path)
        if not is_local:
            self.send_error(403, "Blocked external egress during audit")
            return
        self.send_error(502, "Localhost should bypass proxy")

    do_GET = _handle_http
    do_POST = _handle_http
    do_HEAD = _handle_http
    do_PUT = _handle_http
    do_DELETE = _handle_http
    do_OPTIONS = _handle_http


class TestPageHandler(http.server.BaseHTTPRequestHandler):
    report_received: dict | None = None
    received_page_path: str | None = None
    received_cookie_header: str | None = None
    report_event = threading.Event()

    def log_message(self, format: str, *args) -> None:
        return

    def do_GET(self) -> None:
        if self.path == "/" or self.path.startswith("/?"):
            TestPageHandler.received_page_path = self.path
            TestPageHandler.received_cookie_header = self.headers.get("Cookie", "")
            body = TEST_PAGE_HTML.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Set-Cookie", "ts_secret_cookie=COOKIE_PLAINTEXT_CANARY_987654; Path=/; Max-Age=3600")
            self.send_header("Cache-Control", "public, max-age=3600")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/ok.js":
            body = b"/* CACHE_PLAINTEXT_CANARY_987654 */\nwindow.__CLEAN_LOCAL_OK__ = true;\n"
            self.send_response(200)
            self.send_header("Content-Type", "application/javascript")
            self.send_header("Cache-Control", "public, max-age=3600")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/redirect-to-tracker":
            self.send_response(302)
            self.send_header("Location", "https://ad.doubleclick.net/ddm/activity/src=99999")
            self.send_header("Content-Length", "0")
            self.end_headers()
        else:
            self.send_response(404)
            self.end_headers()

    def do_POST(self) -> None:
        if self.path == "/report":
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            try:
                TestPageHandler.report_received = json.loads(raw.decode("utf-8"))
            except Exception as exc:
                TestPageHandler.report_received = {"parse_error": str(exc)}
            TestPageHandler.report_event.set()
            self.send_response(204)
            self.end_headers()
        else:
            self.send_response(404)
            self.end_headers()


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def collect_process_tree_pids(root_pid: int) -> list[int]:
    try:
        out = subprocess.check_output(["ps", "-eo", "pid,ppid"], text=True)
    except Exception:
        return [root_pid]
    children: dict[int, list[int]] = {}
    for line in out.splitlines()[1:]:
        parts = line.split()
        if len(parts) != 2:
            continue
        try:
            pid, ppid = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        children.setdefault(ppid, []).append(pid)

    seen = []
    stack = [root_pid]
    while stack:
        cur = stack.pop()
        if cur not in seen:
            seen.append(cur)
            stack.extend(children.get(cur, []))
    return seen


def sample_external_sockets(pids: list[int]) -> list[str]:
    if not pids:
        return []
    pid_arg = ",".join(str(p) for p in pids)
    try:
        out = subprocess.check_output(
            ["lsof", "-nP", "-a", "-i", "-p", pid_arg],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except subprocess.CalledProcessError:
        return []

    external = []
    for line in out.splitlines()[1:]:
        if "->" in line:
            remote = line.split("->", 1)[1].split()[0]
            if not (
                remote.startswith("127.0.0.1:")
                or remote.startswith("[::1]:")
                or remote.startswith("localhost:")
            ):
                external.append(line.strip())
    return external


def main() -> int:
    parser = argparse.ArgumentParser(description="Audit TraceShield.app egress, security, and adblock.")
    parser.add_argument(
        "--app",
        default="/Users/gavi/work/traceshield/chromium/src/out/Release/TraceShield.app/Contents/MacOS/TraceShield",
        help="Path to the TraceShield binary inside TraceShield.app",
    )
    parser.add_argument(
        "--idle-seconds",
        type=int,
        default=15,
        help="Seconds to keep the engine running and monitor network sockets",
    )
    args = parser.parse_args()

    if not os.path.exists(args.app):
        print(f"ERROR: Binary not found at {args.app}", file=sys.stderr)
        return 2

    test_server = ThreadingHTTPServer(("127.0.0.1", 0), TestPageHandler)
    test_port = test_server.server_address[1]
    threading.Thread(target=test_server.serve_forever, daemon=True).start()

    proxy_server = ThreadingHTTPServer(("127.0.0.1", 0), CapturingProxyHandler)
    proxy_port = proxy_server.server_address[1]
    threading.Thread(target=proxy_server.serve_forever, daemon=True).start()

    profile_dir = tempfile.mkdtemp(prefix="traceshield-audit-")
    # Pre-seed a legacy Chromium v24 plaintext cookie to prove zero-logout
    # automatic in-place AES-256-GCM migration + VACUUM on startup.
    seed_db = os.path.join(profile_dir, "Cookies")
    conn = sqlite3.connect(seed_db)
    conn.execute("CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR)")
    conn.execute("INSERT INTO meta VALUES ('mmap_status', '-1'), ('version', '24'), ('last_compatible_version', '24')")
    conn.execute(
        "CREATE TABLE cookies(creation_utc INTEGER NOT NULL,host_key TEXT NOT NULL,top_frame_site_key TEXT NOT NULL,"
        "name TEXT NOT NULL,value TEXT NOT NULL,encrypted_value BLOB NOT NULL,path TEXT NOT NULL,"
        "expires_utc INTEGER NOT NULL,is_secure INTEGER NOT NULL,is_httponly INTEGER NOT NULL,"
        "last_access_utc INTEGER NOT NULL,has_expires INTEGER NOT NULL,is_persistent INTEGER NOT NULL,"
        "priority INTEGER NOT NULL,samesite INTEGER NOT NULL,source_scheme INTEGER NOT NULL,"
        "source_port INTEGER NOT NULL,last_update_utc INTEGER NOT NULL,source_type INTEGER NOT NULL,"
        "has_cross_site_ancestor INTEGER NOT NULL)"
    )
    conn.execute(
        "CREATE UNIQUE INDEX cookies_unique_index ON cookies(host_key, top_frame_site_key, "
        "has_cross_site_ancestor, name, path, source_scheme, source_port)"
    )
    now_chrome_us = int((time.time() + 11644473600) * 1_000_000)
    exp_chrome_us = now_chrome_us + 3600 * 1_000_000
    conn.execute(
        "INSERT INTO cookies VALUES (?, '127.0.0.1', '', 'legacy_login_token', 'LEGACY_PLAINTEXT_CANARY_555', "
        "X'', '/', ?, 0, 0, ?, 1, 1, 1, -1, 1, ?, ?, 0, 0)",
        (now_chrome_us, exp_chrome_us, now_chrome_us, test_port, now_chrome_us),
    )
    conn.commit()
    conn.close()

    url = f"http://127.0.0.1:{test_port}/?ok=1&utm_source=tracker&fbclid=abc123&gclid=xyz"

    cmd = [
        args.app,
        f"--user-data-dir={profile_dir}",
        f"--proxy-server=http://127.0.0.1:{proxy_port}",
        "--proxy-bypass-list=127.0.0.1;localhost",
        "--deny-media-prompts",
        "--ephemeral-encryption-key",
        url,
    ]
    print(f"Launching: {' '.join(cmd)}")
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    external_sockets: set[str] = set()
    max_process_count = 0

    try:
        deadline = time.time() + args.idle_seconds
        while time.time() < deadline:
            if proc.poll() is not None:
                print(f"ERROR: CleanEngine exited early with code {proc.returncode}", file=sys.stderr)
                break
            pids = collect_process_tree_pids(proc.pid)
            max_process_count = max(max_process_count, len(pids))
            for sock in sample_external_sockets(pids):
                external_sockets.add(sock)
            time.sleep(0.5)
    finally:
        if proc.poll() is None:
            proc.send_signal(signal.SIGTERM)
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()

    stdout, stderr = proc.communicate()
    test_server.shutdown()
    proxy_server.shutdown()

    report = TestPageHandler.report_received
    received_path = TestPageHandler.received_page_path
    external_proxy_reqs = CapturingProxyHandler.external_requests

    print("\n=== TraceShield Security & Adblock Audit Summary ===")
    print(f"Max multi-process count observed: {max_process_count}")
    print(f"Navigation path received by server: {received_path}")
    print(f"External HTTP/CONNECT proxy requests: {len(external_proxy_reqs)}")
    for req in external_proxy_reqs:
        print(f"  [BLOCKED PROXY] {req['method']} {req['target']}")
    print(f"External sockets observed via lsof: {len(external_sockets)}")
    for sock in sorted(external_sockets):
        print(f"  [EXTERNAL SOCKET] {sock}")
    print(f"In-page self-test report: {json.dumps(report, indent=2)}")

    failures = []
    if external_proxy_reqs:
        failures.append(f"Observed {len(external_proxy_reqs)} external proxy request(s)")
    if external_sockets:
        failures.append(f"Observed {len(external_sockets)} external socket(s)")
    if max_process_count < 3:
        failures.append(f"Expected multi-process architecture (>=3 procs), got {max_process_count}")
    if received_path != "/?ok=1":
        failures.append(f"Tracking query params were not stripped cleanly (got {received_path!r}, expected '/?ok=1')")
    if not report:
        failures.append("Did not receive self-test report from rendered page")
    else:
        if not report.get("jsEvalOk"):
            failures.append("JavaScript execution failed")
        if not report.get("webglOk"):
            failures.append("WebGL rendering check failed")
        if report.get("h264AacSupport") != "probably":
            failures.append(f"H.264/AAC MP4 codec not supported (canPlayType={report.get('h264AacSupport')!r})")
        if not report.get("geoDenied"):
            failures.append("Geolocation permission was NOT denied by default")
        if not report.get("cameraMicDenied"):
            failures.append("Camera/microphone access was NOT denied by default")
        ab = report.get("adblock", {})
        # googlesyndication and googleAnalytics are served via in-memory uBO surrogates
        # (loaded cleanly with 0 external egress) or hard-blocked.
        for key in ("googlesyndication", "googleAnalytics"):
            if ab.get(key) not in ("blocked", "loaded"):
                failures.append(f"Ad/tracker {key} unexpected status={ab.get(key)!r}")
        if ab.get("googleAnalytics") == "loaded" and not ab.get("gaSurrogateActive"):
            failures.append("googleAnalytics loaded without executing uBO ga() surrogate")
        for key in ("doubleclick", "redirectTracker", "trackerWebSocket"):
            if ab.get(key) != "blocked":
                failures.append(f"Ad/tracker {key} was NOT blocked (status={ab.get(key)!r})")
        if not ab.get("benignLocalExecuted"):
            failures.append("Benign local script /ok.js did not execute")

    # Verify on-disk AES-256-GCM encryption for BOTH Cookies and EncryptedCache
    cookies_candidates = [
        os.path.join(profile_dir, "Network", "Cookies"),
        os.path.join(profile_dir, "Cookies"),
    ]
    cookies_db = next(
        (p for p in cookies_candidates if os.path.exists(p) and os.path.getsize(p) > 0),
        cookies_candidates[0],
    )
    cache_dir = os.path.join(profile_dir, "EncryptedCache")
    cookie_encrypted_ok = False
    legacy_migrated_ok = False
    cookie_plaintext_found = False
    if os.path.exists(cookies_db) and os.path.getsize(cookies_db) > 0:
        raw_db = open(cookies_db, "rb").read()
        if b"COOKIE_PLAINTEXT_CANARY_987654" in raw_db or b"LEGACY_PLAINTEXT_CANARY_555" in raw_db:
            cookie_plaintext_found = True
        try:
            conn = sqlite3.connect(cookies_db)
            row = conn.execute(
                "SELECT value, encrypted_value FROM cookies WHERE name = 'ts_secret_cookie'"
            ).fetchone()
            leg = conn.execute(
                "SELECT value, encrypted_value FROM cookies WHERE name = 'legacy_login_token'"
            ).fetchone()
            conn.close()
            if row and row[0] == "" and isinstance(row[1], (bytes, bytearray)) and row[1].startswith(b"ts1"):
                cookie_encrypted_ok = True
            if leg and leg[0] == "" and isinstance(leg[1], (bytes, bytearray)) and leg[1].startswith(b"ts1"):
                legacy_migrated_ok = True
        except Exception as exc:
            print(f"Cookie DB check error: {exc}")

    legacy_cookie_sent = "legacy_login_token=LEGACY_PLAINTEXT_CANARY_555" in (TestPageHandler.received_cookie_header or "")
    print(f"Legacy plaintext cookie zero-logout migration: sent_to_server={legacy_cookie_sent}, encrypted_on_disk={legacy_migrated_ok}")
    if not legacy_cookie_sent or not legacy_migrated_ok:
        failures.append(f"Legacy cookie migration failed (sent={legacy_cookie_sent}, encrypted={legacy_migrated_ok})")

    cache_files = 0
    cache_plaintext_found = False
    if os.path.isdir(cache_dir):
        for root_dir, _, files in os.walk(cache_dir):
            for fn in files:
                fp = os.path.join(root_dir, fn)
                cache_files += 1
                try:
                    data = open(fp, "rb").read()
                    if b"CACHE_PLAINTEXT_CANARY_987654" in data or b"CleanEngine Shield" in data:
                        cache_plaintext_found = True
                except OSError:
                    pass

    print(f"On-disk cookie encryption (ts1 AES-256-GCM): ok={cookie_encrypted_ok}, plaintext_leak={cookie_plaintext_found}")
    print(f"On-disk HTTP cache encryption (EncryptedCache): files={cache_files}, plaintext_leak={cache_plaintext_found}")

    if cookie_plaintext_found or not cookie_encrypted_ok:
        failures.append(f"Cookie encryption check failed (ok={cookie_encrypted_ok}, plaintext_leak={cookie_plaintext_found})")
    if cache_plaintext_found or cache_files == 0:
        failures.append(f"Encrypted HTTP cache check failed (files={cache_files}, plaintext_leak={cache_plaintext_found})")

    if failures:
        print("\nAUDIT FAILED:")
        for f in failures:
            print(f"  - {f}")
        if stderr.strip():
            print("\n--- Engine stderr (tail) ---")
            print("\n".join(stderr.splitlines()[-30:]))
        return 1

    print("\nAUDIT PASSED: Zero external/Google hooks, all ads/trackers blocked pre-wire, tracking params stripped, permissions & WebGL verified.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
