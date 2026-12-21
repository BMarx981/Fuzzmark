"""Starter tests for a form: a draft from the page's fields and buttons, pure."""

from __future__ import annotations

import ast
import re
from pathlib import Path

import pytest

from fuzzmark.driver import models as driver_models
from fuzzmark.driver.flow import parse_test
from fuzzmark.extractor import CTA, Field, Option, Validation
from fuzzmark.server import RouteError, dispatch
from fuzzmark.server import routes as server_routes
from fuzzmark.suggestions.starter import (
    MAX_VARIANTS,
    StarterError,
    control_value,
    forms_on_page,
    starter_test,
)

PAGE = "http://site.test/contact"
CONTACT = "#contact"
SEARCH = "#search"


def _field(selector, kind="input", type_="text", *, name=None, label=None, form=CONTACT, options=(), **validation):
    return Field(
        selector=selector,
        kind=kind,
        type=type_,
        name=name,
        id=selector.lstrip("#"),
        label=label,
        validation=Validation(**validation),
        options=[Option(value=v, label=l) for v, l in options],
        form=form,
    )


def _contact_fields() -> list[Field]:
    return [
        _field("#name", name="name", label="Your name", required=True),
        _field("#email", type_="email", name="email", label="Your email", required=True),
        _field(
            "#topic", "select", None, name="topic", label="Topic", required=True,
            options=(("", "Choose"), ("praise", "Praise"), ("bug", "Bug")),
        ),
        _field("#reply-email", type_="radio", name="reply", label="Email", required=True),
        _field("#reply-phone", type_="radio", name="reply", label="Phone"),
        _field("#agree", type_="checkbox", name="agree", label="I agree", required=True),
        _field("#news", type_="checkbox", name="news", label="Send me news"),
        _field("#file", type_="file", name="file", label="Attachment"),
        _field("#message", "textarea", None, name="message", label="Message", required=True),
    ]


def _ctas() -> list[CTA]:
    return [
        CTA(selector="#search-go", kind="button", label="Search", form=SEARCH),
        CTA(selector="#preview", kind="button", label="Preview"),
        CTA(selector="#send", kind="button", label="Send message", form=CONTACT),
        CTA(selector="a.home", kind="link", label="Home", href="/"),
    ]


def _draft(**kw) -> dict:
    return starter_test(PAGE, _contact_fields(), _ctas(), **kw)


def _variants(draft: dict) -> dict[str, dict]:
    return {v["id"]: v for v in draft["test"].get("variants", [])}


def test_one_form_gives_a_draft_with_control_values_submit_and_capture() -> None:
    draft = _draft()
    assert draft["form"] == CONTACT
    assert draft["name"] == "contact-form"
    assert draft["capture"] == "contact-form-after-submit"
    assert draft["test"]["flow"] == [
        {"kind": "visit", "url": PAGE},
        {"kind": "fill", "selector": "#name", "value": "Ada Lovelace"},
        {"kind": "fill", "selector": "#email", "value": "user@example.com"},
        {"kind": "interact", "selector": "#topic", "action": "select_option", "value": "praise"},
        {"kind": "interact", "selector": "#reply-email", "action": "check"},
        {"kind": "interact", "selector": "#agree", "action": "check"},
        {"kind": "fill", "selector": "#message", "value": "Testing this form with Fuzzmark.", "unique": True},
        {"kind": "interact", "selector": "#send", "action": "click"},
        {"kind": "capture", "name": "contact-form-after-submit"},
    ]
    assert draft["submit"] == {"selector": "#send", "label": "Send message"}
    assert "note" not in draft
    assert [r["label"] for r in draft["fields"]] == [
        "Your name", "Your email", "Topic", "Email", "I agree", "Message",
    ]
    assert draft["fields"][2]["control"] == "Praise"
    assert draft["fields"][4]["control"] == "checked"


def test_the_draft_is_a_valid_test_and_counts_its_submits() -> None:
    draft = _draft()
    test = parse_test(draft["test"])
    assert len(test.variants) == len(draft["test"]["variants"])
    assert draft["submits"] == 1 + len(test.variants)
    assert sum(r["variants"] for r in draft["fields"]) == len(test.variants)
    assert all(not step.expect for step in test.flow)


