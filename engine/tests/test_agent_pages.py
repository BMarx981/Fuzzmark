"""Agent tools for pages the scan can't reach (item 18, step 4): `add_page`,
`source` in `list_pages` and scan results, and `use_sitemap` on `scan_site`.

Shares the engine and project fixtures with the run-tool tests; the crawl is
stubbed through `server_routes._crawl`.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.agent import EngineError, Toolset
from fuzzmark.scanner import Page, SiteMap
from fuzzmark.server import routes as server_routes

from tests.test_agent_runs import engine, project, toolset  # noqa: F401

SKILL = Path(__file__).resolve().parents[2] / ".claude" / "skills" / "fuzzmark-qa" / "SKILL.md"


class StubCrawl:
    def __init__(self) -> None:
        self.calls: list[dict] = []

    def __call__(self, base_url, bounds, *, on_progress=None, start_pages=(), only=None, **_kw):
        self.calls.append({"only": only, "start_pages": start_pages, "use_sitemap": bounds.use_sitemap})
        site = SiteMap(base_url=base_url, bounds=bounds)
        for url in only or [base_url]:
            site.pages.append(Page(url=url, depth=0, parent_url=None, title=url, field_count=2,
                                   source="added" if url in start_pages else None))
            if on_progress is not None:
                on_progress(site)
        return site


@pytest.fixture
def crawl(monkeypatch) -> StubCrawl:
    stub = StubCrawl()
    monkeypatch.setattr(server_routes, "_crawl", stub)
    return stub


def _scan(project: Path, pages: list[dict]) -> None:
    (project.parent / "scan.json").write_text(
        json.dumps({"base_url": "http://x/", "pages": pages, "skipped": []}), encoding="utf-8"
    )
    raw = json.loads(project.read_text(encoding="utf-8"))
    project.write_text(json.dumps({**raw, "scan": "scan.json"}), encoding="utf-8")


def _page(url: str, **extra) -> dict:
    return {"url": url, "depth": 0, "parent_url": None, "title": url, "links": [], "ctas": [], **extra}


def test_list_pages_says_how_a_page_no_link_led_to_was_found(toolset: Toolset, project: Path) -> None:
    _scan(project, [_page("http://x/"), _page("http://x/c", source="added"), _page("http://x/m", source="sitemap")])
    pages = toolset.call("list_pages", {})["pages"]
    assert [p.get("source") for p in pages] == [None, "added", "sitemap"]
    assert "source" not in pages[0]


def test_add_page_scans_the_page_into_the_saved_scan(toolset: Toolset, project: Path, crawl: StubCrawl) -> None:
    _scan(project, [_page("http://x/")])
    out = toolset.call("add_page", {"url": "http://x/contact"})
    assert (out["status"], out["url"], out["state"], out["origin"]) == ("added", "http://x/contact", "finished", "agent")
    assert out["scan"]["pages"] == [
        {"url": "http://x/contact", "title": "http://x/contact", "depth": 0, "ctas": 0, "source": "added"}]
    assert out["saved_to"] == str(project.parent / "scan.json")
    assert "extract_fields" in out["next"]
    assert crawl.calls[-1]["only"] == ["http://x/contact"]
    listed = toolset.call("list_pages", {})["pages"]
    assert [(p["url"], p.get("source")) for p in listed] == [("http://x/", None), ("http://x/contact", "added")]
    assert json.loads(project.read_text(encoding="utf-8"))["start_pages"] == ["http://x/contact"]


def test_add_page_on_a_scanned_page_scans_nothing(toolset: Toolset, project: Path, crawl: StubCrawl) -> None:
    _scan(project, [_page("http://x/"), _page("http://x/about")])
    out = toolset.call("add_page", {"url": "http://x/about"})
    assert out["status"] == "present"
    assert "job_id" not in out
    assert crawl.calls == []


@pytest.mark.parametrize(
    ("url", "words"),
    [("http://other.test/contact", "another site"), ("http://x/user/login", "login page"),
     ("http://x/user/logout", "Scans never visit")],
)
def test_add_page_refusals_say_why(toolset: Toolset, project: Path, url: str, words: str) -> None:
    with pytest.raises(EngineError, match=words):
        toolset.call("add_page", {"url": url})


def test_scan_site_passes_use_sitemap(toolset: Toolset, crawl: StubCrawl) -> None:
    toolset.call("scan_site", {"use_sitemap": False, "save": False})
    toolset.call("scan_site", {"save": False})
    assert [c["use_sitemap"] for c in crawl.calls] == [False, True]


def test_add_page_prompts_and_the_skill_names_it(toolset: Toolset) -> None:
    tool = next(t for t in toolset.definitions() if t["name"] == "add_page")
    assert tool["annotations"]["readOnlyHint"] is False
    text = SKILL.read_text(encoding="utf-8")
    assert "`add_page`" in text and "`source`" in text
