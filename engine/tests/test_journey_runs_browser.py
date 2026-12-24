"""Journey runs: captures across pages carry their URL, and a flow that stops
says where, with a screenshot of the page it stopped on (spec §11, item 17,
step 4). Uses the fixture server's `/journey/` pages."""

from __future__ import annotations

import functools
import json
from pathlib import Path

import pytest

from fuzzmark import check as check_module
from fuzzmark.check import check_test
from fuzzmark.driver import SKIP_CONTROL_STOPPED, parse_test, run_flow
from fuzzmark.report import render_report

pytestmark = pytest.mark.browser

ALPHA = 'a[href="/journey/posts/alpha"]'
TIMEOUT_MS = 2000


def _run(raw: dict, out: Path):
    return run_flow(parse_test(raw), out, timeout_ms=TIMEOUT_MS)


def _journey(base: str, *, start: str = "/journey/") -> dict:
    return {
        "name": "blog-tour",
        "flow": [
            {"kind": "visit", "url": f"{base}{start}"},
            {"kind": "capture", "name": "blog-tour-1-home"},
            {"kind": "interact", "selector": "#read-posts", "action": "click"},
            {"kind": "capture", "name": "blog-tour-2-posts"},
            {"kind": "scroll", "to": "bottom"},
            {"kind": "interact", "selector": ALPHA, "action": "click"},
            {"kind": "capture", "name": "blog-tour-3-alpha"},
        ],
    }


def test_captures_across_pages_carry_their_url_and_get_a_strip(
    fixture_http_url: str, tmp_path: Path
) -> None:
    result = _run(_journey(fixture_http_url), tmp_path / "out")
    out = result.to_dict()
    assert [c["url"] for c in out["captures"]] == [
        f"{fixture_http_url}/journey/",
        f"{fixture_http_url}/journey/posts",
        f"{fixture_http_url}/journey/posts/alpha",
    ]
    assert "stops" not in out
    assert not result.control_stopped

    report = render_report(out, tmp_path / "report")
    assert len(report.strips) == 1
    items = report.strips[0]["items"]
    assert [(i["kind"], i["name"], i["verdict"]) for i in items] == [
        ("capture", "blog-tour-1-home", "no-baseline"),
        ("capture", "blog-tour-2-posts", "no-baseline"),
        ("capture", "blog-tour-3-alpha", "no-baseline"),
    ]
    assert all(Path(i["capture_path"]).parent == tmp_path / "report" / "images" for i in items)
    assert report.to_dict()["strips"] == report.strips
    page = Path(report.index_path).read_text(encoding="utf-8")
    assert 'id="pages"' in page
    assert "step 6 &middot; /journey/posts/alpha" in page


def test_a_one_page_run_keeps_its_result_and_report_shape(
    fixture_http_url: str, tmp_path: Path
) -> None:
    raw = {
        "name": "comment-form",
        "flow": [
            {"kind": "visit", "url": f"{fixture_http_url}/journey/posts/alpha"},
            {"kind": "fill", "selector": "#comment-name", "value": "Ada"},
            {"kind": "capture", "name": "comment-form-filled"},
        ],
    }
    out = _run(raw, tmp_path / "out").to_dict()
    assert set(out) == {
        "test_name", "captures", "console_errors", "page_errors", "failed_requests",
        "spam_checks", "blocked_requests", "sandbox_requests", "skipped_runs",
        "environment", "assertions", "outcomes", "novalidate",
    }
    assert set(out["captures"][0]) == {"name", "step_index", "screenshot_path", "masks", "viewport"}
    report = render_report(out, tmp_path / "report").to_dict()
    assert "strips" not in report and "stops" not in report
    assert 'id="pages"' not in Path(report["index_path"]).read_text(encoding="utf-8")


