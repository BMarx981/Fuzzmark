"""Variants without a browser: the `variants` list in the Test JSON, how each
variant resolves against the flow, and the rules the loader holds it to."""

from __future__ import annotations

import pytest

from fuzzmark.driver import (
    DEFAULT_VARIANT,
    MAX_VARIANTS,
    FillOverride,
    parse_test,
    resolve_variant,
    select_variants,
)


_VISIT = {"kind": "visit", "url": "file:///x.html"}
_SUBMIT = {"kind": "submit", "selector": "#go"}
_CAPTURE = {"kind": "capture", "name": "end"}


def _fill(selector: str, value: str, expect: str | None = None) -> dict:
    step = {"kind": "fill", "selector": selector, "value": value}
    if expect is not None:
        step["expect"] = expect
    return step


def _flow() -> list[dict]:
    return [
        _VISIT,
        _fill("#email", "ada@example.com"),
        _fill("#name", "Ada"),
        _SUBMIT,
        _CAPTURE,
    ]


def _variant(vid: str, selector: str = "#email", value: str = "bad", expect: str | None = "rejected") -> dict:
    override: dict = {"value": value}
    if expect is not None:
        override["expect"] = expect
    return {"id": vid, "fill": {selector: override}}


def _raw(*variants: dict, flow: list[dict] | None = None) -> dict:
    raw: dict = {"name": "t", "flow": flow if flow is not None else _flow()}
    if variants:
        raw["variants"] = list(variants)
    return raw


class TestShape:
    def test_parses_and_round_trips(self) -> None:
        raw = _raw(_variant("email-no-at", value="ada.example.com"), _variant("email-plus", value="a+b@x.io", expect="accepted"))
        test = parse_test(raw)
        assert [v.id for v in test.variants] == ["email-no-at", "email-plus"]
        assert test.variants[0].fill["#email"] == FillOverride(value="ada.example.com", expect="rejected")
        assert test.to_dict()["variants"] == raw["variants"]
        assert parse_test(test.to_dict()) == test

    def test_a_test_without_variants_writes_none(self) -> None:
        test = parse_test(_raw())
        assert test.variants == ()
        assert "variants" not in test.to_dict()

    def test_override_without_expect_round_trips_without_it(self) -> None:
        test = parse_test(_raw(_variant("blank", value="", expect=None)))
        assert test.to_dict()["variants"] == [{"id": "blank", "fill": {"#email": {"value": ""}}}]

    def test_override_order_is_kept(self) -> None:
        raw = _raw(
            {"id": "two", "fill": {"#name": {"value": "Bo"}, "#email": {"value": "x", "expect": "rejected"}}}
        )
        assert list(parse_test(raw).variants[0].fill) == ["#name", "#email"]

    @pytest.mark.parametrize("value", [[], {}, "x"])
    def test_variants_must_be_a_non_empty_list(self, value: object) -> None:
        raw = _raw()
        raw["variants"] = value
        with pytest.raises(ValueError, match="'variants' must be a non-empty list"):
            parse_test(raw)

    def test_at_most_the_cap(self) -> None:
        raw = _raw(*(_variant(f"v{i}") for i in range(MAX_VARIANTS + 1)))
        with pytest.raises(ValueError, match=f"at most {MAX_VARIANTS} variants"):
            parse_test(raw)

    def test_the_cap_itself_loads(self) -> None:
        assert len(parse_test(_raw(*(_variant(f"v{i}") for i in range(MAX_VARIANTS)))).variants) == MAX_VARIANTS


class TestIds:
    @pytest.mark.parametrize("vid", ["", "-x", "has space", "a/b", "@x", 3, None])
    def test_must_match_the_name_pattern(self, vid: object) -> None:
        with pytest.raises(ValueError, match=r"variants\[0\]: 'id' must match"):
            parse_test(_raw({"id": vid, "fill": {"#email": {"value": "x"}}}))

    def test_default_is_reserved(self) -> None:
        with pytest.raises(ValueError, match="cannot be 'default'"):
            parse_test(_raw(_variant(DEFAULT_VARIANT)))

    def test_must_be_unique(self) -> None:
        with pytest.raises(ValueError, match="'email-bad' repeats"):
            parse_test(_raw(_variant("email-bad"), _variant("email-bad", value="other")))

    def test_ids_that_differ_only_by_case_repeat(self) -> None:
        with pytest.raises(ValueError, match="ignoring case; 'EMAIL-bad' repeats"):
            parse_test(_raw(_variant("email-bad"), _variant("EMAIL-bad", value="other")))


