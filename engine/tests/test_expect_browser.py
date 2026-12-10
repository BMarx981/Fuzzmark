"""Browser tests for `expect` steps: each check, waiting, and soft failure.

Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import time
from pathlib import Path

import pytest

from fuzzmark.driver import ASSERTION_FAILED, ASSERTION_PASS, RunResult, parse_test, run_flow

pytestmark = pytest.mark.browser


def _run(tmp_path: Path, url: str, *steps: dict, capture: bool = False) -> RunResult:
    flow = [{"kind": "visit", "url": url}, *steps]
    if capture:
        flow.append({"kind": "capture", "name": "end"})
    return run_flow(parse_test({"name": "expects", "flow": flow}), tmp_path)


def _verdicts(result: RunResult) -> list[str]:
    return [a.verdict for a in result.assertions]


def _expect(check: str, **fields) -> dict:
    return {"kind": "expect", "check": check, **fields}


def test_url_text_and_element_checks(tmp_path: Path, fixture_form_url: str) -> None:
    result = _run(
        tmp_path,
        fixture_form_url,
        _expect("url", value="form.html"),
        _expect("text_visible", text="Send"),
        _expect("text_visible", text="Send", selector="form"),
        _expect("element_visible", selector="button[type='submit']"),
        _expect("element_hidden", selector="input[name='csrf']"),
        _expect("element_hidden", selector="#does-not-exist"),
    )
    assert _verdicts(result) == [ASSERTION_PASS] * 6
    assert [a.step_index for a in result.assertions] == [1, 2, 3, 4, 5, 6]


def test_failures_are_recorded_and_the_run_goes_on(tmp_path: Path, fixture_form_url: str) -> None:
    result = _run(
        tmp_path,
        fixture_form_url,
        _expect("url", value="/thank-you", timeout_s=0.3),
        _expect("element_visible", selector="input[name='csrf']", timeout_s=0.3),
        _expect("text_visible", text="Nowhere on this page", timeout_s=0.3),
        capture=True,
    )
    assert _verdicts(result) == [ASSERTION_FAILED] * 3
    url, csrf, text = result.assertions
    assert "form.html" in url.actual and "/thank-you" in url.message
    assert csrf.actual == "1 match, 0 visible"
    assert text.actual == "text not found"
    assert [c.name for c in result.captures] == ["end"]


def test_timeout_bounds_a_failing_check(tmp_path: Path, fixture_form_url: str) -> None:
    started = time.monotonic()
    _run(tmp_path, fixture_form_url, _expect("element_visible", selector="#nope", timeout_s=0.5))
    assert time.monotonic() - started < 5


def test_field_invalid(tmp_path: Path, fixture_form_url: str) -> None:
    result = _run(
        tmp_path,
        fixture_form_url,
        _expect("field_invalid", selector="#email"),
        {"kind": "fill", "selector": "#email", "value": "not-an-email"},
        _expect("field_invalid", selector="#email"),
        {"kind": "fill", "selector": "#email", "value": "ada@example.com"},
        _expect("field_invalid", selector="#email", timeout_s=0.3),
    )
    assert _verdicts(result) == [ASSERTION_PASS, ASSERTION_PASS, ASSERTION_FAILED]
    assert result.assertions[0].actual == ":invalid"
    assert result.assertions[2].actual == "valid"


def test_field_invalid_reads_aria_invalid(tmp_path: Path) -> None:
    page = tmp_path / "aria.html"
    page.write_text('<input id="x" aria-invalid="true">', encoding="utf-8")
    result = _run(tmp_path / "out", page.as_uri(), _expect("field_invalid", selector="#x"))
    assert result.assertions[0].actual == 'aria-invalid="true"'


def test_response_status_of_a_page_submit(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(
        tmp_path,
        f"{fixture_http_url}/status-form.html?code=422",
        _expect("response_status", status=422),
        {"kind": "fill", "selector": "#name", "value": "Ada"},
        {"kind": "submit", "selector": "#send"},
        _expect("response_status", status=422),
        _expect("response_status", status="4xx"),
        _expect("response_status", status="2xx"),
    )
    first, exact, klass, wrong = result.assertions
    assert first.verdict == ASSERTION_FAILED
    assert first.actual == "no submit has run in this viewport"
    assert (exact.verdict, klass.verdict, wrong.verdict) == (
        ASSERTION_PASS,
        ASSERTION_PASS,
        ASSERTION_FAILED,
    )
    assert exact.actual.startswith("422 from ")


def test_response_status_of_a_fetch_submit_via_click(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = _run(
        tmp_path,
        f"{fixture_http_url}/status-form.html?code=500&mode=fetch",
        {"kind": "fill", "selector": "#name", "value": "Ada"},
        {"kind": "interact", "selector": "#send", "action": "click"},
        _expect("text_visible", text="Got 500"),
        _expect("response_status", status=500),
        _expect("url", value="status-form.html"),
    )
    assert _verdicts(result) == [ASSERTION_PASS] * 3


def test_no_console_errors_counts_since_the_last_visit(tmp_path: Path, fixture_form_url: str) -> None:
    noisy = tmp_path / "noisy.html"
    noisy.write_text(
        "<script>console.warn('just a warning'); console.error('boom');</script>",
        encoding="utf-8",
    )
    quiet = tmp_path / "quiet.html"
    quiet.write_text("<script>console.warn('only a warning');</script>", encoding="utf-8")
    result = _run(
        tmp_path / "out",
        noisy.as_uri(),
        _expect("no_console_errors"),
        {"kind": "visit", "url": quiet.as_uri()},
        _expect("no_console_errors"),
    )
    noisy_check, quiet_check = result.assertions
    assert noisy_check.verdict == ASSERTION_FAILED
    assert "boom" in noisy_check.actual and "warning" not in noisy_check.actual
    assert quiet_check.verdict == ASSERTION_PASS


def test_checks_run_per_viewport(tmp_path: Path, fixture_form_url: str) -> None:
    test = parse_test(
        {
            "name": "vp",
            "viewports": [
                {"name": "desktop", "width": 1280, "height": 800},
                {"name": "mobile", "width": 375, "height": 667},
            ],
            "flow": [
                {"kind": "visit", "url": fixture_form_url},
                _expect("element_visible", selector="button[type='submit']"),
            ],
        }
    )
    result = run_flow(test, tmp_path)
    assert [(a.viewport, a.verdict) for a in result.assertions] == [
        ("desktop", ASSERTION_PASS),
        ("mobile", ASSERTION_PASS),
    ]
