"""Browser tests for honoring Drupal Honeypot's time-limit rejection.

Served by the stdlib HTTP fixture's Honeypot-style form. Skipped unless
`pytest --run-browser` is passed.
"""

from __future__ import annotations

import threading
import time
from pathlib import Path

import cv2
import pytest

from fuzzmark.driver import (
    CAPTURE,
    FILL,
    INTERACT,
    SPAM_OVER_CAP,
    SPAM_PASSED_ON_RETRY,
    SPAM_REJECTED_AGAIN,
    SUBMIT,
    VISIT,
    FlowStep,
    SpamCheck,
    Test,
    run_flow,
)
from fuzzmark.driver import runner as runner_mod
from fuzzmark.jobs import JobCancelled

pytestmark = pytest.mark.browser

REJECTED = (200, 0, 0)
SENT = (0, 160, 0)


def _status_rgb(path: str) -> tuple[int, int, int]:
    img = cv2.imread(path)
    assert img is not None, f"unreadable screenshot: {path}"
    b, g, r = (int(v) for v in img[100, 200])
    return (r, g, b)


def _flow(url: str, kind: str = SUBMIT) -> Test:
    click = (
        FlowStep(kind=SUBMIT, selector="#send")
        if kind == SUBMIT
        else FlowStep(kind=INTERACT, selector="#send", action="click")
    )
    return Test(
        name="honeypot",
        flow=[
            FlowStep(kind=VISIT, url=url),
            FlowStep(kind=FILL, selector="#name", value="Ada"),
            click,
            FlowStep(kind=CAPTURE, name="after"),
        ],
    )


def _step_duration(events: list[tuple[float, dict]], index: int) -> float:
    started = next(
        t for t, e in events if e["event"] == "step_started" and e["index"] == index
    )
    finished = next(
        t for t, e in events if e["event"] == "step_finished" and e["index"] == index
    )
    return finished - started


@pytest.mark.parametrize("kind", [INTERACT, SUBMIT])
def test_rejected_submit_is_retried_after_the_stated_delay(
    tmp_path: Path, fixture_http_url: str, kind: str
) -> None:
    events: list[tuple[float, dict]] = []
    result = run_flow(
        _flow(f"{fixture_http_url}/honeypot-form.html?wait=2", kind),
        tmp_path / "captures",
        on_event=lambda e: events.append((time.monotonic(), e)),
    )

    assert _status_rgb(result.captures[0].screenshot_path) == SENT
    assert result.spam_checks == [
        SpamCheck(
            step_index=2,
            selector="#send",
            source="honeypot",
            wait_seconds=2,
            outcome=SPAM_PASSED_ON_RETRY,
        )
    ]
    outcomes = [e["outcome"] for _, e in events if e["event"] == "spam_check"]
    assert outcomes == ["retrying", SPAM_PASSED_ON_RETRY]
    assert 3.0 <= _step_duration(events, 2) < 6.0
    assert result.to_dict()["spam_checks"][0]["outcome"] == SPAM_PASSED_ON_RETRY


def test_submit_that_passes_records_no_spam_check(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = run_flow(
        _flow(f"{fixture_http_url}/honeypot-form.html?wait=0"), tmp_path / "captures"
    )

    assert _status_rgb(result.captures[0].screenshot_path) == SENT
    assert result.spam_checks == []


def test_second_rejection_is_recorded_and_not_retried_again(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = run_flow(
        _flow(f"{fixture_http_url}/honeypot-form.html?wait=1&always=1"),
        tmp_path / "captures",
    )

    assert _status_rgb(result.captures[0].screenshot_path) == REJECTED
    assert [c.outcome for c in result.spam_checks] == [SPAM_REJECTED_AGAIN]


def test_delay_over_the_cap_is_recorded_without_a_retry(
    tmp_path: Path, fixture_http_url: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(runner_mod, "_SPAM_RETRY_MAX_S", 1)
    events: list[tuple[float, dict]] = []
    result = run_flow(
        _flow(f"{fixture_http_url}/honeypot-form.html?wait=5"),
        tmp_path / "captures",
        on_event=lambda e: events.append((time.monotonic(), e)),
    )

    assert _status_rgb(result.captures[0].screenshot_path) == REJECTED
    assert [(c.wait_seconds, c.outcome) for c in result.spam_checks] == [
        (5, SPAM_OVER_CAP)
    ]
    assert _step_duration(events, 2) < 2.0


def test_cancel_interrupts_the_spam_wait(
    tmp_path: Path, fixture_http_url: str
) -> None:
    cancel = threading.Event()
    retry_started: list[float] = []

    def _on_event(evt: dict) -> None:
        if evt.get("event") == "spam_check" and evt.get("outcome") == "retrying":
            retry_started.append(time.monotonic())
            threading.Timer(0.3, cancel.set).start()

    with pytest.raises(JobCancelled):
        run_flow(
            _flow(f"{fixture_http_url}/honeypot-form.html?wait=8"),
            tmp_path / "captures",
            on_event=_on_event,
            cancel=cancel,
        )
    assert retry_started
    assert time.monotonic() - retry_started[0] < 2.0
