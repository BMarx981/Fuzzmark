"""Expected outcomes without a browser: the fill `expect` key, the ordered
outcome rule, the comparison, and where outcomes show up (project, report,
check gate, agent summary)."""

from __future__ import annotations

from pathlib import Path

import pytest

import fuzzmark.check as check_module
from fuzzmark.agent.summaries import report_summary, run_progress
from fuzzmark.driver import (
    ACCEPTED,
    OUTCOME_ERROR,
    OUTCOME_UNDETERMINED,
    REJECTED,
    VERDICT_ACCEPTED_INVALID,
    VERDICT_ERROR,
    VERDICT_PASS,
    VERDICT_REJECTED_VALID,
    VERDICT_UNDETERMINED,
    OutcomeConfig,
    OutcomeResult,
    RunResult,
    check_expectations,
    parse_test,
)
from fuzzmark.driver.outcomes import (
    ALL_RULES,
    REASON_CAPTCHA,
    REASON_DUPLICATE,
    REASON_NO_SIGNAL,
    REASON_OTHER_FIELD,
    REASON_SEND_FAILED,
    REASON_SPAM,
    REASON_VALUE_CHANGED,
    REASON_VALUE_TRUNCATED,
    Judgement,
    compare,
    judge,
    other_field_rejected,
    value_change,
)
from fuzzmark.project import parse_project
from fuzzmark.report import render_report


def _test(*steps: dict) -> dict:
    return {"name": "t", "flow": [{"kind": "visit", "url": "file:///x.html"}, *steps]}


def _fill(selector: str = "#email", value: str = "x", expect: str | None = "rejected") -> dict:
    step = {"kind": "fill", "selector": selector, "value": value}
    if expect is not None:
        step["expect"] = expect
    return step


_SUBMIT = {"kind": "submit", "selector": "#go"}
_CAPTURE = {"kind": "capture", "name": "end"}


class TestFillExpect:
    def test_round_trips_through_the_saved_json(self) -> None:
        test = parse_test(_test(_fill(expect="accepted"), _SUBMIT, _CAPTURE))
        assert test.flow[1].expect == ACCEPTED
        again = parse_test(test.to_dict())
        assert again.to_dict()["flow"][1] == {
            "kind": "fill", "selector": "#email", "value": "x", "expect": "accepted",
        }

    def test_fill_without_expect_is_unchanged(self) -> None:
        test = parse_test(_test(_fill(expect=None), _CAPTURE))
        assert "expect" not in test.to_dict()["flow"][1]

    def test_unknown_expectation_is_refused(self) -> None:
        with pytest.raises(ValueError, match="'expect' must be one of"):
            parse_test(_test(_fill(expect="maybe"), _SUBMIT, _CAPTURE))

    def test_expect_on_another_step_kind_is_refused(self) -> None:
        with pytest.raises(ValueError, match="only valid on fill steps"):
            parse_test(_test({**_SUBMIT, "expect": "accepted"}, _CAPTURE))

    def test_an_interact_click_counts_as_the_submit(self) -> None:
        click = {"kind": "interact", "selector": "#go", "action": "click"}
        parse_test(_test(_fill(), click, _CAPTURE))

    def test_needs_a_submit_after_it(self) -> None:
        with pytest.raises(ValueError, match="no submit or click follows it"):
            parse_test(_test(_fill(), _CAPTURE))

    def test_needs_the_submit_before_the_next_visit(self) -> None:
        visit = {"kind": "visit", "url": "file:///y.html"}
        with pytest.raises(ValueError, match="before the visit at step 2"):
            parse_test(_test(_fill(), visit, _SUBMIT, _CAPTURE))

    def test_two_expectations_before_one_submit_are_refused(self) -> None:
        with pytest.raises(ValueError, match="steps 1 and 3 both set 'expect'.*one field at a time"):
            parse_test(
                _test(_fill("#a"), _fill("#b", expect=None), _fill("#c"), _SUBMIT, _CAPTURE)
            )

    def test_one_expectation_per_submit_is_fine(self) -> None:
        parse_test(_test(_fill("#a"), _SUBMIT, _fill("#b"), _SUBMIT, _CAPTURE))

    def test_known_good_fills_alongside_are_fine(self) -> None:
        parse_test(_test(_fill("#a", expect=None), _fill("#b"), _fill("#c", expect=None), _SUBMIT, _CAPTURE))

    def test_check_runs_on_a_bare_step_list(self) -> None:
        steps = parse_test(_test(_fill(), _SUBMIT, _CAPTURE)).flow
        check_expectations(steps)


