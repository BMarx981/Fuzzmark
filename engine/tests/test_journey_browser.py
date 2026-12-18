"""Browser tests for the journey steps on the fixture server's `/journey/`
pages: list positions from `extract_ctas`, the `scroll` step, a click that
loads the next page, and a position step following a reordered list.
Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import ASSERTION_PASS, parse_test, run_flow
from fuzzmark.extractor import extract_ctas

pytestmark = pytest.mark.browser

_VIEWPORT = (800, 900)


def _run(tmp_path: Path, flow: list[dict]):
    return run_flow(parse_test({"name": "journey", "flow": flow}), tmp_path, viewport=_VIEWPORT)


def _verdicts(result) -> list[str]:
    return [a.verdict for a in result.assertions]


def _list_ctas(base: str, query: str = ""):
    ctas = extract_ctas(f"{base}/journey/posts{query}")
    return [c for c in ctas if (c.href or "").startswith("/journey/posts/")]


def test_post_links_carry_their_list_position(fixture_http_url: str) -> None:
    posts = _list_ctas(fixture_http_url)
    assert [c.href for c in posts] == [
        f"/journey/posts/{s}" for s in ("alpha", "bravo", "charlie", "delta", "echo", "foxtrot")
    ]
    for i, cta in enumerate(posts):
        assert cta.list is not None, cta
        assert (cta.list.index, cta.list.count) == (i + 1, 6)
        assert cta.list.selector.endswith(f" >> nth={i}")
        assert cta.list.selector != cta.selector
        assert cta.to_dict()["list"] == {
            "selector": cta.list.selector,
            "index": i + 1,
            "count": 6,
        }


def test_menu_lone_and_inline_links_get_no_list(fixture_http_url: str) -> None:
    ctas = extract_ctas(f"{fixture_http_url}/journey/posts")
    menu = [c for c in ctas if c.href in ("/journey/", "/journey/posts")]
    assert len(menu) == 2
    for cta in menu:
        assert cta.list is None
        assert "list" not in cta.to_dict()
    home = extract_ctas(f"{fixture_http_url}/journey/")
    read = next(c for c in home if c.label == "Read the posts")
    assert read.list is None
    picks = [c for c in home if c.label in ("Alpha", "Bravo", "Charlie")]
    assert len(picks) == 3
    assert all(c.list is None for c in picks)


def test_position_selector_finds_that_item(fixture_http_url: str, tmp_path: Path) -> None:
    third = _list_ctas(fixture_http_url)[2]
    result = _run(
        tmp_path,
        [
            {"kind": "visit", "url": f"{fixture_http_url}/journey/posts"},
            {"kind": "interact", "selector": third.list.selector, "action": "click"},
            {"kind": "expect", "check": "url", "value": "/journey/posts/charlie"},
        ],
    )
    assert _verdicts(result) == [ASSERTION_PASS]


def test_scroll_to_bottom_loads_every_post(fixture_http_url: str, tmp_path: Path) -> None:
    last = {"kind": "expect", "check": "element_visible", "selector": 'a[href="/journey/posts/romeo"]', "timeout_s": 1}
    visit = {"kind": "visit", "url": f"{fixture_http_url}/journey/posts"}
    scrolled = _run(tmp_path / "scrolled", [visit, {"kind": "scroll", "to": "bottom"}, last])
    assert _verdicts(scrolled) == [ASSERTION_PASS]
    unscrolled = _run(tmp_path / "unscrolled", [visit, last])
    assert _verdicts(unscrolled) == ["assertion-failed"]


def test_scroll_to_selector_loads_what_comes_into_view(fixture_http_url: str, tmp_path: Path) -> None:
    loaded = {"kind": "expect", "check": "text_visible", "text": "Related posts loaded", "timeout_s": 1}
    visit = {"kind": "visit", "url": f"{fixture_http_url}/journey/posts/alpha"}
    scrolled = _run(tmp_path / "scrolled", [visit, {"kind": "scroll", "selector": "#related"}, loaded])
    assert _verdicts(scrolled) == [ASSERTION_PASS]
    unscrolled = _run(tmp_path / "unscrolled", [visit, loaded])
    assert _verdicts(unscrolled) == ["assertion-failed"]


def test_a_click_that_navigates_waits_for_the_next_page_to_load(fixture_http_url: str, tmp_path: Path) -> None:
    second = _list_ctas(fixture_http_url, "?slow_ms=1500")[1]
    result = _run(
        tmp_path,
        [
            {"kind": "visit", "url": f"{fixture_http_url}/journey/posts?slow_ms=1500"},
            {"kind": "interact", "selector": second.selector, "action": "click"},
            {"kind": "expect", "check": "text_visible", "text": "All images loaded", "timeout_s": 0.3},
            {"kind": "capture", "name": "journey-bravo"},
        ],
    )
    assert _verdicts(result) == [ASSERTION_PASS]
    assert Path(result.captures[0].screenshot_path).exists()


def test_a_position_step_follows_a_reordered_list(fixture_http_url: str, tmp_path: Path) -> None:
    first = _list_ctas(fixture_http_url)[0]
    assert first.href == "/journey/posts/alpha"
    reversed_url = f"{fixture_http_url}/journey/posts?order=reversed"
    by_position = _run(
        tmp_path / "position",
        [
            {"kind": "visit", "url": reversed_url},
            {"kind": "interact", "selector": first.list.selector, "action": "click"},
            {"kind": "expect", "check": "url", "value": "/journey/posts/romeo"},
        ],
    )
    assert _verdicts(by_position) == [ASSERTION_PASS]
    by_item = _run(
        tmp_path / "item",
        [
            {"kind": "visit", "url": reversed_url},
            {"kind": "scroll", "to": "bottom"},
            {"kind": "interact", "selector": first.selector, "action": "click"},
            {"kind": "expect", "check": "url", "value": "/journey/posts/alpha"},
        ],
    )
    assert _verdicts(by_item) == [ASSERTION_PASS]
