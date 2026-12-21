"""Agent surfaces for unique values each run (item 19, step 2): `starter_test`
gives a textarea's control value `unique`, `save_test` keeps it, and the tool
descriptions and the skill say when to keep it.

Shares the engine, project, and page fixtures with the journey tool tests.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.agent import EngineError, Toolset

from tests.test_agent_journeys import page_form  # noqa: F401
from tests.test_agent_runs import engine, project, toolset  # noqa: F401

SKILL = Path(__file__).resolve().parents[2] / ".claude" / "skills" / "fuzzmark-qa" / "SKILL.md"


def _fills(flow: list[dict]) -> dict[str, dict]:
    return {s["selector"]: s for s in flow if s["kind"] == "fill"}


def test_the_starter_draft_marks_the_textarea_and_save_test_keeps_it(
    toolset: Toolset, page_form: dict, project: Path
) -> None:
    out = toolset.call("starter_test", {"url": "http://x/contact"})
    fills = _fills(out["test"]["flow"])
    assert fills["#message"]["unique"] is True
    assert "unique" not in fills["#email"]

    toolset.call("save_test", {"test": out["test"]})
    saved = json.loads((project.parent / "tests" / f"{out['name']}.json").read_text())
    assert _fills(saved["flow"])["#message"]["unique"] is True
    assert "unique" not in _fills(saved["flow"])["#email"]


def _test(fill: dict) -> dict:
    return {"name": "Comment", "flow": [
        {"kind": "visit", "url": "http://x/"},
        {"kind": "fill", "selector": "#comment", "value": "Nice post.", **fill},
        {"kind": "interact", "selector": "#go", "action": "click"},
        {"kind": "capture", "name": "comment-after"},
    ]}


def test_save_test_takes_unique_on_a_fill(toolset: Toolset, project: Path) -> None:
    toolset.call("save_test", {"test": _test({"unique": True})})
    saved = json.loads((project.parent / "tests" / "Comment.json").read_text())
    assert saved["flow"][1] == {"kind": "fill", "selector": "#comment", "value": "Nice post.", "unique": True}


def test_unique_with_expect_is_refused_word_for_word(toolset: Toolset) -> None:
    with pytest.raises(EngineError, match="can't carry an 'expect'"):
        toolset.call("save_test", {"test": _test({"unique": True, "expect": "accepted"})})


def test_the_tools_and_the_skill_say_when_to_keep_unique(toolset: Toolset) -> None:
    described = {t["name"]: t["description"] for t in toolset.definitions()}
    assert '"unique"?: true' in described["save_test"]
    assert "keep it where starter_test set it" in described["save_test"]
    assert '"unique"?: true' in described["walk_step"]
    text = SKILL.read_text()
    assert '"unique": true' in text
    assert "Keep it when you save the" in text
    assert "never with `expect`" in text
