"""Agent surfaces for tests with variants: saving, running some, small summaries,
viewing and approving one variant's captures. No browser."""

from __future__ import annotations

import json
from pathlib import Path

import cv2
import numpy as np
import pytest

from fuzzmark.agent import EngineError, Toolset
from fuzzmark.agent.summaries import LIST_LIMIT, report_summary, run_progress
from fuzzmark.agent.tools import ToolError
from fuzzmark.driver import CaptureArtifact, OutcomeResult, RunResult, VariantRun
from fuzzmark.report import render_report
from fuzzmark.server import dispatch, review_state
from fuzzmark.server import routes as server_routes

from tests.test_agent_runs import engine, project, toolset  # noqa: F401


def _test(*ids: str) -> dict:
    return {
        "name": "Contact",
        "flow": [
            {"kind": "visit", "url": "http://x/contact"},
            {"kind": "fill", "selector": "#mail", "value": "ada@example.com"},
            {"kind": "submit", "selector": "#go"},
            {"kind": "capture", "name": "after"},
        ],
        "variants": [{"id": i, "fill": {"#mail": {"value": f"{i}-value", "expect": "rejected"}}} for i in ids],
    }


class VariantRunner:
    """Stands in for `run_flow`: one capture and one outcome per variant, the control first."""

    def __init__(self) -> None:
        self.ran: list[list[str]] = []
        self.changed: set[str] = set()
        self.verdicts: dict[str, tuple[str, str | None]] = {}

    def __call__(self, test, output_dir, *, on_event=None, **_):
        emit = on_event or (lambda e: None)
        ids = ["default", *(v.id for v in test.variants)]
        self.ran.append(ids)
        emit({"event": "started", "total_steps": 4 * len(ids), "viewports": [], "variants": ids})
        captures, outcomes, rows = [], [], []
        for n, vid in enumerate(ids):
            variant = None if vid == "default" else vid
            emit({"event": "variant_started", "variant": vid})
            path = Path(output_dir) / (f"@{vid}" if variant else ".") / "after.png"
            path.parent.mkdir(parents=True, exist_ok=True)
            image = np.full((60, 80, 3), 10 + n * 20, np.uint8)
            if vid in self.changed:
                image[10:50, 10:70] = (0, 0, 255)
            cv2.imwrite(str(path), image)
            captures.append(CaptureArtifact(name="after", step_index=3, screenshot_path=str(path), variant=variant))
            tag = {"variant": variant} if variant else {}
            emit({"event": "capture", "name": "after", "viewport": None, **tag})
            verdict, reason = self.verdicts.get(vid, ("pass", None))
            outcomes.append(OutcomeResult(step_index=1, selector="#mail", value=f"{vid}-value", expected="rejected",
                                          outcome="rejected", verdict=verdict, reason=reason, variant=variant,
                                          control=variant is None))
            rows.append(VariantRun(id=vid, fill={}))
            emit({"event": "variant_finished", "variant": vid, "status": "ran"})
        return RunResult(test_name=test.name, captures=captures, outcomes=outcomes, variants=rows)


@pytest.fixture
def runner(monkeypatch: pytest.MonkeyPatch) -> VariantRunner:
    fake = VariantRunner()
    monkeypatch.setattr(server_routes, "_run_flow", fake)
    review_state.clear()
    yield fake
    review_state.clear()


@pytest.fixture
def saved(toolset: Toolset, runner: VariantRunner) -> Toolset:
    toolset.call("save_test", {"test": _test("a", "b", "c")})
    return toolset


class TestSave:
    def test_lists_the_variant_count(self, saved: Toolset) -> None:
        signup, contact = saved.call("list_tests", {})["tests"]
        assert "variants" not in signup
        assert contact["variants"] == 3

    def test_value_refs_in_overrides_are_expanded(self, toolset: Toolset, project: Path) -> None:
        toolset._values["vlong"] = "L" * 500
        test = _test("long")
        test["variants"][0]["fill"]["#mail"] = {"value_ref": "vlong", "expect": "accepted"}
        toolset.call("save_test", {"test": test})
        raw = json.loads((project.parent / "tests" / "Contact.json").read_text())
        assert raw["variants"][0]["fill"]["#mail"] == {"value": "L" * 500, "expect": "accepted"}

    @pytest.mark.parametrize(
        ("override", "match"),
        [({"value_ref": "vnope"}, r"variant 'long' '#mail': unknown value_ref 'vnope'"),
         ({"value_ref": "vnope", "value": "x"}, r"variant 'long' '#mail' has both value and value_ref")],
    )
    def test_bad_value_refs_name_the_override(self, toolset: Toolset, override: dict, match: str) -> None:
        test = _test("long")
        test["variants"][0]["fill"]["#mail"] = override
        with pytest.raises(ToolError, match=match):
            toolset.call("save_test", {"test": test})

    @pytest.mark.parametrize("variants", ["x", ["x"], [{"id": "x"}], [{"id": "x", "fill": {"#mail": "y"}}]])
    def test_malformed_variants_get_the_engines_message(self, toolset: Toolset, variants: object) -> None:
        with pytest.raises(EngineError, match="invalid test"):
            toolset.call("save_test", {"test": {**_test("a"), "variants": variants}})