def _snap(**kw) -> dict:
    base = {
        "url": "https://site.test/contact",
        "field": {
            "ariaInvalid": False, "invalid": False, "invalidEvent": False,
            "described": [], "wrapper": "drupal-form-item", "wrapperLines": ["Email"],
        },
        "others": [],
        "marked": True,
        "errorScreens": [],
        "success": [],
        "formErrors": [],
        "captchas": [],
        "cf7Status": None,
    }
    for key, value in kw.items():
        if key == "field" and value is not None:
            base["field"] = {**base["field"], **value}
        else:
            base[key] = value
    return base


class TestOrderedRule:
    def test_5xx_is_an_error_whatever_else_shows(self) -> None:
        after = _snap(success=[["cf7-sent", "x"]], field={"ariaInvalid": True})
        j = judge(_snap(), after, server_error=(500, "https://site.test/contact"))
        assert (j.outcome, j.rule, j.evidence) == (OUTCOME_ERROR, "5xx", "500 from https://site.test/contact")

    def test_a_new_cms_error_screen_is_an_error(self) -> None:
        after = _snap(errorScreens=[["drupal-fatal", "The website encountered an unexpected error."]])
        assert judge(_snap(), after).outcome == OUTCOME_ERROR

    def test_an_error_screen_already_showing_does_not_count(self) -> None:
        screens = [["php-fatal", "Fatal error: x in a.php"]]
        j = judge(_snap(errorScreens=screens), _snap(errorScreens=screens))
        assert j.outcome != OUTCOME_ERROR

    def test_success_beats_field_level_invalid(self) -> None:
        after = _snap(success=[["success-selector", ".thanks"]], field={"ariaInvalid": True})
        j = judge(_snap(), after)
        assert (j.outcome, j.rule) == (ACCEPTED, "success-selector")

    def test_success_already_showing_does_not_count(self) -> None:
        success = [["success-text", "Thanks"]]
        assert judge(_snap(success=success), _snap(success=success)).outcome == OUTCOME_UNDETERMINED

    @pytest.mark.parametrize(
        "after_field, rule",
        [
            ({"invalidEvent": True}, "native-invalid"),
            ({"ariaInvalid": True}, "aria-invalid"),
            ({"invalid": True}, "scripted-invalid"),
            ({"described": ["Enter a valid email."]}, "described-error"),
            ({"wrapperLines": ["Email", "Enter a valid email."]}, "drupal-form-item"),
        ],
    )
    def test_field_level_signals_reject_and_attribute(self, after_field: dict, rule: str) -> None:
        j = judge(_snap(), _snap(field=after_field))
        assert (j.outcome, j.rule, j.attributed) == (REJECTED, rule, True)

    def test_invalid_on_a_new_page_is_not_a_rejection(self) -> None:
        after = _snap(marked=False, url="https://site.test/contact?sent=1", field={"invalid": True})
        j = judge(_snap(), after)
        assert (j.outcome, j.rule) == (ACCEPTED, "url-changed")
        same_url = _snap(marked=False, field={"invalid": True})
        assert judge(_snap(), same_url).outcome == OUTCOME_UNDETERMINED

    def test_server_signals_on_a_new_page_still_reject(self) -> None:
        j = judge(_snap(), _snap(marked=False, field={"ariaInvalid": True, "invalid": True}))
        assert (j.outcome, j.rule) == (REJECTED, "aria-invalid")

    def test_field_signals_already_present_do_not_count(self) -> None:
        field = {"ariaInvalid": True, "invalid": True, "described": ["Old"], "wrapperLines": ["Email", "Old"]}
        assert judge(_snap(field=field), _snap(field=field)).outcome == OUTCOME_UNDETERMINED

    def test_field_level_beats_form_level(self) -> None:
        after = _snap(field={"ariaInvalid": True}, formErrors=[["drupal-messages-error", "Error"]])
        assert judge(_snap(), after).attributed is True

    def test_a_new_form_level_region_rejects_without_attribution(self) -> None:
        after = _snap(formErrors=[["role-alert", "Please fix the errors."]])
        j = judge(_snap(), after)
        assert (j.outcome, j.rule, j.attributed) == (REJECTED, "role-alert", False)

    def test_a_banner_already_showing_does_not_count(self) -> None:
        banner = [["role-alert", "We use cookies."]]
        assert judge(_snap(formErrors=banner), _snap(formErrors=banner)).outcome == OUTCOME_UNDETERMINED

    def test_form_level_beats_url_change(self) -> None:
        after = _snap(url="https://site.test/", formErrors=[["drupal-messages-error", "Error"]])
        assert judge(_snap(), after).outcome == REJECTED

    def test_url_change_accepts(self) -> None:
        j = judge(_snap(), _snap(url="https://site.test/thanks"))
        assert (j.outcome, j.rule) == (ACCEPTED, "url-changed")

    def test_form_gone_accepts(self) -> None:
        j = judge(_snap(), _snap(marked=False, field=None))
        assert (j.outcome, j.rule) == (ACCEPTED, "form-gone")

    def test_a_rerendered_form_is_not_gone(self) -> None:
        assert judge(_snap(), _snap(marked=False)).outcome == OUTCOME_UNDETERMINED

    def test_otherwise_undetermined_with_no_signal(self) -> None:
        j = judge(_snap(), _snap())
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_NO_SIGNAL)

    def test_captcha_turns_a_form_level_rejection_undetermined(self) -> None:
        after = _snap(captchas=["recaptcha"], formErrors=[["role-alert", "Verify you are human"]])
        j = judge(_snap(captchas=["recaptcha"]), after)
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_CAPTCHA)

    def test_captcha_leaves_field_level_rejection_and_success(self) -> None:
        captcha = _snap(captchas=["recaptcha"])
        assert judge(captcha, _snap(captchas=["recaptcha"], field={"ariaInvalid": True})).outcome == REJECTED
        assert judge(captcha, _snap(captchas=["recaptcha"], success=[["cf7-sent", "x"]])).outcome == ACCEPTED

    def test_honeypot_rejection_is_never_a_rejection(self) -> None:
        after = _snap(formErrors=[["drupal-messages-error", "Please wait 6 seconds"]])
        j = judge(_snap(), after, spam=True)
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_SPAM)

    def test_a_wordpress_refusal_page_is_a_rejection(self) -> None:
        after = _snap(
            url="https://site.test/wp-comments-post.php",
            marked=False,
            field=None,
            formErrors=[["wordpress-die-message", "Error: Please type your comment text."]],
        )
        j = judge(_snap(), after)
        assert (j.outcome, j.rule) == (REJECTED, "wordpress-die-message")
        assert compare(REJECTED, j) == (VERDICT_PASS, None)

    def test_a_refused_repeat_is_undetermined_not_accepted(self) -> None:
        text = "Duplicate comment detected; it looks as though you’ve already said that!"
        after = _snap(
            url="https://site.test/wp-comments-post.php",
            marked=False,
            field=None,
            formErrors=[["wordpress-die-message", text]],
            duplicates=[["wordpress-duplicate-comment", text]],
        )
        j = judge(_snap(), after)
        assert (j.outcome, j.reason) == (OUTCOME_UNDETERMINED, REASON_DUPLICATE)
        assert compare(ACCEPTED, j) == (VERDICT_UNDETERMINED, REASON_DUPLICATE)

    def test_cf7_spam_and_send_failure_are_undetermined(self) -> None:
        assert judge(_snap(), _snap(cf7Status="spam")).reason == REASON_SPAM
        assert judge(_snap(), _snap(cf7Status="failed")).reason == REASON_SEND_FAILED


