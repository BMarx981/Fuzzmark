"""Page titles without the site name they share (item 19, step 3): the pure
helpers, the pages route, journey ideas, walks, and the agent's scan summary.
The saved scan keeps whole titles, so none of this needs a re-scan."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.agent.summaries import scan_summary
from fuzzmark.project import load_project
from fuzzmark.project.journeys import journey_ideas
from fuzzmark.scanner.titles import page_title_suffix, short_title, title_suffix
from fuzzmark.server import routes as server_routes
from fuzzmark.server.routes import dispatch

BASE = "http://site.test/"
DRUPAL = " | Fuzzmark Drupal"


class TestSuffix:
    def test_the_site_name_drupal_titles_share(self) -> None:
        titles = ["Home | Fuzzmark Drupal", "Contact | Fuzzmark Drupal", "About us | Fuzzmark Drupal"]
        assert title_suffix(titles) == DRUPAL

    def test_wordpress_titles_share_one_after_an_en_dash(self) -> None:
        titles = ["fuzzmark-wp", "Hello world! – fuzzmark-wp", "Sample Page – fuzzmark-wp", "Blog – fuzzmark-wp"]
        assert title_suffix(titles) == " – fuzzmark-wp"

    def test_a_suffix_needs_two_titles_and_more_than_half(self) -> None:
        assert title_suffix(["Contact | Site"]) is None
        assert title_suffix(["A | Site", "B | Site", "C", "D"]) is None
        assert title_suffix(["A | Site", "B | Site", "C"]) == " | Site"

    def test_titles_without_a_separator_share_nothing(self) -> None:
        assert title_suffix(["Home", "Contact", "About"]) is None
        assert title_suffix([]) is None
        assert title_suffix([None, "", "  "]) is None

    def test_the_last_separator_counts_so_a_section_stays(self) -> None:
        titles = ["Post A | Blog | Site", "Post B | Blog | Site", "Contact | Site"]
        assert title_suffix(titles) == " | Site"
        assert short_title(titles[0], " | Site") == "Post A | Blog"

    def test_short_title_drops_the_suffix(self) -> None:
        assert short_title("Contact | Fuzzmark Drupal", DRUPAL) == "Contact"
        assert short_title("Contact", DRUPAL) == "Contact"

    def test_a_title_that_is_only_the_site_name_stays_whole(self) -> None:
        assert short_title(" | Fuzzmark Drupal", DRUPAL) == " | Fuzzmark Drupal"
        assert short_title("fuzzmark-wp", " – fuzzmark-wp") == "fuzzmark-wp"

    def test_no_suffix_or_no_title_changes_nothing(self) -> None:
        assert short_title("Contact | Site", None) == "Contact | Site"
        assert short_title(None, DRUPAL) is None

    def test_page_title_suffix_reads_a_saved_scan(self) -> None:
        assert page_title_suffix({"pages": [{"title": "A | S"}, {"title": "B | S"}, "junk"]}) == " | S"
        assert page_title_suffix({"pages": "junk"}) is None
        assert page_title_suffix({}) is None


def _page(url: str, title: str, parent: str | None = None, **extra) -> dict:
    return {"url": url, "depth": 0 if parent is None else 1, "parent_url": parent,
            "title": title, "links": [], "ctas": [], **extra}


def _drupal_scan() -> dict:
    home = _page(BASE, f"Home{DRUPAL}", ctas=[
        {"kind": "link", "selector": f"a.n{i}", "href": f"/node/{i}", "label": f"Post {i}"}
        for i in range(1, 4)
    ])
    posts = [_page(f"{BASE}node/{i}", f"Post {i}{DRUPAL}", BASE) for i in range(1, 4)]
    contact = _page(f"{BASE}contact", f"Contact{DRUPAL}", field_count=4, source="added")
    return {"base_url": BASE, "bounds": {}, "pages": [home, *posts, contact], "skipped": []}


@pytest.fixture
def project(tmp_path: Path) -> str:
    (tmp_path / "scan.json").write_text(json.dumps(_drupal_scan()), encoding="utf-8")
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "site", "base_url": BASE, "scan": "scan.json"}), encoding="utf-8")
    return str(path)


def test_the_pages_route_shows_short_titles_and_the_suffix(project: str, tmp_path: Path) -> None:
    out = dispatch("POST", "/api/projects/pages", {"path": project})
    assert out["title_suffix"] == DRUPAL
    assert [p["title"] for p in out["pages"]] == ["Home", "Post 1", "Post 2", "Post 3", "Contact"]
    saved = json.loads((tmp_path / "scan.json").read_text(encoding="utf-8"))
    assert saved["pages"][0]["title"] == f"Home{DRUPAL}", "the saved scan keeps whole titles"


def test_a_scan_with_no_shared_suffix_says_so(tmp_path: Path) -> None:
    (tmp_path / "scan.json").write_text(json.dumps(
        {"base_url": BASE, "pages": [_page(BASE, "Home"), _page(f"{BASE}a", "About", BASE)]}), encoding="utf-8")
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "site", "base_url": BASE, "scan": "scan.json"}), encoding="utf-8")
    out = dispatch("POST", "/api/projects/pages", {"path": str(path)})
    assert out["title_suffix"] is None
    assert [p["title"] for p in out["pages"]] == ["Home", "About"]


def test_journey_ideas_carry_no_site_name() -> None:
    ideas = journey_ideas(_drupal_scan())
    assert ideas, "the scan suggests a list and a form"
    for idea in ideas:
        assert "Fuzzmark Drupal" not in idea["title"], idea["title"]
    assert any(idea["title"].startswith("Contact") for idea in ideas)


def test_journey_ideas_route_agrees(project: str) -> None:
    ideas = dispatch("POST", "/api/projects/journey-ideas", {"path": project})["ideas"]
    assert ideas and all("Fuzzmark Drupal" not in i["title"] for i in ideas)


def test_a_walk_takes_the_suffix_from_the_saved_scan(project: str) -> None:
    config = server_routes._walk_config(project, load_project(project))
    assert config.title_suffix == DRUPAL


def test_a_walk_with_no_saved_scan_has_no_suffix(tmp_path: Path) -> None:
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "site", "base_url": BASE}), encoding="utf-8")
    assert server_routes._walk_config(str(path), load_project(path)).title_suffix is None


def test_the_agent_scan_summary_shows_short_titles() -> None:
    summary = scan_summary(_drupal_scan())
    assert [p["title"] for p in summary["pages"]] == ["Home", "Post 1", "Post 2", "Post 3", "Contact"]
