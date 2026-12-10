#!/usr/bin/env python3
from http.server import BaseHTTPRequestHandler, HTTPServer
import copy
import json
import os
from pathlib import Path
from prometheus_client import start_http_server, Counter, Gauge
import threading
import time

try:
    from fl.common import env_int, env_bool, read_config_file
except ModuleNotFoundError:
    from common import env_int, env_bool, read_config_file


def _env_int(name, default):
    return env_int(name, default)


def _env_bool(name, default):
    return env_bool(name, default)


def _read_config_file(path):
    return read_config_file(path)


def _load_config():
    file_cfg = _read_config_file(os.environ.get("FL_CONFIG_FILE", ""))
    server_cfg = file_cfg.get("server", {}) if isinstance(file_cfg.get("server", {}), dict) else {}
    metrics_cfg = (
        file_cfg.get("metrics", {}) if isinstance(file_cfg.get("metrics", {}), dict) else {}
    )
    profiling_cfg = (
        file_cfg.get("profiling", {}) if isinstance(file_cfg.get("profiling", {}), dict) else {}
    )
    storage_cfg = (
        file_cfg.get("storage", {}) if isinstance(file_cfg.get("storage", {}), dict) else {}
    )
    security_cfg = (
        file_cfg.get("security", {}) if isinstance(file_cfg.get("security", {}), dict) else {}
    )

    return {
        "host": os.environ.get("FL_SERVER_HOST", str(server_cfg.get("host", "0.0.0.0"))),
        "port": _env_int("FL_SERVER_PORT", int(server_cfg.get("port", 9000))),
        "metrics_enabled": _env_bool("FL_METRICS_ENABLED", bool(metrics_cfg.get("enabled", True))),
        "metrics_port": _env_int("FL_METRICS_PORT", int(metrics_cfg.get("port", 9001))),
        "profiling_enabled": _env_bool(
            "FL_PROFILING_ENABLED", bool(profiling_cfg.get("enabled", True))
        ),
        "default_profile_duration_seconds": _env_int(
            "FL_PROFILING_DEFAULT_DURATION_SECONDS",
            int(profiling_cfg.get("default_duration_seconds", 2)),
        ),
        "state_dir": os.environ.get("FL_STATE_DIR", str(storage_cfg.get("state_dir", "run_data"))),
        # Shared secret required on write endpoints. Empty keeps writes open,
        # which is only acceptable on a loopback or otherwise isolated bind.
        "auth_token": os.environ.get("FL_AUTH_TOKEN", str(security_cfg.get("auth_token", ""))),
    }


CONFIG = _load_config()
STATE = Path(CONFIG["state_dir"]) / "rounds.json"
STATE.parent.mkdir(parents=True, exist_ok=True)

# Prometheus metrics
REQUESTS = Counter("fl_requests_total", "Total HTTP requests to coordinator", ["method"])
UPDATES = Counter("fl_updates_total", "Total updates received")
ROUNDS = Counter("fl_rounds_aggregated_total", "Total rounds aggregated")
GLOBAL = Gauge("fl_global_value", "Last aggregated global value")
UNAUTHORIZED = Counter("fl_unauthorized_total", "Rejected write requests", ["method"])

# In-memory state cache
STATE_LOCK = threading.Lock()
_STATE_CACHE = None
_STATE_CACHE_PATH = None
_STATE_CACHE_MTIME = None


def _get_state(default_factory):
    global _STATE_CACHE, _STATE_CACHE_PATH, _STATE_CACHE_MTIME
    with STATE_LOCK:
        current_path = STATE
        current_mtime = None
        if current_path.exists():
            try:
                current_mtime = current_path.stat().st_mtime
            except OSError:
                current_mtime = None

        if (
            _STATE_CACHE is None
            or _STATE_CACHE_PATH != current_path
            or _STATE_CACHE_MTIME != current_mtime
        ):
            _STATE_CACHE_PATH = current_path
            if current_path.exists():
                try:
                    _STATE_CACHE = json.loads(current_path.read_text())
                    _STATE_CACHE_MTIME = current_mtime
                except Exception:
                    _STATE_CACHE = default_factory()
                    _STATE_CACHE_MTIME = None
            else:
                _STATE_CACHE = default_factory()
                _STATE_CACHE_MTIME = None

        return copy.deepcopy(_STATE_CACHE)


