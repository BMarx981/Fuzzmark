"""The record job: `POST /api/jobs/record` opens a recording window for a
project, streams each step and note as it is recorded, and finishes with
the steps when the user is done or closes the window. The window itself is
replaced by a fake here; `test_record_browser.py` drives a real one."""

from __future__ import annotations

import inspect
import threading
from pathlib import Path

import pytest

from fuzzmark.agent import tools as agent_tools
from fuzzmark.driver.record import RecordResult
from fuzzmark.jobs import JobCancelled, get_job
from fuzzmark.server import routes as server_routes
from fuzzmark.server.routes import RouteError, dispatch

BASE = "http://shop.test/"
STEP = {"kind": "interact", "selector": "a.posts", "action": "click"}


@pytest.fixture
def project(tmp_path: Path) -> str:
    path = str(tmp_path / "project.json")
    dispatch("POST", "/api/projects/init", {"path": path, "name": "shop", "base_url": BASE})
    return path


class FakeWindow:
    """Stands in for `record`: emits what a recording would, then ends as told."""

    def __init__(self, end: str = "done") -> None:
        self.end = end
        self.calls: list[dict] = []
        self.opened = threading.Event()
        self.release = threading.Event()

    def __call__(self, config, url, *, steps, done, cancel, on_event, **_kw) -> RecordResult:
        self.calls.append({"config": config, "url": url, "steps": steps})
        on_event({"event": "recording_started", "url": url, "replayed": [], "failed_at": None})
        on_event({"event": "step_recorded", "index": 0, "step": STEP, "target": "Posts"})
        on_event({"event": "recording_note", "after": 0, "reason": "reload", "message": "A reload isn't a step."})
        self.opened.set()
        if self.end == "done":
            assert done.wait(5), "the job was never told the user is done"
        elif self.end == "cancel":
            assert cancel.wait(5), "the job was never cancelled"
            raise JobCancelled()
        else:
            assert self.release.wait(5)
        return RecordResult(
            steps=[STEP],
            entries=[{"step": STEP, "target": "Posts"}],
            replayed=[],
            failed_at=None,
            stopped=self.end,
            notes=[{"after": 0, "reason": "reload", "message": "A reload isn't a step."}],
        )


def _wait(handle: dict) -> dict:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


def _start(project: str, monkeypatch, window: FakeWindow, **payload) -> dict:
    monkeypatch.setattr(server_routes, "_record", window)
    body = {"path": project, "url": f"{BASE}posts", **payload}
    handle = dispatch("POST", "/api/jobs/record", body)
    assert window.opened.wait(5)
    return handle


def test_steps_and_notes_stream_as_they_happen_and_done_finishes(project, monkeypatch) -> None:
    window = FakeWindow()
    handle = _start(project, monkeypatch, window)
    job = get_job(handle["job_id"])
    assert handle["kind"] == "record"
    assert job.state == "running", "the job waits for the user"
    names = [e["event"] for e in job.events]
    assert names == ["job_started", "recording_opening", "recording_started", "step_recorded", "recording_note"]
    assert job.events[1] == {"event": "recording_opening", "url": f"{BASE}posts", "replaying": 1}
    assert job.events[3]["step"] == STEP

    assert dispatch("POST", f"/api/jobs/{job.id}/done", {}) == {"ok": True, "job_id": job.id}
    snap = _wait(handle)
    assert snap["state"] == "finished"
    assert snap["label"] == f"{BASE}posts"
    assert snap["result"]["start_url"] == f"{BASE}posts"
    assert snap["result"]["steps"] == [STEP]
    assert snap["result"]["stopped"] == "done"
    assert snap["result"]["notes"][0]["reason"] == "reload"


