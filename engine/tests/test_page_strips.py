"""The page strip, capture URLs in results, and what a stop does to the gate
(spec §11, item 17, step 4). No browser."""

from __future__ import annotations

from pathlib import Path

import cv2
import numpy as np
import pytest

from fuzzmark import check as check_module
from fuzzmark.check import check_test
from fuzzmark.driver import (
    VARIANT_RAN,
    VARIANT_STOPPED,
    CaptureArtifact,
    RunResult,
    StopRecord,
    VariantRun,
    parse_test,
)
from fuzzmark.report.strip import page_strips

SITE = "http://site.test"


def _capture(name: str, step: int, url: str | None, **tags) -> dict:
    return {"name": name, "step_index": step, "screenshot_path": f"/run/{name}.png", "url": url, **tags}


def _entry(name: str, verdict: str, **tags) -> dict:
    return {"name": name, "verdict": verdict, "capture_path": f"/report/{name}.png", **tags}


def test_a_flow_on_one_page_gets_no_strip() -> None:
    captures = [_capture("a", 1, f"{SITE}/x"), _capture("b", 3, f"{SITE}/x#done")]
    assert page_strips(captures, [], []) == []
    assert page_strips([_capture("a", 1, None), _capture("b", 3, None)], [], []) == []


def test_a_flow_across_pages_gets_its_captures_in_step_order_with_verdicts() -> None:
    captures = [
        _capture("post", 6, f"{SITE}/blog/a"),
        _capture("home", 1, f"{SITE}/"),
        _capture("home", 1, f"{SITE}/", variant="v1"),
        _capture("v1-only", 2, f"{SITE}/other", variant="v1"),
    ]
    entries = [_entry("home", "pass"), _entry("post", "content-change"), _entry("home", "layout-break", variant="v1")]
    [strip] = page_strips(captures, entries, [])
    assert strip["viewport"] is None
    assert strip["items"] == [
        {"kind": "capture", "name": "home", "step_index": 1, "url": f"{SITE}/",
         "verdict": "pass", "capture_path": "/report/home.png"},
        {"kind": "capture", "name": "post", "step_index": 6, "url": f"{SITE}/blog/a",
         "verdict": "content-change", "capture_path": "/report/post.png"},
    ]


def test_each_viewport_gets_its_own_strip_and_a_stop_ends_one() -> None:
    captures = [
        _capture("home", 1, f"{SITE}/", viewport="desktop"),
        _capture("list", 3, f"{SITE}/blog", viewport="desktop"),
        _capture("home", 1, f"{SITE}/", viewport="phone"),
    ]
    stops = [
        {"step_index": 2, "reason": "nothing on the page matches #menu", "url": f"{SITE}/",
         "screenshot_path": "/report/stop.png", "viewport": "phone"},
        {"step_index": 4, "reason": "x", "url": f"{SITE}/", "viewport": "desktop", "variant": "v1"},
    ]
    strips = page_strips(captures, [_entry("home", "pass", viewport="phone")], stops)
    assert [s["viewport"] for s in strips] == ["desktop", "phone"]
    assert [i["kind"] for i in strips[0]["items"]] == ["capture", "capture"]
    assert strips[1]["items"] == [
        {"kind": "capture", "name": "home", "step_index": 1, "url": f"{SITE}/",
         "verdict": "pass", "capture_path": "/report/home.png"},
        {"kind": "stop", "step_index": 2, "reason": "nothing on the page matches #menu",
         "url": f"{SITE}/", "screenshot_path": "/report/stop.png"},
    ]


