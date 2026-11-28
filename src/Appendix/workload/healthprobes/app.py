#!/usr/bin/env python3
"""
Kubernetes health-probe demo app (Python standard library only, no build needed).

Endpoints
  /            "real" traffic: returns the pod name (or an error when broken/starting)
  /startupz    startup probe   -> 200 once STARTUP_DELAY seconds have passed
  /healthz     liveness probe  -> 500 after /admin/break
  /readyz      readiness probe -> 503 after /admin/unready
  /admin/break | /admin/unready | /admin/ready | /admin/status   failure injection

CLI (run inside the pod with kubectl exec):
  python /app/app.py break | unready | ready | status
"""
import os
import signal
import socket
import sys
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.getenv("PORT", "8080"))
STARTUP_DELAY = float(os.getenv("STARTUP_DELAY", "20"))
POD = socket.gethostname()
STARTED_AT = time.time()

# In-memory state: a container restart resets it -> that is the "self-healing" effect.
state = {"alive": True, "ready": True}


def started() -> bool:
    return time.time() - STARTED_AT >= STARTUP_DELAY


def log(msg: str) -> None:
    print(f"{time.strftime('%H:%M:%S')} [{POD}] {msg}", flush=True)


class Handler(BaseHTTPRequestHandler):
    def _send(self, code: int, text: str) -> None:
        body = (text + "\n").encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        if self.path != "/":  # keep logs readable: show probes and admin calls only
            log(f"{self.path} -> {code}")

    def do_GET(self) -> None:
        p = self.path
        if p == "/":
            if not started():
                return self._send(503, f"{POD}: still starting...")
            if not state["alive"]:
                return self._send(500, f"{POD}: BROKEN")
            return self._send(200, f"{POD}: OK")

        if p == "/startupz":
            return self._send(200 if started() else 503, "started" if started() else "starting")
        if p == "/healthz":
            return self._send(200 if state["alive"] else 500, "alive" if state["alive"] else "broken")
        if p == "/readyz":
            ok = started() and state["ready"]
            return self._send(200 if ok else 503, "ready" if ok else "not ready")

        if p == "/admin/break":
            state["alive"] = False
            return self._send(200, f"{POD}: now BROKEN (liveness will fail)")
        if p == "/admin/unready":
            state["ready"] = False
            return self._send(200, f"{POD}: now NOT READY (readiness will fail)")
        if p == "/admin/ready":
            state["ready"] = True
            return self._send(200, f"{POD}: READY again")
        if p == "/admin/status":
            return self._send(200, f"{POD}: started={started()} alive={state['alive']} ready={state['ready']}")

        return self._send(404, "not found")

    def log_message(self, *args) -> None:  # silence default access log
        pass


def cli(cmd: str) -> None:
    url = f"http://localhost:{PORT}/admin/{cmd}"
    try:
        print(urllib.request.urlopen(url, timeout=3).read().decode().strip())
    except urllib.error.HTTPError as e:
        print(f"HTTP {e.code}: {e.read().decode().strip()}")
        sys.exit(1)


def main() -> None:
    # Python as PID 1 ignores SIGTERM by default -> handle it so pods stop quickly.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    log(f"starting on :{PORT}, simulated startup time {STARTUP_DELAY:.0f}s")
    ThreadingHTTPServer(("", PORT), Handler).serve_forever()


if __name__ == "__main__":
    if len(sys.argv) > 1:
        cli(sys.argv[1])
    else:
        main()
