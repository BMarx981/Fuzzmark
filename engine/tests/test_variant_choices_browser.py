"""Browser tests for interact overrides: variants that change a select, a
checkbox, or a radio on the fixture server's `/outcome/choices` form, judged
by the browser's own validation and, with `novalidate`, by the server's.
Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import (
    ACCEPTED,
    OPTION_NOT_OFFERED,
    RADIO_NOT_IN_GROUP,
    REJECTED,
    VERDICT_PASS,
    parse_test,
    run_flow,
)
from fuzzmark.report import render_report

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


def _stopped(result) -> dict:
    return {v.id: (v.status, v.step_index, v.reason) for v in result.variants if v.status != "ran"}


def test_an_option_the_list_does_not_offer_stops_the_variant(tmp_path: Path, fixture_http_url: str) -> None:
    raw = {
        "name": "choices",
        "flow": _flow(fixture_http_url),
        "variants": [_variant("topic-other", "#edit-topic", REJECTED, value="refund")],
    }
    result = run_flow(parse_test(raw), tmp_path, viewport=(800, 900))
    [(status, step, reason)] = _stopped(result).values()
    assert (status, step) == ("stopped", 2)
    assert reason.startswith(f"{OPTION_NOT_OFFERED}: #edit-topic offers no option 'refund'")
    assert [o.variant for o in result.outcomes] == [None]


def test_with_novalidate_the_option_is_added_and_the_server_refuses_it(
    tmp_path: Path, fixture_http_url: str
) -> None:
    raw = {
        "name": "choices",
        "novalidate": True,
        "flow": _flow(fixture_http_url),
        "variants": [_variant("topic-other", "#edit-topic", REJECTED, value="refund")],
    }
    result = run_flow(parse_test(raw), tmp_path, viewport=(800, 900))
    assert _stopped(result) == {}
    rows = {o.variant or "default": (o.outcome, o.verdict) for o in result.outcomes}
    assert rows == {"default": (ACCEPTED, VERDICT_PASS), "topic-other": (REJECTED, VERDICT_PASS)}


@pytest.mark.parametrize("other", ["#edit-priority-urgent", "#edit-consent"])
def test_a_radio_outside_the_group_stops_the_variant(
    tmp_path: Path, fixture_http_url: str, other: str
) -> None:
    raw = {
        "name": "choices",
        "flow": _flow(fixture_http_url),
        "variants": [_variant("contact-wrong", "#edit-contact-email", ACCEPTED, select=other)],
    }
    result = run_flow(parse_test(raw), tmp_path, viewport=(800, 900))
    [(status, step, reason)] = _stopped(result).values()
    assert (status, step) == ("stopped", 3)
    assert reason == (
        f"{RADIO_NOT_IN_GROUP}: {other} is not a radio in the same group as "
        "#edit-contact-email, the radio the flow selects"
    )


def test_rows_and_the_report_show_what_each_variant_chose(tmp_path: Path, fixture_http_url: str) -> None:
    raw = {"name": "choices", "flow": _flow(fixture_http_url), "variants": _VARIANTS}
    result = run_flow(parse_test(raw), tmp_path, viewport=(800, 900))
    runs = {v.id: v.to_dict() for v in result.variants}
    assert "interact" not in runs["default"]
    assert runs["contact-none"]["interact"] == {"#edit-contact-email": {"select": "skip", "expect": REJECTED}}
    assert runs["contact-none"]["fill"] == {}
    page = Path(render_report(result.to_dict(), tmp_path / "report").index_path).read_text(encoding="utf-8")
    for text in ("no radio chosen", "#edit-contact-phone chosen", "left as the page set it",
                 "unchecked", "(empty option)", "&#x27;complaint&#x27;"):
        assert text in page, text
