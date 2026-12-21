"""Unique values each run (item 19): the mark, the step flag, and where the mark may not appear."""

from __future__ import annotations

import pytest

from fuzzmark.driver.flow import parse_test, resolve_variant
from fuzzmark.driver.oracles import clip
from fuzzmark.driver.outcomes import _clip as outcome_clip
from fuzzmark.driver.unique import (
    MARK_LENGTH,
    has_mark,
    new_mark,
    strip_marks,
    with_mark,
)
from fuzzmark.extractor import CTA, Field, Validation
from fuzzmark.suggestions.starter import starter_test


_SUBMIT = {"kind": "interact", "selector": "#go", "action": "click"}
_CAPTURE = {"kind": "capture", "name": "t-after"}


def _test(*steps: dict, **extra) -> dict:
    flow = [{"kind": "visit", "url": "http://site.test/"}, *steps, _SUBMIT, _CAPTURE]
    return {"name": "t", "flow": flow, **extra}


_COMMENT = {"kind": "fill", "selector": "#comment", "value": "Nice post.", "unique": True}
_EMAIL = {"kind": "fill", "selector": "#email", "value": "user@example.com"}


class TestMark:
    def test_a_mark_is_a_space_fz_and_eight_digits(self) -> None:
        mark = new_mark()
        assert len(mark) == MARK_LENGTH == 12
        assert mark.startswith(" fz-") and mark[4:].isdigit()

    def test_marks_differ_from_run_to_run(self) -> None:
        marks = {new_mark() for _ in range(200)}
        assert len(marks) == 200

    def test_the_mark_goes_at_the_end_of_the_written_value(self) -> None:
        mark = new_mark()
        marked = with_mark("Nice post.", mark)
        assert marked == "Nice post." + mark
        assert has_mark(marked) and not has_mark("Nice post.")

    def test_a_maxlength_cuts_the_value_not_the_mark(self) -> None:
        mark = new_mark()
        marked = with_mark("x" * 20, mark, max_length=MARK_LENGTH + 5)
        assert marked == "xxxxx" + mark

    def test_a_value_that_fits_is_left_whole(self) -> None:
        mark = new_mark()
        assert with_mark("short", mark, max_length=100) == "short" + mark

    def test_a_field_too_short_for_a_mark_gets_none(self) -> None:
        assert with_mark("abc", new_mark(), max_length=MARK_LENGTH) == "abc"

    def test_maxlength_counts_utf16_units_as_a_browser_does(self) -> None:
        mark = new_mark()
        marked = with_mark("\U0001f600\U0001f600", mark, max_length=MARK_LENGTH + 3)
        assert marked == "\U0001f600" + mark

    def test_strip_removes_whole_marks(self) -> None:
        assert strip_marks(f"Thanks for: Nice post.{new_mark()} (pending)") == "Thanks for: Nice post. (pending)"

    def test_strip_leaves_other_numbers_alone(self) -> None:
        for text in ("Order #20261221 confirmed", "fz-1234567 is short", "fz-123456789 is long", "call 555 0100"):
            assert strip_marks(text) == text

    def test_a_mark_inside_echoed_text_is_stripped_too(self) -> None:
        assert strip_marks(f"You said “Nice post.{new_mark()}”.") == "You said “Nice post.”."

    def test_evidence_clips_drop_marks(self) -> None:
        mark = new_mark()
        assert clip(f"echo: hi{mark}") == "echo: hi"
        assert outcome_clip(f"echo: hi{mark}") == "echo: hi"


class TestStep:
    def test_unique_loads_and_saves_on_a_fill(self) -> None:
        test = parse_test(_test(_COMMENT, _EMAIL))
        comment, email = test.flow[1], test.flow[2]
        assert comment.unique and not email.unique
        assert comment.to_dict() == _COMMENT
        assert "unique" not in email.to_dict()

    def test_a_test_without_unique_saves_as_before(self) -> None:
        raw = _test(_EMAIL)
        assert [s.to_dict() for s in parse_test(raw).flow] == raw["flow"]

    def test_unique_false_is_left_out(self) -> None:
        step = parse_test(_test({**_EMAIL, "unique": False})).flow[1]
        assert step.to_dict() == _EMAIL

    @pytest.mark.parametrize("bad", ["yes", 1, None, []])
    def test_unique_must_be_a_bool(self, bad) -> None:
        with pytest.raises(ValueError, match="'unique' must be true or false"):
            parse_test(_test({**_EMAIL, "unique": bad}))

    def test_unique_is_only_for_fills(self) -> None:
        step = {"kind": "interact", "selector": "#go", "action": "click", "unique": True}
        with pytest.raises(ValueError, match="'unique' is only valid on fill steps"):
            parse_test(_test(step))

    def test_unique_and_expect_do_not_mix(self) -> None:
        with pytest.raises(ValueError, match="can't carry an 'expect'"):
            parse_test(_test({**_COMMENT, "expect": "accepted"}))

    def test_a_variant_overriding_the_field_fills_its_own_value_unmarked(self) -> None:
        test = parse_test(_test(
            _COMMENT, _EMAIL,
            variants=[{"id": "comment-long", "fill": {"#comment": {"value": "x" * 300, "expect": "accepted"}}}],
        ))
        step = resolve_variant(test, "comment-long")[1]
        assert (step.value, step.unique) == ("x" * 300, False)

    def test_a_variant_of_another_field_keeps_the_mark_on_the_control_text(self) -> None:
        test = parse_test(_test(
            _COMMENT, _EMAIL,
            variants=[{"id": "email-plus", "fill": {"#email": {"value": "a+b@example.com", "expect": "accepted"}}}],
        ))
        flow = resolve_variant(test, "email-plus")
        assert flow[1].unique and flow[1].value == "Nice post."
        assert not flow[2].unique


def _field(selector, kind="input", type_="text", **validation) -> Field:
    return Field(
        selector=selector, kind=kind, type=type_, name=selector.lstrip("#"), id=selector.lstrip("#"),
        label=None, validation=Validation(**validation), options=[], form="#f",
    )


def test_starter_tests_mark_textarea_control_values_only() -> None:
    fields = [
        _field("#author", required=True),
        _field("#email", type_="email", required=True),
        _field("#comment", "textarea", None, required=True),
    ]
    ctas = [CTA(selector="#submit", kind="button", label="Post Comment", form="#f")]
    draft = starter_test("http://site.test/post", fields, ctas)
    fills = {s["selector"]: s for s in draft["test"]["flow"] if s["kind"] == "fill"}
    assert fills["#comment"].get("unique") is True
    assert "unique" not in fills["#author"] and "unique" not in fills["#email"]
    test = parse_test(draft["test"])
    for v in draft["test"].get("variants", []):
        for step in resolve_variant(test, v["id"]):
            if step.selector == "#comment" and "#comment" in v.get("fill", {}):
                assert not step.unique


def test_an_empty_value_stays_empty() -> None:
    assert with_mark("", new_mark()) == ""
    assert with_mark("", new_mark(), max_length=100) == ""
