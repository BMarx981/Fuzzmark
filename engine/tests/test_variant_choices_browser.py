"""Browser tests for interact overrides: variants that change a select, a
checkbox, or a radio on the fixture server's `/outcome/choices` form, judged
by the browser's own validation and, with `novalidate`, by the server's.
Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import ACCEPTED, REJECTED, VERDICT_PASS, parse_test, run_flow

pytestmark = pytest.mark.browser


def _flow(base: str) -> list[dict]:
    return [
        {"kind": "visit", "url": f"{base}/outcome/choices"},
        {"kind": "fill", "selector": "#edit-name", "value": "Ada"},
        {"kind": "interact", "selector": "#edit-topic", "action": "select_option", "value": "praise"},
        {"kind": "interact", "selector": "#edit-contact-email", "action": "check"},
        {"kind": "interact", "selector": "#edit-consent", "action": "check"},
        {"kind": "interact", "selector": "#edit-submit", "action": "click"},
        {"kind": "capture", "name": "choices-after"},
    ]


def _variant(vid: str, selector: str, expect: str, **override: str) -> dict:
    return {"id": vid, "interact": {selector: {**override, "expect": expect}}}


_VARIANTS = [
    _variant("topic-complaint", "#edit-topic", ACCEPTED, value="complaint"),
    _variant("topic-placeholder", "#edit-topic", REJECTED, value=""),
    _variant("consent-unchecked", "#edit-consent", REJECTED, action="skip"),
    _variant("consent-unchecked-again", "#edit-consent", REJECTED, action="uncheck"),
    _variant("contact-phone", "#edit-contact-email", ACCEPTED, select="#edit-contact-phone"),
    _variant("contact-none", "#edit-contact-email", REJECTED, select="skip"),
]


@pytest.mark.parametrize("novalidate", [False, True])
def test_each_choice_variant_gets_its_expected_outcome(
    tmp_path: Path, fixture_http_url: str, novalidate: bool
) -> None:
    raw = {"name": "choices", "flow": _flow(fixture_http_url), "variants": _VARIANTS}
    if novalidate:
        raw["novalidate"] = True
    result = run_flow(parse_test(raw), tmp_path, viewport=(800, 900))
    rows = {o.variant or "default": (o.outcome, o.verdict) for o in result.outcomes}
    assert rows == {
        "default": (ACCEPTED, VERDICT_PASS),
        "topic-complaint": (ACCEPTED, VERDICT_PASS),
        "topic-placeholder": (REJECTED, VERDICT_PASS),
        "consent-unchecked": (REJECTED, VERDICT_PASS),
        "consent-unchecked-again": (REJECTED, VERDICT_PASS),
        "contact-phone": (ACCEPTED, VERDICT_PASS),
        "contact-none": (REJECTED, VERDICT_PASS),
    }, result.outcomes
    assert [v.status for v in result.variants] == ["ran"] * 7
