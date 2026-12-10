"""`expect` steps without a browser: validation, the report, the check gate, the agent summary."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark import check as check_module
from fuzzmark.agent.summaries import report_summary, run_progress
from fuzzmark.check import check_test
from fuzzmark.driver import (
    ASSERTION_FAILED,
    ASSERTION_PASS,
    EXPECT_CHECKS,
    AssertionResult,
    RunResult,
    parse_test,
)
from fuzzmark.report import render_report
from fuzzmark.report.models import ASSERTION_FAILED as REPORT_ASSERTION_FAILED


def _test(*steps: dict) -> dict:
    return {"name": "t", "flow": [{"kind": "visit", "url": "http://localhost/"}, *steps]}


def _expect(check: str, **fields) -> dict:
    return {"kind": "expect", "check": check, **fields}


VALID = [
    _expect("url", value="/thanks"),
    _expect("text_visible", text="Thank you"),
    _expect("text_visible", text="Thank you", selector="main"),
    _expect("element_visible", selector="#done"),
    _expect("element_hidden", selector=".spinner", timeout_s=2),
    _expect("field_invalid", selector="#email"),
    _expect("response_status", status=200),
    _expect("response_status", status="4xx"),
    _expect("response_status", status="302"),
    _expect("no_console_errors"),
]


class TestParse:
    @pytest.mark.parametrize("step", VALID)
    def test_valid_steps_round_trip(self, step: dict) -> None:
        parsed = parse_test(_test(step))
        again = parse_test(parsed.to_dict())
        assert again == parsed
        out = parsed.flow[1].to_dict()
        assert out["kind"] == "expect" and out["check"] == step["check"]

    def test_every_check_is_covered(self) -> None:
        assert {s["check"] for s in VALID} == set(EXPECT_CHECKS)

    def test_status_keeps_its_form(self) -> None:
        assert parse_test(_test(_expect("response_status", status=200))).flow[1].to_dict()["status"] == 200
        assert parse_test(_test(_expect("response_status", status="4XX"))).flow[1].to_dict()["status"] == "4xx"

    def test_expect_only_flow_is_allowed(self) -> None:
        assert parse_test(_test(_expect("no_console_errors"))).flow[1].check == "no_console_errors"

    def test_flow_needs_a_capture_or_expect(self) -> None:
        with pytest.raises(ValueError, match="'capture' or 'expect'"):
            parse_test(_test({"kind": "wait", "seconds": 1}))

    @pytest.mark.parametrize(
        "step,match",
        [
            ({"kind": "expect"}, "missing fields \\['check'\\]"),
            (_expect("title"), "unknown check 'title'"),
            (_expect("url"), "'value' must be a non-empty string"),
            (_expect("text_visible", text="  "), "'text' must be a non-empty string"),
            (_expect("element_visible"), "'selector' must be a non-empty string"),
            (_expect("field_invalid", selector=""), "'selector' must be a non-empty string"),
            (_expect("response_status"), "'status' must be"),
            (_expect("response_status", status=99), "'status' must be"),
            (_expect("response_status", status="6xx"), "'status' must be"),
            (_expect("response_status", status=True), "'status' must be"),
            (_expect("url", value="/x", timeout_s=0), "'timeout_s' must be a positive number"),
            (_expect("no_console_errors", timeout_s=2), "'timeout_s' only applies"),
            (_expect("url", value="/x", mask_selectors=[".a"]), "only valid on capture"),
        ],
    )
    def test_invalid_steps(self, step: dict, match: str) -> None:
        with pytest.raises(ValueError, match=match):
            parse_test(_test(step))


def _assertion(verdict: str, idx: int = 1, viewport: str | None = None) -> dict:
    return AssertionResult(
        step_index=idx,
        check="url",
        verdict=verdict,
        message="url: expected URL containing '/thanks'; got 'http://x/'"
        if verdict == ASSERTION_FAILED
        else "url: URL containing '/thanks'",
        expected="URL containing '/thanks'",
        actual="http://x/",
        viewport=viewport,
    ).to_dict()


def test_report_and_driver_share_the_verdict_name() -> None:
    assert REPORT_ASSERTION_FAILED == ASSERTION_FAILED


class TestReport:
    def test_assertions_are_kept_apart_from_capture_verdicts(self, tmp_path: Path) -> None:
        run = {
            "test_name": "t",
            "captures": [],
            "assertions": [_assertion(ASSERTION_PASS), _assertion(ASSERTION_FAILED, 2)],
        }
        report = render_report(run, tmp_path / "report")
        body = report.to_dict()
        assert body["verdict_counts"] == {}
        assert body["assertion_counts"] == {ASSERTION_PASS: 1, ASSERTION_FAILED: 1}
        assert len(body["assertions"]) == 2
        page = Path(report.index_path).read_text()
        assert "checks passed <b>1</b>" in page
        assert "assertion-failed <b>1</b>" in page
        assert "<h2>Checks</h2>" in page

    def test_report_without_assertions_has_no_checks_section(self, tmp_path: Path) -> None:
        report = render_report({"test_name": "t", "captures": []}, tmp_path / "report")
        assert report.to_dict()["assertion_counts"] == {}
        assert "<h2>Checks</h2>" not in Path(report.index_path).read_text()


class TestCheckGate:
    def _gate(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, *verdicts: str):
        def fake_run(test, output_dir, **_kw):
            return RunResult(
                test_name=test.name,
                assertions=[
                    AssertionResult(
                        step_index=i + 1, check="url", verdict=v, message="m", viewport="mobile"
                    )
                    for i, v in enumerate(verdicts)
                ],
            )

        monkeypatch.setattr(check_module, "_run_flow", fake_run)
        test = parse_test(_test(_expect("url", value="/x")))
        return check_test(test, tmp_path / "out", report_dir=tmp_path / "report")

    def test_failed_assertion_fails_the_gate(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        result = self._gate(tmp_path, monkeypatch, ASSERTION_PASS, ASSERTION_FAILED)
        assert not result.passed
        assert result.failing == ()
        assert result.failed_assertions == ("step 2 url@mobile",)

    def test_passing_assertions_pass_the_gate(self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
        assert self._gate(tmp_path, monkeypatch, ASSERTION_PASS).passed


class TestAgentSummary:
    def test_summary_lists_failed_assertions(self) -> None:
        report = {
            "test_name": "t",
            "entries": [],
            "verdict_counts": {},
            "assertions": [_assertion(ASSERTION_PASS), _assertion(ASSERTION_FAILED, 3, "mobile")],
            "assertion_counts": {ASSERTION_PASS: 1, ASSERTION_FAILED: 1},
        }
        out = report_summary({"report": report})
        assert out["assertion_counts"] == {ASSERTION_PASS: 1, ASSERTION_FAILED: 1}
        assert out["failed_assertions"] == [
            {
                "step": 3,
                "check": "url",
                "viewport": "mobile",
                "message": "url: expected URL containing '/thanks'; got 'http://x/'",
            }
        ]

    def test_summary_without_assertions_is_unchanged(self) -> None:
        out = report_summary({"report": {"test_name": "t", "entries": [], "verdict_counts": {}}})
        assert "assertion_counts" not in out and "failed_assertions" not in out

    def test_progress_counts_failed_assertions(self) -> None:
        events = [
            {"event": "started", "total_steps": 3},
            {"event": "assertion", "verdict": ASSERTION_PASS},
            {"event": "assertion", "verdict": ASSERTION_FAILED},
        ]
        assert run_progress(events)["assertions_failed"] == 1
        assert "assertions_failed" not in run_progress(events[:2])
