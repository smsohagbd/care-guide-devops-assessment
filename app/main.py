"""Small web service for the Care Guide DevOps assessment (Step 1).

Standard library only: no pip dependencies, small image, easy to explain.
Endpoints: GET /  GET /health  GET /metrics (Prometheus text format).
Config via environment variables, JSON logs to stdout, graceful SIGTERM.
"""
import json
import os
import signal
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

APP_NAME = os.environ.get("APP_NAME", "care-guide-service")
APP_VERSION = os.environ.get("APP_VERSION", "1.0.0")
ENVIRONMENT = os.environ.get("ENVIRONMENT", "local")
LOG_LEVEL = os.environ.get("LOG_LEVEL", "info").lower()
PORT = int(os.environ.get("PORT", "8080"))
START_TIME = time.time()
LEVELS = {"debug": 10, "info": 20, "warning": 30, "error": 40}

# Prometheus metrics state (guarded by a lock: the server is threaded).
_lock = threading.Lock()
_requests = {}          # (method, path, status) -> count
_errors = {}            # (method, path, status) -> count, status >= 400
_latency_buckets = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0]
_latency_counts = [0] * (len(_latency_buckets) + 1)  # last bucket is +Inf
_latency_sum = 0.0
_latency_total = 0


def log(level, message, **fields):
    if LEVELS.get(level, 20) < LEVELS.get(LOG_LEVEL, 20):
        return
    print(json.dumps({"level": level, "message": message, "app": APP_NAME,
                      "environment": ENVIRONMENT, **fields}), flush=True)


def root_payload():
    return {"message": "Hello from DevOps Task!", "status": "running",
            "version": APP_VERSION}


def health_payload():
    return {"status": "ok", "app": APP_NAME, "version": APP_VERSION,
            "environment": ENVIRONMENT,
            "uptime_seconds": round(time.time() - START_TIME, 1)}


def record(method, path, status, duration):
    global _latency_sum, _latency_total
    with _lock:
        key = (method, path, str(status))
        _requests[key] = _requests.get(key, 0) + 1
        if status >= 400:
            _errors[key] = _errors.get(key, 0) + 1
        for i, bound in enumerate(_latency_buckets):
            if duration <= bound:
                _latency_counts[i] += 1
        _latency_counts[-1] += 1
        _latency_sum += duration
        _latency_total += 1


def metrics_text():
    with _lock:
        requests, errors = dict(_requests), dict(_errors)
        counts, total, lat_sum = list(_latency_counts), _latency_total, _latency_sum
    lines = ["# HELP http_requests_total Total HTTP requests by method, path and status",
             "# TYPE http_requests_total counter"]
    for (method, path, status), count in sorted(requests.items()):
        lines.append(f'http_requests_total{{method="{method}",path="{path}",'
                     f'status="{status}"}} {count}')
    lines += ["# HELP http_errors_total Total HTTP error responses (status >= 400)",
              "# TYPE http_errors_total counter"]
    for (method, path, status), count in sorted(errors.items()):
        lines.append(f'http_errors_total{{method="{method}",path="{path}",'
                     f'status="{status}"}} {count}')
    lines += ["# HELP http_request_duration_seconds HTTP request latency histogram",
              "# TYPE http_request_duration_seconds histogram"]
    for bound, count in zip(_latency_buckets, counts):
        lines.append(f'http_request_duration_seconds_bucket{{le="{bound}"}} {count}')
    lines.append(f'http_request_duration_seconds_bucket{{le="+Inf"}} {counts[-1]}')
    lines.append(f"http_request_duration_seconds_sum {lat_sum:.6f}")
    lines.append(f"http_request_duration_seconds_count {total}")
    lines += ["# HELP app_uptime_seconds Seconds since process start",
              "# TYPE app_uptime_seconds gauge",
              f"app_uptime_seconds {time.time() - START_TIME:.1f}"]
    return "\n".join(lines) + "\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        started = time.time()
        path = self.path.split("?")[0]
        if path == "/":
            status, body, ctype = 200, json.dumps(root_payload()).encode(), "application/json"
        elif path == "/health":
            status, body, ctype = 200, json.dumps(health_payload()).encode(), "application/json"
        elif path == "/metrics":
            status, body, ctype = 200, metrics_text().encode(), "text/plain; version=0.0.4"
        else:
            status = 404
            body, ctype = json.dumps({"error": "not found"}).encode(), "application/json"
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        duration = time.time() - started
        record("GET", path, status, duration)
        log("info" if status < 400 else "warning", "request",
            method="GET", path=path, status=status,
            duration_ms=round(duration * 1000, 2))

    def log_message(self, *args):  # silence default access log; we emit JSON instead
        pass


def main():
    server = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)

    def shutdown(signum, frame):
        log("info", "graceful shutdown", signal=signum)
        # shutdown() must run outside the serve_forever thread.
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, shutdown)
    signal.signal(signal.SIGINT, shutdown)
    log("info", "starting", port=PORT, version=APP_VERSION)
    server.serve_forever()
    log("info", "stopped")
    sys.exit(0)


if __name__ == "__main__":
    main()
