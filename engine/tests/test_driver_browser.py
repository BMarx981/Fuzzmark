"""Browser-driven tests for the driver/flow runner.

Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import threading
import time
from pathlib import Path

import pytest

from fuzzmark.driver import (
    CAPTURE,
    FILL,
    INTERACT,
    SUBMIT,
    VISIT,
    WAIT,
    FlowStep,
    Test,
    Viewport,
    run_flow,
)
from fuzzmark.jobs import JobCancelled

pytestmark = pytest.mark.browser


def _flow_fixture(url: str) -> Test:
    return Test(
        name="fill-and-submit",
        flow=[
            FlowStep(kind=VISIT, url=url),
            FlowStep(kind=CAPTURE, name="before-fill"),
            FlowStep(kind=FILL, selector="#email", value="user@example.com"),
            FlowStep(kind=FILL, selector="input[name='fullname']", value="Ada"),
            FlowStep(kind=FILL, selector="input[name='zip']", value="19711"),
            FlowStep(kind=FILL, selector="input[name='age']", value="30"),
            FlowStep(
                kind=INTERACT,
                selector="#state",
                action="select_option",
                value="DE",
            ),
            FlowStep(kind=FILL, selector="#msg", value="hello"),
            FlowStep(kind=CAPTURE, name="after-fill"),
        ],
    )


def test_run_writes_one_screenshot_per_capture(
    tmp_path: Path, fixture_form_url: str
) -> None:
    out = tmp_path / "captures"
    result = run_flow(_flow_fixture(fixture_form_url), out)

    assert [c.name for c in result.captures] == ["before-fill", "after-fill"]
    for c in result.captures:
        path = Path(c.screenshot_path)
        assert path.exists()
        assert path.stat().st_size > 0
        assert path.parent == out


def test_run_collects_no_errors_on_clean_fixture(
    tmp_path: Path, fixture_form_url: str
) -> None:
    result = run_flow(_flow_fixture(fixture_form_url), tmp_path / "captures")
    assert result.has_errors is False
    assert result.console_errors == []
    assert result.page_errors == []


def test_filled_state_visibly_differs_from_blank_state(
    tmp_path: Path, fixture_form_url: str
) -> None:
    """Fills must change rendered pixels — proves the fill steps actually landed."""
    out = tmp_path / "captures"
    result = run_flow(_flow_fixture(fixture_form_url), out)
    before = next(c for c in result.captures if c.name == "before-fill")
    after = next(c for c in result.captures if c.name == "after-fill")

    assert Path(before.screenshot_path).read_bytes() != Path(after.screenshot_path).read_bytes()


def test_run_returns_test_name(tmp_path: Path, fixture_form_url: str) -> None:
    result = run_flow(_flow_fixture(fixture_form_url), tmp_path / "captures")
    assert result.test_name == "fill-and-submit"


def test_selector_masks_resolve_to_bounding_boxes(
    tmp_path: Path, fixture_form_url: str
) -> None:
    """A `mask_selectors` entry on a capture step becomes a MaskRegion on the artifact."""
    flow = Test(
        name="masked-capture",
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(
                kind=CAPTURE,
                name="snap",
                mask_selectors=("h1", "#email"),
            ),
        ],
    )
    result = run_flow(flow, tmp_path / "captures")
    [art] = result.captures
    sources = [m.source for m in art.masks]
    assert "h1" in sources
    assert "#email" in sources
    for m in art.masks:
        assert m.width > 0 and m.height > 0
        assert m.x >= 0 and m.y >= 0


def test_missing_selector_masks_are_silently_skipped(
    tmp_path: Path, fixture_form_url: str
) -> None:
    flow = Test(
        name="missing-selector",
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(
                kind=CAPTURE,
                name="snap",
                mask_selectors=("#does-not-exist",),
            ),
        ],
    )
    result = run_flow(flow, tmp_path / "captures")
    assert result.captures[0].masks == ()


def test_submit_does_not_raise_on_form_without_handler(
    tmp_path: Path, fixture_form_url: str
) -> None:
    """The fixture form has no action; submit shouldn't hang or error."""
    flow = Test(
        name="submit-only",
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(kind=FILL, selector="#email", value="a@b.c"),
            FlowStep(kind=FILL, selector="input[name='zip']", value="12345"),
            FlowStep(kind=SUBMIT, selector="button[type='submit']"),
            FlowStep(kind=CAPTURE, name="after-submit"),
        ],
    )
    result = run_flow(flow, tmp_path / "captures")
    assert len(result.captures) == 1


