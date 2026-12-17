"""Interact overrides without a browser: a variant that changes what a flow's
select, checkbox, or radio step does, how it resolves, and what the loader
refuses."""

from __future__ import annotations

import pytest

from fuzzmark.driver import (
    SKIP,
    FillOverride,
    InteractOverride,
    Test,
    parse_test,
    resolve_variant,
)
from fuzzmark.driver.guard import Guard, GuardRefused


_VISIT = {"kind": "visit", "url": "http://localhost:8000/contact"}
_NAME = {"kind": "fill", "selector": "#name", "value": "Ada"}
_TOPIC = {"kind": "interact", "selector": "#topic", "action": "select_option", "value": "praise"}
_CONSENT = {"kind": "interact", "selector": "#consent", "action": "check"}
_NEWS = {"kind": "interact", "selector": "#news", "action": "uncheck"}
_RADIO = {"kind": "interact", "selector": "#contact-email", "action": "check"}
_CLICK = {"kind": "interact", "selector": "#send", "action": "click"}
_CAPTURE = {"kind": "capture", "name": "after"}


def _flow() -> list[dict]:
    return [_VISIT, _NAME, _TOPIC, _CONSENT, _NEWS, _RADIO, _CLICK, _CAPTURE]


def _raw(*variants: dict, flow: list[dict] | None = None) -> dict:
    return {"name": "t", "flow": flow if flow is not None else _flow(), "variants": list(variants)}


def _interact(vid: str, selector: str, **override: str) -> dict:
    return {"id": vid, "interact": {selector: override}}


def _step(test: Test, vid: str, index: int):
    return resolve_variant(test, vid)[index]


class TestShape:
    def test_parses_and_round_trips(self) -> None:
        raw = _raw(
            _interact("topic-complaint", "#topic", value="complaint", expect="accepted"),
            _interact("consent-unchecked", "#consent", action="uncheck", expect="rejected"),
            _interact("contact-phone", "#contact-email", select="#contact-phone", expect="accepted"),
            _interact("contact-none", "#contact-email", select="skip", expect="rejected"),
        )
        test = parse_test(raw)
        assert test.variants[0].interact == {"#topic": InteractOverride(value="complaint", expect="accepted")}
        assert test.variants[0].fill == {}
        assert parse_test(test.to_dict()) == test
        assert test.to_dict()["variants"] == raw["variants"]

    def test_fill_and_interact_together(self) -> None:
        raw = _raw({
            "id": "both",
            "fill": {"#name": {"value": "Grace"}},
            "interact": {"#topic": {"value": "complaint", "expect": "accepted"}},
        })
        variant = parse_test(raw).variants[0]
        assert variant.fill == {"#name": FillOverride(value="Grace")}
        assert variant.to_dict() == raw["variants"][0]

    def test_a_variant_needs_fill_or_interact(self) -> None:
        with pytest.raises(ValueError, match="variant 'v': needs 'fill' or 'interact'"):
            parse_test(_raw({"id": "v"}))

    @pytest.mark.parametrize("value", [{}, [], "x", None])
    def test_interact_must_be_a_non_empty_object(self, value: object) -> None:
        with pytest.raises(ValueError, match="'interact' must be a non-empty object"):
            parse_test(_raw({"id": "v", "interact": value}))

    def test_tests_without_interact_write_no_interact_key(self) -> None:
        raw = _raw({"id": "v", "fill": {"#name": {"value": "", "expect": "rejected"}}})
        assert parse_test(raw).to_dict()["variants"] == raw["variants"]


