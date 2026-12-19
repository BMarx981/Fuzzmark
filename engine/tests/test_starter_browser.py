"""Starter tests on the fixture server's `/journey/contact` page, a page with
three forms: the form each field and button belongs to, the draft the route
makes from the page or from a walk on it, and a run of that draft.
Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import run_flow
from fuzzmark.driver.flow import parse_test
from fuzzmark.driver.walk import close_all_walks
from fuzzmark.extractor import extract_ctas, extract_fields
from fuzzmark.project import init_project
from fuzzmark.server.routes import dispatch

pytestmark = pytest.mark.browser


@pytest.fixture(autouse=True)
def _close_walks():
    yield
    close_all_walks()


def _project(tmp_path: Path, base: str) -> str:
    path = tmp_path / "project.json"
    init_project(path, "starter", f"{base}/journey/")
    return str(path)


def test_fields_and_buttons_name_their_form(fixture_http_url: str) -> None:
    url = f"{fixture_http_url}/journey/contact"
    fields = {f.id: f.form for f in extract_fields(url)}
    assert fields["q"] == "#search"
    for name in ("c-name", "c-email", "c-topic", "reply-email", "c-agree", "c-message"):
        assert fields[name] == "#contact", name
    assert fields["nl-email"] is None
    buttons = {c.label: c.form for c in extract_ctas(url) if c.kind == "button"}
    assert buttons["Search"] == "#search"
    assert buttons["Send message"] == "#contact"
    assert buttons["Preview"] is None, "a type=button submits nothing"
    assert buttons["Join"] is None


def test_a_draft_from_the_page_runs_with_every_variant(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    url = f"{fixture_http_url}/journey/contact"
    asked = dispatch("POST", "/api/starter-test", {"path": project, "url": url})
    assert [(f["form"], f["submit"]) for f in asked["forms"]] == [
        ("#search", "Search"),
        ("#contact", "Send message"),
        (None, None),
    ]
    draft = dispatch("POST", "/api/starter-test", {"path": project, "url": url, "form": "#contact"})
    assert draft["submit"]["label"] == "Send message"
    flow = draft["test"]["flow"]
    flow.insert(-1, {"kind": "expect", "check": "text_visible", "text": "Your message was sent."})
    result = run_flow(parse_test(draft["test"]), tmp_path / "run", timeout_ms=5000)

    assert not result.stops
    assert [a for a in result.assertions if not a.passed] == []
    ran = [v for v in result.variants if v.id != "default"]
    assert len(ran) == draft["submits"] - 1
    assert all(v.status == "ran" for v in ran), [(v.id, v.status, v.reason) for v in ran]
    assert [(o.variant, o.verdict, o.outcome) for o in result.outcomes if o.verdict != "pass"] == []
    rejected = {o.variant: o.outcome for o in result.outcomes if o.expected == "rejected"}
    assert rejected.get("agree-unchecked") == "rejected"


def test_a_draft_from_a_walk_matches_the_page(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    url = f"{fixture_http_url}/journey/contact"
    wid = dispatch("POST", "/api/walks", {"path": project, "url": url})["walk_id"]
    walked = dispatch("POST", "/api/starter-test", {"path": project, "walk_id": wid, "form": "#contact"})
    read = dispatch("POST", "/api/starter-test", {"path": project, "url": url, "form": "#contact"})
    assert walked["test"] == read["test"]
