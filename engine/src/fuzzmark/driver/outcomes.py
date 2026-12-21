"""Judge what a form did with a fuzzed value: the ordered outcome rule.

Spec §11, item 10, step 4. After the submit settles, the first rule that
matches decides the outcome:

1. A 5xx response to the submit, or a CMS error screen: `error`.
2. A success signal (the project's success selector or text, or a built-in
   success row): `accepted`.
3. The fuzzed field shows an invalid signal: `rejected`, attributed to it.
4. A form-level error region appears: `rejected`, not attributed.
5. The URL changed or the form is gone: `accepted`.
6. Otherwise: `undetermined`.

Only signals that appeared after the submit count: the runner snapshots the
page just before the click and again after, and every rule compares the two.
Spam protection, rate limits, CAPTCHAs, and a site's refusal of a repeated
submit never produce a rejection: when one was met, a rule-4 rejection
becomes `undetermined` with that reason.

The signal tables are maintained like the crawl exclude list in
`scanner/exclude.py`: each row is named and described, and each must have a
positive test case. Add rows only from markup verified on the CMS or plugin
it names.

Browser-free: the snapshot is a JavaScript string the runner evaluates, and
`judge` and `compare` are pure functions over its results.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Optional

from .unique import strip_marks
from .models import (
    ACCEPTED,
    OUTCOME_ERROR,
    OUTCOME_UNDETERMINED,
    REJECTED,
    VERDICT_ACCEPTED_INVALID,
    VERDICT_ERROR,
    VERDICT_PASS,
    VERDICT_REJECTED_VALID,
    VERDICT_UNDETERMINED,
)


REASON_NO_SIGNAL = "no-signal"
REASON_CAPTCHA = "captcha"
REASON_SPAM = "spam-protection"
REASON_SEND_FAILED = "send-failed"
REASON_NO_SUBMIT = "no-submit"
REASON_SEVERAL = "several-expectations"
REASON_VALUE_TRUNCATED = "value-truncated"
REASON_VALUE_CHANGED = "value-changed"
REASON_OTHER_FIELD = "other-field-rejected"
REASON_UNREADABLE = "page-unreadable"
REASON_VENDOR_BLOCKED = "vendor-blocked"
REASON_RATE_LIMITED = "rate-limited"
REASON_SPAM_LIMIT = "spam-limit"
REASON_DUPLICATE = "duplicate"
REASON_CONTROL_REJECTED = "control-rejected"

RULE_SERVER_ERROR = "5xx"
RULE_SUCCESS_SELECTOR = "success-selector"
RULE_SUCCESS_TEXT = "success-text"
RULE_NATIVE_INVALID = "native-invalid"
RULE_ARIA_INVALID = "aria-invalid"
RULE_SCRIPTED_INVALID = "scripted-invalid"
RULE_DESCRIBED_ERROR = "described-error"
RULE_URL_CHANGED = "url-changed"
RULE_FORM_GONE = "form-gone"

_EVIDENCE_MAX = 160


@dataclass(frozen=True)
class SignalRule:
    """A named page signal: a CSS `selector`, a `text` substring, or a regex `pattern`."""

    name: str
    description: str
    selector: Optional[str] = None
    text: Optional[str] = None
    pattern: Optional[str] = None


ERROR_SCREEN_RULES: tuple[SignalRule, ...] = (
    SignalRule(
        name="drupal-fatal",
        description="Drupal's page for an uncaught exception (FinalExceptionSubscriber)",
        text="The website encountered an unexpected error.",
    ),
    SignalRule(
        name="wordpress-fatal",
        description="WordPress's fatal-error handler page",
        text="There has been a critical error on this website",
    ),
    SignalRule(
        name="php-fatal",
        description="A PHP fatal or parse error printed into the page (display_errors on)",
        pattern=r"\b(?:Fatal|Parse) error:\s.+\.php",
    ),
)


SUCCESS_RULES: tuple[SignalRule, ...] = (
    SignalRule(
        name="cf7-sent",
        description="Contact Form 7 sets its form's data-status to sent after a sent message",
        selector='form.wpcf7-form[data-status="sent"]',
    ),
)


FIELD_WRAPPER_RULES: tuple[SignalRule, ...] = (
    SignalRule(
        name="drupal-form-item",
        description="Drupal's form element wrapper (inline errors render inside it)",
        selector=".form-item",
    ),
    SignalRule(
        name="gravity-forms-field",
        description="Gravity Forms field wrapper (validation message renders inside it)",
        selector=".gfield",
    ),
    SignalRule(
        name="cf7-control-wrap",
        description="Contact Form 7 control wrapper (.wpcf7-not-valid-tip renders inside it)",
        selector=".wpcf7-form-control-wrap",
    ),
)


FORM_ERROR_RULES: tuple[SignalRule, ...] = (
    SignalRule(
        name="drupal-messages-error",
        description="Drupal's error message list",
        selector=".messages--error",
    ),
    SignalRule(
        name="cf7-invalid",
        description="Contact Form 7 response output while its form is invalid or unaccepted",
        selector=(
            'form.wpcf7-form[data-status="invalid"] .wpcf7-response-output, '
            'form.wpcf7-form[data-status="unaccepted"] .wpcf7-response-output'
        ),
    ),
    SignalRule(
        name="gravity-forms-validation",
        description="Gravity Forms validation summary above the form",
        selector=".gform_validation_errors",
    ),
    SignalRule(
        name="role-alert",
        description='Any element with role="alert"',
        selector='[role="alert"]',
    ),
    SignalRule(
        name="wordpress-die-message",
        description=(
            "WordPress's wp_die page (body#error-page), which wp-comments-post.php "
            "shows with the reason when it refuses a comment"
        ),
        selector="body#error-page .wp-die-message",
    ),
)


CAPTCHA_RULES: tuple[SignalRule, ...] = (
    SignalRule(
        name="recaptcha",
        description="Google reCAPTCHA widget, challenge frame, or v3 badge",
        selector='iframe[src*="/recaptcha/"], .g-recaptcha, .grecaptcha-badge',
    ),
    SignalRule(
        name="hcaptcha",
        description="hCaptcha widget or frame",
        selector='iframe[src*="hcaptcha.com"], .h-captcha',
    ),
    SignalRule(
        name="turnstile",
        description="Cloudflare Turnstile widget or frame",
        selector='iframe[src*="challenges.cloudflare.com"], .cf-turnstile',
    ),
    SignalRule(
        name="friendly-captcha",
        description="Friendly Captcha widget",
        selector=".frc-captcha",
    ),
    SignalRule(
        name="drupal-captcha",
        description="Drupal CAPTCHA module element",
        selector=".captcha",
    ),
)


RATE_LIMIT_RULES: tuple[SignalRule, ...] = (
    SignalRule(
        name="drupal-contact-flood",
        description=(
            "Drupal core contact form flood control: more sent messages than "
            "contact.settings flood.limit within flood.interval (5 an hour by default)"
        ),
        pattern=r"You cannot send more than \d+ messages? in [^.]+\. Try again later\.",
    ),
    SignalRule(
        name="wordpress-comment-flood",
        description=(
            "WordPress comment flood control (wp_check_comment_flood): a second "
            "comment from the same address within 15 seconds, answered with a 429"
        ),
        pattern=r"You are posting comments too quickly\. Slow down\.",
    ),
)


DUPLICATE_RULES: tuple[SignalRule, ...] = (
    SignalRule(
        name="wordpress-duplicate-comment",
        description=(
            "WordPress refuses a comment with the same text and author or email "
            "as one already on the post (wp_allow_comment), answered with a 409"
        ),
        pattern=r"Duplicate comment detected; it looks as though you.ve already said that!",
    ),
)


CF7_SPAM_STATUSES = frozenset({"spam"})
CF7_FAILED_STATUSES = frozenset({"failed", "aborted"})


ALL_RULES: tuple[SignalRule, ...] = (
    ERROR_SCREEN_RULES
    + SUCCESS_RULES
    + FIELD_WRAPPER_RULES
    + FORM_ERROR_RULES
    + CAPTCHA_RULES
    + RATE_LIMIT_RULES
    + DUPLICATE_RULES
)


@dataclass(frozen=True)
class OutcomeConfig:
    """The project's own success signals for rule 2."""

    success_selector: Optional[str] = None
    success_text: Optional[str] = None

    @classmethod
    def for_project(cls, project) -> "OutcomeConfig":
        return cls(
            success_selector=getattr(project, "success_selector", None),
            success_text=getattr(project, "success_text", None),
        )


