"""The test-level `novalidate` option without a browser: the saved JSON, and
where a bypassed run shows up (report, agent summary). The browser behaviour
is in `test_outcomes_browser.py`."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.agent.summaries import report_summary
from fuzzmark.driver import RunResult, parse_test
from fuzzmark.report import render_report


def _raw(**extra) -> dict:
    flow = [{"kind": "visit", "url": "file:///x.html"}, {"kind": "capture", "name": "end"}]
    return {"name": "t", "flow": flow, **extra}


class TestTestJson:
    def test_off_by_default_and_not_written(self) -> None:
        test = parse_test(_raw())
        assert test.novalidate is False
        assert "novalidate" not in test.to_dict()

    def test_round_trips(self) -> None:
        test = parse_test(_raw(novalidate=True))
        assert test.novalidate is True
        assert parse_test(test.to_dict()).to_dict()["novalidate"] is True

    @pytest.mark.parametrize("value", ["yes", 1, None])
    def test_must_be_a_boolean(self, value: object) -> None:
        with pytest.raises(ValueError, match="'novalidate' must be true or false"):
            parse_test(_raw(novalidate=value))


class TestSurfaces:
    def test_report_says_validation_was_bypassed(self, tmp_path: Path) -> None:
        report = render_report(RunResult(test_name="t", novalidate=True).to_dict(), tmp_path / "r")
        assert report.to_dict()["novalidate"] is True
        assert "browser validation <b>bypassed</b>" in Path(report.index_path).read_text(encoding="utf-8")

    def test_report_is_silent_without_it(self, tmp_path: Path) -> None:
        report = render_report(RunResult(test_name="t").to_dict(), tmp_path / "r")
        assert "bypassed" not in Path(report.index_path).read_text(encoding="utf-8")

    def test_agent_summary_flags_it(self) -> None:
        assert report_summary({"report": {"test_name": "t", "novalidate": True}})["novalidate"] is True
        assert "novalidate" not in report_summary({"report": {"test_name": "t"}})
