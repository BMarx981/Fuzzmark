"""Expected outcomes on suggestions: category defaults, row overrides, field rules.

Pure: builds `Field` objects directly, no browser.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.extractor import Field, Option, Validation
from fuzzmark.suggestions import (
    ACCEPTED,
    BOUNDARY,
    EMPTY,
    FORMAT_INVALID,
    FORMAT_VALID,
    I18N,
    LAYOUT,
    REJECTED,
    SECURITY,
    CustomTablesError,
    load_custom_tables,
    merge_tables,
    suggest,
)


def _field(type: str | None = "text", *, kind: str = "input", **validation) -> Field:
    return Field(
        selector="#x", kind=kind, type=type, name="x", id=None, label=None,
        validation=Validation(**validation),
    )


def _by_label(field: Field, **kw) -> dict[str, str | None]:
    return {s.label: s.expect for s in suggest(field, **kw)}


def _by_value(field: Field) -> dict[str, str | None]:
    return {s.value: s.expect for s in suggest(field)}


def test_every_resolved_expectation_is_accepted_rejected_or_none() -> None:
    for type_ in ("text", "email", "url", "tel", "number", "password", "date", "color"):
        for s in suggest(_field(type_, required=True, maxlength=10)):
            assert s.expect in (ACCEPTED, REJECTED, None), (type_, s)


def test_empty_rows_are_rejected_on_a_required_field() -> None:
    expects = {s.value: s.expect for s in suggest(_field(required=True)) if s.category == EMPTY}
    assert expects == {"": REJECTED, "   ": REJECTED}


def test_optional_select_placeholder_has_no_expectation() -> None:
    field = Field(
        selector="#s",
        kind="select",
        type=None,
        name="s",
        id=None,
        label=None,
        validation=Validation(),
        options=[Option(value="", label="Choose"), Option(value="a", label="A")],
    )
    expects = {(s.category, s.value): s.expect for s in suggest(field)}
    assert expects[(EMPTY, "")] is None
    assert expects[(FORMAT_VALID, "a")] == ACCEPTED
    assert expects[(FORMAT_INVALID, "__not_a_real_option__")] == REJECTED


def test_format_rows_on_a_typed_field() -> None:
    expects = _by_value(_field("email"))
    assert expects["user@example.com"] == ACCEPTED
    assert expects["not-an-email"] == REJECTED
    assert expects["user@@example.com"] == REJECTED


@pytest.mark.parametrize("type_", ["text", "search", "password"])
def test_free_text_fields_get_no_accepted_format_rows(type_: str) -> None:
    for s in suggest(_field(type_)):
        if s.category == FORMAT_VALID:
            assert s.expect is None, s


def test_textarea_ordinary_text_has_no_expectation() -> None:
    expects = {s.value: s.expect for s in suggest(_field(None, kind="textarea"))}
    assert expects["Quick brown fox"] is None


@pytest.mark.parametrize("category", [LAYOUT, I18N, SECURITY])
def test_layout_i18n_and_security_rows_have_no_expectation(category: str) -> None:
    for type_ in ("text", "email", "url", "password"):
        for s in suggest(_field(type_)):
            if s.category == category:
                assert s.expect is None, s


@pytest.mark.parametrize(
    "type_, value",
    [
        ("email", "user+tag@example.com"),
        ("email", "user@例え.テスト"),
        ("url", "https://例え.テスト/パス"),
        ("tel", "+44 20 7946 0958"),
        ("tel", "+81-3-1234-5678"),
    ],
)
def test_real_visitor_values_are_expected_accepted(type_: str, value: str) -> None:
    assert _by_value(_field(type_))[value] == ACCEPTED


@pytest.mark.parametrize(
    "type_, value",
    [
        ("number", "1.5e3"),
        ("tel", "555 555 0123 ext 99"),
        ("password", "password"),
        ("password", "12345678"),
    ],
)
def test_site_policy_values_have_no_expectation(type_: str, value: str) -> None:
    assert _by_value(_field(type_))[value] is None


def test_ambiguous_type_specific_values_have_no_expectation() -> None:
    expects = _by_value(_field("number"))
    assert expects["007"] is None
    assert expects["-0"] is None


def test_length_boundaries_on_a_free_text_field() -> None:
    expects = _by_label(_field(minlength=3, maxlength=8))
    assert expects["one under minlength (2)"] == REJECTED
    assert expects["exactly minlength (3)"] == ACCEPTED
    assert expects["exactly maxlength (8)"] == ACCEPTED
    assert expects["one over maxlength (9)"] == REJECTED


def test_length_boundaries_at_a_limit_have_no_expectation_on_a_typed_field() -> None:
    expects = _by_label(_field("email", maxlength=8))
    assert expects["exactly maxlength (8)"] is None
    assert expects["one over maxlength (9)"] == REJECTED


def test_empty_one_under_minlength_depends_on_required() -> None:
    assert _by_label(_field(minlength=1))["one under minlength (0)"] is None
    assert _by_label(_field(minlength=1, required=True))["one under minlength (0)"] == REJECTED


def test_numeric_boundaries() -> None:
    expects = _by_label(_field("number", min="1", max="10"))
    assert expects["one under min (0)"] == REJECTED
    assert expects["exactly min (1)"] == ACCEPTED
    assert expects["exactly max (10)"] == ACCEPTED
    assert expects["one over max (11)"] == REJECTED


def test_range_clamps_so_out_of_range_rows_have_no_expectation() -> None:
    expects = _by_label(_field("range", min="1", max="10"))
    assert expects["one under min (0)"] is None
    assert expects["one over max (11)"] is None
    assert expects["exactly max (10)"] == ACCEPTED


def test_a_pattern_field_gets_no_accepted_expectations() -> None:
    suggestions = suggest(_field("email", pattern=r".+@corp\.com", maxlength=20))
    assert all(s.expect != ACCEPTED for s in suggestions)
    assert any(s.expect == REJECTED for s in suggestions)


def test_boundary_category_is_unchanged_by_expectations() -> None:
    rows = [s for s in suggest(_field(maxlength=4)) if s.category == BOUNDARY]
    assert [s.value for s in rows] == ["aaaa", "aaaaa"]


def test_suggestion_dict_carries_expect() -> None:
    row = next(s for s in suggest(_field("email")) if s.value == "not-an-email")
    assert row.to_dict()["expect"] == REJECTED


class TestCustomTables:
    def _load(self, tmp_path: Path, rows: list[dict]) -> dict:
        path = tmp_path / "tables.json"
        path.write_text(json.dumps({"tables": {"email": {"extend": rows}}}), encoding="utf-8")
        return merge_tables(load_custom_tables(path))

    def test_row_without_expect_takes_its_category_default(self, tmp_path: Path) -> None:
        tables = self._load(tmp_path, [{"category": "format-invalid", "value": "x@", "label": "x"}])
        assert {s.value: s.expect for s in suggest(_field("email"), tables=tables)}["x@"] == REJECTED

    def test_row_can_override_its_expectation(self, tmp_path: Path) -> None:
        tables = self._load(
            tmp_path,
            [
                {"category": "type-specific", "value": "ceo@acme.com", "label": "a", "expect": "accepted"},
                {"category": "format-invalid", "value": "a@b", "label": "b", "expect": None},
            ],
        )
        expects = {s.value: s.expect for s in suggest(_field("email"), tables=tables)}
        assert expects["ceo@acme.com"] == ACCEPTED
        assert expects["a@b"] is None

    def test_unknown_expect_is_refused(self, tmp_path: Path) -> None:
        with pytest.raises(CustomTablesError, match="expect"):
            self._load(
                tmp_path,
                [{"category": "format-valid", "value": "a@b.c", "label": "a", "expect": "maybe"}],
            )