@dataclass(frozen=True)
class Judgement:
    """The outcome rule's answer for one submit."""

    outcome: str
    rule: Optional[str] = None
    evidence: Optional[str] = None
    attributed: bool = False
    reason: Optional[str] = None


def snapshot_arg(selector: str, config: OutcomeConfig, *, before: bool) -> dict:
    """The argument `SNAPSHOT_JS` takes for the field at `selector`."""
    return {
        "selector": selector,
        "before": before,
        "successSelector": config.success_selector,
        "successText": config.success_text,
        "successRules": [[r.name, r.selector] for r in SUCCESS_RULES],
        "errorScreens": [[r.name, r.text, r.pattern] for r in ERROR_SCREEN_RULES],
        "wrappers": [[r.name, r.selector] for r in FIELD_WRAPPER_RULES],
        "formErrors": [[r.name, r.selector] for r in FORM_ERROR_RULES],
        "captchas": [[r.name, r.selector] for r in CAPTCHA_RULES],
        "rateLimits": rate_limit_arg(),
        "duplicates": [[r.name, r.pattern] for r in DUPLICATE_RULES],
    }


def rate_limit_arg() -> list[list[str]]:
    """The argument `RATE_LIMIT_JS` takes, and the snapshot's rate-limit rows."""
    return [[r.name, r.pattern] for r in RATE_LIMIT_RULES]


