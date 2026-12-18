"""HTTP transport for the local engine API.

Thin adapter around `routes.dispatch`: parse JSON, dispatch, serialize
the result. Long-running operations don't block a single request — the
client `POST`s `/api/jobs/*` to start a background job (route returns a
`job_id` immediately) and `GET`s `/api/jobs/{id}/events` to stream
Server-Sent Events as the job progresses.

Uses stdlib `http.server` so no new runtime dependency is added. Binds
to 127.0.0.1 by default — this server is intentionally a local IPC
channel for the desktop app and local agent bridges, not an exposed service.

When the server has a token, every request except `GET /api/health` must
carry `Authorization: Bearer <token>`. `serve_forever` always sets one and
advertises it, with the bound address, in the discovery file.
"""

from __future__ import annotations

import hmac
import json
import logging
import os
import secrets
import signal
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Optional, Tuple
from urllib.parse import parse_qsl, urlsplit

from ..jobs import get_job
from .discovery import (
    TOKEN_ENV,
    default_discovery_path,
    make_engine_info,
    remove_discovery,
    write_discovery,
)
from ..driver.walk import close_all_walks
from .routes import API_VERSION, RouteError, dispatch, parse_job_events_path


log = logging.getLogger(__name__)


_SSE_KEEPALIVE_SECONDS = 15.0

_UNAUTHENTICATED = frozenset({("GET", "/api/health")})


class EngineServer(ThreadingHTTPServer):
    """ThreadingHTTPServer carrying the bearer token the handler enforces."""

    def __init__(self, address: Tuple[str, int], token: Optional[str]) -> None:
        super().__init__(address, _Handler)
        self.token = token


class _Handler(BaseHTTPRequestHandler):
    server_version = "Fuzzmark/0.1"

    def log_message(self, format: str, *args) -> None:  # noqa: A002
        log.info("%s - - %s", self.address_string(), format % args)

    def do_GET(self) -> None:  # noqa: N802
        path, query = self._split_path()
        if not self._authorized("GET", path):
            return
        # SSE event streams are GET-only.
        sse_job_id = parse_job_events_path(path)
        if sse_job_id is not None:
            self._handle_sse(sse_job_id)
            return
        self._handle("GET", path, dict(parse_qsl(query)))

    def do_POST(self) -> None:  # noqa: N802
        path, _ = self._split_path()
        if not self._authorized("POST", path):
            return
        payload = self._read_payload()
        if payload is None:
            return
        self._handle("POST", path, payload)

    def _split_path(self) -> Tuple[str, str]:
        parts = urlsplit(self.path)
        return parts.path, parts.query

    def _authorized(self, method: str, path: str) -> bool:
        token = getattr(self.server, "token", None)
        if token is None or (method, path) in _UNAUTHENTICATED:
            return True
        header = self.headers.get("Authorization") or ""
        scheme, _, supplied = header.partition(" ")
        if scheme.lower() == "bearer" and hmac.compare_digest(
            supplied.strip().encode("utf-8"), token.encode("utf-8")
        ):
            return True
        # The request body (if any) is left unread, so the connection can't be reused.
        self.close_connection = True
        self._respond(401, {"error": "missing or invalid bearer token"})
        return False

    def _handle(self, method: str, path: str, payload: dict) -> None:
        try:
            body = dispatch(method, path, payload)
            self._respond(200, body)
        except RouteError as err:
            if err.status >= 500:
                log.exception(
                    "RouteError(%s) in %s %s: %s",
                    err.status,
                    method,
                    path,
                    err.message,
                )
            self._respond(err.status, {"error": err.message})
        except Exception as exc:  # noqa: BLE001
            log.exception("unhandled error in %s %s", method, path)
            self._respond(500, {"error": f"internal error: {exc.__class__.__name__}"})

    def _handle_sse(self, job_id: str) -> None:
        """Stream a job's event log as Server-Sent Events until terminal."""
        job = get_job(job_id)
        if job is None:
            self._respond(404, {"error": f"job not found: {job_id}"})
            return
        self._write_sse_headers()
        try:
            for event in job.stream(keepalive_interval=_SSE_KEEPALIVE_SECONDS):
                if event is None:
                    self._write_sse_comment()
                else:
                    self._write_sse_event(event)
        except (BrokenPipeError, ConnectionResetError, OSError):
            # Client disconnected mid-stream. The job keeps running; another
            # SSE consumer can subscribe and replay from the start.
            return

    def _read_payload(self) -> dict | None:
        length = int(self.headers.get("Content-Length") or 0)
        if length == 0:
            return {}
        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            self._respond(400, {"error": f"invalid JSON body: {exc}"})
            return None
        if not isinstance(payload, dict):
            self._respond(400, {"error": "request body must be a JSON object"})
            return None
        return payload

    def _respond(self, status: int, body: dict) -> None:
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self._write_status(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _write_sse_headers(self) -> None:
        # Close the TCP socket when the stream ends so the client sees EOF
        # immediately after the terminal SSE event — otherwise the kept-alive
        # connection would block the client's reader until socket timeout.
        self.close_connection = True
        self._write_status(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.send_header("X-Accel-Buffering", "no")  # disable proxy buffering
        self.end_headers()

    def _write_sse_event(self, event: dict) -> None:
        data = json.dumps(event, ensure_ascii=False)
        self.wfile.write(f"data: {data}\n\n".encode("utf-8"))
        self.wfile.flush()

    def _write_sse_comment(self) -> None:
        # SSE comment line — clients ignore but proxies see traffic.
        self.wfile.write(b": keepalive\n\n")
        self.wfile.flush()

    def _write_status(self, code: int) -> None:
        self.send_response(code)


def make_server(
    host: str = "127.0.0.1", port: int = 8765, *, token: Optional[str] = None
) -> EngineServer:
    """Construct a configured server; caller owns its lifecycle.

    With `token=None` no authentication is enforced, which in-process tests
    rely on. `serve_forever` always passes a token.
    """
    return EngineServer((host, port), token)


def resolve_token() -> str:
    """Token from `FUZZMARK_ENGINE_TOKEN` (set by the launching app), else a fresh one."""
    supplied = (os.environ.get(TOKEN_ENV) or "").strip()
    return supplied or secrets.token_urlsafe(32)


def serve_forever(
    host: str = "127.0.0.1",
    port: int = 8765,
    *,
    discovery_path: Optional[Path] = None,
    advertise: bool = True,
) -> None:
    """Block, serving the API on host:port until interrupted or sent SIGTERM.

    When `advertise` is set, the bound address and token are written to the
    discovery file (default per-user location) and removed again on exit.
    """
    token = resolve_token()
    server = make_server(host, port, token=token)
    bound_host, bound_port = bound_address(server)
    log.info("fuzzmark serve listening on http://%s:%s", bound_host, bound_port)

    path = discovery_path or default_discovery_path()
    if advertise:
        write_discovery(path, make_engine_info(bound_host, bound_port, token, API_VERSION))
        log.info("fuzzmark serve advertised at %s", path)

    if threading.current_thread() is threading.main_thread():
        signal.signal(signal.SIGTERM, _raise_keyboard_interrupt)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        if advertise:
            remove_discovery(path, token)
        close_all_walks()
        server.server_close()


def _raise_keyboard_interrupt(signum: int, frame: object) -> None:
    raise KeyboardInterrupt


def bound_address(server: ThreadingHTTPServer) -> Tuple[str, int]:
    """Return (host, port) the server is actually bound to (port 0 → resolved)."""
    host, port = server.server_address[:2]
    return str(host), int(port)
