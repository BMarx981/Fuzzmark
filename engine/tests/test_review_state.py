"""Review state: the app's report view, approval history, run jobs' test path, and get_review_state."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.agent import Toolset
from fuzzmark.jobs import create_job
from fuzzmark.server import dispatch
from fuzzmark.server import review_state
from fuzzmark.server.routes import RouteError

from tests.test_agent_runs import FakeRunner, engine, project, runner, toolset  # noqa: F401


@pytest.fixture(autouse=True)
def _fresh_state():
    review_state.clear()
    yield
    review_state.clear()


def _push(project: Path, **view) -> dict:
    return dispatch("POST", "/api/review/state", {"path": str(project), **view})


def _read(project: Path | None = None) -> dict:
    query = {"project": str(project)} if project else {}
    return dispatch("GET", "/api/review/state", query)


class TestReviewRoutes:
    def test_push_then_read(self, project: Path) -> None:
        out = _push(project, test="tests/signup.json", test_name="Signup",
                    selected=["filled"], verdict_filter=["layout-break"])
        assert out["project"] == str(project.resolve())
        view = _read(project)["projects"][0]["view"]
        assert view["open"] is True
        assert view["screen"] == "report"
        assert view["test"] == "tests/signup.json"
        assert view["selected"] == ["filled"]
        assert view["verdict_filter"] == ["layout-break"]
        assert isinstance(view["updated_at"], float)

    def test_push_replaces_the_previous_view(self, project: Path) -> None:
        _push(project, test_name="Signup", selected=["a", "b"])
        _push(project, test_name="Signup", selected=["b"])
        assert _read(project)["projects"][0]["view"]["selected"] == ["b"]

    def test_close_keeps_what_was_open(self, project: Path) -> None:
        _push(project, test_name="Signup", selected=["filled"])
        _push(project, open=False)
        view = _read(project)["projects"][0]["view"]
        assert view["open"] is False
        assert view["test_name"] == "Signup"
        assert view["selected"] == ["filled"]

    def test_selected_variants_show_only_when_there_are_some(self, project: Path) -> None:
        _push(project, test_name="Signup", selected=["filled"], selected_variants=["default", "bad"])
        assert _read(project)["projects"][0]["view"]["selected_variants"] == ["default", "bad"]
        _push(project, test_name="Signup", selected=["filled"], selected_variants=[])
        assert "selected_variants" not in _read(project)["projects"][0]["view"]

    def test_unknown_project_reads_empty(self, tmp_path: Path) -> None:
        entry = _read(tmp_path / "nowhere.json")["projects"][0]
        assert entry["view"] is None and entry["approvals"] == []

    def test_read_all_projects(self, project: Path, tmp_path: Path) -> None:
        other = tmp_path / "other.json"
        _push(project, test_name="Signup")
        _push(other, test_name="Other")
        names = {p["view"]["test_name"] for p in _read()["projects"]}
        assert names == {"Signup", "Other"}

    @pytest.mark.parametrize(
        "bad",
        [{"open": "yes"}, {"selected": "filled"}, {"selected": [1]}, {"test": 3}, {"selected_variants": "bad"},
         {"selected": ["x"] * (review_state.MAX_NAMES + 1)}],
    )
    def test_rejects_malformed_views(self, project: Path, bad: dict) -> None:
        with pytest.raises(RouteError) as exc:
            _push(project, **bad)
        assert exc.value.status == 400


class TestApprovalHistory:
    def _run(self, toolset: Toolset) -> None:
        toolset.call("run_test", {"test": "signup"})

    def test_app_approval_is_recorded(self, toolset: Toolset, runner: FakeRunner, project: Path) -> None:
        self._run(toolset)
        dispatch("POST", "/api/projects/baselines/approve",
                 {"path": str(project), "test": "tests/signup.json"})
        [approval] = _read(project)["projects"][0]["approvals"]
        assert approval["origin"] == "app"
        assert approval["test_name"] == "Signup"
        assert approval["captures"] == ["filled"]

    def test_variants_are_recorded_once_each_when_one_was_approved(self, project: Path) -> None:
        record = review_state.record_approval
        record(str(project), test_name="t", captures=["end", "end"], variants=["default", "default"], origin="app")
        record(str(project), test_name="t", captures=["end", "end"], variants=["default", "bad"], origin="app")
        mixed, control = _read(project)["projects"][0]["approvals"]
        assert (mixed["captures"], mixed["variants"]) == (["end"], ["default", "bad"])
        assert control["captures"] == ["end", "end"] and "variants" not in control

    def test_agent_approval_is_tagged_and_newest_first(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        self._run(toolset)
        dispatch("POST", "/api/projects/baselines/approve",
                 {"path": str(project), "test": "tests/signup.json"})
        toolset.call("approve_baseline", {"test": "signup"})
        origins = [a["origin"] for a in _read(project)["projects"][0]["approvals"]]
        assert origins == ["agent", "app"]

    def test_dry_run_and_empty_approvals_are_not_recorded(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        self._run(toolset)
        dispatch("POST", "/api/projects/baselines/approve",
                 {"path": str(project), "test": "tests/signup.json", "dry_run": True})
        dispatch("POST", "/api/projects/baselines/approve",
                 {"path": str(project), "test": "tests/signup.json", "captures": ["nope"]})
        assert _read(project)["projects"][0]["approvals"] == []

    def test_rejects_unknown_origin(self, toolset: Toolset, runner: FakeRunner, project: Path) -> None:
        self._run(toolset)
        with pytest.raises(RouteError, match="origin"):
            dispatch("POST", "/api/projects/baselines/approve",
                     {"path": str(project), "test": "tests/signup.json", "origin": "robot"})

    def test_history_is_capped(self, project: Path) -> None:
        for i in range(review_state.MAX_APPROVALS + 5):
            review_state.record_approval(str(project), test_name="t", captures=[f"c{i}"], origin="app")
        approvals = _read(project)["projects"][0]["approvals"]
        assert len(approvals) == review_state.MAX_APPROVALS
        assert approvals[0]["captures"] == [f"c{review_state.MAX_APPROVALS + 4}"]


class TestRunJobTestPath:
    def test_run_jobs_carry_the_project_relative_test_path(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        handle = dispatch("POST", "/api/jobs/run",
                          {"path": str(project), "test": str(project.parent / "tests" / "signup.json")})
        assert toolset.call("wait_job", {"job_id": handle["job_id"], "wait_s": 10})["state"] == "finished"
        [job] = dispatch("GET", "/api/jobs", {"project": str(project)})["jobs"]
        assert job["kind"] == "run"
        assert job["test"] == "tests/signup.json"

    def test_other_jobs_have_no_test(self, project: Path) -> None:
        job = create_job("extract", project=str(project), label="http://x/")
        assert job.snapshot()["test"] is None


class TestGetReviewStateTool:
    def test_reports_the_open_view(self, toolset: Toolset, project: Path) -> None:
        _push(project, test="tests/signup.json", test_name="Signup", selected=["filled"])
        out = toolset.call("get_review_state", {})
        assert out["app_connected"] is True
        assert out["view"]["test_name"] == "Signup"
        assert out["view"]["selected"] == ["filled"]
        assert out["view"]["updated_s_ago"] >= 0
        assert "updated_at" not in out["view"]
        assert "note" not in out

    def test_notes_when_no_report_is_open(self, toolset: Toolset, project: Path) -> None:
        out = toolset.call("get_review_state", {})
        assert out["view"] is None
        assert out["approvals"] == []
        assert "no report open" in out["note"]
        _push(project, test_name="Signup")
        _push(project, open=False)
        assert "no report open" in toolset.call("get_review_state", {})["note"]

    def test_lists_approvals_with_age(self, toolset: Toolset, runner: FakeRunner, project: Path) -> None:
        toolset.call("run_test", {"test": "signup"})
        toolset.call("approve_baseline", {"test": "signup"})
        [approval] = toolset.call("get_review_state", {})["approvals"]
        assert approval["origin"] == "agent"
        assert approval["captures"] == ["filled"]
        assert approval["s_ago"] >= 0 and "at" not in approval

    def test_all_projects(self, toolset: Toolset, project: Path, tmp_path: Path) -> None:
        _push(project, test_name="Signup")
        _push(tmp_path / "other.json", test_name="Other")
        out = toolset.call("get_review_state", {"all_projects": True})
        assert "view" not in out
        assert {p["view"]["test_name"] for p in out["projects"]} == {"Signup", "Other"}

    def test_is_read_only(self, toolset: Toolset) -> None:
        [tool] = [t for t in toolset.definitions() if t["name"] == "get_review_state"]
        assert tool["annotations"]["readOnlyHint"] is True
        assert tool["annotations"]["destructiveHint"] is False