def test_a_result_writes_capture_urls_only_across_pages_or_after_a_stop() -> None:
    one_page = RunResult(
        test_name="t",
        captures=[
            CaptureArtifact("a", 1, "/a.png", url=f"{SITE}/x"),
            CaptureArtifact("b", 2, "/b.png", url=f"{SITE}/x#y"),
        ],
    )
    out = one_page.to_dict()
    assert all("url" not in c for c in out["captures"])
    assert "stops" not in out
    assert not one_page.crosses_pages

    variant_only = RunResult(
        test_name="t",
        captures=[
            CaptureArtifact("a", 1, "/a.png", url=f"{SITE}/x"),
            CaptureArtifact("a", 1, "/v/a.png", url=f"{SITE}/x", variant="v"),
        ],
    )
    assert not variant_only.crosses_pages

    across = RunResult(
        test_name="t",
        captures=[
            CaptureArtifact("a", 1, "/a.png", url=f"{SITE}/x"),
            CaptureArtifact("b", 3, "/b.png", url=f"{SITE}/y"),
        ],
    )
    assert [c["url"] for c in across.to_dict()["captures"]] == [f"{SITE}/x", f"{SITE}/y"]

    stopped = RunResult(
        test_name="t",
        captures=[CaptureArtifact("a", 1, "/a.png", url=f"{SITE}/x")],
        stops=[StopRecord(2, "nothing on the page matches #go", f"{SITE}/x", "/s.png")],
    )
    out = stopped.to_dict()
    assert out["captures"][0]["url"] == f"{SITE}/x"
    assert out["stops"] == [
        {"step_index": 2, "reason": "nothing on the page matches #go", "url": f"{SITE}/x",
         "screenshot_path": "/s.png", "viewport": None},
    ]
    assert stopped.control_stopped


def test_a_variant_row_writes_its_stop_screenshot_only_when_it_has_one() -> None:
    assert "screenshot" not in VariantRun(id="default", fill={}).to_dict()
    row = VariantRun(id="v", fill={}, status=VARIANT_STOPPED, step_index=3, reason="r", screenshot="/s.png")
    assert row.to_dict()["screenshot"] == "/s.png"


def _png(path: Path) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    cv2.imwrite(str(path), np.full((20, 20, 3), 128, dtype=np.uint8))
    return str(path)


@pytest.mark.parametrize(
    ("stops", "variants", "passed", "stopped"),
    [
        ([], [], True, ()),
        ([StopRecord(2, "r", f"{SITE}/")], [], False, ("step 2 stopped",)),
        ([StopRecord(2, "r", f"{SITE}/", viewport="phone")], [], False, ("step 2 stopped@phone",)),
        (
            [StopRecord(2, "r", f"{SITE}/", variant="v")],
            [VariantRun("default", {}), VariantRun("v", {}, status=VARIANT_STOPPED, step_index=2)],
            True,
            ("step 2 stopped[v]",),
        ),
        (
            [StopRecord(2, "r", f"{SITE}/")],
            [VariantRun("default", {}, status=VARIANT_STOPPED, step_index=2), VariantRun("v", {}, status=VARIANT_RAN)],
            False,
            ("step 2 stopped[default]",),
        ),
    ],
)
def test_a_stopped_control_fails_the_gate_and_a_stopped_variant_does_not(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, stops, variants, passed, stopped
) -> None:
    baselines = tmp_path / "baselines"
    _png(baselines / "home.png")

    def fake_run(test, output_dir, **_):
        shot = _png(Path(output_dir) / "home.png")
        return RunResult(
            test_name=test.name,
            captures=[CaptureArtifact("home", 1, shot)],
            stops=stops,
            variants=variants,
        )

    monkeypatch.setattr(check_module, "_run_flow", fake_run)
    test = parse_test({"name": "t", "flow": [{"kind": "visit", "url": SITE}, {"kind": "capture", "name": "home"}]})
    result = check_test(test, tmp_path / "out", report_dir=tmp_path / "report", baselines_dir=baselines)
    assert result.failing == ()
    assert result.passed is passed
    assert result.stopped == stopped


def test_the_agent_hears_where_the_flow_stopped() -> None:
    from fuzzmark.agent.summaries import report_summary

    stop = {"step_index": 2, "reason": "nothing on the page matches #go", "url": f"{SITE}/x",
            "screenshot_path": "/r/images/stopped-step-2.png"}
    out = report_summary({"report": {"test_name": "t", "entries": [], "stops": [stop]}})
    assert out["stops"] == [{"step_index": 2, "reason": "nothing on the page matches #go", "url": f"{SITE}/x"}]
    assert "could not finish" in out["stop_note"]

    skipped = [{"step_index": 2, "reason": "control-stopped", "variant": "v"}]
    out = report_summary({"report": {"test_name": "t", "entries": [], "stops": [stop], "skipped_runs": skipped}})
    assert "control-stopped" in out["control_stopped_note"]
    assert "skipped_note" not in out

    variant_stop = {**stop, "variant": "v"}
    out = report_summary({"report": {"test_name": "t", "entries": [], "stops": [variant_stop]}})
    assert out["stops"][0]["variant"] == "v"
    assert "stop_note" not in out
