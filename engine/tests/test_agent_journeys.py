"""Agent tools for journeys (item 17, step 10): journey_ideas, starter_test,
start_walk, walk_step, and close_walk, over a stand-in walk and extractor.

Shares the engine and project fixtures with the run-tool tests.
"""

from __future__ import annotations

import pytest

from fuzzmark.agent import EngineError, Toolset
from fuzzmark.agent.tools import ToolError
from fuzzmark.extractor import CTA, Field, Validation
from fuzzmark.extractor.models import ListPosition
from fuzzmark.server import routes as server_routes

from tests.test_agent_runs import engine, project, toolset  # noqa: F401

LONG = "x" * 300


def _home(url: str) -> dict:
    return {
        "url": url,
        "title": "Home",
        "screenshot": "/site/.fuzzmark/walks/w1/001.png",
        "size": {"width": 1280, "height": 900},
        "ctas": [
            {"selector": "nav .posts", "kind": "link", "label": "Posts", "href": "http://x/posts",
             "disabled": False, "box": {"x": 1, "y": 2, "width": 3, "height": 4}},
            {"selector": "#hidden", "kind": "button", "label": "Menu", "disabled": False, "box": None},
        ],
        "fields": [],
    }


POSTS = {
    "url": "http://x/posts",
    "title": "Posts",
    "screenshot": "/site/.fuzzmark/walks/w1/002.png",
    "size": {"width": 1280, "height": 900},
    "ctas": [
        {"selector": "a.post-alpha", "kind": "link", "label": "Alpha", "href": "http://x/posts/alpha",
         "disabled": False, "list": {"selector": "main li >> nth=0", "index": 1, "count": 3},
         "box": {"x": 0, "y": 0, "width": 9, "height": 9}},
        {"selector": "#send", "kind": "button", "label": "Send", "form": "#comment", "disabled": False,
         "box": {"x": 0, "y": 0, "width": 9, "height": 9}},
    ],
    "fields": [
        {"selector": "#name", "kind": "input", "type": "text", "name": "name", "id": "name",
         "label": "Name", "validation": {"required": True}, "options": [], "form": "#comment",
         "box": {"x": 0, "y": 0, "width": 9, "height": 9}},
        {"selector": "#topic", "kind": "select", "type": None, "name": "topic", "id": "topic",
         "label": "Topic", "validation": {"required": False},
         "options": [{"value": "", "label": "Pick"}, {"value": "a", "label": "A"}],
         "box": {"x": 0, "y": 0, "width": 9, "height": 9}},
    ],
}


class FakeWalks:
    """Stands in for the walk module: one walk whose steps lead to the posts page."""

    def __init__(self) -> None:
        self.opened: list[str] = []
        self.steps: list[dict] = []
        self.closed: list[str] = []
        self.fields = [Field(selector="#name", kind="input", type="text", name="name", id="name",
                             label="Name", validation=Validation(required=True), form="#comment")]
        self.ctas = [CTA(selector="#send", kind="button", label="Send", form="#comment")]

    def open_walk(self, config, url: str) -> dict:
        self.opened.append(url)
        return {"walk_id": "w1", "steps": [{"kind": "visit", "url": url}], "page": _home(url)}

    def get_walk(self, walk_id: str):
        if walk_id != "w1" or "w1" in self.closed:
            from fuzzmark.driver.walk import WalkError

            raise WalkError(404, f"walk {walk_id} is closed or unknown; rebuild it from its steps")
        return self

    def step(self, raw: dict) -> dict:
        self.steps.append(raw)
        return {"index": len(self.steps), "step": raw, "page": POSTS}

    def controls(self):
        return "http://x/posts", self.fields, self.ctas

    def close_walk(self, walk_id: str) -> bool:
        self.closed.append(walk_id)
        return True


@pytest.fixture
def walks(monkeypatch: pytest.MonkeyPatch) -> FakeWalks:
    fake = FakeWalks()
    monkeypatch.setattr(server_routes, "open_walk", fake.open_walk)
    monkeypatch.setattr(server_routes, "get_walk", fake.get_walk)
    monkeypatch.setattr(server_routes, "close_walk", fake.close_walk)
    return fake