class TestWhichStep:
    def test_selector_must_name_an_interact_step(self) -> None:
        with pytest.raises(ValueError, match="overrides '#zip' in 'interact', but no interact step"):
            parse_test(_raw(_interact("v", "#zip", value="x")))

    def test_a_fill_selector_is_not_an_interact(self) -> None:
        with pytest.raises(ValueError, match="overrides '#name' in 'interact', but no interact step"):
            parse_test(_raw(_interact("v", "#name", value="x")))

    def test_an_interact_selector_is_not_a_fill(self) -> None:
        with pytest.raises(ValueError, match="no fill step in the flow fills it"):
            parse_test(_raw({"id": "v", "fill": {"#topic": {"value": "x"}}}))

    def test_a_control_set_twice_is_refused(self) -> None:
        flow = [_VISIT, _TOPIC, _CLICK, _VISIT, _TOPIC, _CLICK, _CAPTURE]
        with pytest.raises(ValueError, match=r"overrides '#topic', which steps \[1, 4\] all act on"):
            parse_test(_raw(_interact("v", "#topic", value="x"), flow=flow))

    def test_a_click_is_never_overridden(self) -> None:
        with pytest.raises(ValueError, match=r"step 6 \(click\) clicks it, and a variant never clicks something else"):
            parse_test(_raw(_interact("v", "#send", select="#draft")))


class TestOverrideShape:
    @pytest.mark.parametrize(
        "override",
        [{}, {"expect": "rejected"}, {"value": "a", "action": "skip"}, {"action": "skip", "select": "skip"}],
    )
    def test_exactly_one_change(self, override: dict) -> None:
        with pytest.raises(ValueError, match="an interact override has one of 'value', 'action', or 'select'"):
            parse_test(_raw({"id": "v", "interact": {"#consent": override}}))

    def test_must_be_an_object(self) -> None:
        with pytest.raises(ValueError, match="an interact override has one of"):
            parse_test(_raw({"id": "v", "interact": {"#consent": "skip"}}))

    def test_a_misspelled_key_is_refused(self) -> None:
        with pytest.raises(ValueError, match=r"unknown keys \['choose'\]"):
            parse_test(_raw({"id": "v", "interact": {"#consent": {"choose": "skip"}}}))

    def test_unknown_expectation_is_refused(self) -> None:
        with pytest.raises(ValueError, match="'expect' must be one of"):
            parse_test(_raw(_interact("v", "#consent", action="skip", expect="maybe")))


class TestSelect:
    def test_takes_another_value_and_its_expectation(self) -> None:
        test = parse_test(_raw(_interact("v", "#topic", value="complaint", expect="accepted")))
        step = _step(test, "v", 2)
        assert (step.action, step.value, step.expect) == ("select_option", "complaint", "accepted")

    def test_the_empty_option_is_a_value(self) -> None:
        test = parse_test(_raw(_interact("v", "#topic", value="", expect="rejected")))
        assert _step(test, "v", 2).value == ""

    @pytest.mark.parametrize("override", [{"action": "skip"}, {"select": "#other"}])
    def test_only_a_value(self, override: dict) -> None:
        with pytest.raises(ValueError, match=r"step 2 \(select_option\) chooses an option, so its override gives another 'value'"):
            parse_test(_raw({"id": "v", "interact": {"#topic": override}}))

    def test_value_must_be_a_string(self) -> None:
        with pytest.raises(ValueError, match="'value' must be a string"):
            parse_test(_raw(_interact("v", "#topic", value=3)))  # type: ignore[arg-type]


class TestCheckbox:
    @pytest.mark.parametrize(("selector", "index", "action"), [("#consent", 3, "uncheck"), ("#news", 4, "check")])
    def test_takes_the_other_action(self, selector: str, index: int, action: str) -> None:
        test = parse_test(_raw(_interact("v", selector, action=action, expect="rejected")))
        step = _step(test, "v", index)
        assert (step.selector, step.action, step.expect) == (selector, action, "rejected")

    def test_skip_keeps_the_step_and_its_expectation(self) -> None:
        test = parse_test(_raw(_interact("v", "#consent", action="skip", expect="rejected")))
        step = _step(test, "v", 3)
        assert (step.kind, step.selector, step.action, step.expect) == ("interact", "#consent", SKIP, "rejected")

    @pytest.mark.parametrize(("selector", "action", "other"), [("#consent", "check", "uncheck"), ("#news", "uncheck", "check")])
    def test_the_same_action_is_refused(self, selector: str, action: str, other: str) -> None:
        with pytest.raises(ValueError, match=f"can be overridden with 'action' '{other}' or 'skip', not '{action}'"):
            parse_test(_raw(_interact("v", selector, action=action)))

    def test_click_is_not_an_action_override(self) -> None:
        with pytest.raises(ValueError, match="not 'click'"):
            parse_test(_raw(_interact("v", "#consent", action="click")))

    def test_no_value(self) -> None:
        with pytest.raises(ValueError, match=r"step 3 \(check\) has no value to change; give 'action' \('uncheck' or 'skip'\) or, for a radio, 'select'"):
            parse_test(_raw(_interact("v", "#consent", value="1")))

    def test_an_uncheck_step_cannot_select(self) -> None:
        with pytest.raises(ValueError, match=r"'select' chooses another radio .* and step 4 \(uncheck\) unchecks"):
            parse_test(_raw(_interact("v", "#news", select="#other")))


