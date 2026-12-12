"""Running variants without a browser: the order of contexts, how results and
events name their variant, the row per variant, the guard across variants, the
control's judgement, and the CLI, check, report, and approval surfaces.

`_run_one_viewport` is replaced by a fake that adds results the way the real
one does. The browser behaviour is in `test_variant_runs_browser.py`.
"""

from __future__ import annotations

import json
from pathlib import Path

import cv2
import numpy as np
import pytest

import fuzzmark.check as check_module
from fuzzmark import cli
from fuzzmark.baselines import apply_approval, plan_approval
from fuzzmark.capture import ConsoleMessage, FailedRequest
from fuzzmark.driver import (
    ACCEPTED,
    OUTCOME_UNDETERMINED,
    REJECTED,
    CaptureArtifact,
    Guard,
    GuardRefused,
    OutcomeResult,
    RunResult,
    VariantRun,
    parse_test,
    run_flow,
    select_variants,
)
from fuzzmark.driver import runner as runner_mod
from fuzzmark.driver.outcomes import REASON_NO_SIGNAL, REASON_UNREADABLE, judge_control
from fuzzmark.report import render_report

from .test_runner_events import _stub_playwright  # noqa: F401  (autouse fixture)

SCRIPT = "<script>alert(1)</script>"


def _raw(url: str = "https://x.ddev.site/contact", viewports: tuple[str, ...] = (), **values: str) -> dict:
    values = values or {"plus": "a+b@x.io", "bad": "nope"}
    raw: dict = {
        "name": "t",
        "flow": [
            {"kind": "visit", "url": url},
            {"kind": "fill", "selector": "#email", "value": "ada@x.io"},
            {"kind": "submit", "selector": "#go"},
            {"kind": "expect", "check": "text_visible", "text": "Thank you"},
            {"kind": "capture", "name": "end"},
        ],
        "variants": [
            {"id": vid, "fill": {"#email": {"value": value, "expect": "rejected"}}}
            for vid, value in values.items()
        ],
    }
    if viewports:
        raw["viewports"] = [{"name": v, "width": 800, "height": 600} for v in viewports]
    return raw


def _fake(calls: list, *, stop: str = "-", spend: str = "-", refuse: str = "-"):
    def run(_browser, test, vp, out_dir, captures, console, page, failed, **kw):
        variant = kw["variant"]
        calls.append((variant, vp.name, test.flow[1].value, kw["control"], Path(out_dir)))
        console.append(ConsoleMessage(level="error", text="boom"))
        page.append("oops")
        failed.append(FailedRequest(url="u", method="GET", status=404))
        if kw["on_event"]:
            kw["on_event"]({"event": "step_started", "index": 0, "kind": "visit", "viewport": vp.name or None})
        if refuse == variant:
            raise GuardRefused("Refused: step 2 submits a form", action="submit", host="h",
                               environment="production", step_index=2)
        if spend == variant:
            kw["limits"].note_rate_limited(2)
        if stop == variant:
            raise runner_mod._VariantStopped(4, "Timeout 15000ms exceeded.")
        captures.append(CaptureArtifact(name="end", step_index=4, screenshot_path=str(Path(out_dir) / "end.png"),
                                        viewport=vp.name or None))
    return run


def _run(tmp_path: Path, monkeypatch, raw: dict, **fake) -> tuple[RunResult, list, list[dict]]:
    calls: list = []
    events: list[dict] = []
    monkeypatch.setattr(runner_mod, "_run_one_viewport", _fake(calls, **fake))
    return run_flow(parse_test(raw), tmp_path, on_event=events.append), calls, events