@pytest.fixture
def page_form(monkeypatch: pytest.MonkeyPatch) -> dict:
    """A contact page whose message field gets a long suggestion, and a search form."""
    state: dict = {"two_forms": False, "urls": []}
    fields = [
        Field(selector="#email", kind="input", type="email", name="email", id="email", label="Email",
              validation=Validation(required=True), form="#contact"),
        Field(selector="#message", kind="textarea", type=None, name="message", id="message",
              label="Message", validation=Validation(required=True, maxlength=200), form="#contact"),
    ]
    search = Field(selector="#q", kind="input", type="search", name="q", id="q", label="Search",
                   validation=Validation(), form="#search")

    def extract_fields(url, *, session=None):
        state["urls"].append(url)
        return fields + ([search] if state["two_forms"] else [])

    def extract_ctas(url, *, session=None):
        return [CTA(selector="#send", kind="button", label="Send", form="#contact"),
                CTA(selector="#go", kind="button", label="Go", form="#search")]

    monkeypatch.setattr(server_routes, "_extract_fields", extract_fields)
    monkeypatch.setattr(server_routes, "_extract_ctas", extract_ctas)
    return state


class TestJourneyIdeas:
    def test_ideas_come_with_their_steps(self, toolset: Toolset, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(server_routes, "_load_scan", lambda project: {"pages": []})
        monkeypatch.setattr(server_routes, "journey_ideas", lambda site: [{
            "kind": "list", "title": "Home › Posts › first post", "name": "posts-journey",
            "page": "http://x/posts", "then": None,
            "steps": [
                {"step": {"kind": "visit", "url": "http://x/"}, "target": None, "url": "http://x/"},
                {"step": {"kind": "interact", "selector": "a.post-alpha", "action": "click"},
                 "target": "Alpha", "url": "http://x/posts/alpha",
                 "list": {"selector": "main li >> nth=0", "index": 1, "count": 3},
                 "item_selector": "a.post-alpha"},
            ],
        }])
        out = toolset.call("journey_ideas", {})
        assert out["idea_count"] == 1
        idea = out["ideas"][0]
        assert (idea["title"], idea["kind"], idea["page"]) == ("Home › Posts › first post", "list", "http://x/posts")
        assert "then" not in idea
        assert idea["steps"][0] == {"step": {"kind": "visit", "url": "http://x/"}, "url": "http://x/"}
        assert idea["steps"][1]["target"] == "Alpha"
        assert idea["steps"][1]["list"]["count"] == 3

    def test_no_scan_is_the_engines_answer(self, toolset: Toolset) -> None:
        with pytest.raises(EngineError) as exc:
            toolset.call("journey_ideas", {})
        assert "no saved scan" in str(exc.value)


class TestStarterTest:
    def test_a_draft_with_long_values_as_references(self, toolset: Toolset, page_form: dict) -> None:
        out = toolset.call("starter_test", {"url": "http://x/contact"})
        assert page_form["urls"] == ["http://x/contact"]
        assert out["form"] == "#contact"
        assert out["submit"] == {"selector": "#send", "label": "Send"}
        assert out["submits"] == 1 + len(out["test"]["variants"])
        assert "show the user" in out["next"]
        flow = out["test"]["flow"]
        assert flow[0] == {"kind": "visit", "url": "http://x/contact"}
        assert {"kind": "interact", "selector": "#send", "action": "click"} in flow
        overrides = [o for v in out["test"]["variants"] for o in (v.get("fill") or {}).values()]
        assert any("value_ref" in o for o in overrides), "a long boundary value is shortened"
        assert all(len(o.get("value", "")) <= 80 for o in overrides)

    def test_the_draft_saves_with_its_values_put_back(self, toolset: Toolset, page_form: dict, project) -> None:
        import json

        out = toolset.call("starter_test", {"url": "http://x/contact"})
        toolset.call("save_test", {"test": out["test"]})
        saved = json.loads((project.parent / "tests" / f"{out['name']}.json").read_text())
        values = [o["value"] for v in saved["variants"] for o in (v.get("fill") or {}).values()]
        assert any(len(v) > 80 for v in values)
        assert not any("value_ref" in json.dumps(v) for v in saved["variants"])

    def test_several_forms_ask_which(self, toolset: Toolset, page_form: dict) -> None:
        page_form["two_forms"] = True
        out = toolset.call("starter_test", {"url": "http://x/contact"})
        assert [f["form"] for f in out["forms"]] == ["#contact", "#search"]
        assert "form set to the selector" in out["next"]
        picked = toolset.call("starter_test", {"url": "http://x/contact", "form": "#search"})
        assert picked["form"] == "#search"

    def test_a_walk_s_page_drafts_from_its_controls(self, toolset: Toolset, walks: FakeWalks) -> None:
        toolset.call("start_walk", {})
        out = toolset.call("starter_test", {"walk_id": "w1"})
        assert out["test"]["flow"][0] == {"kind": "visit", "url": "http://x/posts"}

    def test_needs_a_url_or_a_walk(self, toolset: Toolset) -> None:
        with pytest.raises(ToolError, match="pass `url` or `walk_id`"):
            toolset.call("starter_test", {})


class TestWalks:
    def test_start_walk_opens_on_the_base_url_and_lists_the_page(self, toolset: Toolset, walks: FakeWalks) -> None:
        out = toolset.call("start_walk", {})
        assert walks.opened == ["http://x/"]
        assert out["walk_id"] == "w1"
        assert out["journey"] == [{"kind": "visit", "url": "http://x/"}]
        page = out["page"]
        assert (page["title"], page["screenshot"]) == ("Home", "/site/.fuzzmark/walks/w1/001.png")
        assert page["links"] == [{"selector": "nav .posts", "label": "Posts", "href": "http://x/posts"}]
        assert page["buttons"] == [{"selector": "#hidden", "label": "Menu", "hidden": True}]
        assert page["fields"] == []

    def test_steps_use_only_the_current_page_s_selectors(self, toolset: Toolset, walks: FakeWalks) -> None:
        toolset.call("start_walk", {"url": "http://x/"})
        with pytest.raises(ToolError, match="not on the walk's current page"):
            toolset.call("walk_step", {"walk_id": "w1", "step": {
                "kind": "interact", "selector": "a.post-alpha", "action": "click"}})
        assert walks.steps == []
        out = toolset.call("walk_step", {"walk_id": "w1", "step": {
            "kind": "interact", "selector": "nav .posts", "action": "click"}})
        assert out["page"]["links"][0] == {
            "selector": "a.post-alpha", "label": "Alpha", "href": "http://x/posts/alpha",
            "list": "item 1 of 3", "position_selector": "main li >> nth=0"}
        assert out["page"]["buttons"] == [{"selector": "#send", "label": "Send", "form": "#comment"}]
        assert out["page"]["fields"][0] == {"selector": "#name", "kind": "input", "type": "text",
                                            "name": "name", "label": "Name", "required": True,
                                            "form": "#comment"}
        assert out["page"]["fields"][1]["options"] == ["", "a"]
        with pytest.raises(ToolError, match="not on the walk's current page"):
            toolset.call("walk_step", {"walk_id": "w1", "step": {
                "kind": "interact", "selector": "nav .posts", "action": "click"}})
        toolset.call("walk_step", {"walk_id": "w1", "step": {
            "kind": "interact", "selector": "main li >> nth=0", "action": "click"}})
        toolset.call("walk_step", {"walk_id": "w1", "step": {"kind": "scroll", "to": "bottom"}})
        assert [s.get("selector") for s in walks.steps] == ["nav .posts", "main li >> nth=0", None]

    def test_captures_join_the_journey_without_the_browser(self, toolset: Toolset, walks: FakeWalks) -> None:
        toolset.call("start_walk", {})
        capture = {"kind": "capture", "name": "posts-journey-1-home"}
        out = toolset.call("walk_step", {"walk_id": "w1", "step": capture})
        assert out == {"added": capture, "journey": [{"kind": "visit", "url": "http://x/"}, capture]}
        assert walks.steps == []

    def test_a_visit_goes_to_a_page_by_its_address(self, toolset: Toolset, walks: FakeWalks) -> None:
        toolset.call("start_walk", {})
        visit = {"kind": "visit", "url": "http://x/posts"}
        out = toolset.call("walk_step", {"walk_id": "w1", "step": visit})
        assert walks.steps == [visit]
        assert out["journey"] == [{"kind": "visit", "url": "http://x/"}, visit]
        toolset.call("walk_step", {"walk_id": "w1", "step": {
            "kind": "interact", "selector": "main li >> nth=0", "action": "click"}})

    def test_a_fill_takes_a_value_ref(self, toolset: Toolset, walks: FakeWalks) -> None:
        from fuzzmark.agent.values import ref_for

        toolset.call("start_walk", {})
        toolset.call("walk_step", {"walk_id": "w1", "step": {
            "kind": "interact", "selector": "nav .posts", "action": "click"}})
        toolset._values[ref_for(LONG)] = LONG
        out = toolset.call("walk_step", {"walk_id": "w1", "step": {
            "kind": "fill", "selector": "#name", "value_ref": ref_for(LONG)}})
        assert walks.steps[-1] == {"kind": "fill", "selector": "#name", "value": LONG}
        assert out["journey"][-1]["value"] == LONG
        with pytest.raises(ToolError, match="unknown value_ref"):
            toolset.call("walk_step", {"walk_id": "w1", "step": {
                "kind": "fill", "selector": "#name", "value_ref": "vnope"}})

    def test_close_walk_returns_the_journey_to_save(self, toolset: Toolset, walks: FakeWalks, project) -> None:
        toolset.call("start_walk", {})
        toolset.call("walk_step", {"walk_id": "w1", "step": {
            "kind": "interact", "selector": "nav .posts", "action": "click"}})
        toolset.call("walk_step", {"walk_id": "w1", "step": {"kind": "capture", "name": "home-to-posts-2-posts"}})
        out = toolset.call("close_walk", {"walk_id": "w1"})
        assert out["closed"] is True and walks.closed == ["w1"]
        assert [s["kind"] for s in out["journey"]] == ["visit", "interact", "capture"]
        assert "save_test" in out["next"]
        saved = toolset.call("save_test", {"test": {"name": "home-to-posts", "flow": out["journey"]}})
        assert saved["saved"]["path"] == "tests/home-to-posts.json"
        with pytest.raises(ToolError, match="not started here"):
            toolset.call("walk_step", {"walk_id": "w1", "step": {"kind": "scroll", "to": "bottom"}})

    def test_a_walk_the_agent_did_not_open_is_refused(self, toolset: Toolset, walks: FakeWalks) -> None:
        with pytest.raises(ToolError, match="not started here"):
            toolset.call("walk_step", {"walk_id": "w1", "step": {"kind": "wait", "seconds": 1}})

    def test_an_engine_refusal_comes_back_as_written(self, toolset: Toolset, walks: FakeWalks,
                                                     monkeypatch: pytest.MonkeyPatch) -> None:
        from fuzzmark.driver.walk import WalkError

        toolset.call("start_walk", {})

        def refuse(raw):
            raise WalkError(403, "step 1: this site is production; a walk refuses submits")

        monkeypatch.setattr(walks, "step", refuse)
        with pytest.raises(EngineError, match="a walk refuses submits"):
            toolset.call("walk_step", {"walk_id": "w1", "step": {
                "kind": "interact", "selector": "nav .posts", "action": "click"}})
        assert toolset.call("close_walk", {"walk_id": "w1"})["journey"] == [{"kind": "visit", "url": "http://x/"}]

    def test_a_step_needs_a_kind(self, toolset: Toolset, walks: FakeWalks) -> None:
        toolset.call("start_walk", {})
        with pytest.raises(ToolError, match="with a `kind`"):
            toolset.call("walk_step", {"walk_id": "w1", "step": "click"})


def test_the_skill_covers_journeys_and_starter_tests() -> None:
    from pathlib import Path

    text = (Path(__file__).resolve().parents[2] / ".claude" / "skills" / "fuzzmark-qa" / "SKILL.md").read_text()
    for name in ("journey_ideas", "start_walk", "walk_step", "close_walk", "starter_test"):
        assert f"`{name}`" in text, name
    assert "## Journeys" in text and "## Starter tests" in text
    assert "`submits`" in text
    assert "position_selector" in text