RATE_LIMIT_JS = r"""(rules) => {
  const body = document.body ? (document.body.innerText || '') : '';
  for (const [name, pattern] of rules) {
    const m = new RegExp(pattern).exec(body);
    if (m) return [name, m[0].length > 200 ? m[0].slice(0, 197) + '...' : m[0]];
  }
  return null;
}"""


SNAPSHOT_JS = r"""(arg) => {
  if (arg.before) {
    if (!window.__fuzzmarkInvalidHooked) {
      window.__fuzzmarkInvalidHooked = true;
      document.addEventListener('invalid', (e) => window.__fuzzmarkInvalid.push(e.target), true);
    }
    window.__fuzzmarkInvalid = [];
  }
  const invalidHits = window.__fuzzmarkInvalid || [];
  const visible = (el) => {
    if (!el || !el.isConnected) return false;
    if (el.checkVisibility) return el.checkVisibility({checkOpacity: true, checkVisibilityCSS: true});
    return !!(el.offsetWidth || el.offsetHeight || el.getClientRects().length);
  };
  const clip = (t) => (t.length > 200 ? t.slice(0, 197) + '...' : t);
  const lines = (el) => (visible(el)
    ? (el.innerText || '').split('\n').map((s) => clip(s.trim())).filter(Boolean)
    : []);
  const query = (sel) => { try { return Array.from(document.querySelectorAll(sel)); } catch (e) { return []; } };
  const wrapperSel = arg.wrappers.map((w) => w[1]).join(', ');

  const fieldState = (el) => {
    const out = {
      ariaInvalid: el.getAttribute('aria-invalid') === 'true',
      invalid: typeof el.matches === 'function' && 'validity' in el && el.matches(':invalid'),
      invalidEvent: invalidHits.includes(el),
      described: [],
      wrapper: null,
      wrapperLines: [],
    };
    for (const attr of ['aria-describedby', 'aria-errormessage']) {
      for (const id of (el.getAttribute(attr) || '').split(/\s+/).filter(Boolean)) {
        out.described.push(...lines(document.getElementById(id)));
      }
    }
    const wrap = wrapperSel ? el.closest(wrapperSel) : null;
    if (wrap) {
      const hit = arg.wrappers.find((w) => wrap.matches(w[1]));
      out.wrapper = hit ? hit[0] : null;
      out.wrapperLines = lines(wrap);
    }
    return out;
  };

  let field = null;
  try { field = document.querySelector(arg.selector); } catch (e) { field = null; }
  const form = field ? (field.form || field.closest('form')) : null;
  const target = form || field;

  if (arg.before) {
    document.querySelectorAll('[data-fuzzmark-submit]').forEach((el) => el.removeAttribute('data-fuzzmark-submit'));
    if (target) target.setAttribute('data-fuzzmark-submit', '1');
  }
  const marked = !!document.querySelector('[data-fuzzmark-submit]');

  const others = [];
  const scope = form ? Array.from(form.elements) : [];
  scope.forEach((el, i) => {
    if (el === field || !['INPUT', 'SELECT', 'TEXTAREA'].includes(el.tagName)) return;
    if (['hidden', 'submit', 'button', 'image', 'reset'].includes(el.type)) return;
    const key = el.name || el.id || ('#' + i);
    others.push([key, fieldState(el)]);
  });

  const body = document.body ? (document.body.innerText || '') : '';
  const errorScreens = [];
  for (const [name, text, pattern] of arg.errorScreens) {
    if (text && body.includes(text)) errorScreens.push([name, text]);
    if (pattern) {
      const m = new RegExp(pattern).exec(body);
      if (m) errorScreens.push([name, clip(m[0])]);
    }
  }

  const success = [];
  if (arg.successSelector && query(arg.successSelector).some(visible)) success.push(['success-selector', arg.successSelector]);
  if (arg.successText && body.includes(arg.successText)) success.push(['success-text', arg.successText]);
  for (const [name, sel] of arg.successRules) {
    if (query(sel).length) success.push([name, sel]);
  }

  const formErrors = [];
  for (const [name, sel] of arg.formErrors) {
    for (const el of query(sel)) {
      const text = lines(el).join(' ');
      if (text) formErrors.push([name, clip(text)]);
    }
  }

  const captchas = arg.captchas.filter(([, sel]) => query(sel).length).map(([name]) => name);
  const rateLimits = [];
  for (const [name, pattern] of arg.rateLimits || []) {
    const m = new RegExp(pattern).exec(body);
    if (m) rateLimits.push([name, clip(m[0])]);
  }
  const duplicates = [];
  for (const [name, pattern] of arg.duplicates || []) {
    const m = new RegExp(pattern).exec(body);
    if (m) duplicates.push([name, clip(m[0])]);
  }
  const cf7 = document.querySelector('form.wpcf7-form[data-status]');

  return {
    url: location.href.split('#')[0],
    field: field ? fieldState(field) : null,
    others,
    marked,
    errorScreens,
    success,
    formErrors,
    captchas,
    rateLimits,
    duplicates,
    cf7Status: cf7 ? cf7.getAttribute('data-status') : null,
  };
}"""


