"""Discovery file: how other local clients find a running engine.

The desktop app starts `fuzzmark serve` on a free port it picks at launch,
so nothing else can guess the address. On startup the engine writes a small
JSON file (URL, port, bearer token, pid) to a well-known per-user location;
an agent bridge reads it to reach the same engine the app is using. The file
is created with mode 0600 because the token grants full API access.

Only the engine that wrote the file removes it, matched by token, so a second
engine shutting down never deletes the live engine's file. A file left behind
by a killed engine is detected by `read_discovery` via its pid.
"""

from __future__ import annotations

import json
import os
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Optional


DISCOVERY_FILE_ENV = "FUZZMARK_DISCOVERY_FILE"
TOKEN_ENV = "FUZZMARK_ENGINE_TOKEN"
DISCOVERY_FILENAME = "engine.json"


@dataclass(frozen=True)
class EngineInfo:
    url: str
    host: str
    port: int
    token: str
    pid: int
    started_at: float
    api_version: str

    def to_dict(self) -> dict:
        return {
            "url": self.url,
            "host": self.host,
            "port": self.port,
            "token": self.token,
            "pid": self.pid,
            "started_at": self.started_at,
            "api_version": self.api_version,
        }


def default_discovery_path() -> Path:
    """Per-user discovery file location, overridable via `FUZZMARK_DISCOVERY_FILE`."""
    override = os.environ.get(DISCOVERY_FILE_ENV)
    if override:
        return Path(override).expanduser()
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "fuzzmark" / DISCOVERY_FILENAME
    state = os.environ.get("XDG_STATE_HOME")
    base = Path(state) if state else Path.home() / ".local" / "state"
    return base / "fuzzmark" / DISCOVERY_FILENAME


def make_engine_info(host: str, port: int, token: str, api_version: str) -> EngineInfo:
    return EngineInfo(
        url=f"http://{host}:{port}",
        host=host,
        port=port,
        token=token,
        pid=os.getpid(),
        started_at=time.time(),
        api_version=api_version,
    )


def write_discovery(path: Path, info: EngineInfo) -> None:
    """Atomically write `info` to `path` with owner-only permissions."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(info.to_dict(), fh, indent=2)
            fh.write("\n")
        os.replace(tmp, path)
    except BaseException:
        tmp.unlink(missing_ok=True)
        raise


def read_discovery(path: Optional[Path] = None) -> Optional[EngineInfo]:
    """Return the advertised engine, or None if absent, malformed, or its pid is gone."""
    path = path or default_discovery_path()
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
        info = EngineInfo(
            url=str(raw["url"]),
            host=str(raw["host"]),
            port=int(raw["port"]),
            token=str(raw["token"]),
            pid=int(raw["pid"]),
            started_at=float(raw["started_at"]),
            api_version=str(raw["api_version"]),
        )
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if not pid_alive(info.pid):
        return None
    return info


def remove_discovery(path: Path, token: str) -> bool:
    """Delete `path` only if it still advertises `token`. Returns True if removed."""
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    if not isinstance(raw, dict) or raw.get("token") != token:
        return False
    try:
        path.unlink()
    except OSError:
        return False
    return True


def pid_alive(pid: int) -> bool:
    """Whether a process with this id is running."""
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True
