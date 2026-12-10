"""Find the engine to talk to, preferring the one the desktop app is using.

On every call the locator re-reads the shared discovery file. If it
advertises a live engine, the bridge uses it, so agent jobs show up in the
running app and the agent sees the app's jobs. If no shared engine exists,
the locator starts a private `fuzzmark serve` that advertises only to a
temporary discovery file, so it never takes over the app's slot. When the
app starts later, the next call switches to the app's engine.
"""

from __future__ import annotations

import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Optional

from ..server.discovery import EngineInfo, default_discovery_path, read_discovery
from .client import EngineClient, EngineError, EngineUnavailable


SOURCE_SHARED = "shared"
SOURCE_SPAWNED = "spawned"


class EngineLocator:
    def __init__(
        self,
        *,
        discovery_path: Optional[Path] = None,
        allow_spawn: bool = True,
        log_file: Optional[Path] = None,
        boot_timeout: float = 20.0,
    ) -> None:
        self.discovery_path = discovery_path or default_discovery_path()
        self.allow_spawn = allow_spawn
        self.log_file = log_file
        self.boot_timeout = boot_timeout
        self._client: Optional[EngineClient] = None
        self._info: Optional[EngineInfo] = None
        self._source: Optional[str] = None
        self._proc: Optional[subprocess.Popen] = None
        self._tmpdir: Optional[tempfile.TemporaryDirectory] = None

    def client(self) -> EngineClient:
        shared = read_discovery(self.discovery_path)
        if shared is not None:
            if self._source == SOURCE_SHARED and self._info == shared:
                return self._client
            candidate = EngineClient(shared.url, shared.token)
            if _healthy(candidate):
                self._use(candidate, shared, SOURCE_SHARED)
                return candidate
        if self._source == SOURCE_SPAWNED and self._proc is not None and self._proc.poll() is None:
            return self._client
        if not self.allow_spawn:
            raise EngineUnavailable(
                f"no running Fuzzmark engine advertised at {self.discovery_path}; "
                "open the Fuzzmark app or run `fuzzmark serve`"
            )
        return self._spawn()

    def status(self) -> dict:
        client = self.client()
        return {
            "url": client.url,
            "source": self._source,
            "pid": self._info.pid if self._info else None,
            "api_version": self._info.api_version if self._info else None,
            "discovery_file": str(self.discovery_path),
        }

    def close(self) -> None:
        proc, self._proc = self._proc, None
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        if self._tmpdir is not None:
            self._tmpdir.cleanup()
            self._tmpdir = None
        if self._source == SOURCE_SPAWNED:
            self._client = self._info = self._source = None

    def _use(self, client: EngineClient, info: EngineInfo, source: str) -> None:
        self._client, self._info, self._source = client, info, source

    def _spawn(self) -> EngineClient:
        self.close()
        self._tmpdir = tempfile.TemporaryDirectory(prefix="fuzzmark-agent-")
        private = Path(self._tmpdir.name) / "engine.json"
        cmd = [
            sys.executable,
            "-m",
            "fuzzmark",
            "serve",
            "--host",
            "127.0.0.1",
            "--port",
            "0",
            "--discovery-file",
            str(private),
        ]
        if self.log_file is not None:
            cmd += ["--log-file", str(self.log_file)]
        # stdout must never be inherited: it carries the MCP protocol stream.
        self._proc = subprocess.Popen(
            cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
        )
        deadline = time.monotonic() + self.boot_timeout
        while time.monotonic() < deadline:
            if self._proc.poll() is not None:
                break
            info = read_discovery(private)
            if info is not None:
                client = EngineClient(info.url, info.token)
                if _healthy(client):
                    self._use(client, info, SOURCE_SPAWNED)
                    return client
            time.sleep(0.1)
        code = self._proc.poll()
        self.close()
        detail = f"exited with code {code}" if code is not None else "did not become ready"
        raise EngineUnavailable(f"started a private `fuzzmark serve` but it {detail}")


def _healthy(client: EngineClient) -> bool:
    try:
        return bool(client.health().get("ok"))
    except EngineError:
        return False