def test_a_removed_item_stops_the_journey_with_that_page(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    raw = {
        "name": "reversed-tour",
        "flow": [
            {"kind": "visit", "url": f"{fixture_http_url}/journey/posts?order=reversed"},
            {"kind": "capture", "name": "reversed-tour-1-posts"},
            {"kind": "interact", "selector": ALPHA, "action": "click"},
            {"kind": "capture", "name": "reversed-tour-2-alpha"},
        ],
    }
    result = _run(raw, tmp_path / "out")
    assert result.control_stopped
    [stop] = result.stops
    assert stop.step_index == 2
    assert stop.reason == f"nothing on the page matches {ALPHA}"
    assert stop.url == f"{fixture_http_url}/journey/posts?order=reversed"
    assert Path(stop.screenshot_path).is_file()
    assert Path(stop.screenshot_path).parent.name == "_stopped"
    out = result.to_dict()
    assert [c["name"] for c in out["captures"]] == ["reversed-tour-1-posts"]
    assert out["captures"][0]["url"] == stop.url
    assert out["stops"][0]["step_index"] == 2
    assert "variant" not in out["stops"][0]

    report = render_report(out, tmp_path / "report")
    [strip] = report.strips
    assert [i["kind"] for i in strip["items"]] == ["capture", "stop"]
    shot = strip["items"][1]["screenshot_path"]
    assert Path(shot).parent == tmp_path / "report" / "images"
    assert [e.name for e in report.entries] == ["reversed-tour-1-posts"], "the stop is never compared"
    page = Path(report.index_path).read_text(encoding="utf-8")
    assert "<b>Stopped:</b> nothing on the page matches" in page

    monkeypatch.setattr(check_module, "_run_flow", functools.partial(run_flow, timeout_ms=TIMEOUT_MS))
    checked = check_test(parse_test(raw), tmp_path / "check", report_dir=tmp_path / "check-report")
    assert not checked.passed
    assert checked.stopped == ("step 2 stopped",)


def test_a_control_that_stops_skips_the_variants(fixture_http_url: str, tmp_path: Path) -> None:
    raw = {
        "name": "stopped-control",
        "flow": [
            {"kind": "visit", "url": f"{fixture_http_url}/journey/posts?order=reversed"},
            {"kind": "interact", "selector": ALPHA, "action": "click"},
            {"kind": "fill", "selector": "#comment-name", "value": "Ada"},
            {"kind": "fill", "selector": "#comment-text", "value": "Hello"},
            {"kind": "submit", "selector": "#comment-submit"},
            {"kind": "capture", "name": "stopped-control-sent"},
        ],
        "variants": [
            {"id": "name-blank", "fill": {"#comment-name": {"value": "", "expect": "rejected"}}},
            {"id": "name-long", "fill": {"#comment-name": {"value": "A" * 300}}},
        ],
    }
    result = _run(raw, tmp_path / "out")
    rows = {v.id: v for v in result.variants}
    assert rows["default"].status == "stopped"
    assert rows["default"].step_index == 1
    assert Path(rows["default"].screenshot).is_file()
    for vid in ("name-blank", "name-long"):
        assert rows[vid].status == "skipped"
        assert rows[vid].reason == SKIP_CONTROL_STOPPED
    assert [(s.variant, s.reason) for s in result.skipped_runs] == [
        ("name-blank", SKIP_CONTROL_STOPPED),
        ("name-long", SKIP_CONTROL_STOPPED),
    ]

    report = render_report(result.to_dict(), tmp_path / "report")
    control = next(r for r in report.variants if r.control)
    assert Path(control.stop_screenshot).parent == tmp_path / "report" / "images"
    assert control.to_dict()["stop_screenshot"] == control.stop_screenshot
    page = Path(report.index_path).read_text(encoding="utf-8")
    assert "page it stopped on" in page
    assert "the control could not finish its flow" in page


def test_a_variant_that_stops_gets_its_page_on_its_row(fixture_http_url: str, tmp_path: Path) -> None:
    raw = {
        "name": "comment-journey",
        "flow": [
            {"kind": "visit", "url": f"{fixture_http_url}/journey/posts/alpha"},
            {"kind": "fill", "selector": "#comment-name", "value": "Ada"},
            {"kind": "fill", "selector": "#comment-text", "value": "Hello"},
            {"kind": "capture", "name": "comment-journey-filled"},
            {"kind": "submit", "selector": "#comment-submit"},
            {"kind": "scroll", "selector": "text=Your comment was received."},
            {"kind": "capture", "name": "comment-journey-sent"},
        ],
        "variants": [
            {"id": "name-blank", "fill": {"#comment-name": {"value": "", "expect": "rejected"}}},
        ],
    }
    result = _run(raw, tmp_path / "out")
    rows = {v.id: v for v in result.variants}
    assert rows["default"].status == "ran"
    assert rows["default"].screenshot is None
    assert rows["name-blank"].status == "stopped"
    assert rows["name-blank"].step_index == 5
    [stop] = result.stops
    assert stop.variant == "name-blank"
    assert stop.reason == "nothing on the page matches text=Your comment was received."
    assert rows["name-blank"].screenshot == stop.screenshot_path
    assert "@name-blank" in Path(stop.screenshot_path).parts

    out = result.to_dict()
    assert "screenshot" not in next(v for v in out["variants"] if v["id"] == "default")
    report = render_report(out, tmp_path / "report")
    [strip] = report.strips
    assert [i["name"] for i in strip["items"]] == ["comment-journey-filled", "comment-journey-sent"]
    assert json.loads(json.dumps(report.to_dict()))["stops"][0]["variant"] == "name-blank"


def test_a_journey_with_a_second_visit_captures_both_pages(
    fixture_http_url: str, tmp_path: Path
) -> None:
    raw = {
        "name": "to-contact",
        "flow": [
            {"kind": "visit", "url": f"{fixture_http_url}/journey/"},
            {"kind": "capture", "name": "to-contact-1-home"},
            {"kind": "visit", "url": f"{fixture_http_url}/journey/contact"},
            {"kind": "capture", "name": "to-contact-2-contact"},
        ],
    }
    out = _run(raw, tmp_path / "out").to_dict()
    assert [(c["name"], c["url"]) for c in out["captures"]] == [
        ("to-contact-1-home", f"{fixture_http_url}/journey/"),
        ("to-contact-2-contact", f"{fixture_http_url}/journey/contact"),
    ]
    assert "stops" not in out