def test_every_suggestion_with_an_expectation_is_a_variant_except_the_control() -> None:
    variants = _variants(_draft())
    for v in variants.values():
        override = next(iter((v.get("fill") or v.get("interact")).values()))
        assert override["expect"] in ("accepted", "rejected")
    email = [v["fill"]["#email"] for v in variants.values() if "#email" in v.get("fill", {})]
    assert {"value": "user+tag@example.com", "expect": "accepted"} in email
    assert all(o["value"] != "user@example.com" for o in email)
    topic = [v["interact"]["#topic"] for v in variants.values() if "#topic" in v.get("interact", {})]
    assert {"value": "bug", "expect": "accepted"} in topic
    assert {"value": "", "expect": "rejected"} in topic
    assert all(o["value"] != "praise" for o in topic)
    reply = [v["interact"]["#reply-email"] for v in variants.values() if "#reply-email" in v.get("interact", {})]
    assert reply == [{"select": "#reply-phone", "expect": "accepted"}, {"select": "skip", "expect": "rejected"}]
    agree = [v["interact"]["#agree"] for v in variants.values() if "#agree" in v.get("interact", {})]
    assert agree == [{"action": "uncheck", "expect": "rejected"}]
    assert not any("#news" in (v.get("interact") or {}) for v in variants.values())


def test_a_variant_that_needs_novalidate_is_left_out_and_counted() -> None:
    draft = _draft()
    values = [o["value"] for v in _variants(draft).values() for o in (v.get("interact") or {}).values() if "value" in o]
    assert "__not_a_real_option__" not in values
    assert draft["left_out"]["needs_novalidate"] >= 1


