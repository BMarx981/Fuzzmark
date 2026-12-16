"""Two tests in a project never share a baseline file (spec §11, item 13)."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark import cli
from fuzzmark.baselines import (
    baseline_keys,
    conflict_message,
    find_conflicts,
    other_project_tests,
    run_result_keys,
)
from fuzzmark.driver import parse_test
from fuzzmark.project import load_project
from fuzzmark.server import RouteError, dispatch
from fuzzmark.server import routes as server_routes


def _test(name: str, *captures: str, viewports: list[str] | None = None,
          variants: list[str] | None = None) -> dict:
    raw: dict = {
        "name": name,
        "flow": [
            {"kind": "visit", "url": "http://x/contact"},
            {"kind": "fill", "selector": "#email", "value": "ada@example.com"},
            *({"kind": "capture", "name": c} for c in captures),
        ],
    }
    if viewports:
        raw["viewports"] = [{"name": v, "width": 800, "height": 600} for v in viewports]
    if variants:
        raw["variants"] = [
            {"id": v, "fill": {"#email": {"value": f"{v}@example.com"}}} for v in variants
        ]
    return raw


def _project(tmp_path: Path, *tests: dict, baselines: bool = True) -> str:
    path = tmp_path / "project.json"
    raw: dict = {"name": "demo", "base_url": "http://x/", "tests": []}
    if baselines:
        raw["baselines"] = "baselines"
    (tmp_path / "tests").mkdir(exist_ok=True)
    for t in tests:
        rel = f"tests/{t['name']}.json"
        (tmp_path / rel).write_text(json.dumps(t), encoding="utf-8")
        raw["tests"].append(rel)
    path.write_text(json.dumps(raw), encoding="utf-8")
    return str(path)


class TestKeys:
    def test_control_keys_leave_out_the_test(self) -> None:
        keys = baseline_keys(parse_test(_test("a", "after-fill", "end")))
        assert [k.path for k in keys] == ["after-fill.png", "end.png"]

    def test_each_viewport_and_variant_has_its_own_key(self) -> None:
        test = parse_test(_test("Contact form", "shot", viewports=["desktop", "phone"],
                                variants=["email-plus"]))
        assert [k.path for k in baseline_keys(test)] == [
            "desktop/shot.png",
            "phone/shot.png",
            "desktop/@Contact-form/email-plus/shot.png",
            "phone/@Contact-form/email-plus/shot.png",
        ]

    def test_run_result_keys_match_the_tests(self) -> None:
        result = {"test_name": "Contact form", "captures": [
            {"name": "shot", "viewport": "desktop"},
            {"name": "shot", "viewport": "desktop", "variant": "email-plus"},
        ]}
        assert [k.path for k in run_result_keys(result)] == [
            "desktop/shot.png",
            "desktop/@Contact-form/email-plus/shot.png",
        ]


class TestFindConflicts:
    def test_same_capture_name_at_the_same_viewport_conflicts(self) -> None:
        mine = baseline_keys(parse_test(_test("a", "after-fill")))
        others = [("tests/b.json", parse_test(_test("b", "After-Fill")))]
        [conflict] = find_conflicts(mine, others)
        assert (conflict.key.capture_name, conflict.other_name) == ("after-fill", "b")
        message = conflict_message("a", [conflict])
        assert "capture 'after-fill' is also in test 'b' (tests/b.json)" in message

    def test_other_viewports_and_test_scoped_variants_do_not(self) -> None:
        mine = baseline_keys(parse_test(_test("a", "shot", viewports=["desktop"],
                                              variants=["v1"])))
        others = [
            ("tests/b.json", parse_test(_test("b", "shot"))),
            ("tests/c.json", parse_test(_test("c", "shot", viewports=["phone"]))),
            ("tests/d.json", parse_test(_test("d", "other", viewports=["desktop"],
                                              variants=["v1"]))),
        ]
        assert find_conflicts(mine, others) == []

    def test_message_caps_its_list(self) -> None:
        mine = baseline_keys(parse_test(_test("a", "s1", "s2", "s3", "s4", "s5")))
        others = [("tests/b.json", parse_test(_test("b", "s1", "s2", "s3", "s4", "s5")))]
        message = conflict_message("a", find_conflicts(mine, others))
        assert message.count("is also in") == 3
        assert "and 2 more" in message

    def test_project_tests_leave_out_the_one_in_question_and_broken_files(
        self, tmp_path: Path
    ) -> None:
        path = _project(tmp_path, _test("a", "x"), _test("b", "y"), _test("c", "z"))
        (tmp_path / "tests" / "c.json").write_text("{", encoding="utf-8")
        project = load_project(path)
        by_path = other_project_tests(project, exclude_path=tmp_path / "tests" / "a.json")
        assert [rel for rel, _ in by_path] == ["tests/b.json"]
        by_name = other_project_tests(project, exclude_name="b")
        assert [rel for rel, _ in by_name] == ["tests/a.json"]


class TestSaveRoute:
    def test_refuses_a_shared_capture_with_409(self, tmp_path: Path) -> None:
        path = _project(tmp_path, _test("first", "after-fill"), baselines=False)
        with pytest.raises(RouteError) as excinfo:
            dispatch("POST", "/api/projects/tests/save",
                     {"path": path, "test": _test("second", "after-fill")})
        assert excinfo.value.status == 409
        assert "'first' (tests/first.json)" in excinfo.value.message
        assert not (tmp_path / "tests" / "second.json").exists()
        assert json.loads(Path(path).read_text())["tests"] == ["tests/first.json"]

    def test_overwriting_a_test_does_not_count_itself(self, tmp_path: Path) -> None:
        path = _project(tmp_path, _test("first", "after-fill"))
        body = dispatch("POST", "/api/projects/tests/save", {
            "path": path, "test": _test("first", "after-fill", "end"), "force": True,
        })
        assert body["tests"] == ["tests/first.json"]

    def test_distinct_names_save(self, tmp_path: Path) -> None:
        path = _project(tmp_path, _test("first", "first"))
        body = dispatch("POST", "/api/projects/tests/save",
                        {"path": path, "test": _test("second", "second")})
        assert body["tests"] == ["tests/first.json", "tests/second.json"]


def _shared_pair(tmp_path: Path, *, baselines: bool = True) -> str:
    path = _project(tmp_path, _test("first", "after-fill"), baselines=baselines)
    (tmp_path / "tests" / "second.json").write_text(
        json.dumps(_test("second", "after-fill")), encoding="utf-8"
    )
    raw = json.loads(Path(path).read_text())
    raw["tests"].append("tests/second.json")
    Path(path).write_text(json.dumps(raw), encoding="utf-8")
    return path


class TestRunRoute:
    def test_refuses_before_running(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        path = _shared_pair(tmp_path)
        monkeypatch.setattr(server_routes, "_run_flow", lambda *a, **k: pytest.fail("ran"))
        with pytest.raises(RouteError) as excinfo:
            dispatch("POST", "/api/jobs/run", {"path": path, "test": "tests/second.json"})
        assert excinfo.value.status == 409
        assert "test 'second' would share baselines" in excinfo.value.message

    def test_a_project_without_baselines_runs(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        path = _shared_pair(tmp_path, baselines=False)
        started: list = []
        monkeypatch.setattr(server_routes, "spawn", lambda job, *a, **k: started.append(job))
        dispatch("POST", "/api/jobs/run", {"path": path, "test": "tests/second.json"})
        assert len(started) == 1


class TestApproveRoute:
    def _result(self, tmp_path: Path, name: str) -> dict:
        shot = tmp_path / "shot.png"
        shot.write_bytes(b"png")
        return {"test_name": name, "captures": [
            {"name": "after-fill", "step_index": 2, "screenshot_path": str(shot)},
        ]}

    def test_refuses_to_overwrite_another_tests_baseline(self, tmp_path: Path) -> None:
        path = _shared_pair(tmp_path)
        with pytest.raises(RouteError) as excinfo:
            dispatch("POST", "/api/projects/baselines/approve",
                     {"path": path, "result": self._result(tmp_path, "second")})
        assert excinfo.value.status == 409
        assert not (tmp_path / "baselines").exists()

    def test_a_named_test_path_identifies_the_run(self, tmp_path: Path) -> None:
        path = _project(tmp_path, _test("first", "after-fill"))
        body = dispatch("POST", "/api/projects/baselines/approve", {
            "path": path, "result": self._result(tmp_path, "renamed"),
            "test": "tests/first.json",
        })
        assert body["written_count"] == 1


class TestCli:
    def test_check_refuses_against_the_projects_baselines(
        self, tmp_path: Path, capsys: pytest.CaptureFixture, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        path = _shared_pair(tmp_path)
        monkeypatch.setattr(cli, "check_test", lambda *a, **k: pytest.fail("ran"))
        with pytest.raises(SystemExit) as excinfo:
            cli.main(["check", str(tmp_path / "tests" / "second.json"),
                      "--out", str(tmp_path / "out"), "--project", path])
        assert excinfo.value.code == cli.USAGE_EXIT
        assert "capture 'after-fill' is also in test 'first'" in capsys.readouterr().err

    def test_check_with_its_own_baselines_folder_is_not_checked(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        path = _shared_pair(tmp_path)

        class Ran(Exception):
            pass

        def fake_check(*_a, **_k):
            raise Ran

        monkeypatch.setattr(cli, "check_test", fake_check)
        with pytest.raises(Ran):
            cli.main(["check", str(tmp_path / "tests" / "second.json"),
                      "--out", str(tmp_path / "out"), "--project", path,
                      "--baselines", str(tmp_path / "elsewhere")])

    def test_approve_refuses(self, tmp_path: Path, capsys: pytest.CaptureFixture) -> None:
        path = _shared_pair(tmp_path)
        result = tmp_path / "result.json"
        shot = tmp_path / "shot.png"
        shot.write_bytes(b"png")
        result.write_text(json.dumps({"test_name": "second", "captures": [
            {"name": "after-fill", "step_index": 2, "screenshot_path": str(shot)},
        ]}))
        with pytest.raises(SystemExit) as excinfo:
            cli.main(["approve", str(result), "--project", path])
        assert excinfo.value.code == cli.USAGE_EXIT
        assert "would share baselines" in capsys.readouterr().err
        assert not (tmp_path / "baselines").exists()
