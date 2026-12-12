"""Browser tests for running variants: fresh contexts, the control's judgement
and what it does to the variants', expect steps in the control only, and a
flow that cannot go on. Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.baselines import apply_approval, plan_approval
from fuzzmark.driver import (
    ACCEPTED,
    REJECTED,
    VERDICT_ACCEPTED_INVALID,
    VERDICT_ERROR,
    VERDICT_PASS,
    VERDICT_REJECTED_VALID,
    VERDICT_UNDETERMINED,
    parse_test,
    run_flow,
)
from fuzzmark.driver.outcomes import REASON_CONTROL_REJECTED, REASON_RATE_LIMITED
from fuzzmark.report import render_report

pytestmark = pytest.mark.browser

_DRUPAL_SUBMIT = {"kind": "submit", "selector": "#edit-submit"}
_CLICK_SUBMIT = {"kind": "interact", "selector": "#edit-submit", "action": "click"}
_CAPTURE = {"kind": "capture", "name": "after"}


def _mail(vid: str, value: str, expect: str, selector: str = "#edit-mail") -> dict:
    return {"id": vid, "fill": {selector: {"value": value, "expect": expect}}}


def _drupal(base: str, *after: dict, name: str = "Ada", query: str = "", submit: dict = _DRUPAL_SUBMIT) -> list:
    return [
        {"kind": "visit", "url": f"{base}/outcome/drupal{query}"},
        {"kind": "fill", "selector": "#edit-name", "value": name},
        {"kind": "fill", "selector": "#edit-mail", "value": "ada@example.com"},
        submit,
        *after,
    ]


def _run(tmp_path: Path, flow: list, *variants: dict, **kwargs):
    test = parse_test({"name": "v", "flow": flow, "variants": list(variants)})
    return run_flow(test, tmp_path, **kwargs)


def _by_variant(result) -> dict:
    return {o.variant: (o.outcome, o.verdict, o.reason) for o in result.outcomes}


@pytest.mark.parametrize("submit", [_DRUPAL_SUBMIT, _CLICK_SUBMIT])
def test_each_variant_is_judged_on_its_own_value(tmp_path: Path, fixture_http_url: str, submit: dict) -> None:
    result = _run(
        tmp_path, _drupal(fixture_http_url, _CAPTURE, submit=submit),
        _mail("plus", "ada+tag@example.com", ACCEPTED),
        _mail("no-at", "ada.example.com", REJECTED),
        _mail("no-tld", "a@b", REJECTED),
    )
    assert _by_variant(result) == {
        None: (ACCEPTED, VERDICT_PASS, None),
        "plus": (ACCEPTED, VERDICT_PASS, None),
        "no-at": (REJECTED, VERDICT_PASS, None),
        "no-tld": (ACCEPTED, VERDICT_ACCEPTED_INVALID, None),
    }
    control = result.outcomes[0]
    assert (control.control, control.selector, control.step_index) == (True, "#edit-submit", 3)
    assert [c.variant for c in result.captures] == [None, "plus", "no-at", "no-tld"]
    assert all(Path(c.screenshot_path).exists() for c in result.captures)
    assert len({c.screenshot_path for c in result.captures}) == 4


def test_a_rejected_control_holds_back_unattributed_rejections_only(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = _run(
        tmp_path, _drupal(fixture_http_url, name=""),
        _mail("plus", "ada+tag@example.com", ACCEPTED),
        _mail("no-at", "ada.example.com", REJECTED),
    )
    assert _by_variant(result) == {
        None: (REJECTED, VERDICT_REJECTED_VALID, None),
        "plus": (REJECTED, VERDICT_UNDETERMINED, REASON_CONTROL_REJECTED),
        "no-at": (REJECTED, VERDICT_PASS, None),
    }
    assert result.outcomes[0].evidence.startswith("name: ")


def test_a_crash_is_an_error_in_every_row(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(
        tmp_path, _drupal(fixture_http_url, query="?crash=1"), _mail("no-at", "ada.example.com", REJECTED)
    )
    assert [o.verdict for o in result.outcomes] == [VERDICT_ERROR, VERDICT_ERROR]


def test_expect_steps_run_in_the_control_only(tmp_path: Path, fixture_http_url: str) -> None:
    sent = {"kind": "expect", "check": "text_visible", "text": "Your message has been sent.", "timeout_s": 2}
    result = _run(
        tmp_path, _drupal(fixture_http_url, sent), _mail("no-at", "ada.example.com", REJECTED)
    )
    assert [a.passed for a in result.assertions] == [True]


def test_a_flow_a_rejection_cuts_short_stops_that_variant_only(
    tmp_path: Path, fixture_http_url: str
) -> None:
    on_next_page = {"kind": "interact", "selector": "h1", "action": "click"}
    result = _run(
        tmp_path, _drupal(fixture_http_url, on_next_page, _CAPTURE),
        _mail("no-at", "ada.example.com", REJECTED),
        _mail("plus", "ada+tag@example.com", ACCEPTED),
        timeout_ms=2000,
    )
    assert [(v.id, v.status, v.step_index) for v in result.variants] == [
        ("default", "ran", None), ("no-at", "stopped", 4), ("plus", "ran", None),
    ]
    assert _by_variant(result)["no-at"] == (REJECTED, VERDICT_PASS, None)
    assert [c.variant for c in result.captures] == [None, "plus"]


def test_cf7_by_ajax_judges_the_control_and_its_variants(tmp_path: Path, fixture_http_url: str) -> None:
    mail = 'input[name="your-email"]'
    result = _run(
        tmp_path,
        [
            {"kind": "visit", "url": f"{fixture_http_url}/outcome/cf7"},
            {"kind": "fill", "selector": mail, "value": "ada@example.com"},
            {"kind": "interact", "selector": "input.wpcf7-submit", "action": "click"},
        ],
        _mail("no-at", "ada.example.com", REJECTED, mail),
    )
    assert _by_variant(result) == {
        None: (ACCEPTED, VERDICT_PASS, None), "no-at": (REJECTED, VERDICT_PASS, None),
    }


def test_a_flood_limit_skips_the_variants_after_it(tmp_path: Path, fixture_http_url: str) -> None:
    flow = [
        {"kind": "visit", "url": f"{fixture_http_url}/flood-form.html?key={tmp_path.name}&limit=1"},
        {"kind": "fill", "selector": "#email", "value": "ada@example.com"},
        {"kind": "submit", "selector": "#send"},
    ]
    result = _run(
        tmp_path, flow,
        _mail("plus", "ada+tag@example.com", ACCEPTED, "#email"),
        _mail("other", "bo@example.com", ACCEPTED, "#email"),
    )
    assert [(v.id, v.status, v.reason) for v in result.variants] == [
        ("default", "ran", None), ("plus", "ran", None), ("other", "skipped", REASON_RATE_LIMITED),
    ]
    assert result.outcomes[1].reason == REASON_RATE_LIMITED
    assert result.findings == []


def test_approved_variants_pass_on_the_next_run(tmp_path: Path, fixture_http_url: str) -> None:
    def run(out: str) -> dict:
        return _run(
            tmp_path / out, _drupal(fixture_http_url, _CAPTURE),
            _mail("plus", "ada+tag@example.com", ACCEPTED),
            _mail("no-at", "ada.example.com", REJECTED),
        ).to_dict()

    baselines = tmp_path / "baselines"
    apply_approval(plan_approval(run("first"), baselines))
    report = render_report(run("second"), tmp_path / "report", baselines_dir=baselines)
    assert [(e.variant, e.verdict) for e in report.entries] == [
        (None, "pass"), ("plus", "pass"), ("no-at", "pass"),
    ]
    rejected = (baselines / "@v" / "no-at" / "after.png").read_bytes()
    assert rejected != (baselines / "after.png").read_bytes()
