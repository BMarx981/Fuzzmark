"""Suggestions for selects, checkboxes, and radios: each carries the interact
override a variant applies, and checkbox and radio rows are their own
`choice` category. No browser."""

from __future__ import annotations

from fuzzmark.driver import parse_test
from fuzzmark.extractor import Field, Option, Validation
from fuzzmark.suggestions import (
    ACCEPTED,
    CATEGORIES,
    CHOICE,
    REJECTED,
    suggest,
    suggest_all,
    suggest_site,
)


def _field(selector: str, type: str | None, *, kind: str = "input", name: str | None = None,
           label: str | None = None, required: bool = False, options: list[Option] | None = None) -> Field:
    return Field(
        selector=selector, kind=kind, type=type, name=name, id=None, label=label,
        validation=Validation(required=required), options=options or [],
    )


def _rows(suggestions) -> list[tuple]:
    return [(s.category, s.label, s.expect, s.to_dict().get("interact")) for s in suggestions]


_EMAIL = _field("#edit-contact-email", "radio", name="contact", label="By email", required=True)
_PHONE = _field("#edit-contact-phone", "radio", name="contact", label="By phone", required=True)
_POST = _field("#edit-contact-post", "radio", name="contact", label="By post", required=True)
_URGENT = _field("#edit-priority-urgent", "radio", name="priority", label="Urgent")
_TOPIC = _field(
    "#edit-topic", None, kind="select", required=True,
    options=[Option(value="", label="- Select -"), Option(value="praise", label="Praise")],
)


class TestCheckbox:
    def test_checked_and_unchecked(self) -> None:
        assert _rows(suggest(_field("#c", "checkbox"))) == [
            (CHOICE, "checked", None, {"action": "check"}),
            (CHOICE, "unchecked", None, {"action": "uncheck"}),
        ]

    def test_unchecked_expects_rejected_when_required(self) -> None:
        rows = _rows(suggest(_field("#c", "checkbox", required=True)))
        assert rows[1] == (CHOICE, "unchecked", REJECTED, {"action": "uncheck"})
        assert rows[0][2] is None


class TestRadio:
    def test_every_other_radio_in_the_group_then_none_chosen(self) -> None:
        page = [_EMAIL, _PHONE, _URGENT, _POST]
        assert _rows(suggest(_EMAIL, page_fields=page)) == [
            (CHOICE, "option 'By phone' chosen", ACCEPTED, {"select": "#edit-contact-phone"}),
            (CHOICE, "option 'By post' chosen", ACCEPTED, {"select": "#edit-contact-post"}),
            (CHOICE, "none chosen", REJECTED, {"select": "skip"}),
        ]

    def test_none_chosen_has_no_expectation_in_an_optional_group(self) -> None:
        normal = _field("#edit-priority-normal", "radio", name="priority", label="Normal")
        rows = _rows(suggest(normal, page_fields=[normal, _URGENT]))
        assert rows[-1] == (CHOICE, "none chosen", None, {"select": "skip"})

    def test_one_required_radio_makes_the_group_required(self) -> None:
        optional = _field("#a", "radio", name="g")
        required = _field("#b", "radio", name="g", required=True)
        assert suggest(optional, page_fields=[optional, required])[-1].expect == REJECTED

    def test_without_the_page_only_none_chosen(self) -> None:
        assert [s.label for s in suggest(_EMAIL)] == ["none chosen"]

    def test_a_radio_with_no_name_has_no_group(self) -> None:
        lone = _field("#lone", "radio")
        assert [s.label for s in suggest(lone, page_fields=[lone, _field("#other", "radio")])] == ["none chosen"]

    def test_suggest_all_and_suggest_site_find_the_group(self) -> None:
        page = [_EMAIL, _PHONE]
        assert [s.value for s in suggest_all(page)["#edit-contact-email"]] == ["#edit-contact-phone", "skip"]
        site = suggest_site({"pages": [{"url": "u", "fields": [f.to_dict() for f in page]}]})
        values = [s["value"] for s in site["pages"][0]["fields"][1]["suggestions"]]
        assert values == ["#edit-contact-email", "skip"]


class TestSelect:
    def test_each_chip_carries_its_override(self) -> None:
        assert _rows(suggest(_TOPIC)) == [
            ("empty", "placeholder option ('- Select -')", REJECTED, {"value": ""}),
            ("format-valid", "option 'Praise'", ACCEPTED, {"value": "praise"}),
            ("format-invalid", "value not in options", REJECTED, {"value": "__not_a_real_option__"}),
        ]

    def test_a_select_without_a_placeholder_gets_no_blank_row(self) -> None:
        field = _field("#s", None, kind="select", required=True, options=[Option(value="a", label="A")])
        assert [s.label for s in suggest(field)] == ["option 'A'", "value not in options"]

    def test_the_value_not_in_options_needs_novalidate(self) -> None:
        [row] = [s for s in suggest(_TOPIC) if s.label == "value not in options"]
        assert (row.expect, row.needs_novalidate) == (REJECTED, True)
        assert row.to_dict()["needs_novalidate"] is True

    def test_only_that_chip_needs_novalidate(self) -> None:
        assert [s.label for s in suggest(_TOPIC) if s.needs_novalidate] == ["value not in options"]


class TestShape:
    def test_typed_suggestions_keep_their_keys(self) -> None:
        [first, *_] = suggest(_field("#mail", "email", required=True))
        assert set(first.to_dict()) == {"category", "value", "label", "field_ref", "expect"}

    def test_choice_is_not_a_custom_table_category(self) -> None:
        assert CHOICE not in CATEGORIES

    def test_each_chip_makes_an_override_the_loader_takes(self) -> None:
        flow = [
            {"kind": "visit", "url": "http://localhost/c"},
            {"kind": "interact", "selector": "#edit-topic", "action": "select_option", "value": "praise"},
            {"kind": "interact", "selector": "#edit-contact-email", "action": "check"},
            {"kind": "interact", "selector": "#c", "action": "check"},
            {"kind": "interact", "selector": "#go", "action": "click"},
        ]
        chips = [
            *suggest(_TOPIC),
            *suggest(_EMAIL, page_fields=[_EMAIL, _PHONE]),
            *[s for s in suggest(_field("#c", "checkbox", required=True)) if s.label == "unchecked"],
        ]
        variants = [
            {"id": f"v{i}", "interact": {s.field_ref: {**s.to_dict()["interact"], **({"expect": s.expect} if s.expect else {})}}}
            for i, s in enumerate(chips)
            if s.interact is not None
        ]
        test = parse_test({"name": "t", "flow": flow, "variants": variants})
        assert len(test.variants) == len(variants) == 6
