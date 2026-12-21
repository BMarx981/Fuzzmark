"""Browser tests for unique values each run (item 19), on a WordPress-shaped
comment form that refuses a comment it has already seen.

Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import json
import re
import secrets
from pathlib import Path
from urllib.request import urlopen

import pytest

from fuzzmark.driver import VERDICT_PASS, parse_test, run_flow
from fuzzmark.driver.outcomes import REASON_DUPLICATE
from fuzzmark.compare import compare_images
from fuzzmark.driver.unique import has_mark, strip_marks

pytestmark = pytest.mark.browser

TEXT = "Testing this form with Fuzzmark."


def _comment_test(url: str, *, unique: bool, **extra) -> dict:
    comment = {"kind": "fill", "selector": "#comment", "value": TEXT}
    if unique:
        comment["unique"] = True
    return {
        "name": "comments",
        "flow": [
            {"kind": "visit", "url": url},
            comment,
            {"kind": "fill", "selector": "#author", "value": "Ada Lovelace"},
            {"kind": "fill", "selector": "#email", "value": "user@example.com"},
            {"kind": "fill", "selector": "#url", "value": "https://example.com"},
            {"kind": "interact", "selector": "#submit", "action": "click"},
            {"kind": "capture", "name": "comments-after-submit"},
        ],
        "variants": [
            {"id": "url-path", "fill": {"#url": {"value": "https://example.com/a?b=1", "expect": "accepted"}}},
            {"id": "author-accent", "fill": {"#author": {"value": "José Núñez", "expect": "accepted"}}},
            {"id": "email-no-at", "fill": {"#email": {"value": "user.example.com", "expect": "rejected"}}},
        ],
        **extra,
    }


def _post(fixture_http_url: str) -> tuple[str, str]:
    key = secrets.token_hex(6)
    return f"{fixture_http_url}/outcome/comments?post={key}", key


def _seen(fixture_http_url: str, key: str) -> list[dict]:
    with urlopen(f"{fixture_http_url}/outcome/comments-seen?post={key}") as resp:
        return json.loads(resp.read())


def _control_only(test: dict) -> dict:
    return {k: v for k, v in test.items() if k != "variants"}


def _no_marks(obj) -> bool:
    return re.search(r"fz-\d{8}", json.dumps(obj, ensure_ascii=False)) is None


def test_without_unique_the_site_refuses_the_repeated_text(tmp_path: Path, fixture_http_url: str) -> None:
    url, key = _post(fixture_http_url)
    result = run_flow(parse_test(_comment_test(url, unique=False)), tmp_path)
    reasons = {o.variant: o.reason for o in result.outcomes if not o.control}
    assert reasons["url-path"] == REASON_DUPLICATE
    assert reasons["author-accent"] != REASON_DUPLICATE
    assert [c["duplicate"] for c in _seen(fixture_http_url, key)] == [False, True, False]


def test_with_unique_each_run_is_judged_on_its_own_value(tmp_path: Path, fixture_http_url: str) -> None:
    url, key = _post(fixture_http_url)
    result = run_flow(parse_test(_comment_test(url, unique=True)), tmp_path)
    assert all(o.reason != REASON_DUPLICATE for o in result.outcomes), result.outcomes
    verdicts = {o.variant: o.verdict for o in result.outcomes if not o.control}
    assert verdicts["url-path"] == VERDICT_PASS
    assert verdicts["author-accent"] == VERDICT_PASS

    seen = _seen(fixture_http_url, key)
    assert [c["duplicate"] for c in seen] == [False, False, False]
    assert all(strip_marks(c["comment"]) == TEXT and has_mark(c["comment"]) for c in seen)
    assert len({c["comment"] for c in seen}) == 3


def test_results_and_the_saved_run_never_hold_the_mark(tmp_path: Path, fixture_http_url: str) -> None:
    url, _key = _post(fixture_http_url)
    test = _comment_test(url, unique=True)
    test["variants"] = [
        {"id": "email-plus", "fill": {"#email": {"value": "user+tag@example.com", "expect": "accepted"}}},
    ]
    result = run_flow(parse_test(test), tmp_path)
    assert _no_marks(result.to_dict())
    for path in tmp_path.rglob("*.json"):
        assert _no_marks(json.loads(path.read_text())), path


def test_a_second_run_of_the_same_test_gets_a_new_mark(tmp_path: Path, fixture_http_url: str) -> None:
    url, key = _post(fixture_http_url)
    test = parse_test(_control_only(_comment_test(url, unique=True)))
    first = run_flow(test, tmp_path / "one")
    second = run_flow(test, tmp_path / "two")
    for result in (first, second):
        assert all(o.reason != REASON_DUPLICATE for o in result.outcomes), result.outcomes
    assert [c["duplicate"] for c in _seen(fixture_http_url, key)] == [False, False]


def test_each_viewport_gets_its_own_mark(tmp_path: Path, fixture_http_url: str) -> None:
    url, key = _post(fixture_http_url)
    viewports = [{"name": "narrow", "width": 420, "height": 800}, {"name": "wide", "width": 1200, "height": 800}]
    test = parse_test(_control_only(_comment_test(url, unique=True, viewports=viewports)))
    result = run_flow(test, tmp_path)
    assert all(o.reason != REASON_DUPLICATE for o in result.outcomes), result.outcomes
    seen = _seen(fixture_http_url, key)
    assert len(seen) == 2 and len({c["comment"] for c in seen}) == 2


def test_a_variant_of_the_marked_field_sends_its_own_value_unmarked(tmp_path: Path, fixture_http_url: str) -> None:
    url, key = _post(fixture_http_url)
    test = _comment_test(url, unique=True)
    test["variants"] = [{"id": "comment-other", "fill": {"#comment": {"value": "Another view.", "expect": "accepted"}}}]
    run_flow(parse_test(test), tmp_path)
    comments = [c["comment"] for c in _seen(fixture_http_url, key)]
    assert len(comments) == 2 and has_mark(comments[0])
    assert comments[1] == "Another view."


def test_a_walk_marks_a_unique_fill_and_a_rebuild_marks_it_anew(tmp_path: Path, fixture_http_url: str) -> None:
    from fuzzmark.driver.walk import close_all_walks
    from fuzzmark.project import init_project
    from fuzzmark.server.routes import dispatch

    url, key = _post(fixture_http_url)
    project = tmp_path / "project.json"
    init_project(project, "walks", f"{fixture_http_url}/outcome/")
    steps = [
        {"kind": "fill", "selector": "#comment", "value": TEXT, "unique": True},
        {"kind": "fill", "selector": "#author", "value": "Ada Lovelace"},
        {"kind": "fill", "selector": "#email", "value": "user@example.com"},
        {"kind": "submit", "selector": "#submit"},
    ]
    try:
        wid = dispatch("POST", "/api/walks", {"path": str(project), "url": url})["walk_id"]
        answers = [dispatch("POST", f"/api/walks/{wid}/steps", {"step": s}) for s in steps]
        assert answers[0]["step"] == steps[0]
        assert "unapproved=0" in answers[-1]["page"]["url"]
        rebuilt = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": [{"kind": "visit", "url": url}, *steps]})
        assert rebuilt["failed_at"] is None
    finally:
        close_all_walks()
    seen = _seen(fixture_http_url, key)
    assert [c["duplicate"] for c in seen] == [False, False]
    assert all(has_mark(c["comment"]) and strip_marks(c["comment"]) == TEXT for c in seen)


def _capture(result):
    return next(c for c in result.captures if c.name == "comments-after-submit")


def test_a_capture_masks_the_mark_where_the_page_shows_it(tmp_path: Path, fixture_http_url: str) -> None:
    url, key = _post(fixture_http_url)
    test = parse_test(_control_only(_comment_test(url, unique=True)))
    first = run_flow(test, tmp_path / "one")
    second = run_flow(test, tmp_path / "two")
    comments = [c["comment"] for c in _seen(fixture_http_url, key)]
    assert len(comments) == 2 and comments[0] != comments[1]

    shot1, shot2 = _capture(first), _capture(second)
    masks = [m for m in shot2.masks if m.source == "unique"]
    assert len(masks) == 1
    assert masks[0].width > 0 and masks[0].height > 0
    masked = compare_images(shot1.screenshot_path, shot2.screenshot_path, masks=list(shot1.masks) + list(shot2.masks))
    assert masked.verdict == VERDICT_PASS
    bare = compare_images(shot1.screenshot_path, shot2.screenshot_path)
    assert bare.score < masked.score, "the mark is visible, so only the mask keeps captures equal"


def test_a_test_without_unique_gets_no_mark_masks(tmp_path: Path, fixture_http_url: str) -> None:
    url, _key = _post(fixture_http_url)
    result = run_flow(parse_test(_control_only(_comment_test(url, unique=False))), tmp_path)
    assert _capture(result).masks == ()


def test_a_field_still_holding_the_mark_is_masked(tmp_path: Path, fixture_http_url: str) -> None:
    url, _key = _post(fixture_http_url)
    test = {
        "name": "comments-typed",
        "flow": [
            {"kind": "visit", "url": url},
            {"kind": "fill", "selector": "#comment", "value": TEXT, "unique": True},
            {"kind": "capture", "name": "comments-typed", "full_page": False},
        ],
    }
    result = run_flow(parse_test(test), tmp_path)
    capture = next(c for c in result.captures if c.name == "comments-typed")
    assert [m.source for m in capture.masks] == ["unique"]
