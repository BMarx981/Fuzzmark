"""Adding a page nothing links to, with a real browser (item 18, step 1).

`/journey/contact` on the fixture server is linked from no page.
Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.jobs import get_job
from fuzzmark.project import load_project
from fuzzmark.server import RouteError, dispatch

pytestmark = pytest.mark.browser


def _finish(handle: dict) -> dict:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    snap = job.snapshot()
    assert snap["state"] == "finished", snap
    return snap


def _pages(path: str) -> dict[str, dict]:
    body = dispatch("POST", "/api/projects/pages", {"path": path})
    return {p["url"]: p for p in body["pages"]}


def test_an_added_page_joins_the_tree_and_every_later_scan(tmp_path: Path, fixture_http_url: str) -> None:
    home = f"{fixture_http_url}/journey/"
    contact = f"{fixture_http_url}/journey/contact"
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "journey", "base_url": home}), encoding="utf-8")

    _finish(dispatch("POST", "/api/jobs/scan", {"path": str(path), "max_depth": 1}))
    first = _pages(str(path))
    assert home in first and contact not in first

    with pytest.raises(RouteError) as info:
        dispatch("POST", "/api/projects/pages/add", {"path": str(path), "url": f"{fixture_http_url}/journey/login"})
    assert "login page" in str(info.value)

    added = dispatch("POST", "/api/projects/pages/add", {"path": str(path), "url": contact})
    assert added["status"] == "added"
    _finish(added)
    after = _pages(str(path))
    assert set(first) < set(after)
    page = after[contact]
    assert (page["source"], page["depth"], page["parent_url"], page["access"]) == ("added", 0, None, None)
    assert page["field_count"] >= 5
    assert any(c.get("form") and c["label"] == "Send message" for c in page["ctas"]), page["ctas"]
    assert load_project(path).start_pages == (contact,)

    _finish(dispatch("POST", "/api/jobs/scan", {"path": str(path), "max_depth": 1}))
    rescanned = _pages(str(path))
    assert rescanned[contact]["source"] == "added"
    assert all(p["source"] is None for url, p in rescanned.items() if url != contact)