class TestRun:
    def test_all_by_default_and_only_those_named(self, saved: Toolset, runner: VariantRunner) -> None:
        saved.call("run_test", {"test": "contact"})
        out = saved.call("run_test", {"test": "contact", "variants": ["c"]})
        assert runner.ran == [["default", "a", "b", "c"], ["default", "c"]]
        assert out["report"]["variant_counts"] == {"pass": 2}
        assert (out["progress"]["variants_done"], out["progress"]["variants_total"]) == (2, 2)

    def test_unknown_variant_lists_the_known_ones(self, saved: Toolset, runner: VariantRunner) -> None:
        with pytest.raises(EngineError, match="has no variant 'nope'; it has: a, b, c"):
            saved.call("run_test", {"test": "contact", "variants": ["nope"]})
        with pytest.raises(ToolError, match="non-empty list"):
            saved.call("run_test", {"test": "contact", "variants": []})
        assert runner.ran == []


class TestViewAndApprove:
    def _meta(self, content) -> dict:
        return json.loads(content.blocks[0]["text"])

    def test_view_takes_a_variant_even_for_a_passing_capture(self, saved: Toolset) -> None:
        saved.call("run_test", {"test": "contact"})
        saved.call("approve_baseline", {"test": "contact", "variants": ["default", "a", "b", "c"]})
        assert "entries" not in saved.call("render_report", {"test": "contact"})
        control = self._meta(saved.call("view_capture", {"test": "contact", "capture": "after"}))
        bad = self._meta(saved.call("view_capture", {"test": "contact", "capture": "after", "variant": "b"}))
        assert (control["variant"], bad["variant"]) == ("default", "b")
        assert control["path"] != bad["path"] and "@b__" in bad["path"]

    def test_view_names_the_variants_it_has(self, saved: Toolset) -> None:
        saved.call("run_test", {"test": "contact", "variants": ["a"]})
        with pytest.raises(ToolError, match=r"no captures from variant 'b' .* it has: \['default', 'a'\]"):
            saved.call("view_capture", {"test": "contact", "capture": "after", "variant": "b"})

    def test_approves_the_control_unless_told_otherwise(self, saved: Toolset, project: Path) -> None:
        saved.call("run_test", {"test": "contact"})
        out = saved.call("approve_baseline", {"test": "contact"})
        assert out["approved"] == [{"capture": "after", "action": "new"}]
        assert "3 variant(s) were left out" in out["note"]
        assert not list((project.parent / "baselines").glob("@*"))

        out = saved.call("approve_baseline", {"test": "contact", "variants": ["b"]})
        assert out["approved"] == [{"capture": "after", "variant": "b", "action": "new"}]
        assert "note" not in out
        assert out["report"]["verdict_counts"] == {"pass": 2, "no-baseline": 2}
        [latest, _] = saved.call("get_review_state", {})["approvals"]
        assert latest["variants"] == ["b"]

    def test_approving_an_unknown_variant_says_so(self, saved: Toolset) -> None:
        saved.call("run_test", {"test": "contact"})
        out = saved.call("approve_baseline", {"test": "contact", "variants": ["nope"]})
        assert out["approved"] == []
        assert out["skipped"] == [{"variant": "nope", "reason": "unknown-variant"}]

    def test_a_changed_variant_needs_review(self, saved: Toolset, runner: VariantRunner) -> None:
        saved.call("run_test", {"test": "contact"})
        saved.call("approve_baseline", {"test": "contact", "variants": ["default", "a", "b"]})
        runner.changed.add("b")
        report = saved.call("run_test", {"test": "contact"})["report"]
        assert report["needs_review"] == ["after[b]"]
        assert [(e["variant"], e["verdict"]) for e in report["entries"]][1] == ("c", "no-baseline")
        assert report["entries"][0]["variant"] == "b"


class TestReviewState:
    def test_shows_selected_variants_and_caps_approved_ones(self, toolset: Toolset, project: Path, runner) -> None:
        ids = [f"v{i}" for i in range(30)]
        dispatch("POST", "/api/review/state", {"path": str(project), "selected_variants": ids})
        review_state.record_approval(str(project), test_name="t", captures=["after"], variants=ids, origin="app")
        out = toolset.call("get_review_state", {})
        assert out["view"]["selected_variants"] == ids
        [approval] = out["approvals"]
        assert (len(approval["variants"]), approval["variants_total"]) == (LIST_LIMIT, 30)


