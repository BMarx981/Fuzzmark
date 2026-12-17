"""Agent surfaces for variants that override interact steps: saving them,
summaries and review state that say what a choice variant did, the chips'
long values, and the tool and skill text. No browser."""

from __future__ import annotations

import json
import re
from pathlib import Path

import cv2
import numpy as np
import pytest

from fuzzmark.agent import EngineError, Toolset
from fuzzmark.agent.summaries import LIST_LIMIT, report_summary
from fuzzmark.agent.tools import ToolError
from fuzzmark.agent.values import ref_for
from fuzzmark.report import render_report
from fuzzmark.server import dispatch, review_state

from tests.test_agent_runs import engine, project, toolset  # noqa: F401
from tests.test_agent_security import SKILL


def _test(*variants: dict) -> dict:
    return {
        "name": "Choices",
        "flow": [
            {"kind": "visit", "url": "http://x/choices"},
            {"kind": "fill", "selector": "#name", "value": "Ada"},
            {"kind": "interact", "selector": "#topic", "action": "select_option", "value": "praise"},
            {"kind": "interact", "selector": "#contact-email", "action": "check"},
            {"kind": "interact", "selector": "#consent", "action": "check"},
            {"kind": "submit", "selector": "#go"},
            {"kind": "capture", "name": "choices-after"},
        ],
        "variants": list(variants),
    }


CHOICES = (
    {"id": "consent-unchecked", "interact": {"#consent": {"action": "uncheck", "expect": "rejected"}}},
    {"id": "contact-none", "interact": {"#contact-email": {"select": "skip", "expect": "rejected"}}},
    {"id": "contact-phone", "interact": {"#contact-email": {"select": "#contact-phone", "expect": "accepted"}}},
    {"id": "topic-blank", "interact": {"#topic": {"value": "", "expect": "rejected"}}},
    {"id": "name-blank", "fill": {"#name": {"value": "", "expect": "rejected"}}},
)


@pytest.fixture
def clean_state():
    review_state.clear()
    yield
    review_state.clear()


class TestSave:
    def test_interact_overrides_are_saved_as_given(self, toolset: Toolset, project: Path) -> None:
        out = toolset.call("save_test", {"test": _test(*CHOICES)})
        assert out["saved"]["variants"] == len(CHOICES)
        raw = json.loads((project.parent / "tests" / "Choices.json").read_text())
        assert raw["variants"] == list(CHOICES)

    @pytest.mark.parametrize(
        ("interact", "message"),
        [
            ({"#nope": {"action": "uncheck"}},
             "variant 'bad' overrides '#nope' in 'interact', but no interact step in the flow acts on it; "
             "a variant can only change a select, checkbox, or radio the flow sets"),
            ({"#consent": {"action": "check"}},
             "variant 'bad' '#consent': step 4 (check) can be overridden with 'action' 'uncheck' or 'skip', "
             "not 'check'"),
            ({"#topic": {"action": "uncheck"}},
             "variant 'bad' '#topic': step 2 (select_option) chooses an option, so its override gives "
             "another 'value'"),
        ],
    )
    def test_bad_overrides_get_the_engines_message_word_for_word(
        self, toolset: Toolset, interact: dict, message: str
    ) -> None:
        with pytest.raises(EngineError, match=re.escape(message)):
            toolset.call("save_test", {"test": _test({"id": "bad", "interact": interact})})

    def test_a_long_option_comes_as_a_reference_and_is_expanded(self, toolset: Toolset, project: Path) -> None:
        option = "o" * 120
        chip = toolset._agent_suggestion(
            {"category": "type-specific", "label": "option", "value": option,
             "interact": {"value": option}, "field_ref": "#topic"}
        )
        ref = ref_for(option)
        assert chip["interact"] == {"value_ref": ref} and chip["value_ref"] == ref
        variant = {"id": "topic-long", "interact": {"#topic": {**chip["interact"], "expect": "accepted"}}}
        toolset.call("save_test", {"test": _test(variant)})
        raw = json.loads((project.parent / "tests" / "Choices.json").read_text())
        assert raw["variants"][0]["interact"]["#topic"] == {"value": option, "expect": "accepted"}

    def test_short_chips_are_passed_through(self, toolset: Toolset) -> None:
        chip = {"category": "choice", "label": "unchecked", "value": "", "expect": "rejected",
                "interact": {"action": "uncheck"}, "field_ref": "#consent"}
        assert toolset._agent_suggestion(chip) == {k: v for k, v in chip.items() if k != "field_ref"}

    def test_an_unknown_reference_in_an_interact_override_names_it(self, toolset: Toolset) -> None:
        variant = {"id": "topic-long", "interact": {"#topic": {"value_ref": "vnope"}}}
        with pytest.raises(ToolError, match=r"variant 'topic-long' '#topic': unknown value_ref 'vnope'"):
            toolset.call("save_test", {"test": _test(variant)})