def test_variant_ids_are_unique_and_valid() -> None:
    ids = [v["id"] for v in _draft()["test"]["variants"]]
    assert len({i.lower() for i in ids}) == len(ids)
    assert "default" not in ids
    assert all(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", i) for i in ids)
    assert any(i.startswith("email-") for i in ids)


def test_a_page_with_several_forms_asks_which() -> None:
    fields = [
        _field("#q", type_="search", name="q", label="Search", form=SEARCH),
        *_contact_fields(),
        _field("#nl", type_="email", name="nl", label="Newsletter email", form=None),
    ]
    asked = starter_test(PAGE, fields, _ctas())
    assert asked == {
        "forms": [
            {"form": SEARCH, "fields": ["Search"], "field_count": 1, "submit": "Search"},
            {
                "form": CONTACT,
                "fields": ["Your name", "Your email", "Topic", "Email", "Phone", "I agree", "Message"],
                "field_count": 7,
                "submit": "Send message",
            },
            {"form": None, "fields": ["Newsletter email"], "field_count": 1, "submit": None},
        ]
    }
    assert starter_test(PAGE, fields, _ctas(), form=CONTACT)["form"] == CONTACT
    loose = starter_test(PAGE, fields, _ctas(), form=None)
    assert loose["submit"] is None
    assert loose["note"].startswith("No button on the page submits this form")
    assert [s["kind"] for s in loose["test"]["flow"]] == ["visit", "fill", "capture"]


def test_an_unknown_form_or_a_page_with_none_is_refused() -> None:
    with pytest.raises(StarterError, match="no form '#other'"):
        _draft(form="#other")
    with pytest.raises(StarterError, match="no form on this page"):
        starter_test(PAGE, [_field("#news", type_="checkbox", label="News")], _ctas())


def test_fields_take_turns_past_the_cap() -> None:
    fields = [_field(f"#f{i}", type_="email", name=f"f{i}", label=f"Email {i}") for i in range(30)]
    draft = starter_test(PAGE, fields, [CTA(selector="#send", kind="button", label="Send", form=CONTACT)])
    assert len(draft["test"]["variants"]) == MAX_VARIANTS
    assert all(r["variants"] >= 3 for r in draft["fields"])
    assert draft["left_out"]["over_cap"] > 0
    order = [next(iter(v["fill"])) for v in draft["test"]["variants"]]
    assert order == sorted(order, key=lambda s: int(s[2:])), "variants stay in field order"
    parse_test(draft["test"])


def test_the_cap_is_the_runners() -> None:
    assert MAX_VARIANTS == driver_models.MAX_VARIANTS


@pytest.mark.parametrize(
    ("field", "expected"),
    [
        (_field("#u", name="username", label="Username"), "ada_lovelace"),
        (_field("#fn", name="first_name", label="First name"), "Ada"),
        (_field("#ln", label="Last name"), "Lovelace"),
        (_field("#zip", label="ZIP code"), "94103"),
        (_field("#mail", label="E-mail"), "user@example.com"),
        (_field("#x", label="Favourite colour"), "Fuzzmark test"),
        (_field("#t", type_="tel", label="Phone"), "+15555550123"),
        (_field("#n", type_="number", label="Guests", min="1", max="10"), "1"),
        (_field("#n2", type_="number", label="Year", min="1900", max="2100"), "1900"),
        (_field("#n3", type_="number", label="Count"), "42"),
        (_field("#short", label="Initials", maxlength=2), "Fu"),
        (_field("#long", "textarea", None, label="Story", minlength=40), None),
        (_field("#pat", label="Code", pattern="[A-Z]{3}"), "Fuzzmark test"),
    ],
)
def test_control_values(field: Field, expected) -> None:
    from fuzzmark.suggestions import suggest

    value = control_value(field, suggest(field))
    if expected is None:
        assert len(value) >= 40
    else:
        assert value == expected


def test_forms_on_page_skips_forms_with_nothing_to_set() -> None:
    fields = [_field("#news", type_="checkbox", label="News", form="#nl"), *_contact_fields()]
    assert [f["form"] for f in forms_on_page(fields, _ctas())] == [CONTACT]


def test_the_module_imports_no_browser() -> None:
    source = Path(__file__).parents[1] / "src" / "fuzzmark" / "suggestions" / "starter.py"
    names = set()
    for node in ast.walk(ast.parse(source.read_text(encoding="utf-8"))):
        if isinstance(node, ast.ImportFrom):
            names.add(node.module or "")
        elif isinstance(node, ast.Import):
            names.update(a.name for a in node.names)
    assert not any("playwright" in n or "driver" in n for n in names)


class TestStarterRoute:
    def _project(self, tmp_path: Path) -> str:
        path = str(tmp_path / "project.json")
        dispatch("POST", "/api/projects/init", {"path": path, "name": "demo", "base_url": "http://site.test/"})
        return path

    def _fake_page(self, monkeypatch, fields, ctas, seen: list) -> None:
        def fake_fields(url, *, session=None):
            seen.append(("fields", url, session))
            return fields

        def fake_ctas(url, *, session=None):
            seen.append(("ctas", url, session))
            return ctas

        monkeypatch.setattr(server_routes, "_extract_fields", fake_fields)
        monkeypatch.setattr(server_routes, "_extract_ctas", fake_ctas)

    def test_reads_the_page_and_answers_a_draft(self, tmp_path: Path, monkeypatch) -> None:
        seen: list = []
        self._fake_page(monkeypatch, _contact_fields(), _ctas(), seen)
        body = dispatch("POST", "/api/starter-test", {"path": self._project(tmp_path), "url": PAGE})
        assert seen == [("fields", PAGE, None), ("ctas", PAGE, None)]
        assert body == starter_test(PAGE, _contact_fields(), _ctas())

    def test_asks_which_form_then_takes_the_choice(self, tmp_path: Path, monkeypatch) -> None:
        fields = [_field("#q", type_="search", label="Search", form=SEARCH), *_contact_fields()]
        self._fake_page(monkeypatch, fields, _ctas(), [])
        path = self._project(tmp_path)
        asked = dispatch("POST", "/api/starter-test", {"path": path, "url": PAGE})
        assert [f["form"] for f in asked["forms"]] == [SEARCH, CONTACT]
        chosen = dispatch("POST", "/api/starter-test", {"path": path, "url": PAGE, "form": CONTACT})
        assert chosen["form"] == CONTACT
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/starter-test", {"path": path, "url": PAGE, "form": 3})
        assert exc.value.status == 400

    def test_a_page_with_no_form_is_422(self, tmp_path: Path, monkeypatch) -> None:
        self._fake_page(monkeypatch, [], _ctas(), [])
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/starter-test", {"path": self._project(tmp_path), "url": PAGE})
        assert exc.value.status == 422

    def test_a_page_that_cannot_be_read_is_502(self, tmp_path: Path, monkeypatch) -> None:
        def broken(url, *, session=None):
            raise RuntimeError("net::ERR_CONNECTION_REFUSED")

        monkeypatch.setattr(server_routes, "_extract_fields", broken)
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/starter-test", {"path": self._project(tmp_path), "url": PAGE})
        assert exc.value.status == 502
        assert "ERR_CONNECTION_REFUSED" in exc.value.message

    def test_reads_the_walks_page(self, tmp_path: Path, monkeypatch) -> None:
        class _Walk:
            def controls(self):
                return PAGE, _contact_fields(), _ctas()

        monkeypatch.setattr(server_routes, "get_walk", lambda wid: _Walk())
        body = dispatch("POST", "/api/starter-test", {"path": self._project(tmp_path), "walk_id": "w1"})
        assert body["test"]["flow"][0] == {"kind": "visit", "url": PAGE}

    def test_a_walk_that_is_gone_is_404(self, tmp_path: Path) -> None:
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/starter-test", {"path": self._project(tmp_path), "walk_id": "nope"})
        assert exc.value.status == 404
