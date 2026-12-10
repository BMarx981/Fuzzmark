"""Engine discovery, bearer-token auth, job listing, and test listing.

These cover what a second local client (the agent bridge) needs to share the
engine the desktop app started: find it, authenticate, see every job, and
list the project's saved tests.
"""

from __future__ import annotations

import json
import os
import signal
import stat
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import pytest

from fuzzmark.jobs import TERMINAL_STATES, create_job, get_job
from fuzzmark.server import RouteError, dispatch, make_server, read_discovery
from fuzzmark.server import routes as server_routes
from fuzzmark.server.app import bound_address
from fuzzmark.server.discovery import (
    default_discovery_path,
    make_engine_info,
    remove_discovery,
    write_discovery,
)


TOKEN = "test-token-123"


def _request(url: str, *, method: str = "GET", body: dict | None = None, token: str | None = None):
    headers = {"Content-Type": "application/json"}
    if token is not None:
        headers["Authorization"] = f"Bearer {token}"
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=5) as resp:
        return resp.status, json.loads(resp.read().decode("utf-8"))


def _status_of(url: str, **kwargs) -> int:
    try:
        return _request(url, **kwargs)[0]
    except urllib.error.HTTPError as err:
        return err.code


def _wait_terminal(job_id: str, timeout: float = 5.0) -> None:
    job = get_job(job_id)
    deadline = time.time() + timeout
    while time.time() < deadline and job.state not in TERMINAL_STATES:
        time.sleep(0.005)
    assert job.state in TERMINAL_STATES


def _init_project(tmp_path: Path, name: str = "project.json") -> str:
    path = str(tmp_path / name)
    dispatch("POST", "/api/projects/init", {"path": path, "name": "demo", "base_url": "http://x/"})
    return path


@pytest.fixture
def token_server():
    server = make_server(host="127.0.0.1", port=0, token=TOKEN)
    host, port = bound_address(server)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://{host}:{port}"
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)


class TestDiscoveryFile:
    def test_round_trip_with_owner_only_permissions(self, tmp_path: Path) -> None:
        path = tmp_path / "sub" / "engine.json"
        info = make_engine_info("127.0.0.1", 4321, TOKEN, "0.1.0")
        write_discovery(path, info)
        assert stat.S_IMODE(path.stat().st_mode) == 0o600
        read = read_discovery(path)
        assert read == info
        assert read.url == "http://127.0.0.1:4321"
        assert read.pid == os.getpid()

    def test_missing_or_malformed_reads_as_none(self, tmp_path: Path) -> None:
        assert read_discovery(tmp_path / "absent.json") is None
        bad = tmp_path / "bad.json"
        bad.write_text("{not json", encoding="utf-8")
        assert read_discovery(bad) is None
        partial = tmp_path / "partial.json"
        partial.write_text(json.dumps({"url": "http://x"}), encoding="utf-8")
        assert read_discovery(partial) is None

    def test_dead_pid_reads_as_none(self, tmp_path: Path) -> None:
        proc = subprocess.Popen([sys.executable, "-c", "pass"])
        proc.wait()
        path = tmp_path / "engine.json"
        info = make_engine_info("127.0.0.1", 4321, TOKEN, "0.1.0")
        raw = info.to_dict() | {"pid": proc.pid}
        path.write_text(json.dumps(raw), encoding="utf-8")
        assert read_discovery(path) is None

    def test_remove_only_when_token_matches(self, tmp_path: Path) -> None:
        path = tmp_path / "engine.json"
        write_discovery(path, make_engine_info("127.0.0.1", 1, TOKEN, "0.1.0"))
        assert remove_discovery(path, "someone-else") is False
        assert path.exists()
        assert remove_discovery(path, TOKEN) is True
        assert not path.exists()
        assert remove_discovery(path, TOKEN) is False

    def test_env_override(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        target = tmp_path / "custom.json"
        monkeypatch.setenv("FUZZMARK_DISCOVERY_FILE", str(target))
        assert default_discovery_path() == target


class TestBearerAuth:
    def test_health_is_open(self, token_server: str) -> None:
        status, body = _request(f"{token_server}/api/health")
        assert status == 200 and body["ok"] is True

    def test_routes_reject_missing_or_wrong_token(self, token_server: str, tmp_path: Path) -> None:
        body = {"path": str(tmp_path / "p.json")}
        assert _status_of(f"{token_server}/api/projects/load", method="POST", body=body) == 401
        assert (
            _status_of(f"{token_server}/api/projects/load", method="POST", body=body, token="nope")
            == 401
        )
        assert _status_of(f"{token_server}/api/jobs") == 401
        assert _status_of(f"{token_server}/api/jobs/abc/events") == 401

    def test_routes_accept_correct_token(self, token_server: str, tmp_path: Path) -> None:
        path = str(tmp_path / "project.json")
        status, created = _request(
            f"{token_server}/api/projects/init",
            method="POST",
            body={"path": path, "name": "demo", "base_url": "http://x/"},
            token=TOKEN,
        )
        assert status == 200 and created["name"] == "demo"
        status, listing = _request(f"{token_server}/api/jobs", token=TOKEN)
        assert status == 200 and isinstance(listing["jobs"], list)

    def test_no_cors_headers(self, token_server: str) -> None:
        with urllib.request.urlopen(f"{token_server}/api/health", timeout=5) as resp:
            assert resp.headers.get("Access-Control-Allow-Origin") is None

    def test_untokened_server_stays_open(self, tmp_path: Path) -> None:
        server = make_server(host="127.0.0.1", port=0)
        host, port = bound_address(server)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            assert _status_of(f"http://{host}:{port}/api/jobs") == 200
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=2)