def _save_state(new_state):
    global _STATE_CACHE, _STATE_CACHE_PATH, _STATE_CACHE_MTIME
    with STATE_LOCK:
        _STATE_CACHE = copy.deepcopy(new_state)
        _STATE_CACHE_PATH = STATE
        STATE.write_text(json.dumps(_STATE_CACHE))
        if STATE.exists():
            try:
                _STATE_CACHE_MTIME = STATE.stat().st_mtime
            except OSError:
                _STATE_CACHE_MTIME = None


class Handler(BaseHTTPRequestHandler):
    def _send(self, code=200, data=None):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        if data is None:
            data = {}
        self.wfile.write(json.dumps(data).encode())

    def _authorized(self):
        """Check the optional write token.

        True when no token is configured (open mode) or the caller supplied
        the configured token. hmac.compare_digest keeps the comparison
        constant-time so a wrong token cannot be recovered byte by byte.
        """
        expected = CONFIG.get("auth_token", "")
        if not expected:
            return True
        provided = self.headers.get("Authorization", "")
        if provided.startswith("Bearer "):
            provided = provided[len("Bearer ") :]
        import hmac as _hmac

        return _hmac.compare_digest(provided, expected)

    def do_GET(self):
        REQUESTS.labels(method="GET").inc()
        path = self.path.split("?")[0]
        if path == "/healthz":
            self._send(200, {"status": "ok"})
            return
        if path == "/ready":
            self._send(200, {"ready": True})
            return
        if path.startswith("/debug/pprof") or path.startswith("/debug/profile"):
            if not CONFIG["profiling_enabled"]:
                self._send(404, {"error": "profiling disabled"})
                return
            try:
                dur = int(CONFIG["default_profile_duration_seconds"])
                if "?" in self.path:
                    q = self.path.split("?", 1)[1]
                    for part in q.split("&"):
                        if part.startswith("duration="):
                            try:
                                dur = int(part.split("=", 1)[1])
                            except Exception:
                                pass
                # use pyinstrument to profile for `dur` seconds and return HTML
                try:
                    from pyinstrument import Profiler
                except Exception:
                    self._send(500, {"error": "pyinstrument not installed"})
                    return
                profiler = Profiler()
                profiler.start()
                end = time.time() + dur
                while time.time() < end:
                    s = 0
                    for i in range(10000):
                        s += i * i
                profiler.stop()
                html = profiler.output_html()
                # save to workspace run_data for CI artifact capture
                profdir = STATE.parent / "profiles"
                profdir.mkdir(parents=True, exist_ok=True)
                fname = profdir / f"fl-profile-{int(time.time())}.html"
                fname.write_text(html)
                # return html inline
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.end_headers()
                self.wfile.write(html.encode())
            except Exception as e:
                self._send(500, {"error": str(e)})
            return
        # return current round
        content = _get_state(lambda: {"round": 0, "global": 0.0})
        self._send(200, content)

    def do_POST(self):
        REQUESTS.labels(method="POST").inc()
        if not self._authorized():
            UNAUTHORIZED.labels(method="POST").inc()
            self._send(401, {"error": "unauthorized"})
            return
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length else b""
        try:
            payload = json.loads(body.decode())
        except Exception:
            self._send(400, {"error": "invalid json"})
            return
        # append update
        content = _get_state(lambda: {"round": 0, "updates": []})
        content.setdefault("updates", []).append(payload.get("value", 0.0))
        UPDATES.inc()
        # simple aggregation when 2 updates collected
        if len(content["updates"]) >= 2:
            vals = content["updates"]
            agg = sum(vals) / len(vals)
            content = {"round": content.get("round", 0) + 1, "global": agg, "updates": []}
            ROUNDS.inc()
            GLOBAL.set(agg)
        _save_state(content)
        self._send(200, content)


def main():
    if CONFIG["metrics_enabled"]:
        start_http_server(int(CONFIG["metrics_port"]))
    server = HTTPServer((CONFIG["host"], int(CONFIG["port"])), Handler)
    print(
        "FL coordinator listening on",
        CONFIG["port"],
        "metrics",
        CONFIG["metrics_port"] if CONFIG["metrics_enabled"] else "disabled",
        "write auth",
        "enabled" if CONFIG["auth_token"] else "disabled",
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
