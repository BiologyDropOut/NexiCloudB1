"""Stress bench worker: burns a bounded amount of CPU per request.

GET /work?ms=N  -> busy loop of N ms of CPU time (0-500), JSON answer
GET /health     -> 200, or 503 once draining
More than MAX_CONCURRENT (4) requests in progress -> 503 at once (load shedding:
the worker stays healthy and the overload shows up as errors).
SIGTERM         -> drain: /health fails, keep serving DRAIN_SECONDS, then exit
"""
import json
import os
import signal
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

HOST = socket.gethostname()
DRAIN_SECONDS = float(os.environ.get("DRAIN_SECONDS", "10"))
MAX_CONCURRENT = int(os.environ.get("MAX_CONCURRENT", "4"))
# Docker healthcheck without starting a Python process (it would compete for
# the same 0.25 CPU): a heartbeat file and a draining flag in /dev/shm.
HEARTBEAT, DRAIN_FLAG = "/dev/shm/alive", "/dev/shm/draining"
slots = threading.BoundedSemaphore(MAX_CONCURRENT)
draining = threading.Event()
served = 0
served_lock = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def _send(self, code, payload):
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Worker", HOST)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):  # noqa: N802 (http.server API)
        url = urlparse(self.path)
        if url.path == "/health":
            self._send(503 if draining.is_set() else 200, {"worker": HOST, "draining": draining.is_set()})
        elif url.path == "/work":
            if not slots.acquire(blocking=False):
                self._send(503, {"worker": HOST, "error": "surcharge"})
                return
            try:
                self._work(url)
            finally:
                slots.release()
        else:
            self._send(404, {"error": "not found"})

    def _work(self, url):
        global served
        try:
            ms = int(parse_qs(url.query).get("ms", ["20"])[0])
        except ValueError:
            ms = 20
        ms = max(0, min(ms, 500))
        end = time.thread_time() + ms / 1000
        x = 0
        while time.thread_time() < end:  # CPU time: slower when throttled
            x += 1
        with served_lock:
            served += 1
            count = served
        self._send(200, {"worker": HOST, "ms": ms, "served": count})

    def log_message(self, *_):
        pass


server = ThreadingHTTPServer(("", 8080), Handler)
server.daemon_threads = True


def heartbeat():
    while True:
        with open(HEARTBEAT, "w") as f:
            f.write(str(time.time()))
        time.sleep(1)


def drain(*_):
    if not draining.is_set():
        draining.set()
        open(DRAIN_FLAG, "w").close()
        threading.Timer(DRAIN_SECONDS, server.shutdown).start()


signal.signal(signal.SIGTERM, drain)
signal.signal(signal.SIGINT, drain)
threading.Thread(target=heartbeat, daemon=True).start()
server.serve_forever()