class TestJobListing:
    def test_jobs_carry_origin_project_and_label(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        path = _init_project(tmp_path)
        monkeypatch.setattr(server_routes, "_extract_fields", lambda url, *, session=None: [])
        handle = dispatch(
            "POST", "/api/jobs/extract", {"path": path, "url": "http://x/a", "origin": "agent"}
        )
        _wait_terminal(handle["job_id"])
        snap = dispatch("GET", f"/api/jobs/{handle['job_id']}", {})
        assert snap["origin"] == "agent"
        assert snap["project"] == str(Path(path).resolve())
        assert snap["label"] == "http://x/a"
        assert snap["finished_at"] >= snap["started_at"]

    def test_origin_defaults_to_app_and_rejects_unknown(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        path = _init_project(tmp_path)
        monkeypatch.setattr(server_routes, "_extract_fields", lambda url, *, session=None: [])
        handle = dispatch("POST", "/api/jobs/extract", {"path": path, "url": "http://x/"})
        _wait_terminal(handle["job_id"])
        assert get_job(handle["job_id"]).origin == "app"
        with pytest.raises(RouteError) as excinfo:
            dispatch(
                "POST", "/api/jobs/extract", {"path": path, "url": "http://x/", "origin": "robot"}
            )
        assert excinfo.value.status == 400
        with pytest.raises(ValueError):
            create_job("extract", origin="robot")

    def test_list_filters_and_omits_results(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        mine = _init_project(tmp_path, "mine.json")
        other = _init_project(tmp_path, "other.json")
        monkeypatch.setattr(server_routes, "_extract_fields", lambda url, *, session=None: [])
        a = dispatch("POST", "/api/jobs/extract", {"path": mine, "url": "http://x/1"})
        b = dispatch(
            "POST", "/api/jobs/extract", {"path": mine, "url": "http://x/2", "origin": "agent"}
        )
        c = dispatch("POST", "/api/jobs/extract", {"path": other, "url": "http://x/3"})
        for h in (a, b, c):
            _wait_terminal(h["job_id"])

        listed = dispatch("GET", "/api/jobs", {"project": mine})["jobs"]
        assert [j["job_id"] for j in listed] == [b["job_id"], a["job_id"]]
        assert all("result" not in j for j in listed)

        agent_only = dispatch("GET", "/api/jobs", {"project": mine, "origin": "agent"})["jobs"]
        assert [j["job_id"] for j in agent_only] == [b["job_id"]]

        assert dispatch("GET", "/api/jobs", {"project": mine, "active": "true"})["jobs"] == []

    def test_active_filter_over_http_query_string(
        self, token_server: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        path = _init_project(tmp_path)
        release = threading.Event()

        def slow_extract(url, *, session=None):
            release.wait(timeout=5)
            return []

        monkeypatch.setattr(server_routes, "_extract_fields", slow_extract)
        _, handle = _request(
            f"{token_server}/api/jobs/extract",
            method="POST",
            body={"path": path, "url": "http://x/", "origin": "agent"},
            token=TOKEN,
        )
        try:
            query = urllib.parse.urlencode({"project": path, "active": "true"})
            _, listing = _request(f"{token_server}/api/jobs?{query}", token=TOKEN)
            assert [j["job_id"] for j in listing["jobs"]] == [handle["job_id"]]
            assert listing["jobs"][0]["state"] in ("pending", "running")
        finally:
            release.set()
            _wait_terminal(handle["job_id"])


class TestTestsListRoute:
    def test_lists_valid_missing_and_invalid_tests(self, tmp_path: Path) -> None:
        path = _init_project(tmp_path)
        dispatch(
            "POST",
            "/api/projects/tests/save",
            {
                "path": path,
                "test": {
                    "name": "contact form",
                    "flow": [
                        {"kind": "visit", "url": "http://x/"},
                        {"kind": "fill", "selector": "#email", "value": "a@b.co"},
                        {"kind": "capture", "name": "filled"},
                        {"kind": "capture", "name": "after"},
                    ],
                },
            },
        )
        raw = json.loads(Path(path).read_text(encoding="utf-8"))
        raw["tests"] += ["tests/gone.json", "tests/broken.json"]
        Path(path).write_text(json.dumps(raw), encoding="utf-8")
        (tmp_path / "tests" / "broken.json").write_text('{"name": "x"}', encoding="utf-8")

        body = dispatch("POST", "/api/projects/tests/list", {"path": path})
        by_path = {t["path"]: t for t in body["tests"]}
        assert list(by_path) == ["tests/contact-form.json", "tests/gone.json", "tests/broken.json"]

        ok = by_path["tests/contact-form.json"]
        assert ok["name"] == "contact form"
        assert ok["steps"] == 4
        assert ok["captures"] == ["filled", "after"]
        assert ok["error"] is None
        assert ok["abs_path"] == str(tmp_path / "tests" / "contact-form.json")

        assert "not found" in by_path["tests/gone.json"]["error"]
        assert by_path["tests/broken.json"]["error"].startswith("invalid test:")

    def test_requires_path(self) -> None:
        with pytest.raises(RouteError) as excinfo:
            dispatch("POST", "/api/projects/tests/list", {})
        assert excinfo.value.status == 400


class TestServeProcess:
    def test_serve_advertises_then_cleans_up_on_sigterm(self, tmp_path: Path) -> None:
        discovery = tmp_path / "engine.json"
        env = os.environ | {"FUZZMARK_ENGINE_TOKEN": TOKEN}
        proc = subprocess.Popen(
            [
                sys.executable,
                "-m",
                "fuzzmark",
                "serve",
                "--port",
                "0",
                "--discovery-file",
                str(discovery),
                "--log-file",
                str(tmp_path / "engine.log"),
            ],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            deadline = time.time() + 15
            info = None
            while time.time() < deadline and info is None:
                info = read_discovery(discovery)
                time.sleep(0.05)
            assert info is not None, "serve never wrote the discovery file"
            assert info.pid == proc.pid
            assert info.token == TOKEN
            assert info.port > 0

            assert _status_of(f"{info.url}/api/jobs") == 401
            status, _ = _request(f"{info.url}/api/jobs", token=info.token)
            assert status == 200

            proc.send_signal(signal.SIGTERM)
            proc.wait(timeout=10)
            assert not discovery.exists()
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