class TestOverrides:
    def test_selector_must_be_filled_by_the_flow(self) -> None:
        with pytest.raises(ValueError, match="variant 'v' overrides '#zip', but no fill step in the flow fills it"):
            parse_test(_raw(_variant("v", selector="#zip")))

    def test_an_interact_selector_is_not_a_fill(self) -> None:
        flow = [_VISIT, {"kind": "interact", "selector": "#state", "action": "select_option", "value": "CA"},
                _fill("#email", "ada@example.com"), _SUBMIT, _CAPTURE]
        with pytest.raises(ValueError, match="no fill step in the flow fills it"):
            parse_test(_raw(_variant("v", selector="#state"), flow=flow))

    def test_selector_filled_twice_is_refused(self) -> None:
        flow = [_VISIT, _fill("#email", "a@x.io"), _SUBMIT, _VISIT, _fill("#email", "a@x.io"), _SUBMIT, _CAPTURE]
        with pytest.raises(ValueError, match=r"overrides '#email', which steps \[1, 4\] all fill"):
            parse_test(_raw(_variant("v"), flow=flow))

    def test_fill_must_be_a_non_empty_object(self) -> None:
        for fill in ({}, [], "x", None):
            with pytest.raises(ValueError, match="'fill' must be a non-empty object"):
                parse_test(_raw({"id": "v", "fill": fill}))

    def test_value_must_be_a_string(self) -> None:
        with pytest.raises(ValueError, match="'value' must be a string"):
            parse_test(_raw({"id": "v", "fill": {"#email": {"value": 5}}}))

    def test_value_is_required(self) -> None:
        with pytest.raises(ValueError, match="'value' must be a string"):
            parse_test(_raw({"id": "v", "fill": {"#email": {"expect": "rejected"}}}))

    def test_override_must_be_an_object(self) -> None:
        with pytest.raises(ValueError, match="an override must be an object"):
            parse_test(_raw({"id": "v", "fill": {"#email": "bad"}}))

    def test_unknown_expectation_is_refused(self) -> None:
        with pytest.raises(ValueError, match="'expect' must be one of"):
            parse_test(_raw(_variant("v", expect="maybe")))

    def test_a_misspelled_key_is_refused_not_ignored(self) -> None:
        with pytest.raises(ValueError, match=r"unknown keys \['expected'\]"):
            parse_test(_raw({"id": "v", "fill": {"#email": {"value": "x", "expected": "rejected"}}}))

    def test_unknown_variant_key_is_refused(self) -> None:
        with pytest.raises(ValueError, match=r"variants\[0\]: unknown keys \['values'\]"):
            parse_test(_raw({"id": "v", "values": {}, "fill": {"#email": {"value": "x"}}}))


class TestControl:
    def test_flow_with_variants_carries_no_expect(self) -> None:
        flow = [_VISIT, _fill("#email", "bad", "rejected"), _fill("#name", "Ada"), _SUBMIT, _CAPTURE]
        with pytest.raises(ValueError, match="step 1 \\(fill\\) sets 'expect', but a test with variants"):
            parse_test(_raw(_variant("v", selector="#name", value="", expect="rejected"), flow=flow))

    def test_flow_with_expect_and_no_variants_still_loads(self) -> None:
        flow = [_VISIT, _fill("#email", "bad", "rejected"), _SUBMIT, _CAPTURE]
        assert parse_test(_raw(flow=flow)).flow[1].expect == "rejected"

    def test_expectations_on_variants_count_as_a_result(self) -> None:
        flow = [_VISIT, _fill("#email", "ada@example.com"), _SUBMIT]
        test = parse_test(_raw(_variant("v"), flow=flow))
        assert test.variants[0].id == "v"

    def test_without_captures_or_expectations_the_test_is_refused(self) -> None:
        flow = [_VISIT, _fill("#email", "ada@example.com"), _SUBMIT]
        with pytest.raises(ValueError, match="at least one 'capture' or 'expect' step"):
            parse_test(_raw(_variant("v", expect=None), flow=flow))