class TestRadio:
    def test_select_clicks_another_radio_and_remembers_the_first(self) -> None:
        test = parse_test(_raw(_interact("v", "#contact-email", select="#contact-phone", expect="accepted")))
        step = _step(test, "v", 5)
        assert (step.selector, step.replaces, step.action, step.expect) == (
            "#contact-phone", "#contact-email", "check", "accepted",
        )

    def test_select_skip_chooses_none(self) -> None:
        test = parse_test(_raw(_interact("v", "#contact-email", select="skip", expect="rejected")))
        step = _step(test, "v", 5)
        assert (step.selector, step.action, step.replaces) == ("#contact-email", SKIP, None)

    def test_the_same_radio_is_refused(self) -> None:
        with pytest.raises(ValueError, match="names the radio the flow already selects"):
            parse_test(_raw(_interact("v", "#contact-email", select="#contact-email")))

    def test_select_must_be_a_selector(self) -> None:
        with pytest.raises(ValueError, match="'select' must be another radio's selector, or 'skip'"):
            parse_test(_raw(_interact("v", "#contact-email", select=" ")))

    def test_the_resolved_step_writes_no_replaces(self) -> None:
        test = parse_test(_raw(_interact("v", "#contact-email", select="#contact-phone")))
        assert "replaces" not in _step(test, "v", 5).to_dict()


class TestExpectations:
    def test_an_interact_expectation_counts_as_a_result(self) -> None:
        flow = [_VISIT, _NAME, _CONSENT, _CLICK]
        test = parse_test(_raw(_interact("v", "#consent", action="skip", expect="rejected"), flow=flow))
        assert test.variants[0].overrides_expect()

    def test_one_expectation_per_submit_across_fill_and_interact(self) -> None:
        raw = _raw({
            "id": "v",
            "fill": {"#name": {"value": "", "expect": "rejected"}},
            "interact": {"#consent": {"action": "skip", "expect": "rejected"}},
        })
        with pytest.raises(ValueError, match=r"variant 'v': steps 1 and 3 both set 'expect' before the same submit"):
            parse_test(raw)

    def test_an_interact_expectation_needs_a_submit_after_it(self) -> None:
        flow = [_VISIT, _NAME, _CLICK, _CONSENT, _CAPTURE]
        with pytest.raises(ValueError, match=r"step 3 \(interact\) sets 'expect' but no submit or click follows it"):
            parse_test(_raw(_interact("v", "#consent", action="skip", expect="rejected"), flow=flow))

    def test_a_flow_interact_step_still_takes_no_expect(self) -> None:
        flow = [_VISIT, {**_CONSENT, "expect": "rejected"}, _CLICK]
        with pytest.raises(ValueError, match=r"'expect' is only valid on fill steps"):
            parse_test({"name": "t", "flow": flow})

    def test_the_guard_counts_an_interact_expectation_as_a_submit(self) -> None:
        url = "https://www.example.com/contact"
        flow = [{**_VISIT, "url": url}, _NAME, _CONSENT, _CLICK]
        test = parse_test(_raw(_interact("v", "#consent", action="skip", expect="rejected"), flow=flow))
        with pytest.raises(GuardRefused) as exc:
            Guard().preflight(test)
        assert (exc.value.variant, exc.value.step_index, exc.value.action) == ("v", 3, "submit")