class TestOrderAndTags:
    def test_the_control_runs_first_then_each_variant_at_every_viewport(self, tmp_path, monkeypatch) -> None:
        _, calls, _ = _run(tmp_path, monkeypatch, _raw(viewports=("a", "b")))
        assert [(v, vp, value, control) for v, vp, value, control, _ in calls] == [
            (None, "a", "ada@x.io", True), (None, "b", "ada@x.io", True),
            ("plus", "a", "a+b@x.io", False), ("plus", "b", "a+b@x.io", False),
            ("bad", "a", "nope", False), ("bad", "b", "nope", False),
        ]

    def test_screenshots_land_under_the_variant(self, tmp_path, monkeypatch) -> None:
        _, calls, _ = _run(tmp_path, monkeypatch, _raw(viewports=("a",)))
        assert [c[4].relative_to(tmp_path).as_posix() for c in calls] == ["a", "a/@plus", "a/@bad"]
        _, calls, _ = _run(tmp_path, monkeypatch, _raw())
        assert [c[4].relative_to(tmp_path).as_posix() for c in calls] == [".", "@plus", "@bad"]

    def test_results_name_their_variant_and_the_control_names_none(self, tmp_path, monkeypatch) -> None:
        result, _, _ = _run(tmp_path, monkeypatch, _raw())
        out = result.to_dict()
        for key in ("captures", "console_errors", "failed_requests"):
            assert [i.get("variant") for i in out[key]] == [None, "plus", "bad"], key
            assert "variant" not in out[key][0]
        assert out["failed_requests"][1] == {
            "url": "u", "method": "GET", "failure": None, "status": 404, "variant": "plus",
        }

    def test_a_row_per_variant_with_its_own_error_counts(self, tmp_path, monkeypatch) -> None:
        result, _, _ = _run(tmp_path, monkeypatch, _raw(viewports=("a", "b"), long="x" * 200))
        assert [v.id for v in result.variants] == ["default", "long"]
        row = result.to_dict()["variants"][1]
        assert (row["status"], row["console_errors"], row["page_errors"], row["failed_requests"]) == ("ran", 2, 2, 2)
        assert row["fill"]["#email"]["expect"] == "rejected"
        assert len(row["fill"]["#email"]["value"]) == 80

    def test_events_name_their_variant(self, tmp_path, monkeypatch) -> None:
        _, _, events = _run(tmp_path, monkeypatch, _raw())
        assert events[0]["variants"] == ["default", "plus", "bad"]
        assert events[0]["total_steps"] == 5 + 4 + 4
        assert [(e["event"], e.get("variant")) for e in events[1:]] == [
            ("variant_started", "default"), ("step_started", None), ("variant_finished", "default"),
            ("variant_started", "plus"), ("step_started", "plus"), ("variant_finished", "plus"),
            ("variant_started", "bad"), ("step_started", "bad"), ("variant_finished", "bad"),
        ]

    def test_a_test_without_variants_keeps_its_shape(self, tmp_path, monkeypatch) -> None:
        raw = _raw()
        del raw["variants"]
        result, calls, events = _run(tmp_path, monkeypatch, raw)
        assert calls[0][3] is False
        assert "variants" not in result.to_dict() and "variants" not in events[0]
        assert '"variant"' not in json.dumps(result.to_dict())
        assert [e["event"] for e in events] == ["started", "step_started"]


class TestStopsAndSkips:
    def test_a_step_that_cannot_run_stops_only_that_variant(self, tmp_path, monkeypatch) -> None:
        result, calls, events = _run(tmp_path, monkeypatch, _raw(), stop="plus")
        assert len(calls) == 3
        assert [(v.id, v.status, v.step_index) for v in result.variants] == [
            ("default", "ran", None), ("plus", "stopped", 4), ("bad", "ran", None),
        ]
        assert result.variants[1].reason == "Timeout 15000ms exceeded."
        done = [e for e in events if e["event"] == "variant_finished"]
        assert (done[1]["status"], done[1]["index"]) == ("stopped", 4)

    def test_a_spent_limit_skips_the_variants_after_it(self, tmp_path, monkeypatch) -> None:
        result, calls, events = _run(tmp_path, monkeypatch, _raw(), spend="plus")
        assert [c[0] for c in calls] == [None, "plus"]
        assert (result.variants[2].status, result.variants[2].reason) == ("skipped", "rate-limited")
        assert result.to_dict()["skipped_runs"] == [
            {"step_index": 2, "reason": "rate-limited", "viewport": None, "variant": "bad"}
        ]
        assert [(e["event"], e["variant"]) for e in events[-3:]] == [
            ("variant_started", "bad"), ("run_skipped", "bad"), ("variant_skipped", "bad"),
        ]

    def test_a_variant_that_ran_at_one_viewport_counts_as_run(self, tmp_path, monkeypatch) -> None:
        result, calls, _ = _run(tmp_path, monkeypatch, _raw(viewports=("a", "b"), only="x"), spend="only")
        assert [(c[0], c[1]) for c in calls] == [(None, "a"), (None, "b"), ("only", "a")]
        assert result.variants[1].status == "ran"
        assert result.skipped_runs[0].viewport == "b"


