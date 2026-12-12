"""Browser tests for rate limits carried across contexts: a Honeypot limit one
viewport met is waited out in the next, a limit past the cap or a flood-control
refusal skips the contexts after it, and a flood refusal is never a rejection.

Several viewports stand in for several contexts on one form. Served by the
stdlib HTTP fixture. Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import time
import uuid
from pathlib import Path

import cv2
import pytest

from fuzzmark.driver import (
    CAPTURE,
    FILL,
    SPAM_OVER_CAP,
    SPAM_PASSED_ON_RETRY,
    SPAM_RATE_LIMITED,
    SPAM_WAITED_AHEAD,
    SUBMIT,
    VERDICT_PASS,
    VERDICT_UNDETERMINED,
    VISIT,
    FlowStep,
    SkippedRun,
    Test,
    Viewport,
    run_flow,
)
from fuzzmark.driver import runner as runner_mod
from fuzzmark.driver.outcomes import REASON_RATE_LIMITED, REASON_SPAM_LIMIT

pytestmark = pytest.mark.browser

_VIEWPORTS = (
    Viewport(name="a", width=800, height=600),
    Viewport(name="b", width=800, height=600),
    Viewport(name="c", width=800, height=600),
)


def _honeypot(url: str, count: int) -> Test:
    return Test(
        name="honeypot",
        flow=[
            FlowStep(kind=VISIT, url=url),
            FlowStep(kind=FILL, selector="#name", value="Ada"),
            FlowStep(kind=SUBMIT, selector="#send"),
            FlowStep(kind=CAPTURE, name="after"),
        ],
        viewports=_VIEWPORTS[:count],
    )


def _flood(base: str, limit: int, count: int) -> Test:
    url = f"{base}/flood-form.html?key={uuid.uuid4().hex}&limit={limit}"
    return Test(
        name="flood",
        flow=[
            FlowStep(kind=VISIT, url=url),
            FlowStep(kind=FILL, selector="#email", value="ada@example.com", expect="accepted"),
            FlowStep(kind=SUBMIT, selector="#send"),
            FlowStep(kind=CAPTURE, name="after"),
        ],
        viewports=_VIEWPORTS[:count],
    )


_SENT = (0, 160, 0)


def _status_rgb(path: str) -> tuple[int, int, int]:
    img = cv2.imread(path)
    assert img is not None, f"unreadable screenshot: {path}"
    b, g, r = (int(v) for v in img[100, 200])
    return (r, g, b)


def test_a_later_context_waits_out_the_limit_instead_of_failing(
    tmp_path: Path, fixture_http_url: str
) -> None:
    events: list[tuple[float, dict]] = []
    result = run_flow(
        _honeypot(f"{fixture_http_url}/honeypot-form.html?wait=2", 2),
        tmp_path / "captures",
        on_event=lambda e: events.append((time.monotonic(), e)),
    )

    assert [(c.viewport, c.outcome, c.wait_seconds) for c in result.spam_checks] == [
        ("a", SPAM_PASSED_ON_RETRY, 2),
        ("b", SPAM_WAITED_AHEAD, 2),
    ]
    assert result.skipped_runs == []
    live = [e["outcome"] for _, e in events if e["event"] == "spam_check" and e["viewport"] == "b"]
    assert live == ["waiting_ahead", SPAM_WAITED_AHEAD]
    assert [_status_rgb(c.screenshot_path) for c in result.captures] == [_SENT, _SENT]


def test_no_limit_met_means_no_wait(tmp_path: Path, fixture_http_url: str) -> None:
    result = run_flow(
        _honeypot(f"{fixture_http_url}/honeypot-form.html?wait=0", 2), tmp_path / "captures"
    )
    assert result.spam_checks == []
    assert len(result.captures) == 2


def test_a_limit_over_the_cap_skips_the_later_contexts(
    tmp_path: Path, fixture_http_url: str, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(runner_mod, "_SPAM_RETRY_MAX_S", 1)
    events: list[dict] = []
    result = run_flow(
        _honeypot(f"{fixture_http_url}/honeypot-form.html?wait=5", 3),
        tmp_path / "captures",
        on_event=events.append,
    )

    assert [(c.viewport, c.outcome) for c in result.spam_checks] == [("a", SPAM_OVER_CAP)]
    assert result.skipped_runs == [
        SkippedRun(step_index=2, reason=REASON_SPAM_LIMIT, viewport="b"),
        SkippedRun(step_index=2, reason=REASON_SPAM_LIMIT, viewport="c"),
    ]
    assert [c.viewport for c in result.captures] == ["a"]
    assert [(e["viewport"], e["reason"]) for e in events if e["event"] == "run_skipped"] == [
        ("b", REASON_SPAM_LIMIT), ("c", REASON_SPAM_LIMIT),
    ]


def test_a_flood_refusal_is_undetermined_and_skips_what_follows(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = run_flow(_flood(fixture_http_url, limit=1, count=3), tmp_path / "captures")

    assert [(o.viewport, o.verdict, o.reason) for o in result.outcomes] == [
        ("a", VERDICT_PASS, None),
        ("b", VERDICT_UNDETERMINED, REASON_RATE_LIMITED),
    ]
    assert [(c.viewport, c.source, c.outcome) for c in result.spam_checks] == [
        ("b", "drupal-contact-flood", SPAM_RATE_LIMITED),
    ]
    assert result.skipped_runs == [
        SkippedRun(step_index=2, reason=REASON_RATE_LIMITED, viewport="c"),
    ]
    assert result.findings == []


def test_under_the_flood_limit_every_context_runs(tmp_path: Path, fixture_http_url: str) -> None:
    result = run_flow(_flood(fixture_http_url, limit=5, count=3), tmp_path / "captures")
    assert [o.verdict for o in result.outcomes] == [VERDICT_PASS] * 3
    assert result.spam_checks == [] and result.skipped_runs == []
