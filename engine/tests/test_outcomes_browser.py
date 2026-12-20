"""Browser tests for expected outcomes: each signal row, and the rule end to end.

`RULE_CASES` holds one positive case per row in the signal tables; the pure
suite checks it covers every row. The flow tests submit the CMS-shaped pages
in `outcome_pages.py`. Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

from pathlib import Path

import pytest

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
    parse_test,
    run_flow,
)
from fuzzmark.driver.outcomes import (
    REASON_CAPTCHA,
    REASON_NO_SIGNAL,
    REASON_OTHER_FIELD,
    REASON_SPAM,
    REASON_VALUE_CHANGED,
    REASON_VALUE_TRUNCATED,
    SNAPSHOT_JS,
    snapshot_arg,
)

pytestmark = pytest.mark.browser


RULE_CASES: dict[str, tuple[str, str]] = {
    "drupal-fatal": ("<p>The website encountered an unexpected error. Try again later.</p>", "errorScreens"),
    "wordpress-fatal": (
        "<p>There has been a critical error on this website. Please reach out to your site "
        "administrator.</p>",
        "errorScreens",
    ),
    "php-fatal": (
        "<b>Fatal error</b>: Uncaught Error: Call to undefined function foo() in "
        "/var/www/html/index.php:3",
        "errorScreens",
    ),
    "cf7-sent": ('<form class="wpcf7-form sent" data-status="sent"><input id="f"></form>', "success"),
    "drupal-form-item": ('<div class="form-item"><input id="f"></div>', "wrapper"),
    "gravity-forms-field": ('<div class="gfield"><input id="f"></div>', "wrapper"),
    "cf7-control-wrap": (
        '<span class="wpcf7-form-control-wrap" data-name="f"><input id="f"></span>',
        "wrapper",
    ),
    "drupal-messages-error": (
        '<div class="messages messages--error"><div role="alert">Error message</div></div>',
        "formErrors",
    ),
    "cf7-invalid": (
        '<form class="wpcf7-form invalid" data-status="invalid"><input id="f">'
        '<div class="wpcf7-response-output">One or more fields have an error.</div></form>',
        "formErrors",
    ),
    "gravity-forms-validation": (
        '<div class="gform_validation_errors"><h2>There was a problem with your submission.</h2></div>',
        "formErrors",
    ),
    "role-alert": ('<div role="alert">Something went wrong.</div>', "formErrors"),
    "wordpress-die-message": (
        "<script>document.body.id = 'error-page'</script><div class=\"wp-die-message\">"
        "<p><strong>Error:</strong> Please type your comment text.</p></div>",
        "formErrors",
    ),
    "wordpress-comment-flood": (
        '<div class="wp-die-message"><p>You are posting comments too quickly. Slow down.</p></div>',
        "rateLimits",
    ),
    "wordpress-duplicate-comment": (
        '<div class="wp-die-message"><p>Duplicate comment detected; it looks as though '
        "you&#8217;ve already said that!</p></div>",
        "duplicates",
    ),
    "drupal-contact-flood": (
        '<div class="messages messages--error"><div role="alert">You cannot send more than '
        '<em class="placeholder">5</em> messages in 1 hour. Try again later.</div></div>',
        "rateLimits",
    ),
    "recaptcha": ('<div class="g-recaptcha" data-sitekey="x"></div>', "captchas"),
    "hcaptcha": ('<div class="h-captcha" data-sitekey="x"></div>', "captchas"),
    "turnstile": ('<div class="cf-turnstile" data-sitekey="x"></div>', "captchas"),
    "friendly-captcha": ('<div class="frc-captcha" data-sitekey="x"></div>', "captchas"),
    "drupal-captcha": ('<fieldset class="captcha"><legend>CAPTCHA</legend></fieldset>', "captchas"),
}


def test_every_rule_has_a_positive_case() -> None:
    from playwright.sync_api import sync_playwright

    misses = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        try:
            page = browser.new_page()
            for rule, (html, key) in sorted(RULE_CASES.items()):
                page.set_content(f"<!doctype html><body>{html}<input id='f'></body>")
                snap = page.evaluate(SNAPSHOT_JS, snapshot_arg("#f", OutcomeConfig(), before=True))
                if key == "wrapper":
                    hit = snap["field"]["wrapper"] == rule
                elif key == "captchas":
                    hit = rule in snap["captchas"]
                else:
                    hit = rule in [name for name, _ in snap[key]]
                if not hit:
                    misses.append((rule, snap[key] if key != "wrapper" else snap["field"]))
        finally:
            browser.close()
    assert misses == []


def _run(tmp_path: Path, url: str, *steps: dict, config: OutcomeConfig | None = None, **test):
    flow = [{"kind": "visit", "url": url}, *steps]
    return run_flow(parse_test({"name": "outcomes", "flow": flow, **test}), tmp_path, outcome_config=config)


def _fill(selector: str, value: str, expect: str | None = None) -> dict:
    step = {"kind": "fill", "selector": selector, "value": value}
    if expect:
        step["expect"] = expect
    return step


def _only(result) -> OutcomeResult:
    assert len(result.outcomes) == 1, result.outcomes
    return result.outcomes[0]


_DRUPAL_SUBMIT = {"kind": "submit", "selector": "#edit-submit"}
_CF7_SUBMIT = {"kind": "interact", "selector": "input.wpcf7-submit", "action": "click"}


class TestDrupal:
    def test_invalid_email_is_rejected_on_the_field(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/drupal",
            _fill("#edit-name", "Ada"), _fill("#edit-mail", "not-an-email", REJECTED), _DRUPAL_SUBMIT,
        ))
        assert (o.outcome, o.rule, o.attributed, o.verdict) == (REJECTED, "aria-invalid", True, VERDICT_PASS)
        assert o.submit_index == 3 and o.screenshot_path is None

    def test_valid_email_redirects_and_is_accepted(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/drupal",
            _fill("#edit-name", "Ada"), _fill("#edit-mail", "user+tag@example.com", ACCEPTED), _DRUPAL_SUBMIT,
        ))
        assert (o.outcome, o.rule, o.verdict) == (ACCEPTED, "url-changed", VERDICT_PASS)

    def test_accepting_invalid_input_is_a_finding(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/drupal",
            _fill("#edit-name", "Ada"), _fill("#edit-mail", "a@b", REJECTED), _DRUPAL_SUBMIT,
        ))
        assert (o.outcome, o.verdict) == (ACCEPTED, VERDICT_ACCEPTED_INVALID)
        assert o.screenshot_path and Path(o.screenshot_path).exists()

    def test_rejecting_valid_input_is_a_finding(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/drupal",
            _fill("#edit-mail", "user@example.com"), _fill("#edit-name", "   ", ACCEPTED), _DRUPAL_SUBMIT,
        ))
        assert (o.outcome, o.rule, o.verdict) == (REJECTED, "aria-invalid", VERDICT_REJECTED_VALID)

    def test_another_fields_rejection_is_not_blamed_on_this_one(
        self, tmp_path: Path, fixture_http_url: str
    ) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/drupal",
            _fill("#edit-mail", "user@example.com", ACCEPTED), _DRUPAL_SUBMIT,
        ))
        assert (o.outcome, o.attributed) == (REJECTED, False)
        assert (o.verdict, o.reason) == (VERDICT_UNDETERMINED, REASON_OTHER_FIELD)

    def test_a_crash_is_an_error(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/drupal?crash=1",
            _fill("#edit-name", "Ada"), _fill("#edit-mail", "x@example.com", ACCEPTED), _DRUPAL_SUBMIT,
        ))
        assert (o.outcome, o.rule, o.verdict) == (OUTCOME_ERROR, "5xx", VERDICT_ERROR)

    def test_one_outcome_per_viewport(self, tmp_path: Path, fixture_http_url: str) -> None:
        result = _run(
            tmp_path, f"{fixture_http_url}/outcome/drupal",
            _fill("#edit-name", "Ada"), _fill("#edit-mail", "nope", REJECTED), _DRUPAL_SUBMIT,
            viewports=[{"name": "desktop", "width": 1280, "height": 800},
                       {"name": "phone", "width": 390, "height": 844}],
        )
        assert [(o.viewport, o.verdict) for o in result.outcomes] == [
            ("desktop", VERDICT_PASS), ("phone", VERDICT_PASS),
        ]


class TestContactForm7:
    def test_invalid_email_is_rejected_on_the_field(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/cf7",
            _fill('input[name="your-email"]', "not-an-email", REJECTED), _CF7_SUBMIT,
        ))
        assert (o.outcome, o.rule, o.attributed, o.verdict) == (REJECTED, "aria-invalid", True, VERDICT_PASS)

    def test_sent_is_accepted(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/cf7",
            _fill('input[name="your-email"]', "user+tag@example.com", ACCEPTED), _CF7_SUBMIT,
        ))
        assert (o.outcome, o.rule, o.verdict) == (ACCEPTED, "cf7-sent", VERDICT_PASS)

    def test_spam_is_never_a_rejection(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/cf7?spam=1",
            _fill('input[name="your-email"]', "user@example.com", ACCEPTED), _CF7_SUBMIT,
        ))
        assert (o.outcome, o.verdict, o.reason) == (OUTCOME_UNDETERMINED, VERDICT_UNDETERMINED, REASON_SPAM)


class TestOtherPages:
    def test_native_validation_blocks_and_rejects(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/native",
            _fill("#email", "not-an-email", REJECTED), {"kind": "submit", "selector": "#go"},
        ))
        assert (o.outcome, o.rule, o.verdict) == (REJECTED, "native-invalid", VERDICT_PASS)

    def test_a_truncated_value_is_held_back(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/native",
            _fill("#code", "abcdefg", REJECTED), {"kind": "submit", "selector": "#go"},
        ))
        assert o.browser_value == "abcde"
        assert (o.outcome, o.verdict, o.reason) == (ACCEPTED, VERDICT_UNDETERMINED, REASON_VALUE_TRUNCATED)

    def test_whitespace_emptied_by_an_email_field_is_held_back(
        self, tmp_path: Path, fixture_http_url: str
    ) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/native",
            _fill("#email", "   ", REJECTED), {"kind": "submit", "selector": "#go"},
        ))
        assert o.browser_value == ""
        assert (o.verdict, o.reason) == (VERDICT_UNDETERMINED, REASON_VALUE_CHANGED)

    def test_an_unknown_page_is_undetermined(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/plain",
            _fill("#email", "user@example.com", ACCEPTED), {"kind": "submit", "selector": "#go"},
        ))
        assert (o.outcome, o.reason) == (OUTCOME_UNDETERMINED, REASON_NO_SIGNAL)
        assert o.screenshot_path and Path(o.screenshot_path).exists()

    def test_the_project_success_text_decides(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/plain",
            _fill("#email", "user@example.com", ACCEPTED), {"kind": "submit", "selector": "#go"},
            config=OutcomeConfig(success_text="Thanks, we got it."),
        ))
        assert (o.outcome, o.rule, o.verdict) == (ACCEPTED, "success-text", VERDICT_PASS)

    def test_the_project_success_selector_decides(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/plain",
            _fill("#email", "user@example.com", ACCEPTED), {"kind": "submit", "selector": "#go"},
            config=OutcomeConfig(success_selector=".notice"),
        ))
        assert (o.outcome, o.rule) == (ACCEPTED, "success-selector")

    def test_a_captcha_rejection_is_undetermined(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/captcha",
            _fill("#email", "user@example.com", ACCEPTED), {"kind": "submit", "selector": "#go"},
        ))
        assert (o.outcome, o.rule, o.reason) == (OUTCOME_UNDETERMINED, "role-alert", REASON_CAPTCHA)

    def test_fills_without_expectations_record_no_outcome(
        self, tmp_path: Path, fixture_http_url: str
    ) -> None:
        result = _run(
            tmp_path, f"{fixture_http_url}/outcome/plain",
            _fill("#email", "user@example.com"), {"kind": "submit", "selector": "#go"},
            {"kind": "capture", "name": "after"},
        )
        assert result.outcomes == []


_STRICT_SUBMIT = {"kind": "submit", "selector": "#go"}


class TestNovalidate:
    """The strict page leaves the browser's validation on and checks again on the server."""

    def test_without_it_the_browser_rejects(self, tmp_path: Path, fixture_http_url: str) -> None:
        result = _run(
            tmp_path, f"{fixture_http_url}/outcome/strict",
            _fill("#mail", "not-an-email", REJECTED), _STRICT_SUBMIT,
        )
        assert (_only(result).rule, result.novalidate) == ("native-invalid", False)

    def test_with_it_the_server_rejects(self, tmp_path: Path, fixture_http_url: str) -> None:
        result = _run(
            tmp_path, f"{fixture_http_url}/outcome/strict",
            _fill("#mail", "not-an-email", REJECTED), _STRICT_SUBMIT, novalidate=True,
        )
        o = _only(result)
        assert (o.outcome, o.rule, o.verdict, result.novalidate) == (REJECTED, "aria-invalid", VERDICT_PASS, True)

    def test_an_interact_click_is_covered(self, tmp_path: Path, fixture_http_url: str) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/strict",
            _fill("#mail", "not-an-email", REJECTED),
            {"kind": "interact", "selector": "#go", "action": "click"}, novalidate=True,
        ))
        assert (o.rule, o.verdict) == ("aria-invalid", VERDICT_PASS)

    def test_maxlength_is_dropped_so_the_server_sees_the_whole_value(
        self, tmp_path: Path, fixture_http_url: str
    ) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/strict",
            _fill("#mail", "user@example.com"), _fill("#code", "abcdefg", REJECTED), _STRICT_SUBMIT,
            novalidate=True,
        ))
        assert (o.browser_value, o.reason) == (None, None)
        assert (o.rule, o.verdict) == ("aria-invalid", VERDICT_PASS)

    def test_a_server_that_takes_invalid_input_is_a_finding(
        self, tmp_path: Path, fixture_http_url: str
    ) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/native",
            _fill("#email", "not-an-email", REJECTED), {"kind": "submit", "selector": "#go"},
            novalidate=True,
        ))
        assert (o.outcome, o.rule, o.verdict) == (ACCEPTED, "url-changed", VERDICT_ACCEPTED_INVALID)

    def test_a_form_shown_again_empty_after_success_is_not_a_rejection(
        self, tmp_path: Path, fixture_http_url: str
    ) -> None:
        o = _only(_run(
            tmp_path, f"{fixture_http_url}/outcome/strict",
            _fill("#mail", "user+tag@example.com", ACCEPTED), _STRICT_SUBMIT,
        ))
        assert (o.outcome, o.rule, o.verdict) == (ACCEPTED, "url-changed", VERDICT_PASS)