class TestGuard:
    def test_preflight_refuses_the_run_and_names_the_variant(self, tmp_path, monkeypatch) -> None:
        calls: list = []
        monkeypatch.setattr(runner_mod, "_run_one_viewport", _fake(calls))
        test = parse_test(_raw(url="https://client-site.com/", ok="x", xss=SCRIPT))
        with pytest.raises(GuardRefused, match=r"Refused: variant 'xss' step 1 fills the security payload") as exc:
            run_flow(test, tmp_path, guard=Guard(allow_submit=True))
        assert exc.value.variant == "xss" and calls == []

    def test_the_controls_own_refusal_names_no_variant(self, tmp_path) -> None:
        with pytest.raises(GuardRefused, match=r"Refused: step 2 submits") as exc:
            Guard().preflight(parse_test(_raw(url="https://client-site.com/")))
        assert exc.value.variant is None

    def test_a_live_refusal_names_the_variant(self, tmp_path, monkeypatch) -> None:
        with pytest.raises(GuardRefused, match=r"Refused: variant 'bad' step 2 submits"):
            _run(tmp_path, monkeypatch, _raw(), refuse="bad")


def _snap(**extra) -> dict:
    base = {"url": "http://x.test/", "field": {}, "others": [["mail", {}]], "marked": True,
            "errorScreens": [], "success": [], "formErrors": [], "captchas": [], "rateLimits": []}
    return {**base, **extra}


class TestJudgeControl:
    def test_any_fields_error_is_a_rejection_naming_it(self) -> None:
        j = judge_control(_snap(), _snap(others=[["mail", {"ariaInvalid": True}]]))
        assert (j.outcome, j.attributed, j.evidence) == (REJECTED, True, 'mail: aria-invalid="true"')

    def test_a_form_level_error_is_a_rejection(self) -> None:
        j = judge_control(_snap(), _snap(formErrors=[["role-alert", "No"]]))
        assert (j.outcome, j.attributed) == (REJECTED, False)

    def test_a_form_reset_after_sending_is_not_a_rejection(self) -> None:
        j = judge_control(_snap(), _snap(others=[["mail", {"invalid": True}]]))
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_NO_SIGNAL)

    def test_success_wins(self) -> None:
        after = _snap(success=[["success-text", "Thanks"]], others=[["mail", {"ariaInvalid": True}]])
        assert judge_control(_snap(), after).outcome == ACCEPTED

    def test_a_submit_control_the_page_script_cannot_find_is_undetermined(self) -> None:
        j = judge_control(_snap(field=None, marked=False), _snap(field=None, marked=False))
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_UNREADABLE)


def _variant_result(tmp_path: Path) -> RunResult:
    captures = []
    for i, variant in enumerate((None, "bad")):
        path = tmp_path / f"shot{i}.png"
        cv2.imwrite(str(path), np.full((40, 40, 3), 60 * (i + 1), np.uint8))
        captures.append(CaptureArtifact(name="end", step_index=4, screenshot_path=str(path), variant=variant))
    finding = OutcomeResult(step_index=1, selector="#email", value="nope", expected="rejected",
                            outcome="accepted", verdict="accepted-invalid", variant="bad")
    rows = [VariantRun(id="default", fill={}),
            VariantRun(id="bad", fill={}, status="stopped", step_index=4, reason="Timeout")]
    return RunResult(test_name="t", captures=captures, outcomes=[finding], variants=rows)


