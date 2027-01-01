"""A test's last results stay whole until another run of it finishes.

Each run keeps its pictures in a folder of its own, so a run that is
cancelled, fails, or is still going never changes the pictures the saved
result names, which are the ones a user reviews and approves.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

from fuzzmark.driver import CaptureArtifact, RunResult
from fuzzmark.jobs import TERMINAL_STATES, JobCancelled, get_job
from fuzzmark.server import review_state
from fuzzmark.server import routes as server_routes
from fuzzmark.server.routes import RouteError, dispatch

TEST = "tests/smoke.json"


@pytest.fixture(autouse=True)
def _forget() -> None:
    review_state.clear()


def _wait(job_id: str, timeout: float = 30.0):
    job = get_job(job_id)
    deadline = time.time() + timeout
    while job.state not in TERMINAL_STATES:
        assert time.time() < deadline, f"job still {job.state}"
        time.sleep(0.005)
    return job


class _Run:
    """One run `_Flow` plays: what it writes, and how it ends."""

    def __init__(self, content: bytes, *, ends: str = "finished", names=("home", "after")) -> None:
        self.content = content
        self.ends = ends
        self.names = names
        self.wrote_first = threading.Event()
        self.go_on = threading.Event()
        self.go_on.set()


class _Flow:
    """Stands in for `run_flow`: writes a picture, then ends as the run says."""

    def __init__(self) -> None:
        self.runs: list[_Run] = []

    def __call__(self, test, output_dir, **_kwargs) -> RunResult:
        run = self.runs.pop(0)
        captures = []
        for i, name in enumerate(run.names):
            shot = Path(output_dir) / f"{name}.png"
            shot.parent.mkdir(parents=True, exist_ok=True)
            shot.write_bytes(run.content)
            captures.append(CaptureArtifact(name=name, step_index=i, screenshot_path=str(shot)))
            if i == 0:
                run.wrote_first.set()
                assert run.go_on.wait(10)
                if run.ends == "cancelled":
                    raise JobCancelled()
                if run.ends == "error":
                    raise RuntimeError("the browser closed")
        return RunResult(test_name=test.name, captures=captures)


class _Site:
    def __init__(self, root: Path, flow: _Flow) -> None:
        self.root = root
        self.flow = flow
        self.path = str(root / "project.json")
        self.run_dir = root / "runs" / "smoke"
        (root / "tests").mkdir()
        (root / TEST).write_text(json.dumps({"name": "smoke", "flow": [
            {"kind": "visit", "url": "http://localhost/"},
            {"kind": "capture", "name": "home"},
            {"kind": "capture", "name": "after"},
        ]}), encoding="utf-8")
        Path(self.path).write_text(json.dumps(
            {"name": "demo", "base_url": "http://localhost/", "baselines": "baselines"}
        ), encoding="utf-8")

    def start(self, run: _Run):
        self.flow.runs.append(run)
        job = dispatch("POST", "/api/jobs/run", {"path": self.path, "test": TEST})["job_id"]
        assert run.wrote_first.wait(10)
        return job

    def run(self, content: bytes, **kwargs):
        return _wait(self.start(_Run(content, **kwargs)))

    def last(self) -> dict:
        return dispatch("POST", "/api/projects/tests/last-run", {"path": self.path, "test": TEST})

    def pictures(self, result: dict | None = None) -> dict[str, bytes]:
        result = result or self.last()["result"]
        return {c["name"]: Path(c["screenshot_path"]).read_bytes() for c in result["captures"]}

    def folders(self) -> list[Path]:
        return sorted(p for p in self.run_dir.iterdir() if p.is_dir())


@pytest.fixture
def site(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> _Site:
    flow = _Flow()
    monkeypatch.setattr(server_routes, "_run_flow", flow)
    return _Site(tmp_path, flow)


@pytest.mark.parametrize("ends", ["cancelled", "error"])
def test_a_run_that_does_not_finish_leaves_the_last_results(site: _Site, ends: str) -> None:
    site.run(b"old")
    before = site.last()
    job = site.run(b"new", ends=ends)
    assert job.state == ends
    assert site.last() == before
    assert site.pictures() == {"home": b"old", "after": b"old"}

    dispatch("POST", "/api/projects/baselines/approve", {"path": site.path, "test": TEST})
    assert (site.root / "baselines" / "home.png").read_bytes() == b"old"


def test_a_run_that_is_going_leaves_the_last_results(site: _Site) -> None:
    site.run(b"old")
    going = _Run(b"new")
    going.go_on.clear()
    job = site.start(going)
    assert site.pictures() == {"home": b"old", "after": b"old"}
    going.go_on.set()
    _wait(job)
    assert site.pictures() == {"home": b"new", "after": b"new"}


def test_a_finished_run_replaces_the_last_one_and_its_pictures(site: _Site) -> None:
    first = site.run(b"old").result
    second = site.run(b"new").result
    assert second["run_dir"] == first["run_dir"] == str(site.run_dir.resolve())
    assert site.last()["result"] == json.loads(json.dumps(second["result"]))
    assert len(site.folders()) == 1
    assert not any(Path(c["screenshot_path"]).exists() for c in first["result"]["captures"])


def test_a_cancelled_run_keeps_its_pictures_until_the_next_run(site: _Site) -> None:
    site.run(b"old")
    site.run(b"cancelled", ends="cancelled")
    assert sorted(f.joinpath("home.png").read_bytes() for f in site.folders()) == [
        b"cancelled", b"old"]
    going = _Run(b"new")
    going.go_on.clear()
    job = site.start(going)
    assert sorted(f.joinpath("home.png").read_bytes() for f in site.folders()) == [b"new", b"old"]
    going.go_on.set()
    _wait(job)
    assert len(site.folders()) == 1


def test_two_runs_at_once_keep_to_their_own_pictures(site: _Site) -> None:
    slow, fast = _Run(b"slow"), _Run(b"fast")
    slow.go_on.clear()
    slow_job = site.start(slow)
    _wait(site.start(fast))
    assert site.pictures() == {"home": b"fast", "after": b"fast"}
    slow.go_on.set()
    _wait(slow_job)
    assert site.pictures() == {"home": b"slow", "after": b"slow"}
    assert len(site.folders()) == 1


def test_what_a_dead_engine_left_goes_and_a_live_one_s_stays(site: _Site) -> None:
    dead = subprocess.Popen([sys.executable, "-c", ""])
    dead.wait()
    left = site.run_dir / f"run-{dead.pid}-abc123"
    live = site.run_dir / f"run-{os.getppid()}-abc123"
    own_folder = site.run_dir / "notes"
    for folder in (left, live, own_folder):
        folder.mkdir(parents=True)
        (folder / "home.png").write_bytes(b"x")
    site.run(b"new")
    assert not left.exists()
    assert live.exists() and own_folder.exists()


def test_results_from_before_runs_had_folders_still_load(site: _Site) -> None:
    site.run_dir.joinpath("phone").mkdir(parents=True)
    captures = []
    for name in ("home", "phone/home"):
        shot = site.run_dir / f"{name}.png"
        shot.write_bytes(b"old")
        captures.append({"name": "home", "step_index": 1, "screenshot_path": str(shot)})
    outside = site.root / "elsewhere.png"
    outside.write_bytes(b"mine")
    captures.append({"name": "mine", "step_index": 2, "screenshot_path": str(outside)})
    mine = site.run_dir / "mine.png"
    mine.write_bytes(b"mine")
    (site.run_dir / "result.json").write_text(
        json.dumps({"test_name": "smoke", "captures": captures}), encoding="utf-8")
    assert site.pictures()["home"] == b"old"

    site.run(b"cancelled", ends="cancelled")
    assert site.pictures()["home"] == b"old"
    site.run(b"new")
    assert site.pictures() == {"home": b"new", "after": b"new"}
    assert not (site.run_dir / "home.png").exists() and not (site.run_dir / "phone").exists()
    assert outside.exists() and mine.exists()


def test_a_result_that_cannot_be_read_keeps_every_picture(site: _Site) -> None:
    site.run(b"old")
    (site.run_dir / "result.json").write_text("{", encoding="utf-8")
    site.run(b"cancelled", ends="cancelled")
    site.run(b"cancelled", ends="cancelled")
    assert len(site.folders()) == 3


def test_results_a_newer_run_replaced_are_not_approved_or_compared(site: _Site) -> None:
    shown = site.run(b"old").result["result"]
    site.run(b"new")
    for route in ("/api/projects/baselines/approve", "/api/projects/tests/report"):
        with pytest.raises(RouteError, match="pictures of this run are gone") as refused:
            dispatch("POST", route, {"path": site.path, "result": shown})
        assert refused.value.status == 409
    assert not (site.root / "baselines").exists()


def test_only_the_captures_asked_for_need_their_pictures(site: _Site) -> None:
    shown = site.run(b"old").result["result"]
    Path(shown["captures"][1]["screenshot_path"]).unlink()
    body = {"path": site.path, "result": shown, "captures": ["home"]}
    out = dispatch("POST", "/api/projects/baselines/approve", body)
    assert [w["capture_name"] for w in out["written"]] == ["home"]


@pytest.mark.browser
def test_cancelling_in_the_browser_leaves_the_last_pictures(tmp_path: Path) -> None:
    page = tmp_path / "page.html"
    page.write_text("<body style='background:#fff'><h1>Before</h1></body>", encoding="utf-8")
    (tmp_path / "tests").mkdir()
    (tmp_path / TEST).write_text(json.dumps({"name": "smoke", "flow": [
        {"kind": "visit", "url": page.as_uri()},
        {"kind": "capture", "name": "home"},
        {"kind": "wait", "seconds": 1.5},
        {"kind": "capture", "name": "after"},
    ]}), encoding="utf-8")
    path = str(tmp_path / "project.json")
    Path(path).write_text(
        json.dumps({"name": "demo", "base_url": page.as_uri()}), encoding="utf-8")

    def start():
        body = {"path": path, "test": TEST}
        return get_job(dispatch("POST", "/api/jobs/run", body)["job_id"])

    first = start()
    _wait(first.id)
    assert first.state == "finished", first.error
    saved = tmp_path / "runs" / "smoke" / "result.json"
    shots = [Path(c["screenshot_path"]) for c in first.result["result"]["captures"]]
    before = [saved.read_bytes(), *(s.read_bytes() for s in shots)]

    page.write_text("<body style='background:#000'><h1>After</h1></body>", encoding="utf-8")
    second = start()
    deadline = time.time() + 30
    while not any(e.get("event") == "capture" for e in list(second.events)):
        assert time.time() < deadline and second.state not in TERMINAL_STATES
        time.sleep(0.01)
    dispatch("POST", f"/api/jobs/{second.id}/cancel", {})
    _wait(second.id)
    assert second.state == "cancelled"
    assert [saved.read_bytes(), *(s.read_bytes() for s in shots)] == before