class TestCompare:
    def test_match_and_mismatches(self) -> None:
        acc = Judgement(ACCEPTED, "url-changed")
        rej = Judgement(REJECTED, "aria-invalid", attributed=True)
        assert compare(ACCEPTED, acc) == (VERDICT_PASS, None)
        assert compare(REJECTED, rej) == (VERDICT_PASS, None)
        assert compare(REJECTED, acc) == (VERDICT_ACCEPTED_INVALID, None)
        assert compare(ACCEPTED, rej) == (VERDICT_REJECTED_VALID, None)

    def test_error_and_undetermined_pass_through(self) -> None:
        assert compare(ACCEPTED, Judgement(OUTCOME_ERROR, "5xx")) == (VERDICT_ERROR, None)
        undetermined = Judgement(OUTCOME_UNDETERMINED, reason=REASON_CAPTCHA)
        assert compare(ACCEPTED, undetermined) == (VERDICT_UNDETERMINED, REASON_CAPTCHA)

    def test_a_changed_value_is_held_back_with_its_reason(self) -> None:
        got = compare(REJECTED, Judgement(ACCEPTED, "url-changed"), held_back=REASON_VALUE_TRUNCATED)
        assert got == (VERDICT_UNDETERMINED, REASON_VALUE_TRUNCATED)
        got = compare(REJECTED, Judgement(REJECTED, "aria-invalid", attributed=True), held_back=REASON_VALUE_CHANGED)
        assert got == (VERDICT_UNDETERMINED, REASON_VALUE_CHANGED)

    def test_a_changed_value_does_not_hide_an_error(self) -> None:
        got = compare(REJECTED, Judgement(OUTCOME_ERROR, "5xx"), held_back=REASON_VALUE_TRUNCATED)
        assert got[0] == VERDICT_ERROR