class TestSurfaces:
    def test_report_keeps_variant_images_apart_and_off_the_controls_baseline(self, tmp_path) -> None:
        result = _variant_result(tmp_path)
        baselines = tmp_path / "baselines"
        baselines.mkdir()
        (baselines / "end.png").write_bytes((tmp_path / "shot0.png").read_bytes())
        report = render_report(result.to_dict(), tmp_path / "report", baselines_dir=baselines)
        assert [(e.variant, e.verdict) for e in report.entries] == [(None, "pass"), ("bad", "no-baseline")]
        assert report.entries[0].capture_path != report.entries[1].capture_path
        assert "variant" not in report.entries[0].to_dict()
        page = Path(report.index_path).read_text(encoding="utf-8")
        assert "end [bad]" in page and "1 [bad]" in page

    def test_report_compares_each_variant_with_its_own_baseline(self, tmp_path) -> None:
        result = _variant_result(tmp_path).to_dict()
        baselines = tmp_path / "baselines"
        apply_approval(plan_approval(result, baselines))
        report = render_report(result, tmp_path / "report", baselines_dir=baselines)
        assert [(e.variant, e.verdict) for e in report.entries] == [(None, "pass"), ("bad", "pass")]

        changed = cv2.imread(str(tmp_path / "shot1.png"))
        changed[5:35, 5:35] = (0, 0, 255)
        cv2.imwrite(str(tmp_path / "shot1.png"), changed)
        control, bad = render_report(result, tmp_path / "report", baselines_dir=baselines).entries
        assert control.verdict == "pass"
        assert bad.verdict not in ("pass", "no-baseline")

    def test_check_fails_on_a_variants_finding_and_names_it(self, tmp_path, monkeypatch) -> None:
        monkeypatch.setattr(check_module, "_run_flow", lambda *a, **k: _variant_result(tmp_path))
        result = check_module.check_test(parse_test(_raw()), tmp_path / "o", report_dir=tmp_path / "r")
        assert not result.passed
        assert result.findings == ("step 1 accepted-invalid[bad]",)
        assert set(result.failing) == {"end", "end[bad]"}
        assert result.stopped == ("step 4 stopped[bad]",)

    def test_cli_variant_narrows_the_run(self, tmp_path, monkeypatch, capsys) -> None:
        path = tmp_path / "t.json"
        path.write_text(json.dumps(_raw()), encoding="utf-8")
        seen: list = []
        monkeypatch.setattr(cli, "run_flow",
                            lambda test, *a, **k: seen.append(test) or RunResult(test_name="t"))
        cli.main(["run", str(path), "--out", str(tmp_path / "o"), "--variant", "bad"])
        cli.main(["run", str(path), "--out", str(tmp_path / "o")])
        assert [[v.id for v in t.variants] for t in seen] == [["bad"], ["plus", "bad"]]

    @pytest.mark.parametrize("command", ["run", "check"])
    def test_cli_refuses_an_unknown_variant(self, command, tmp_path, capsys) -> None:
        path = tmp_path / "t.json"
        path.write_text(json.dumps(_raw()), encoding="utf-8")
        with pytest.raises(SystemExit) as exc:
            cli.main([command, str(path), "--out", str(tmp_path / "o"), "--variant", "nope"])
        assert exc.value.code == 2
        assert "has no variant 'nope'; it has: plus, bad" in capsys.readouterr().err


def test_the_control_alone_is_still_judged_and_gets_its_row(tmp_path, monkeypatch) -> None:
    calls: list = []
    events: list[dict] = []
    monkeypatch.setattr(runner_mod, "_run_one_viewport", _fake(calls))
    result = run_flow(select_variants(parse_test(_raw()), ["default"]), tmp_path, on_event=events.append)
    assert [(variant, control) for variant, _, _, control, _ in calls] == [(None, True)]
    assert [v.id for v in result.variants] == ["default"]
    assert events[0]["variants"] == ["default"]