def test_viewport_matrix_writes_one_capture_per_viewport(
    tmp_path: Path, fixture_form_url: str
) -> None:
    """A test with two viewports runs the flow twice and tags each capture."""
    flow = Test(
        name="matrix",
        viewports=(
            Viewport(name="desktop", width=1280, height=800),
            Viewport(name="mobile", width=390, height=844),
        ),
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(kind=CAPTURE, name="home"),
        ],
    )
    out = tmp_path / "captures"
    result = run_flow(flow, out)

    by_vp = {(c.viewport, c.name) for c in result.captures}
    assert by_vp == {("desktop", "home"), ("mobile", "home")}
    desktop = next(c for c in result.captures if c.viewport == "desktop")
    mobile = next(c for c in result.captures if c.viewport == "mobile")
    assert Path(desktop.screenshot_path).parent == out / "desktop"
    assert Path(mobile.screenshot_path).parent == out / "mobile"
    # Different viewport widths must yield different pixel content.
    assert (
        Path(desktop.screenshot_path).read_bytes()
        != Path(mobile.screenshot_path).read_bytes()
    )


def test_run_emits_step_and_capture_events(
    tmp_path: Path, fixture_form_url: str
) -> None:
    """The runner emits started → step_started/finished → capture for each step."""
    flow = Test(
        name="emits",
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(kind=CAPTURE, name="home"),
        ],
    )
    events: list[dict] = []
    run_flow(flow, tmp_path / "captures", on_event=events.append)

    kinds = [e["event"] for e in events]
    assert kinds[0] == "started"
    assert events[0]["test_name"] == "emits"
    assert events[0]["total_steps"] == 2
    # Every step has paired started/finished, and the capture step fires a capture event.
    assert kinds.count("step_started") == 2
    assert kinds.count("step_finished") == 2
    capture_events = [e for e in events if e["event"] == "capture"]
    assert [c["name"] for c in capture_events] == ["home"]
    assert Path(capture_events[0]["screenshot_path"]).exists()


def test_run_cancel_between_steps_raises_jobcancelled(
    tmp_path: Path, fixture_form_url: str
) -> None:
    """Setting the cancel event before the next step aborts the run."""
    flow = Test(
        name="abort",
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(kind=CAPTURE, name="should-not-run"),
        ],
    )
    cancel = threading.Event()
    events: list[dict] = []

    def _on_event(evt: dict) -> None:
        events.append(evt)
        # As soon as the visit step finishes, request cancel.
        if evt.get("event") == "step_finished" and evt.get("index") == 0:
            cancel.set()

    with pytest.raises(JobCancelled):
        run_flow(flow, tmp_path / "captures", on_event=_on_event, cancel=cancel)

    # Visit step ran to completion; capture step never started.
    kinds = [e["event"] for e in events]
    assert "step_started" in kinds
    assert kinds.count("step_started") == 1
    assert all(e["event"] != "capture" for e in events)


def test_wait_step_pauses_the_flow(tmp_path: Path, fixture_form_url: str) -> None:
    flow = Test(
        name="wait",
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(kind=WAIT, seconds=1.2),
            FlowStep(kind=CAPTURE, name="after-wait"),
        ],
    )
    events: list[tuple[float, dict]] = []
    run_flow(
        flow,
        tmp_path / "captures",
        on_event=lambda e: events.append((time.monotonic(), e)),
    )
    started = next(t for t, e in events if e["event"] == "step_started" and e["index"] == 1)
    finished = next(t for t, e in events if e["event"] == "step_finished" and e["index"] == 1)
    assert 1.15 <= finished - started < 2.0


def test_cancel_interrupts_a_long_wait(tmp_path: Path, fixture_form_url: str) -> None:
    flow = Test(
        name="abort-wait",
        flow=[
            FlowStep(kind=VISIT, url=fixture_form_url),
            FlowStep(kind=WAIT, seconds=30),
            FlowStep(kind=CAPTURE, name="should-not-run"),
        ],
    )
    cancel = threading.Event()

    def _on_event(evt: dict) -> None:
        if evt.get("event") == "step_started" and evt.get("index") == 1:
            threading.Timer(0.3, cancel.set).start()

    began = time.monotonic()
    with pytest.raises(JobCancelled):
        run_flow(flow, tmp_path / "captures", on_event=_on_event, cancel=cancel)
    assert time.monotonic() - began < 10
