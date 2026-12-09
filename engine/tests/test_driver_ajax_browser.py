"""Browser tests for the runner's post-action wait on background fetch/XHR.

Served over the stdlib HTTP fixture because fetch() does not work on file://.
Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import threading
import time
from pathlib import Path

import cv2
import pytest

from fuzzmark.driver import (
    CAPTURE,
    INTERACT,
    SUBMIT,
    VISIT,
    FlowStep,
    Test,
    run_flow,
)
from fuzzmark.driver import runner as runner_mod
from fuzzmark.jobs import JobCancelled

pytestmark = pytest.mark.browser

GRAY = (128, 128, 128)
PENDING = (255, 140, 0)
DONE = (0, 160, 0)
LOCAL = (0, 0, 200)


def _status_rgb(path: str) -> tuple[int, int, int]:
    img = cv2.imread(path)
    assert img is not None, f"unreadable screenshot: {path}"
    b, g, r = (int(v) for v in img[100, 200])
    return (r, g, b)


def _click(kind: str, selector: str) -> FlowStep:
    if kind == SUBMIT:
        return FlowStep(kind=SUBMIT, selector=selector)
    return FlowStep(kind=INTERACT, selector=selector, action="click")


def _step_duration(events: list[tuple[float, dict]], index: int) -> float:
    started = next(
        t for t, e in events if e["event"] == "step_started" and e["index"] == index
    )
    finished = next(
        t for t, e in events if e["event"] == "step_finished" and e["index"] == index
    )
    return finished - started


@pytest.mark.parametrize("kind", [INTERACT, SUBMIT])
def test_capture_after_click_shows_the_finished_fetch_state(
    tmp_path: Path, fixture_http_url: str, kind: str
) -> None:
    flow = Test(
        name="ajax-submit",
        flow=[
            FlowStep(kind=VISIT, url=f"{fixture_http_url}/ajax-form.html"),
            FlowStep(kind=CAPTURE, name="before"),
            _click(kind, "#send"),
            FlowStep(kind=CAPTURE, name="after"),
        ],
    )
    result = run_flow(flow, tmp_path / "captures")
    before, after = result.captures

    assert _status_rgb(before.screenshot_path) == GRAY
    assert _status_rgb(after.screenshot_path) == DONE


def test_click_without_a_request_does_not_wait_on_background_traffic(
    tmp_path: Path, fixture_http_url: str
) -> None:
    """A long-poll opened before the click must not hold up a no-request click."""
    flow = Test(
        name="local-click",
        flow=[
            FlowStep(kind=VISIT, url=f"{fixture_http_url}/ajax-form.html?longpoll=20000"),
            FlowStep(kind=INTERACT, selector="#local", action="click"),
            FlowStep(kind=CAPTURE, name="after"),
        ],
    )
    events: list[tuple[float, dict]] = []
    result = run_flow(
        flow,
        tmp_path / "captures",
        on_event=lambda e: events.append((time.monotonic(), e)),
    )

    assert _step_duration(events, 1) < 0.8
    assert _status_rgb(result.captures[0].screenshot_path) == LOCAL


def test_wait_is_bounded_when_the_request_never_finishes_in_time(
    tmp_path: Path, fixture_http_url: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(runner_mod, "_ACTION_REQUEST_TIMEOUT_MS", 1000)
    flow = Test(
        name="bounded",
        flow=[
            FlowStep(kind=VISIT, url=f"{fixture_http_url}/ajax-form.html?delay=6000"),
            FlowStep(kind=INTERACT, selector="#send", action="click"),
            FlowStep(kind=CAPTURE, name="after"),
        ],
    )
    events: list[tuple[float, dict]] = []
    result = run_flow(
        flow,
        tmp_path / "captures",
        on_event=lambda e: events.append((time.monotonic(), e)),
    )

    assert 0.95 <= _step_duration(events, 1) < 2.0
    assert _status_rgb(result.captures[0].screenshot_path) == PENDING


def test_cancel_interrupts_the_post_click_wait(
    tmp_path: Path, fixture_http_url: str
) -> None:
    flow = Test(
        name="abort-ajax",
        flow=[
            FlowStep(kind=VISIT, url=f"{fixture_http_url}/ajax-form.html?delay=8000"),
            FlowStep(kind=INTERACT, selector="#send", action="click"),
            FlowStep(kind=CAPTURE, name="should-not-run"),
        ],
    )
    cancel = threading.Event()
    click_started: list[float] = []

    def _on_event(evt: dict) -> None:
        if evt.get("event") == "step_started" and evt.get("index") == 1:
            click_started.append(time.monotonic())
            threading.Timer(0.5, cancel.set).start()

    with pytest.raises(JobCancelled):
        run_flow(flow, tmp_path / "captures", on_event=_on_event, cancel=cancel)
    assert time.monotonic() - click_started[0] < 3.0