DOM_QUIET_JS = r"""([quietMs, capMs]) => new Promise((resolve) => {
  let timer = null;
  let cap = null;
  const obs = new MutationObserver(() => { clearTimeout(timer); timer = setTimeout(done, quietMs); });
  function done() { obs.disconnect(); clearTimeout(timer); clearTimeout(cap); resolve(true); }
  obs.observe(document, {subtree: true, childList: true, attributes: true, characterData: true});
  timer = setTimeout(done, quietMs);
  cap = setTimeout(done, capMs);
})"""


def _clip(text: str) -> str:
    text = strip_marks(text)
    return text if len(text) <= _EVIDENCE_MAX else text[: _EVIDENCE_MAX - 3] + "..."


def _new_pairs(before: list, after: list) -> list:
    seen = {tuple(p) for p in before}
    return [p for p in after if tuple(p) not in seen]


def _new_lines(before: list[str], after: list[str]) -> list[str]:
    seen = set(before)
    return [line for line in after if line not in seen]


def _field_signal(
    before: Optional[dict], after: Optional[dict], *, same_document: bool
) -> Optional[tuple[str, str]]:
    """The first invalid signal on a field that appeared after the submit.

    `:invalid` counts only on the page the submit started from: after a page
    load it reflects the fresh field's constraints (an empty required field
    on a form shown again after success), not anything the site said.
    """
    if after is None:
        return None
    before = before or {}
    if after.get("invalidEvent"):
        return RULE_NATIVE_INVALID, "the browser blocked the submit on this field"
    if after.get("ariaInvalid") and not before.get("ariaInvalid"):
        return RULE_ARIA_INVALID, 'aria-invalid="true"'
    if same_document and after.get("invalid") and not before.get("invalid"):
        return RULE_SCRIPTED_INVALID, ":invalid"
    described = _new_lines(before.get("described") or [], after.get("described") or [])
    if described:
        return RULE_DESCRIBED_ERROR, described[0]
    wrapper = _new_lines(before.get("wrapperLines") or [], after.get("wrapperLines") or [])
    if wrapper and after.get("wrapper"):
        return str(after["wrapper"]), wrapper[0]
    return None


