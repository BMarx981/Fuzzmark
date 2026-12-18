"""The `scroll` step: its two shapes, what the loader refuses, and that steps
of other kinds serialize as they did before it existed."""

from __future__ import annotations

import pytest

from fuzzmark.driver import SCROLL, SCROLL_BOTTOM, parse_test


def _test(*steps: dict) -> dict:
    return {
        "name": "journey",
        "flow": [
            {"kind": "visit", "url": "http://example.test/"},
            *steps,
            {"kind": "capture", "name": "journey-end"},
        ],
    }


def test_scroll_to_bottom_parses_and_round_trips() -> None:
    raw = {"kind": "scroll", "to": "bottom"}
    step = parse_test(_test(raw)).flow[1]
    assert step.kind == SCROLL
    assert step.to == SCROLL_BOTTOM
    assert step.selector is None
    assert step.to_dict() == raw


def test_scroll_to_selector_parses_and_round_trips() -> None:
    raw = {"kind": "scroll", "selector": "#related"}
    step = parse_test(_test(raw)).flow[1]
    assert step.to is None
    assert step.selector == "#related"
    assert step.to_dict() == raw


@pytest.mark.parametrize(
    "raw, message",
    [
        ({"kind": "scroll"}, "give exactly one of 'to' or 'selector'"),
        (
            {"kind": "scroll", "to": "bottom", "selector": "#related"},
            "give exactly one of 'to' or 'selector'",
        ),
        ({"kind": "scroll", "to": "top"}, "'to' must be one of ['bottom']"),
        ({"kind": "scroll", "selector": "  "}, "'selector' must be a non-empty string"),
        ({"kind": "scroll", "selector": 3}, "'selector' must be a non-empty string"),
        (
            {"kind": "scroll", "to": "bottom", "expect": "accepted"},
            "'expect' is only valid on fill steps",
        ),
    ],
)
def test_scroll_refuses_bad_shapes(raw: dict, message: str) -> None:
    with pytest.raises(ValueError) as exc:
        parse_test(_test(raw))
    assert message in str(exc.value)
    assert "step 1" in str(exc.value)


def test_other_steps_serialize_without_a_scroll_target() -> None:
    raw = _test(
        {"kind": "interact", "selector": "#go", "action": "click"},
        {"kind": "wait", "seconds": 1},
    )
    flow = parse_test(raw).flow
    assert [s.to_dict() for s in flow] == raw["flow"]
