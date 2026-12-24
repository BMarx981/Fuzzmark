"""The agent builds a journey the way the skill says: walk the fixture's
`/journey/` pages, capture each, save the walk as a test, add a starter
test's form on the last page, and run it (item 17, step 10). Skipped unless
`pytest --run-browser` is passed."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.agent import EngineError, EngineLocator, Toolset
from fuzzmark.agent.tools import ToolError
from fuzzmark.driver.walk import close_all_walks

from tests.test_agent_runs import engine  # noqa: F401

pytestmark = pytest.mark.browser


@pytest.fixture(autouse=True)
def _close_walks():
    yield
    close_all_walks()


@pytest.fixture
def agent(engine: Path, fixture_http_url: str, tmp_path: Path):  # noqa: F811
    root = tmp_path / "site"
    root.mkdir()
    path = root / "project.json"
    path.write_text(json.dumps({
        "name": "journeys", "base_url": f"{fixture_http_url}/journey/", "baselines": "baselines",
    }), encoding="utf-8")
    locator = EngineLocator(discovery_path=engine, allow_spawn=False)
    tools = Toolset(locator)
    tools.call("open_project", {"path": str(path)})
    yield tools, path
    locator.close()


def _link(page: dict, label: str) -> dict:
    return next(link for link in page["links"] if link["label"] == label)


def test_a_visit_partway_through_keeps_the_engine_s_refusals(agent, fixture_http_url: str) -> None:
    tools, _path = agent
    wid = tools.call("start_walk", {})["walk_id"]

    def go(path: str) -> dict:
        return tools.call("walk_step", {"walk_id": wid, "step": {
            "kind": "visit", "url": f"{fixture_http_url}{path}"}})

    for path, reason in (("/journey/login", "login page"), ("/journey/logout", "Journeys never go to")):
        with pytest.raises(EngineError, match=reason):
            go(path)
    contact = go("/journey/contact")
    assert contact["page"]["title"] == "Contact"
    assert [s["url"] for s in contact["journey"]] == [
        f"{fixture_http_url}/journey/", f"{fixture_http_url}/journey/contact",
    ]


def test_walk_capture_save_and_run_a_journey(agent, fixture_http_url: str) -> None:
    tools, path = agent
    opened = tools.call("start_walk", {})
    wid = opened["walk_id"]
    assert opened["page"]["title"] == "Journey home"
    assert Path(opened["page"]["screenshot"]).is_file()
    tools.call("walk_step", {"walk_id": wid, "step": {"kind": "capture", "name": "tour-1-home"}})

    posts = tools.call("walk_step", {"walk_id": wid, "step": {
        "kind": "interact", "selector": _link(opened["page"], "Read the posts")["selector"],
        "action": "click"}})
    assert posts["page"]["url"] == f"{fixture_http_url}/journey/posts"
    tools.call("walk_step", {"walk_id": wid, "step": {"kind": "capture", "name": "tour-2-posts"}})
    with pytest.raises(ToolError, match="not on the walk's current page"):
        tools.call("walk_step", {"walk_id": wid, "step": {
            "kind": "interact", "selector": "#read-posts", "action": "click"}})

    alpha = _link(posts["page"], "Alpha")
    assert alpha["list"].startswith("item 1 of ")
    post = tools.call("walk_step", {"walk_id": wid, "step": {
        "kind": "interact", "selector": alpha["selector"], "action": "click"}})
    assert post["page"]["url"] == f"{fixture_http_url}/journey/posts/alpha"
    assert {f["selector"] for f in post["page"]["fields"]} >= {"#comment-name", "#comment-text"}

    draft = tools.call("starter_test", {"walk_id": wid})
    assert draft["submit"]["selector"] == "#comment-submit"
    for step in draft["test"]["flow"][1:]:
        if step["kind"] != "capture":
            tools.call("walk_step", {"walk_id": wid, "step": step})
    tools.call("walk_step", {"walk_id": wid, "step": {"kind": "capture", "name": "tour-4-sent"}})

    closed = tools.call("close_walk", {"walk_id": wid})
    assert closed["closed"] is True
    variants = draft["test"].get("variants", [])[:2]
    tools.call("save_test", {"test": {"name": "tour", "flow": closed["journey"], "variants": variants}})

    out = tools.call("run_test", {"test": "tour", "wait_s": 120})
    assert out["state"] == "finished", out
    saved = json.loads((path.parent / "runs" / "tour" / "result.json").read_text())
    control = [c["name"] for c in saved["captures"] if not c.get("variant")]
    assert control == ["tour-1-home", "tour-2-posts", "tour-4-sent"]
    assert saved.get("stops") is None
