"""Rate limits across contexts without a browser: the per-run memory, the
rate-limited outcome reason, and where skipped runs show up (report, check
gate, agent summaries). The browser behaviour is in
`test_rate_limits_browser.py`."""

from __future__ import annotations

from pathlib import Path

import fuzzmark.check as check_module
from fuzzmark.agent.summaries import LIST_LIMIT, report_summary, run_progress
from fuzzmark.driver import (
    OUTCOME_UNDETERMINED,
    REJECTED,
    RunResult,
    SkippedRun,
    SpamCheck,
    parse_test,
)
from fuzzmark.driver.outcomes import (
    REASON_CAPTCHA,
    REASON_RATE_LIMITED,
    REASON_SPAM_LIMIT,
    judge,
)
from fuzzmark.driver.runner import _RateLimits
from fuzzmark.report import render_report


_FLOOD = ["drupal-contact-flood", "You cannot send more than 5 messages in 1 hour. Try again later."]
_FORM_ERROR = ["drupal-messages-error", _FLOOD[1]]


def _snap(**extra) -> dict:
    base = {"url": "http://x.test/contact", "field": {}, "others": [], "marked": True,
            "errorScreens": [], "success": [], "formErrors": [], "captchas": [], "rateLimits": []}
    return {**base, **extra}


class TestRateLimitedOutcome:
    def test_flood_error_is_undetermined_not_rejected(self) -> None:
        j = judge(_snap(), _snap(formErrors=[_FORM_ERROR], rateLimits=[_FLOOD]))
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_RATE_LIMITED)

    def test_flood_text_without_a_known_error_region_is_still_undetermined(self) -> None:
        j = judge(_snap(), _snap(rateLimits=[_FLOOD]))
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_RATE_LIMITED)

    def test_flood_text_shown_before_the_submit_does_not_count(self) -> None:
        j = judge(_snap(rateLimits=[_FLOOD]), _snap(formErrors=[["role-alert", "Bad email"]], rateLimits=[_FLOOD]))
        assert j.outcome == REJECTED

    def test_rate_limit_outranks_a_captcha(self) -> None:
        j = judge(_snap(captchas=["recaptcha"]), _snap(captchas=["recaptcha"], formErrors=[_FORM_ERROR],
                                                       rateLimits=[_FLOOD]))
        assert j.reason == REASON_RATE_LIMITED
        j = judge(_snap(captchas=["recaptcha"]), _snap(captchas=["recaptcha"], formErrors=[_FORM_ERROR]))
        assert j.reason == REASON_CAPTCHA

    def test_a_field_rejection_still_stands(self) -> None:
        after = _snap(field={"ariaInvalid": True}, rateLimits=[_FLOOD])
        j = judge(_snap(), after)
        assert (j.outcome, j.attributed) == (REJECTED, True)


class TestRateLimitMemory:
    def test_keeps_the_longest_honeypot_limit_per_step(self) -> None:
        limits = _RateLimits()
        limits.note_honeypot(3, 6, cap=60)
        limits.note_honeypot(3, 5, cap=60)
        limits.note_honeypot(5, 11, cap=60)
        assert limits.honeypot_s == {3: 6, 5: 11}
        assert limits.blocking() is None

    def test_a_limit_over_the_cap_spends_the_step(self) -> None:
        limits = _RateLimits()
        limits.note_honeypot(3, 61, cap=60)
        assert limits.blocking() == (3, REASON_SPAM_LIMIT)

    def test_a_flood_refusal_spends_the_step(self) -> None:
        limits = _RateLimits()
        limits.note_rate_limited(4)
        assert limits.blocking() == (4, REASON_RATE_LIMITED)

    def test_the_first_reason_for_a_step_stays(self) -> None:
        limits = _RateLimits()
        limits.note_rate_limited(4)
        limits.note_honeypot(4, 90, cap=60)
        limits.note_honeypot(2, 90, cap=60)
        assert limits.spent == {4: REASON_RATE_LIMITED, 2: REASON_SPAM_LIMIT}
        assert limits.blocking() == (2, REASON_SPAM_LIMIT)


def _run_with_skips() -> RunResult:
    return RunResult(
        test_name="t",
        spam_checks=[
            SpamCheck(step_index=2, selector="#send", source="drupal-contact-flood",
                      wait_seconds=0, outcome="rate_limited", viewport="desktop"),
        ],
        skipped_runs=[SkippedRun(step_index=2, reason=REASON_RATE_LIMITED, viewport="mobile")],
    )


class TestWhereSkipsShow:
    def test_run_result_round_trips_skipped_runs(self) -> None:
        assert _run_with_skips().to_dict()["skipped_runs"] == [
            {"step_index": 2, "reason": "rate-limited", "viewport": "mobile"}
        ]

    def test_report_carries_and_renders_them(self, tmp_path: Path) -> None:
        report = render_report(_run_with_skips().to_dict(), tmp_path)
        assert report.to_dict()["skipped_runs"][0]["reason"] == "rate-limited"
        page = Path(report.index_path).read_text(encoding="utf-8")
        assert "mobile not run: step 2, the site&#x27;s flood control refused more messages" in page
        assert "refused: too many messages sent" in page

    def test_report_without_skips_has_no_section(self, tmp_path: Path) -> None:
        report = render_report(RunResult(test_name="t").to_dict(), tmp_path)
        assert "Spam protection" not in Path(report.index_path).read_text(encoding="utf-8")

    def test_check_lists_skips_without_failing(self, tmp_path: Path, monkeypatch) -> None:
        monkeypatch.setattr(check_module, "_run_flow", lambda *a, **k: _run_with_skips())
        test = parse_test({"name": "t", "flow": [{"kind": "visit", "url": "file:///x.html"},
                                                 {"kind": "capture", "name": "end"}]})
        result = check_module.check_test(test, tmp_path / "out", report_dir=tmp_path / "report")
        assert result.skipped == ("step 2 skipped (rate-limited)@mobile",)
        assert result.passed

    def test_report_summary_lists_them_with_a_note(self, tmp_path: Path) -> None:
        report = render_report(_run_with_skips().to_dict(), tmp_path)
        out = report_summary({"report": report.to_dict()})
        assert out["skipped_runs"] == [{"step_index": 2, "reason": "rate-limited", "viewport": "mobile"}]
        assert "flood control" in out["skipped_note"]

    def test_run_progress_counts_skips_and_hides_live_waits(self) -> None:
        events = [
            {"event": "started", "total_steps": 8, "viewports": ["a", "b"]},
            {"event": "spam_check", "selector": "#send", "wait_seconds": 6, "outcome": "waiting_ahead"},
            {"event": "spam_check", "selector": "#send", "wait_seconds": 6, "outcome": "waited_ahead"},
            {"event": "run_skipped", "index": 2, "reason": "spam-limit", "viewport": "b"},
        ]
        out = run_progress(events)
        assert out["spam_checks"] == [{"selector": "#send", "wait_seconds": 6, "outcome": "waited_ahead"}]
        assert out["skipped_runs"] == [{"viewport": "b", "reason": "spam-limit"}]

    def test_run_progress_caps_its_spam_list(self) -> None:
        events = [{"event": "spam_check", "selector": "#s", "wait_seconds": i, "outcome": "waited_ahead"}
                  for i in range(LIST_LIMIT + 5)]
        out = run_progress(events)
        assert len(out["spam_checks"]) == LIST_LIMIT
        assert out["spam_checks"][-1]["wait_seconds"] == LIST_LIMIT + 4
        assert out["spam_checks_total"] == LIST_LIMIT + 5
