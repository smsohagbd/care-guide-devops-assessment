import json
import os
import sys
import threading
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "app"))
import main  # noqa: E402


def test_root_payload_matches_spec():
    p = main.root_payload()
    assert p["message"] == "Hello from DevOps Task!"
    assert p["status"] == "running"
    assert p["version"]


def test_health():
    p = main.health_payload()
    assert p["status"] == "ok"
    assert "uptime_seconds" in p


def test_metrics_format():
    main.record("GET", "/health", 200, 0.01)
    main.record("GET", "/missing", 404, 0.02)
    text = main.metrics_text()
    assert 'http_requests_total{method="GET",path="/health",status="200"}' in text
    assert 'http_errors_total{method="GET",path="/missing",status="404"}' in text
    assert "http_request_duration_seconds_bucket" in text
    assert 'le="+Inf"' in text
    assert "app_uptime_seconds" in text


def _get(server, path):
    url = f"http://127.0.0.1:{server.server_address[1]}{path}"
    try:
        with urllib.request.urlopen(url, timeout=5) as resp:
            return resp.status, resp.read().decode()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode()


def test_http_endpoints():
    server = ThreadingHTTPServer(("127.0.0.1", 0), main.Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        status, body = _get(server, "/")
        assert status == 200
        assert json.loads(body)["status"] == "running"
        status, body = _get(server, "/health")
        assert status == 200
        assert json.loads(body)["status"] == "ok"
        status, body = _get(server, "/metrics")
        assert status == 200
        assert "http_requests_total" in body
        status, _ = _get(server, "/nope")
        assert status == 404
    finally:
        server.shutdown()
        server.server_close()
