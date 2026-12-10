"""Minimal HTTP client for the engine API, as used by the agent bridge.

Stdlib-only (`urllib`) so the bridge adds no dependency and never imports
the browser stack. Every job this client starts is tagged `origin: agent`
so the desktop app can tell agent work from its own.
"""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Optional


TERMINAL_STATES = frozenset({"finished", "error", "cancelled"})


class EngineError(Exception):
    """An engine request failed. `status` is the HTTP status, or 0 if unreachable."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.message = message


class EngineUnavailable(EngineError):
    """No engine could be reached or started."""

    def __init__(self, message: str) -> None:
        super().__init__(0, message)


class EngineClient:
    def __init__(self, url: str, token: Optional[str], *, timeout: float = 30.0) -> None:
        self.url = url.rstrip("/")
        self.token = token
        self.timeout = timeout

    def health(self) -> dict:
        return self.get("/api/health")

    def get(self, path: str, query: Optional[dict] = None) -> dict:
        full = path
        if query:
            clean = {k: v for k, v in query.items() if v is not None}
            if clean:
                full = f"{path}?{urllib.parse.urlencode(clean)}"
        return self._send("GET", full, None)

    def post(self, path: str, body: dict) -> dict:
        return self._send("POST", path, body)

    def start_job(self, kind: str, body: dict) -> str:
        handle = self.post(f"/api/jobs/{kind}", {**body, "origin": "agent"})
        return str(handle["job_id"])

    def job(self, job_id: str) -> dict:
        return self.get(f"/api/jobs/{job_id}")

    def wait_job(self, job_id: str, timeout: float, *, poll: float = 0.1) -> dict:
        """Poll until the job is terminal or `timeout` elapses; return the last snapshot."""
        deadline = time.monotonic() + max(0.0, timeout)
        while True:
            snap = self.job(job_id)
            if snap.get("state") in TERMINAL_STATES or time.monotonic() >= deadline:
                return snap
            time.sleep(poll)

    def run_job(self, kind: str, body: dict, *, timeout: float) -> dict:
        """Start a job, wait for it, and return its result; raise if it doesn't finish."""
        job_id = self.start_job(kind, body)
        snap = self.wait_job(job_id, timeout)
        state = snap.get("state")
        if state == "finished":
            return snap.get("result") or {}
        if state == "error":
            raise EngineError(500, snap.get("error") or f"{kind} job failed")
        if state == "cancelled":
            raise EngineError(409, f"{kind} job {job_id} was cancelled")
        raise EngineError(
            504, f"{kind} job {job_id} still {state} after {timeout:.0f}s; it keeps running"
        )

    def _send(self, method: str, path: str, body: Optional[dict]) -> dict:
        headers = {"Accept": "application/json"}
        data = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(body).encode("utf-8")
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        req = urllib.request.Request(f"{self.url}{path}", data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                return _decode(resp.read())
        except urllib.error.HTTPError as err:
            payload = _decode(err.read())
            raise EngineError(err.code, str(payload.get("error") or err.reason)) from None
        except (urllib.error.URLError, OSError) as exc:
            reason = getattr(exc, "reason", exc)
            raise EngineUnavailable(f"engine at {self.url} unreachable: {reason}") from None


def _decode(raw: bytes) -> dict:
    if not raw:
        return {}
    try:
        value = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError):
        return {"error": raw.decode("utf-8", "replace")[:500]}
    return value if isinstance(value, dict) else {"value": value}