def _other_field_signals(before: dict, after: dict) -> list[tuple[str, str, str]]:
    """The other fields in the form with a new invalid signal: key, rule, and text."""
    prior = {key: state for key, state in before.get("others") or []}
    same = bool(after.get("marked"))
    out = []
    for key, state in after.get("others") or []:
        signal = _field_signal(prior.get(key), state, same_document=same)
        if signal is not None:
            out.append((key, *signal))
    return out


def other_field_rejected(before: dict, after: dict) -> Optional[str]:
    """The key of another field in the form that shows a new invalid signal, if any."""
    hits = _other_field_signals(before, after)
    return hits[0][0] if hits else None


def judge(
    before: dict,
    after: dict,
    *,
    server_error: Optional[tuple[int, str]] = None,
    spam: bool = False,
) -> Judgement:
    """Apply the ordered outcome rule to the snapshots around one submit.

    `server_error` is the submit's 5xx response, if it got one. `spam` is
    True when the honeypot retry did not get through.
    """
    if server_error is not None:
        status, url = server_error
        return Judgement(OUTCOME_ERROR, RULE_SERVER_ERROR, _clip(f"{status} from {url}"))
    screens = _new_pairs(before.get("errorScreens") or [], after.get("errorScreens") or [])
    if screens:
        return Judgement(OUTCOME_ERROR, screens[0][0], _clip(str(screens[0][1])))

    success = _new_pairs(before.get("success") or [], after.get("success") or [])
    if success:
        return Judgement(ACCEPTED, success[0][0], _clip(str(success[0][1])))

    signal = _field_signal(
        before.get("field"), after.get("field"), same_document=bool(after.get("marked"))
    )
    if signal is not None:
        return Judgement(REJECTED, signal[0], _clip(signal[1]), attributed=True)

    blocked = _blocked_reason(before, after, spam)
    form_errors = _new_pairs(before.get("formErrors") or [], after.get("formErrors") or [])
    if form_errors:
        rule, text = form_errors[0]
        if blocked is not None:
            return Judgement(OUTCOME_UNDETERMINED, rule, _clip(str(text)), reason=blocked)
        return Judgement(REJECTED, rule, _clip(str(text)))

    if after.get("url") != before.get("url"):
        return Judgement(ACCEPTED, RULE_URL_CHANGED, _clip(str(after.get("url"))))
    if not after.get("marked") and after.get("field") is None:
        return Judgement(ACCEPTED, RULE_FORM_GONE, "the form is no longer on the page")

    reason = blocked
    if reason is None and after.get("cf7Status") in CF7_FAILED_STATUSES:
        reason = REASON_SEND_FAILED
    return Judgement(OUTCOME_UNDETERMINED, reason=reason or REASON_NO_SIGNAL)