def _report(tmp_path: Path) -> dict:
    shot = tmp_path / "shot.png"
    cv2.imwrite(str(shot), np.full((20, 20, 3), 90, np.uint8))
    rows = [
        {"id": "default", "fill": {}, "status": "ran"},
        {"id": "consent-unchecked", "fill": {}, "interact": CHOICES[0]["interact"], "status": "ran"},
        {"id": "contact-phone", "fill": {}, "interact": CHOICES[2]["interact"], "status": "ran"},
        {"id": "topic-made-up", "fill": {},
         "interact": {"#topic": {"value": "__not_a_real_option__", "expect": "rejected"}},
         "status": "stopped", "step_index": 2, "reason": "option-not-offered"},
        {"id": "name-blank", "fill": CHOICES[4]["fill"], "status": "ran"},
        {"id": "name-slow", "fill": {"#name": {"value": "x"}}, "status": "stopped", "step_index": 5,
         "reason": "Timeout"},
    ]
    outcomes = [
        {"step_index": 4, "selector": "#consent", "value": "", "expected": "rejected", "outcome": "accepted",
         "verdict": "accepted-invalid", "variant": "consent-unchecked"},
        {"step_index": 3, "selector": "#contact-phone", "value": "", "expected": "accepted", "outcome": "rejected",
         "verdict": "rejected-valid", "variant": "contact-phone"},
        {"step_index": 1, "selector": "#name", "value": "", "expected": "rejected", "outcome": "accepted",
         "verdict": "accepted-invalid", "variant": "name-blank"},
    ]
    captures = [{"name": "choices-after", "step_index": 6, "screenshot_path": str(shot)}]
    run = {"test_name": "Choices", "captures": captures, "outcomes": outcomes, "variants": rows}
    return {"report": render_report(run, tmp_path / "report").to_dict()}


class TestSummaries:
    def test_findings_say_what_a_choice_variant_did(self, tmp_path: Path) -> None:
        out = report_summary(_report(tmp_path))
        by_variant = {f["variant"]: f for f in out["findings"]}
        assert by_variant["consent-unchecked"]["change"] == "unchecked"
        assert by_variant["contact-phone"]["change"] == "#contact-phone chosen"
        assert "change" not in by_variant["name-blank"]
        assert by_variant["name-blank"]["value"] == ""

    def test_a_stopped_choice_variant_names_its_field_and_value(self, tmp_path: Path) -> None:
        out = report_summary(_report(tmp_path))
        stopped = {s["variant"]: s for s in out["stopped_variants"]}
        assert stopped["topic-made-up"] == {
            "variant": "topic-made-up", "step": 2, "reason": "option-not-offered",
            "field": "#topic", "value": "__not_a_real_option__",
        }
        assert stopped["name-slow"] == {"variant": "name-slow", "step": 5, "reason": "Timeout"}
        assert "never add an option yourself" in out["choice_note"]
        assert "ask the user before turning novalidate on" in out["choice_note"]

    def test_no_choice_note_without_a_choice_stop(self, tmp_path: Path) -> None:
        body = _report(tmp_path)
        for row in body["report"]["variants"]:
            if row.get("status_reason") == "option-not-offered":
                row["status_reason"] = "Timeout"
        assert "choice_note" not in report_summary(body)


class TestReviewState:
    def test_selected_variants_read_as_their_rows(self, toolset: Toolset, project: Path, clean_state) -> None:
        toolset.call("save_test", {"test": _test(*CHOICES)})
        ids = ["consent-unchecked", "nope", "contact-none", "contact-phone", "topic-blank", "name-blank"]
        dispatch("POST", "/api/review/state",
                 {"path": str(project), "test": "tests/Choices.json", "selected_variants": ids})
        view = toolset.call("get_review_state", {})["view"]
        assert view["selected_variants"] == ids
        assert view["selected_rows"] == [
            {"variant": "consent-unchecked", "field": "#consent", "change": "unchecked", "expected": "rejected"},
            {"variant": "contact-none", "field": "#contact-email", "change": "no radio chosen",
             "expected": "rejected"},
            {"variant": "contact-phone", "field": "#contact-email", "change": "#contact-phone chosen",
             "expected": "accepted"},
            {"variant": "topic-blank", "field": "#topic", "value": "", "change": "(empty option)",
             "expected": "rejected"},
            {"variant": "name-blank", "field": "#name", "value": "", "expected": "rejected"},
        ]

    def test_rows_are_capped(self, toolset: Toolset, project: Path, clean_state) -> None:
        many = [{"id": f"c{i}", "interact": {"#consent": {"action": "skip"}}} for i in range(15)]
        toolset.call("save_test", {"test": _test(*many)})
        ids = [v["id"] for v in many]
        dispatch("POST", "/api/review/state",
                 {"path": str(project), "test": "tests/Choices.json", "selected_variants": ids})
        view = toolset.call("get_review_state", {})["view"]
        assert (len(view["selected_rows"]), view["selected_rows_total"]) == (LIST_LIMIT, 15)
        assert view["selected_rows"][0] == {"variant": "c0", "field": "#consent", "change": "left as the page set it"}

    def test_an_unknown_test_gives_no_rows(self, toolset: Toolset, project: Path, clean_state) -> None:
        dispatch("POST", "/api/review/state",
                 {"path": str(project), "test": "tests/gone.json", "selected_variants": ["a"]})
        view = toolset.call("get_review_state", {})["view"]
        assert view["selected_variants"] == ["a"] and "selected_rows" not in view


class TestText:
    def _tools(self, tmp_path: Path) -> dict:
        from fuzzmark.agent import EngineLocator

        locator = EngineLocator(discovery_path=tmp_path / "engine.json", allow_spawn=False)
        return {t["name"]: t["description"] for t in Toolset(locator).definitions()}

    def test_tool_text_covers_interact_overrides(self, tmp_path: Path) -> None:
        tools = self._tools(tmp_path)
        assert "layout, choice)" in tools["suggest_values"]
        for phrase in ("`interact` override", "needs_novalidate", "never write an option yourself"):
            assert phrase in tools["suggest_values"], phrase
        for phrase in ("\"interact\"?: {selector:", "never a click", "needs fill, interact, or both"):
            assert phrase in tools["save_test"], phrase

    def test_the_skill_covers_choice_variants(self) -> None:
        text = SKILL.read_text(encoding="utf-8")
        for phrase in ("**Selects, checkboxes, and radios**", "Never add an option to a select",
                       "`needs_novalidate`", "`option-not-offered`", "`radio-not-in-group`", "its `change`"):
            assert phrase in text, phrase