class TestSummariesStaySmall:
    def _body(self, tmp_path: Path, n: int) -> dict:
        shot = tmp_path / "shot.png"
        cv2.imwrite(str(shot), np.full((20, 20, 3), 90, np.uint8))
        captures = [{"name": "after", "step_index": 3, "screenshot_path": str(shot)}]
        outcomes = [{"step_index": 2, "selector": "#go", "value": "", "expected": "accepted", "outcome": "rejected",
                     "verdict": "rejected-valid", "control": True}]
        rows: list[dict] = [{"id": "default", "fill": {}, "status": "ran"}]
        skipped = []
        for i in range(n):
            vid = f"mail-{i}"
            row = {"id": vid, "fill": {"#mail": {"value": "x" * 80, "expect": "rejected"}}, "status": "ran"}
            if i % 4 == 3:
                row.update(status="skipped", step_index=2, reason="rate-limited")
                skipped.append({"step_index": 2, "reason": "rate-limited", "variant": vid})
            else:
                captures.append({**captures[0], "variant": vid})
                verdict, reason = [("accepted-invalid", None), ("undetermined", "control-rejected"),
                                   ("undetermined", "no-signal")][i % 4]
                outcomes.append({"step_index": 1, "selector": "#mail", "value": "x" * 80, "expected": "rejected",
                                 "outcome": "accepted", "verdict": verdict, "reason": reason, "variant": vid})
                if i % 4 == 2:
                    row.update(status="stopped", step_index=3, reason="Timeout")
            rows.append(row)
        run = {"test_name": "t", "captures": captures, "outcomes": outcomes, "variants": rows, "skipped_runs": skipped}
        return {"report": render_report(run, tmp_path / "report").to_dict()}

    def test_a_hundred_variants(self, tmp_path: Path) -> None:
        out = report_summary(self._body(tmp_path, 100))
        assert out["variant_counts"] == {"rejected-valid": 1, "accepted-invalid": 25, "undetermined": 50, "skipped": 25}
        assert out["undetermined_by_reason"] == {"control-rejected": 25, "no-signal": 25}
        assert out["skipped_by_reason"] == {"rate-limited": 25}
        for key, total in (("findings", 26), ("undetermined", 50), ("entries", 76),
                           ("stopped_variants", 25), ("skipped_runs", 25)):
            assert (len(out[key]), out[f"{key}_total"]) == (LIST_LIMIT, total), key
        assert [f["variant"] for f in out["findings"][:2]] == ["default", "mail-0"]
        assert out["stopped_variants"][0] == {"variant": "mail-2", "step": 3, "reason": "Timeout"}
        assert "known-good" in out["control_note"]

        few = report_summary(self._body(tmp_path, 60))
        assert abs(len(json.dumps(out)) - len(json.dumps(few))) < 300

    def test_needs_review_is_capped_with_changes_before_new_captures(self) -> None:
        entries = [{"name": "after", "variant": f"v{i}", "verdict": "no-baseline"} for i in range(15)]
        entries += [{"name": "after", "variant": f"w{i}", "viewport": "m", "verdict": "layout-break"} for i in range(12)]
        out = report_summary({"report": {"entries": entries, "variants": [{"id": "default"}]}})
        assert (len(out["needs_review"]), out["needs_review_total"]) == (LIST_LIMIT, 12)
        assert out["needs_review"][0] == "after[w0]@m"
        assert {e["verdict"] for e in out["entries"]} == {"layout-break"}

    def test_progress_counts_variants_and_caps_captures(self) -> None:
        events: list[dict] = [{"event": "started", "total_steps": 100, "variants": ["default", *map(str, range(40))]}]
        for i in range(20):
            events += [
                {"event": "variant_started", "variant": str(i)},
                {"event": "capture", "name": "after", "variant": str(i), "viewport": None},
                {"event": "variant_skipped" if i == 5 else "variant_finished", "variant": str(i)},
            ]
        events += [{"event": "variant_started", "variant": "20"},
                   {"event": "step_started", "index": 1, "kind": "fill", "variant": "20"}]
        out = run_progress(events)
        assert (out["variants_done"], out["variants_total"], out["current_variant"]) == (20, 41, "20")
        assert out["current_step"] == "#1 fill[20]"
        assert out["captures"][-1] == "after[19]"
        assert (len(out["captures"]), out["captures_total"]) == (LIST_LIMIT, 20)