class TestValueChange:
    def test_kept_or_unreadable_values_are_judged(self) -> None:
        assert value_change("abc", "abc") is None
        assert value_change("abc", None) is None

    def test_cut_to_maxlength_is_truncated(self) -> None:
        assert value_change("a" * 401, "a" * 400) == REASON_VALUE_TRUNCATED
        assert value_change("abc def", "abc") == REASON_VALUE_TRUNCATED

    def test_whitespace_emptied_by_the_browser_is_changed(self) -> None:
        assert value_change("   ", "") == REASON_VALUE_CHANGED

    def test_any_emptied_value_is_changed(self) -> None:
        assert value_change("2024-99-99", "") == REASON_VALUE_CHANGED

    def test_meaning_preserving_rewrites_are_judged(self) -> None:
        assert value_change("user@例え.テスト", "user@xn--r8jz45g.xn--zckzah") is None
        assert value_change("  user@example.com  ", "user@example.com") is None
        assert value_change("user@example.com  ", "user@example.com") is None

    def test_unattributed_rejection_with_another_field_invalid_is_held_back(self) -> None:
        form_level = Judgement(REJECTED, "drupal-messages-error")
        assert compare(ACCEPTED, form_level, other_field="name") == (VERDICT_UNDETERMINED, REASON_OTHER_FIELD)
        attributed = Judgement(REJECTED, "aria-invalid", attributed=True)
        assert compare(REJECTED, attributed, other_field="name") == (VERDICT_PASS, None)

    def test_other_field_rejected_reads_new_signals_only(self) -> None:
        quiet = {"ariaInvalid": False, "invalid": True, "invalidEvent": False, "described": [],
                 "wrapper": None, "wrapperLines": []}
        before = _snap(others=[["name", quiet]])
        assert other_field_rejected(before, _snap(others=[["name", quiet]])) is None
        after = _snap(others=[["name", {**quiet, "ariaInvalid": True}]])
        assert other_field_rejected(before, after) == "name"

    def test_other_fields_invalid_on_a_new_page_do_not_count(self) -> None:
        quiet = {"ariaInvalid": False, "invalid": False, "invalidEvent": False, "described": [],
                 "wrapper": None, "wrapperLines": []}
        after = _snap(marked=False, others=[["name", {**quiet, "invalid": True}]])
        assert other_field_rejected(_snap(others=[["name", quiet]]), after) is None


def test_rule_names_are_unique() -> None:
    names = [r.name for r in ALL_RULES]
    assert len(names) == len(set(names))


def test_every_rule_has_a_positive_case() -> None:
    from tests.test_outcomes_browser import RULE_CASES

    assert {r.name for r in ALL_RULES} == set(RULE_CASES)


class TestProject:
    def test_success_fields_round_trip(self, tmp_path: Path) -> None:
        raw = {"name": "p", "base_url": "https://x.test", "success_selector": ".thanks",
               "success_text": "Thank you"}
        project = parse_project(raw, source_dir=tmp_path)
        assert project.to_dict()["success_selector"] == ".thanks"
        config = OutcomeConfig.for_project(project)
        assert (config.success_selector, config.success_text) == (".thanks", "Thank you")

    def test_success_fields_are_optional(self, tmp_path: Path) -> None:
        project = parse_project({"name": "p", "base_url": "https://x.test"}, source_dir=tmp_path)
        assert "success_selector" not in project.to_dict()
        assert OutcomeConfig.for_project(project) == OutcomeConfig()

    def test_empty_success_selector_is_refused(self, tmp_path: Path) -> None:
        with pytest.raises(ValueError, match="success_selector"):
            parse_project({"name": "p", "base_url": "https://x.test", "success_selector": " "},
                          source_dir=tmp_path)


