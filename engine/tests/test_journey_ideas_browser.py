"""Journey ideas from a real scan of the fixture server's `/journey/` pages,
each rebuilt in a walk to show that its steps reach every page they name.
Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver.walk import close_all_walks
from fuzzmark.project import init_project
from fuzzmark.project.journeys import IDEA_FORM, IDEA_LIST, THEN_TEST_FORM, journey_ideas
from fuzzmark.scanner import CrawlBounds, crawl
from fuzzmark.server.routes import dispatch

pytestmark = pytest.mark.browser


@pytest.fixture(autouse=True)
def _close_walks():
    yield
    close_all_walks()


def test_scanned_ideas_rebuild_in_a_walk(fixture_http_url: str, tmp_path: Path) -> None:
    base = f"{fixture_http_url}/journey/"
    site = crawl(base, CrawlBounds(max_depth=2, max_pages=40, respect_robots=False)).to_dict()
    ideas = journey_ideas(site)

    listing = [i for i in ideas if i["kind"] == IDEA_LIST]
    assert [i["page"] for i in listing] == [f"{fixture_http_url}/journey/posts"]
    assert listing[0]["steps"][-1]["url"] == f"{fixture_http_url}/journey/posts/alpha"
    assert listing[0]["steps"][-1]["list"]["index"] == 1
    assert listing[0]["steps"][-1]["step"]["selector"] == listing[0]["steps"][-1]["item_selector"]
    assert listing[0]["steps"][-1]["list"]["selector"].endswith(">> nth=0")

    forms = [i for i in ideas if i["kind"] == IDEA_FORM]
    assert len(forms) == 1
    assert forms[0]["page"].startswith(f"{fixture_http_url}/journey/posts/")
    assert forms[0]["then"] == THEN_TEST_FORM
    assert not any(i["page"].endswith("/journey/login") for i in ideas)

    project = tmp_path / "project.json"
    init_project(project, "ideas", base)
    for idea in ideas:
        start = idea["steps"][0]["url"]
        wid = dispatch("POST", "/api/walks", {"path": str(project), "url": start})["walk_id"]
        rebuilt = dispatch(
            "POST", f"/api/walks/{wid}/rebuild", {"steps": [s["step"] for s in idea["steps"]]}
        )
        assert rebuilt["failed_at"] is None, rebuilt["steps"]
        assert rebuilt["page"]["url"] == idea["steps"][-1]["url"]
        if idea["kind"] == IDEA_FORM:
            assert rebuilt["page"]["fields"]
        dispatch("POST", f"/api/walks/{wid}/close", {})