def test_the_window_is_headed_at_the_projects_viewport_and_guard(project, monkeypatch) -> None:
    window = FakeWindow()
    handle = _start(project, monkeypatch, window)
    dispatch("POST", f"/api/jobs/{handle['job_id']}/done", {})
    _wait(handle)
    config = window.calls[0]["config"]
    assert config.headless is False, "a person browses in this window"
    assert config.base_url == BASE
    assert config.viewport == (1280, 800)
    assert config.guard.blocks_submit(BASE) is False
    assert window.calls[0]["steps"] == [{"kind": "visit", "url": f"{BASE}posts"}]


def test_the_journey_so_far_is_replayed_from_its_visit(project, monkeypatch) -> None:
    steps = [
        {"kind": "visit", "url": BASE},
        {"kind": "capture", "name": "home"},
        STEP,
    ]
    window = FakeWindow()
    handle = _start(project, monkeypatch, window, steps=steps, url=None)
    dispatch("POST", f"/api/jobs/{handle['job_id']}/done", {})
    snap = _wait(handle)
    assert window.calls[0]["url"] == BASE
    assert window.calls[0]["steps"] == steps
    assert snap["result"]["start_url"] == BASE


def test_closing_the_window_finishes_with_what_was_recorded(project, monkeypatch) -> None:
    window = FakeWindow(end="closed")
    handle = _start(project, monkeypatch, window)
    window.release.set()
    snap = _wait(handle)
    assert snap["state"] == "finished"
    assert snap["result"]["stopped"] == "closed"
    assert snap["result"]["steps"] == [STEP]


def test_cancelling_discards_the_steps(project, monkeypatch) -> None:
    window = FakeWindow(end="cancel")
    handle = _start(project, monkeypatch, window)
    dispatch("POST", f"/api/jobs/{handle['job_id']}/cancel", {})
    snap = _wait(handle)
    assert snap["state"] == "cancelled"
    assert "result" not in snap
    assert get_job(handle["job_id"]).events[-1] == {"event": "cancelled"}


def test_a_project_has_one_recording_at_a_time(project, tmp_path: Path, monkeypatch) -> None:
    window = FakeWindow()
    first = _start(project, monkeypatch, window)
    with pytest.raises(RouteError) as exc:
        dispatch("POST", "/api/jobs/record", {"path": project, "url": BASE})
    assert exc.value.status == 409
    assert first["job_id"] in exc.value.message

    other = str(tmp_path / "other" / "project.json")
    dispatch("POST", "/api/projects/init", {"path": other, "name": "other", "base_url": BASE})
    second = FakeWindow()
    monkeypatch.setattr(server_routes, "_record", second)
    other_handle = dispatch("POST", "/api/jobs/record", {"path": other, "url": BASE})
    assert second.opened.wait(5), "another project records alongside"

    dispatch("POST", f"/api/jobs/{first['job_id']}/done", {})
    dispatch("POST", f"/api/jobs/{other_handle['job_id']}/done", {})
    _wait(first)
    _wait(other_handle)
    again = FakeWindow()
    handle = _start(project, monkeypatch, again)
    dispatch("POST", f"/api/jobs/{handle['job_id']}/done", {})
    assert _wait(handle)["state"] == "finished", "a finished recording frees the project"


@pytest.mark.parametrize(
    ("payload", "status"),
    [
        ({}, 400),
        ({"url": "http://elsewhere.test/"}, 400),
        ({"steps": []}, 400),
        ({"steps": [STEP]}, 400),
        ({"steps": [{"kind": "visit", "url": BASE}, {"kind": "submit_suggestion"}]}, 400),
        ({"url": BASE, "origin": "agent"}, 403),
        ({"url": BASE, "origin": "robot"}, 400),
    ],
)
def test_refusals(project, monkeypatch, payload, status) -> None:
    window = FakeWindow()
    monkeypatch.setattr(server_routes, "_record", window)
    with pytest.raises(RouteError) as exc:
        dispatch("POST", "/api/jobs/record", {"path": project, **payload})
    assert exc.value.status == status
    assert window.calls == [], "nothing opens"


def test_the_mcp_tools_never_open_a_recording() -> None:
    assert "/api/jobs/record" not in inspect.getsource(agent_tools)
