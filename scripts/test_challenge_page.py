"""Exercise challenge and normal documents on one origin with a temporary profile."""
import http.server
import subprocess
import tempfile
import threading
from pathlib import Path

root = Path(__file__).resolve().parents[1]
app = root / "chromium/src/out/Release/TraceShield.app/Contents/MacOS/TraceShield"
done = threading.Event()
results = []
requests = []

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        requests.append(self.path)
        self.send_response(200)
        if self.path == "/":
            self.send_header("CF-Mitigated", "challenge")
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        if self.path.startswith("/result/"):
            results.append(self.path)
            if len(results) == 2:
                done.set()
        elif self.path in ("/", "/normal"):
            self.wfile.write(b"""<div id="probe">test</div><script>
            async function test() {
              try { await fetch('/blocked.js') } catch {}
              await fetch('/result/' + getComputedStyle(document.querySelector('#probe')).display);
              if (location.pathname === '/') location.replace('/normal');
            }
            window.onload = test;
            </script>""")

with tempfile.TemporaryDirectory() as profile, http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    rules = Path(profile) / "rules.txt"
    rules.write_text("127.0.0.1###probe\n/blocked.js$xmlhttprequest\n")
    subprocess.run([root / "adblock_rs/target/release/compile_filters", rules, Path(profile) / "filters.dat"], check=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    proc = subprocess.Popen([app, "--user-data-dir=" + profile, "--ephemeral-encryption-key",
                             "--proxy-server=http://127.0.0.1:1", "--proxy-bypass-list=127.0.0.1",
                             f"http://127.0.0.1:{server.server_port}/"])
    try:
        done.wait(12)
        assert results == ["/result/block", "/result/none"], results
        assert "/blocked.js" not in requests
    finally:
        proc.terminate()
        proc.wait(timeout=8)
        server.shutdown()