class TestResolvedFlowRules:
    def test_one_expectation_per_submit_holds_in_each_variant(self) -> None:
        two = {"id": "two", "fill": {"#email": {"value": "x", "expect": "rejected"},
                                     "#name": {"value": "", "expect": "rejected"}}}
        with pytest.raises(ValueError, match="variant 'two': steps 1 and 2 both set 'expect'"):
            parse_test(_raw(two))

    def test_other_overrides_without_expect_are_allowed(self) -> None:
        one = {"id": "one", "fill": {"#email": {"value": "x", "expect": "rejected"}, "#name": {"value": "Bo"}}}
        test = parse_test(_raw(one))
        assert test.variants[0].fill["#name"].expect is None

    def test_an_expectation_needs_a_submit_after_it(self) -> None:
        flow = [_VISIT, _SUBMIT, _fill("#email", "ada@example.com"), _CAPTURE]
        with pytest.raises(ValueError, match="variant 'v': step 2 \\(fill\\) sets 'expect' but no submit"):
            parse_test(_raw(_variant("v"), flow=flow))

    def test_one_expectation_per_submit_across_two_forms(self) -> None:
        flow = [_VISIT, _fill("#email", "a@x.io"), _SUBMIT, _VISIT, _fill("#zip", "12345"), _SUBMIT, _CAPTURE]
        both = {"id": "both", "fill": {"#email": {"value": "x", "expect": "rejected"},
                                       "#zip": {"value": "1", "expect": "rejected"}}}
        assert parse_test(_raw(both, flow=flow)).variants[0].id == "both"


class TestResolve:
    def test_default_is_the_flow_as_written(self) -> None:
        test = parse_test(_raw(_variant("v")))
        assert resolve_variant(test, DEFAULT_VARIANT) == test.flow

    def test_variant_replaces_value_and_expect(self) -> None:
        test = parse_test(_raw(_variant("v", value="ada.example.com")))
        flow = resolve_variant(test, "v")
        assert (flow[1].value, flow[1].expect) == ("ada.example.com", "rejected")
        assert (flow[2].value, flow[2].expect) == ("Ada", None)
        assert test.flow[1].value == "ada@example.com"

    def test_other_steps_are_untouched(self) -> None:
        test = parse_test(_raw(_variant("v")))
        flow = resolve_variant(test, "v")
        assert [s.kind for s in flow] == [s.kind for s in test.flow]
        assert flow[3] is test.flow[3]

    def test_unknown_id_is_refused(self) -> None:
        test = parse_test(_raw(_variant("v")))
        with pytest.raises(ValueError, match="has no variant 'nope'"):
            resolve_variant(test, "nope")

    def test_reordering_steps_keeps_overrides_on_their_field(self) -> None:
        flow = [_VISIT, _fill("#name", "Ada"), _fill("#email", "ada@example.com"), _SUBMIT, _CAPTURE]
        test = parse_test(_raw(_variant("v"), flow=flow))
        resolved = resolve_variant(test, "v")
        assert (resolved[2].selector, resolved[2].value) == ("#email", "bad")
        assert resolved[1].value == "Ada"


class TestSelect:
    def test_keeps_the_named_variants_in_the_tests_order(self) -> None:
        test = parse_test(_raw(_variant("a"), _variant("b"), _variant("c")))
        assert [v.id for v in select_variants(test, ["c", "a", "c"]).variants] == ["a", "c"]

    def test_default_alone_keeps_only_the_control(self) -> None:
        test = parse_test(_raw(_variant("a")))
        control = select_variants(test, [DEFAULT_VARIANT])
        assert control.variants == ()
        assert control.has_control and "control_only" not in control.to_dict()
        assert not select_variants(test, ["a"]).control_only

    def test_a_test_without_variants_has_no_control(self) -> None:
        raw = _raw(_variant("a"))
        del raw["variants"]
        assert not select_variants(parse_test(raw), [DEFAULT_VARIANT]).has_control

    def test_unknown_id_is_refused_and_lists_the_known_ones(self) -> None:
        test = parse_test(_raw(_variant("a"), _variant("b")))
        with pytest.raises(ValueError, match="has no variant 'nope'; it has: a, b"):
            select_variants(test, ["a", "nope"])