def _outcome(verdict: str, **kw) -> OutcomeResult:
    outcome = {VERDICT_PASS: REJECTED, VERDICT_ACCEPTED_INVALID: ACCEPTED,
               VERDICT_REJECTED_VALID: REJECTED, VERDICT_ERROR: OUTCOME_ERROR,
               VERDICT_UNDETERMINED: OUTCOME_UNDETERMINED}[verdict]
    defaults = dict(step_index=1, selector="#email", value="not-an-email", expected=REJECTED,
                    outcome=outcome, verdict=verdict, submit_index=2)
    return OutcomeResult(**{**defaults, **kw})


def _run_result(*outcomes: OutcomeResult) -> RunResult:
    return RunResult(test_name="t", outcomes=list(outcomes))


class TestReport:
    def test_outcomes_are_listed_counted_and_their_screenshots_copied(self, tmp_path: Path) -> None:
        shot = tmp_path / "run" / "outcomes" / "step-1.png"
        shot.parent.mkdir(parents=True)
        shot.write_bytes(b"png")
        run = _run_result(
            _outcome(VERDICT_ACCEPTED_INVALID, screenshot_path=str(shot), rule="url-changed"),
            _outcome(VERDICT_UNDETERMINED, step_index=3, reason=REASON_NO_SIGNAL),
        )
        report = render_report(run.to_dict(), tmp_path / "report")
        assert report.outcome_counts == {VERDICT_ACCEPTED_INVALID: 1, VERDICT_UNDETERMINED: 1}
        assert [o["verdict"] for o in report.findings] == [VERDICT_ACCEPTED_INVALID]
        copied = Path(report.outcomes[0]["screenshot_path"])
        assert copied.parent == tmp_path / "report" / "images" and copied.exists()
        assert report.verdict_counts == {}
        html = Path(report.index_path).read_text(encoding="utf-8")
        assert "Expected outcomes" in html
        assert "accepted invalid input" in html
        assert "success selector" in html
        assert report.to_dict()["outcome_counts"][VERDICT_UNDETERMINED] == 1


class TestCheckGate:
    def _check(self, monkeypatch, tmp_path: Path, *outcomes: OutcomeResult):
        def fake_run(test, output_dir, **_kw):
            return _run_result(*outcomes)

        monkeypatch.setattr(check_module, "_run_flow", fake_run)
        test = parse_test(_test(_fill(), _SUBMIT, _CAPTURE))
        return check_module.check_test(test, tmp_path / "out", report_dir=tmp_path / "report")

    @pytest.mark.parametrize("verdict", [VERDICT_ACCEPTED_INVALID, VERDICT_REJECTED_VALID, VERDICT_ERROR])
    def test_findings_fail_the_gate(self, monkeypatch, tmp_path: Path, verdict: str) -> None:
        result = self._check(monkeypatch, tmp_path, _outcome(verdict, viewport="desktop"))
        assert not result.passed
        assert result.findings == (f"step 1 {verdict}@desktop",)

    def test_undetermined_is_listed_but_passes(self, monkeypatch, tmp_path: Path) -> None:
        result = self._check(
            monkeypatch, tmp_path, _outcome(VERDICT_UNDETERMINED, reason=REASON_CAPTCHA),
            _outcome(VERDICT_PASS, step_index=4),
        )
        assert result.passed
        assert result.undetermined == ("step 1 undetermined (captcha)",)


class TestAgentSummary:
    def test_report_summary_lists_findings_and_undetermined(self) -> None:
        outcomes = [
            _outcome(VERDICT_REJECTED_VALID, value="user+tag@example.com", expected=ACCEPTED).to_dict(),
            _outcome(VERDICT_UNDETERMINED, step_index=5, reason=REASON_NO_SIGNAL).to_dict(),
            _outcome(VERDICT_PASS, step_index=7).to_dict(),
        ]
        report = {"test_name": "t", "outcomes": outcomes,
                  "outcome_counts": {VERDICT_REJECTED_VALID: 1, VERDICT_UNDETERMINED: 1, VERDICT_PASS: 1}}
        out = report_summary({"report": report})
        assert out["outcome_counts"][VERDICT_PASS] == 1
        assert [f["value"] for f in out["findings"]] == ["user+tag@example.com"]
        assert out["undetermined"][0]["reason"] == REASON_NO_SIGNAL
        assert "success selector" in out["outcome_note"]

    def test_run_progress_counts_findings(self) -> None:
        events = [
            {"event": "outcome", "verdict": VERDICT_ACCEPTED_INVALID},
            {"event": "outcome", "verdict": VERDICT_UNDETERMINED},
            {"event": "outcome", "verdict": VERDICT_PASS},
        ]
        assert run_progress(events)["findings"] == 1
