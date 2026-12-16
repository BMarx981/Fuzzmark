"""Tokened security payloads: the token, substitution at fill time, the
tables' tokened rows, the retired values the guard still refuses, and how
results record the tokens. The browser test needs `pytest --run-browser`."""

from __future__ import annotations

import re
from pathlib import Path

import pytest

from fuzzmark.driver import (
    ACCEPTED,
    PLACEHOLDER,
    VERDICT_PASS,
    Guard,
    GuardRefused,
    PayloadToken,
    RunResult,
    fill_value,
    has_placeholder,
    parse_test,
    payload_token,
    run_flow,
)
from fuzzmark.suggestions import security_values
from fuzzmark.suggestions.models import SECURITY
from fuzzmark.suggestions.tables import RETIRED_SECURITY_VALUES, TEXTAREA_TABLE, TYPE_TABLES

PROD = "https://shop.example.com/contact"


def _security_rows():
    rows = list(TEXTAREA_TABLE)
    for table in TYPE_TABLES.values():
        rows.extend(table)
    return [s for s in rows if s.category == SECURITY]


class TestToken:
    def test_is_fzm_and_eight_hex_characters(self) -> None:
        assert re.fullmatch(r"fzm[0-9a-f]{8}", payload_token("contact", None, "#edit-name"))

    def test_is_the_same_on_every_call(self) -> None:
        assert payload_token("contact", "a", "#x") == payload_token("contact", "a", "#x")

    def test_the_control_is_the_default_variant(self) -> None:
        assert payload_token("contact", None, "#x") == payload_token("contact", "default", "#x")

    @pytest.mark.parametrize(
        "other",
        [("other", "a", "#x"), ("contact", "b", "#x"), ("contact", "a", "#y")],
    )
    def test_differs_by_test_variant_and_selector(self, other) -> None:
        assert payload_token("contact", "a", "#x") != payload_token(*other)


class TestFillValue:
    def test_replaces_every_placeholder(self) -> None:
        assert fill_value("<b data-fzm=\"{fzm}\">{fzm}</b>", "fzm00000000") == (
            "<b data-fzm=\"fzm00000000\">fzm00000000</b>"
        )

    def test_leaves_other_values_alone(self) -> None:
        assert fill_value("Ada {name}", "fzm00000000") == "Ada {name}"
        assert fill_value(None, "fzm00000000") == ""

    def test_has_placeholder(self) -> None:
        assert has_placeholder("x{fzm}") and not has_placeholder("x") and not has_placeholder(None)


class TestTables:
    def test_the_placeholder_matches_the_driver(self) -> None:
        assert any(PLACEHOLDER in s.value for s in _security_rows())

    def test_no_row_opens_a_dialog_or_reaches_another_host(self) -> None:
        for s in _security_rows():
            assert not re.search(r"(alert|confirm|prompt)\(|https?://", s.value), s

    def test_script_and_markup_rows_are_tokened(self) -> None:
        calls = {"script tag", "image onerror", "attribute breakout", "javascript: URL",
                 "data: URL with script"}
        marked = {"script tag", "image onerror", "attribute breakout"}
        rows = _security_rows()
        assert calls <= {s.label for s in rows}
        for s in rows:
            if s.label in calls:
                assert "__fzm('{fzm}')" in s.value, s
            if s.label in marked:
                assert 'data-fzm="{fzm}' in s.value, s

    def test_generic_text_rows(self) -> None:
        labels = [s.label for s in TYPE_TABLES["text"] if s.category == SECURITY]
        assert labels == [
            "script tag", "image onerror", "attribute breakout",
            "javascript: URL", "SQL-style payload", "SQL quote break",
        ]

    def test_retired_values_are_not_suggested_but_still_count(self) -> None:
        assert not RETIRED_SECURITY_VALUES & {s.value for s in _security_rows()}
        assert RETIRED_SECURITY_VALUES <= security_values()
        assert "<script>alert(1)</script>" in RETIRED_SECURITY_VALUES


class TestGuard:
    @pytest.mark.parametrize(
        "value",
        [
            "<script data-fzm=\"{fzm}\">__fzm('{fzm}')</script>",
            "<script>alert(1)</script>",
            "javascript:alert(1)",
            "hand-written {fzm}",
        ],
    )
    def test_refuses_tokened_retired_and_placeholder_values_on_production(self, value: str) -> None:
        guard = Guard()
        assert guard.is_security_value(value)
        with pytest.raises(GuardRefused):
            guard.check_fill(PROD, value, step_index=1, selector="#name")

    def test_lets_ordinary_values_through(self) -> None:
        guard = Guard()
        assert not guard.is_security_value("Ada Lovelace")
        guard.check_fill(PROD, "Ada Lovelace", step_index=1, selector="#name")

    def test_preflight_refuses_a_tokened_variant_on_production(self) -> None:
        test = parse_test({
            "name": "t",
            "flow": [
                {"kind": "visit", "url": PROD},
                {"kind": "fill", "selector": "#name", "value": "Ada"},
                {"kind": "capture", "name": "c"},
            ],
            "variants": [{"id": "name-img", "fill": {"#name": {"value": "<img src=x data-fzm=\"{fzm}\">"}}}],
        })
        with pytest.raises(GuardRefused, match="name-img"):
            Guard().preflight(test)


class TestResultShape:
    def test_a_run_without_tokens_leaves_the_key_out(self) -> None:
        assert "payload_tokens" not in RunResult(test_name="t").to_dict()

    def test_tokens_are_listed_and_the_control_names_no_variant(self) -> None:
        out = RunResult(
            test_name="t",
            payload_tokens=[
                PayloadToken(token="fzm00000001", step_index=2, selector="#name"),
                PayloadToken(token="fzm00000002", step_index=2, selector="#name", variant="img"),
            ],
        ).to_dict()
        assert out["payload_tokens"] == [
            {"token": "fzm00000001", "step_index": 2, "selector": "#name"},
            {"token": "fzm00000002", "step_index": 2, "selector": "#name", "variant": "img"},
        ]


@pytest.mark.browser
def test_the_browser_fills_the_token_and_the_run_records_it(tmp_path: Path, fixture_http_url: str) -> None:
    test = parse_test({
        "name": "tokens",
        "flow": [
            {"kind": "visit", "url": f"{fixture_http_url}/outcome/drupal"},
            {"kind": "fill", "selector": "#edit-name", "value": "Ada"},
            {"kind": "fill", "selector": "#edit-mail", "value": "ada@example.com"},
            {"kind": "submit", "selector": "#edit-submit"},
        ],
        "variants": [
            {"id": "name-token", "fill": {"#edit-name": {"value": "Ada {fzm}", "expect": ACCEPTED}}},
        ],
    })
    result = run_flow(test, tmp_path, viewport=(800, 600))
    token = payload_token("tokens", "name-token", "#edit-name")
    assert result.payload_tokens == [
        PayloadToken(token=token, step_index=1, selector="#edit-name", variant="name-token")
    ]
    filled = next(o for o in result.outcomes if o.variant == "name-token")
    assert (filled.value, filled.verdict, filled.browser_value) == (f"Ada {token}", VERDICT_PASS, None)
    assert test.variants[0].fill["#edit-name"].value == "Ada {fzm}"