def judge_control(
    before: dict,
    after: dict,
    *,
    server_error: Optional[tuple[int, str]] = None,
    spam: bool = False,
) -> Judgement:
    """Judge a submit of known-good values, where no one field is being fuzzed.

    The snapshots are anchored on the submit control, so every field of its
    form counts: the rule is `judge`'s, except that an invalid signal on any
    field is a rejection, and the evidence names that field. `:invalid` alone
    is not: a form that resets itself after a successful send leaves its
    required fields empty, and so invalid.
    """
    if server_error is None and before.get("field") is None:
        return Judgement(OUTCOME_UNDETERMINED, reason=REASON_UNREADABLE)
    judgement = judge(before, after, server_error=server_error, spam=spam)
    if judgement.outcome != REJECTED and judgement.reason != REASON_NO_SIGNAL:
        return judgement
    hits = [h for h in _other_field_signals(before, after) if h[1] != RULE_SCRIPTED_INVALID]
    if not hits:
        return judgement
    key, rule, text = hits[0]
    return Judgement(REJECTED, rule, _clip(f"{key}: {text}"), attributed=True)


def _blocked_reason(before: dict, after: dict, spam: bool) -> Optional[str]:
    if _new_pairs(before.get("rateLimits") or [], after.get("rateLimits") or []):
        return REASON_RATE_LIMITED
    if _new_pairs(before.get("duplicates") or [], after.get("duplicates") or []):
        return REASON_DUPLICATE
    if (before.get("captchas") or after.get("captchas")):
        return REASON_CAPTCHA
    if spam or after.get("cf7Status") in CF7_SPAM_STATUSES:
        return REASON_SPAM
    return None


def value_change(wanted: str, held: Optional[str]) -> Optional[str]:
    """Why the browser's copy of a filled value can't stand for it, or None.

    `value-truncated` when the browser cut characters off the end (a
    `maxlength`), `value-changed` when it emptied a non-empty value (an email
    or URL field strips a whitespace-only value). A rewrite that keeps the
    value's meaning, such as a punycode domain or trimmed spaces around text,
    is still judged.
    """
    if held is None or held == wanted:
        return None
    if wanted and not held:
        return REASON_VALUE_CHANGED
    if wanted.startswith(held) and wanted[len(held):].strip():
        return REASON_VALUE_TRUNCATED
    return None


def compare(
    expected: str,
    judgement: Judgement,
    *,
    held_back: Optional[str] = None,
    other_field: Optional[str] = None,
) -> tuple[str, Optional[str]]:
    """The verdict for an outcome against its expectation, and why when undetermined.

    The comparison is held back when the browser changed the value (the
    reason from `value_change`), or when an unattributed rejection came with
    another field's invalid signal.
    """
    if judgement.outcome == OUTCOME_ERROR:
        return VERDICT_ERROR, None
    if judgement.outcome == OUTCOME_UNDETERMINED:
        return VERDICT_UNDETERMINED, judgement.reason
    if held_back:
        return VERDICT_UNDETERMINED, held_back
    if judgement.outcome == REJECTED and not judgement.attributed and other_field:
        return VERDICT_UNDETERMINED, REASON_OTHER_FIELD
    if judgement.outcome == expected:
        return VERDICT_PASS, None
    if judgement.outcome == ACCEPTED:
        return VERDICT_ACCEPTED_INVALID, None
    return VERDICT_REJECTED_VALID, None
