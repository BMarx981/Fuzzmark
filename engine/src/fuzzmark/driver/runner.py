"""Execute a `Test` flow in a real Playwright session.

One browser launch per run. If the test declares viewports, the flow runs once
per viewport in its own context; otherwise it runs once at the runner's default
viewport (legacy single-viewport behavior). Screenshots from `capture` steps
land at `<out>/<viewport>/<step>.png` when viewports are configured, or flat
`<out>/<step>.png` when not.

Rate limits are remembered across contexts, since a fresh context does not
reset them: Drupal Honeypot counts failures per account or anonymous IP.

A test with `variants` runs the flow as written first (the control), then once
per variant, each at every viewport in its own context. A variant's
screenshots land under `@<variant>/` in the viewport's directory.
"""

from __future__ import annotations

import threading
import time
from dataclasses import asdict, dataclass, replace
from pathlib import Path
from typing import Callable, Optional
from urllib.parse import urlsplit

from ..capture import ConsoleMessage, FailedRequest
from ..compare import MaskRegion
from ..jobs import JobCancelled
from ..project.vendors import vendor_url_pattern
from .flow import resolve_variant
from .guard import Guard, GuardRefused
from .payloads import fill_value, has_placeholder, payload_token
from .unique import MARK_BOXES_JS, new_mark, strip_marks, with_mark
from .oracles import (
    BINDING_NAME,
    MARKUP_INJECTED,
    MARKUP_PROBE_JS,
    SCRIPT_EXECUTED,
    SQL_ERROR,
    SQL_PROBE_JS,
    TokenSource,
    clip,
    dialog_arguments,
    is_token,
    new_sql_errors,
    page_url,
    sql_probe_arg,
    token_sources,
)
from .outcomes import (
    DOM_QUIET_JS,
    RATE_LIMIT_JS,
    REASON_CONTROL_REJECTED,
    REASON_NO_SUBMIT,
    REASON_OTHER_FIELD,
    REASON_RATE_LIMITED,
    REASON_SEVERAL,
    REASON_SPAM_LIMIT,
    REASON_UNREADABLE,
    REASON_VENDOR_BLOCKED,
    SNAPSHOT_JS,
    Judgement,
    OutcomeConfig,
    compare,
    judge,
    judge_control,
    other_field_rejected,
    rate_limit_arg,
    snapshot_arg,
    value_change,
)
from .models import (
    ACCEPTED,
    ASSERTION_FAILED,
    ASSERTION_PASS,
    CAPTURE,
    CHECK_ELEMENT_HIDDEN,
    CHECK_ELEMENT_VISIBLE,
    CHECK_FIELD_INVALID,
    CHECK_NO_CONSOLE_ERRORS,
    CHECK_RESPONSE_STATUS,
    CHECK_TEXT_VISIBLE,
    CHECK_URL,
    CLICK,
    DEFAULT_EXPECT_TIMEOUT_S,
    DEFAULT_VARIANT,
    EXPECT,
    FILL,
    HONEYPOT,
    INTERACT,
    OUTCOME_ERROR,
    OUTCOME_UNDETERMINED,
    REJECTED,
    OPTION_NOT_OFFERED,
    RADIO_NOT_IN_GROUP,
    SELECT_OPTION,
    SKIP,
    SPAM_OVER_CAP,
    SPAM_PASSED_ON_RETRY,
    SPAM_RATE_LIMITED,
    SPAM_REJECTED_AGAIN,
    SPAM_WAITED_AHEAD,
    SCROLL,
    SUBMIT,
    VISIT,
    WAIT,
    AssertionResult,
    BlockedRequest,
    SandboxRequest,
    CaptureArtifact,
    FlowStep,
    OutcomeResult,
    RunResult,
    VERDICT_ERROR,
    VARIANT_RAN,
    VARIANT_SKIPPED,
    VARIANT_STOPPED,
    VERDICT_PASS,
    VERDICT_UNDETERMINED,
    FillOverride,
    DialogRecord,
    PayloadToken,
    SecurityFinding,
    SkippedRun,
    SKIP_CONTROL_STOPPED,
    StopRecord,
    SpamCheck,
    Test,
    Variant,
    VariantConsoleMessage,
    VariantFailedRequest,
    VariantRun,
    Viewport,
)


_CONSOLE_LEVELS_TRACKED = {"error", "warning"}

_ACTION_REQUEST_TYPES = {"fetch", "xhr"}
_ACTION_REQUEST_TIMEOUT_MS = 10000
_ACTION_QUIET_MS = 150
_ACTION_POLL_MS = 50
_SCROLL_MAX_ROUNDS = 10
_SCROLL_MAX_S = 15.0
_PAGE_HEIGHT_JS = (
    "() => Math.max(document.documentElement.scrollHeight,"
    " document.body ? document.body.scrollHeight : 0)"
)
_SCROLL_TO_END_JS = "() => window.scrollTo(0, document.documentElement.scrollHeight)"

_SPAM_RETRY_MAX_S = 60

_EXPECT_POLL_MS = 100
_EXPECT_MAX_PROBED = 20
_EXPECT_ACTUAL_MAX = 160

_OUTCOME_QUIET_MS = 300
_OUTCOME_QUIET_CAP_MS = 3000
_OUTCOME_VALUE_MAX = 80
_OUTCOMES_SUBDIR = "outcomes"

_FIELD_VALUE_JS = r"""(el) => ('value' in el ? String(el.value) : (el.textContent || ''))"""

_HONEYPOT_WAIT_JS = r"""() => {
  const text = document.body ? document.body.innerText : '';
  const m = /problem with your form submission\.\s*Please wait (\d+) seconds? and try again/i.exec(text);
  return m ? parseInt(m[1], 10) : null;
}"""


EventCallback = Callable[[dict], None]


def _emit(on_event: Optional[EventCallback], event: dict) -> None:
    """Push `event` to `on_event` if a callback was supplied."""
    if on_event is not None:
        on_event(event)


def _check_cancel(cancel: Optional[threading.Event]) -> None:
    """Raise `JobCancelled` if a cancel event was supplied and is set."""
    if cancel is not None and cancel.is_set():
        raise JobCancelled()


def _scroll_into_view(locator, *, timeout_ms: int) -> None:
    """Pull the element into the viewport before acting on it.

    Playwright's click/fill already auto-scroll, but doing it explicitly
    (a) makes the scroll visible to a human watching a headed run, and
    (b) surfaces "element not attached / not visible" errors up front
    rather than waiting the full action timeout.
    """
    from playwright.sync_api import (
        Error as PlaywrightError,
        TimeoutError as PlaywrightTimeoutError,
    )

    try:
        locator.scroll_into_view_if_needed(timeout=min(3000, timeout_ms))
    except (PlaywrightTimeoutError, PlaywrightError):
        pass


def _settle(page, *, timeout_ms: int) -> None:
    """Best-effort wait for the page to finish loading subresources.

    Used after navigation and before a screenshot so images/fonts/late
    content have a chance to render without ever hanging on the kind of
    always-pinging network traffic that breaks `networkidle`.
    """
    from playwright.sync_api import TimeoutError as PlaywrightTimeoutError

    try:
        page.wait_for_load_state("load", timeout=min(3000, timeout_ms))
    except PlaywrightTimeoutError:
        pass
    try:
        page.wait_for_load_state("networkidle", timeout=min(2000, timeout_ms))
    except PlaywrightTimeoutError:
        pass


class _ActionRequestTracker:
    """Tracks the fetch/XHR requests a page starts while an action window is open.

    Listeners stay attached for the page's lifetime, but only requests that
    begin between `open()` and `close()` are counted, so analytics beacons,
    chat widgets and long-polls already in flight before a click can never
    hold up the wait that follows it.
    """

    def __init__(self) -> None:
        self._open = False
        self._pending: set = set()

    def attach(self, page) -> None:
        page.on("request", self._on_request)
        page.on("requestfinished", self._on_done)
        page.on("requestfailed", self._on_done)

    def open(self) -> None:
        self._pending.clear()
        self._open = True

    def close(self) -> None:
        self._open = False
        self._pending.clear()

    @property
    def pending(self) -> int:
        return len(self._pending)

    def _on_request(self, request) -> None:
        if self._open and request.resource_type in _ACTION_REQUEST_TYPES:
            self._pending.add(request)

    def _on_done(self, request) -> None:
        self._pending.discard(request)


def _wait_for_action_requests(
    page,
    tracker: _ActionRequestTracker,
    *,
    timeout_ms: int,
    cancel: Optional[threading.Event] = None,
) -> None:
    """Wait for the fetch/XHR requests the last action started to finish.

    Returns once no tracked request has been in flight for `_ACTION_QUIET_MS`,
    which also gives follow-up requests chained off a response time to start
    and gives the page's response handler time to update the DOM. An action
    that starts nothing costs one quiet window. Bounded by
    `_ACTION_REQUEST_TIMEOUT_MS` (or `timeout_ms` if lower) and polled in short
    chunks so `cancel` interrupts it promptly.
    """
    from playwright.sync_api import Error as PlaywrightError

    budget_s = min(_ACTION_REQUEST_TIMEOUT_MS, timeout_ms) / 1000
    deadline = time.monotonic() + budget_s
    quiet_since = time.monotonic()
    try:
        while True:
            _check_cancel(cancel)
            now = time.monotonic()
            if tracker.pending:
                quiet_since = now
            elif now - quiet_since >= _ACTION_QUIET_MS / 1000:
                return
            if now >= deadline:
                return
            try:
                page.wait_for_timeout(_ACTION_POLL_MS)
            except PlaywrightError:
                return
    finally:
        tracker.close()


def _perform_action(
    page,
    tracker: Optional[_ActionRequestTracker],
    action: Callable[[], None],
    *,
    timeout_ms: int,
    cancel: Optional[threading.Event],
) -> None:
    """Run `action`, then wait for the background requests it started."""
    if tracker is None:
        action()
        return
    tracker.open()
    try:
        action()
    except BaseException:
        tracker.close()
        raise
    _wait_for_action_requests(page, tracker, timeout_ms=timeout_ms, cancel=cancel)


def _scroll_to_bottom(
    page,
    tracker: Optional[_ActionRequestTracker],
    *,
    timeout_ms: int,
    cancel: Optional[threading.Event],
) -> None:
    """Scroll to the end of the page until it stops growing.

    Each round scrolls to the bottom and waits for the requests the scroll
    started, so a list that loads more items as it comes into view has
    loaded them before the next round. Stops when the page height did not
    grow, after `_SCROLL_MAX_ROUNDS` rounds, or after `_SCROLL_MAX_S`.
    """
    deadline = time.monotonic() + _SCROLL_MAX_S
    height = page.evaluate(_PAGE_HEIGHT_JS)
    for _ in range(_SCROLL_MAX_ROUNDS):
        _check_cancel(cancel)
        _perform_action(
            page,
            tracker,
            lambda: page.evaluate(_SCROLL_TO_END_JS),
            timeout_ms=timeout_ms,
            cancel=cancel,
        )
        grown = page.evaluate(_PAGE_HEIGHT_JS)
        if grown <= height or time.monotonic() >= deadline:
            return
        height = grown


def _sleep_cancellable(
    page, seconds: float, cancel: Optional[threading.Event]
) -> None:
    """Pause for `seconds` in 250ms chunks, raising `JobCancelled` on cancel."""
    remaining_ms = int(round(seconds * 1000))
    while remaining_ms > 0:
        chunk = min(250, remaining_ms)
        page.wait_for_timeout(chunk)
        remaining_ms -= chunk
        _check_cancel(cancel)


class _RateLimits:
    """Rate limits met during one run, by the step index of the click that met them.

    Shared by every context of the run, since the site counts per account or
    visitor IP, not per browser context. `honeypot_s` is the longest limit
    Drupal Honeypot stated at each step; `spent` names the steps where every
    further submit would fail or raise the limit, with the reason.
    """

    def __init__(self) -> None:
        self.honeypot_s: dict[int, int] = {}
        self.spent: dict[int, str] = {}

    def note_honeypot(self, idx: int, seconds: int, cap: int) -> None:
        self.honeypot_s[idx] = max(seconds, self.honeypot_s.get(idx, 0))
        if seconds > cap:
            self.spent.setdefault(idx, REASON_SPAM_LIMIT)

    def note_rate_limited(self, idx: int) -> None:
        self.spent.setdefault(idx, REASON_RATE_LIMITED)

    def blocking(self) -> Optional[tuple[int, str]]:
        """The first spent step and its reason, or None when a new context may run."""
        if not self.spent:
            return None
        idx = min(self.spent)
        return idx, self.spent[idx]


def _wait_ahead(
    page,
    step: FlowStep,
    idx: int,
    state: "_ViewportState",
    limits: Optional[_RateLimits],
    *,
    viewport_tag: str | None,
    spam_checks: Optional[list[SpamCheck]],
    on_event: Optional[EventCallback],
    cancel: Optional[threading.Event],
) -> None:
    """Before a click, wait out the Honeypot limit an earlier context met at this step.

    Counts from the page's last navigation, which is no earlier than the
    form was built, so the wait is never too short. A click refused for
    being too soon would raise the limit for every later context.
    """
    limit = limits.honeypot_s.get(idx) if limits is not None else None
    if limit is None or limit > _SPAM_RETRY_MAX_S:
        return
    remaining = limit + 1 - (time.monotonic() - state.loaded_at)
    if remaining <= 0:
        return
    event = {
        "event": "spam_check",
        "index": idx,
        "selector": step.selector,
        "source": HONEYPOT,
        "wait_seconds": limit,
        "viewport": viewport_tag,
    }
    _emit(on_event, {**event, "outcome": "waiting_ahead"})
    _sleep_cancellable(page, remaining, cancel)
    if spam_checks is not None:
        spam_checks.append(
            SpamCheck(
                step_index=idx,
                selector=step.selector,
                source=HONEYPOT,
                wait_seconds=limit,
                outcome=SPAM_WAITED_AHEAD,
                viewport=viewport_tag,
            )
        )
    _emit(on_event, {**event, "outcome": SPAM_WAITED_AHEAD})


def _note_rate_limit(
    page,
    step: FlowStep,
    idx: int,
    limits: Optional[_RateLimits],
    *,
    viewport_tag: str | None,
    spam_checks: Optional[list[SpamCheck]],
    on_event: Optional[EventCallback],
) -> None:
    """After a click, record a flood-control refusal, so later contexts skip this submit."""
    from playwright.sync_api import Error as PlaywrightError

    try:
        hit = page.evaluate(RATE_LIMIT_JS, rate_limit_arg())
    except PlaywrightError:
        return
    if not hit:
        return
    if limits is not None:
        limits.note_rate_limited(idx)
    if spam_checks is not None:
        spam_checks.append(
            SpamCheck(
                step_index=idx,
                selector=step.selector,
                source=hit[0],
                wait_seconds=0,
                outcome=SPAM_RATE_LIMITED,
                viewport=viewport_tag,
            )
        )
    _emit(
        on_event,
        {
            "event": "spam_check",
            "index": idx,
            "selector": step.selector,
            "source": hit[0],
            "wait_seconds": 0,
            "outcome": SPAM_RATE_LIMITED,
            "evidence": hit[1],
            "viewport": viewport_tag,
        },
    )


def _honeypot_wait_seconds(page, *, timeout_ms: int) -> Optional[int]:
    """Return the delay in Drupal Honeypot's time-limit error, if the page shows one.

    Waits for any navigation the click started to finish loading first, since
    a Drupal form submit is a full page load and the error is on the new page.
    """
    from playwright.sync_api import (
        Error as PlaywrightError,
        TimeoutError as PlaywrightTimeoutError,
    )

    for _ in range(2):
        try:
            page.wait_for_load_state("load", timeout=min(3000, timeout_ms))
        except PlaywrightTimeoutError:
            pass
        try:
            return page.evaluate(_HONEYPOT_WAIT_JS)
        except PlaywrightError:
            continue
    return None


def _honor_spam_wait(
    page,
    step: FlowStep,
    idx: int,
    redo: Callable[[], None],
    *,
    timeout_ms: int,
    viewport_tag: str | None,
    spam_checks: Optional[list[SpamCheck]],
    on_event: Optional[EventCallback],
    cancel: Optional[threading.Event],
    limits: Optional[_RateLimits] = None,
) -> Optional[str]:
    """Retry a click once after the delay a spam time-limit rejection asks for.

    Drupal Honeypot raises its limit with each failed submission from the same
    visitor and states the new limit in its error, so a fixed `wait` step that
    once sufficed starts failing. Honoring the stated delay (plus one second
    for its whole-second clock) and clicking again gets the real submission
    result. Each rejection is recorded, and delays over `_SPAM_RETRY_MAX_S`
    are recorded without a retry. Each stated limit is noted in `limits`, so
    later contexts wait it out first. Returns the spam outcome, or None when
    the page showed no time-limit rejection.
    """
    wait_s = _honeypot_wait_seconds(page, timeout_ms=timeout_ms)
    if wait_s is None:
        return None
    if limits is not None:
        limits.note_honeypot(idx, wait_s, _SPAM_RETRY_MAX_S)
    event = {
        "event": "spam_check",
        "index": idx,
        "selector": step.selector,
        "source": HONEYPOT,
        "wait_seconds": wait_s,
        "viewport": viewport_tag,
    }
    if wait_s > _SPAM_RETRY_MAX_S:
        outcome = SPAM_OVER_CAP
    else:
        _emit(on_event, {**event, "outcome": "retrying"})
        _sleep_cancellable(page, wait_s + 1, cancel)
        redo()
        again = _honeypot_wait_seconds(page, timeout_ms=timeout_ms)
        if again is not None and limits is not None:
            limits.note_honeypot(idx, again, _SPAM_RETRY_MAX_S)
        outcome = SPAM_REJECTED_AGAIN if again is not None else SPAM_PASSED_ON_RETRY
    if spam_checks is not None:
        spam_checks.append(
            SpamCheck(
                step_index=idx,
                selector=step.selector,
                source=HONEYPOT,
                wait_seconds=wait_s,
                outcome=outcome,
                viewport=viewport_tag,
            )
        )
    _emit(on_event, {**event, "outcome": outcome})
    return outcome


class _SubmitResponses:
    """Records the response to the most recent submit.

    While open, keeps the last main-frame document response and the last
    fetch/XHR response. A submit that loaded a new page is judged by that
    page's response; otherwise by the last background request it started.

    `server_error` is the first 5xx among the submit's own responses: the
    main-frame document, or a same-origin POST fetch/XHR. Other background
    traffic (analytics, widgets) never counts.
    """

    def __init__(self) -> None:
        self._open = False
        self._page = None
        self._origin: Optional[str] = None
        self._document: Optional[tuple[int, str]] = None
        self._background: Optional[tuple[int, str]] = None
        self.server_error: Optional[tuple[int, str]] = None

    def attach(self, page) -> None:
        self._page = page
        page.on("response", self._on_response)

    def open(self) -> None:
        self._document = None
        self._background = None
        self.server_error = None
        self._origin = _origin(self._page.url) if self._page is not None else None
        self._open = True

    def close(self) -> Optional[tuple[int, str]]:
        self._open = False
        return self._document or self._background

    def _on_response(self, response) -> None:
        if not self._open:
            return
        request = response.request
        try:
            is_document = (
                request.is_navigation_request() and request.frame == self._page.main_frame
            )
        except Exception:
            is_document = False
        if is_document:
            self._document = (response.status, response.url)
        elif request.resource_type in _ACTION_REQUEST_TYPES:
            self._background = (response.status, response.url)
        else:
            return
        if (
            response.status >= 500
            and self.server_error is None
            and (
                is_document
                or (request.method == "POST" and _origin(response.url) == self._origin)
            )
        ):
            self.server_error = (response.status, response.url)


def _origin(url: str) -> str:
    parts = urlsplit(url)
    return f"{parts.scheme}://{parts.netloc}"


@dataclass
class _Pending:
    """A `fill` with an expectation, waiting for the submit that sends it."""

    step_index: int
    step: FlowStep
    browser_value: Optional[str] = None
    held_back: Optional[str] = None
    control: bool = False


class _ChoiceRefused(Exception):
    """A variant's select or radio override the page cannot take as given."""

    def __init__(self, reason: str) -> None:
        super().__init__(reason)
        self.reason = reason


class _VariantStopped(Exception):
    """A step could not run, so the rest of the flow in that context was left out.

    `url` is the page the flow stopped on and `screenshot` its picture, or
    None when it could not be taken.
    """

    def __init__(
        self, step_index: int, reason: str, url: str = "", screenshot: Optional[str] = None
    ) -> None:
        super().__init__(reason)
        self.step_index = step_index
        self.reason = reason
        self.url = url
        self.screenshot = screenshot


_STOPS_DIR = "_stopped"
_STOP_SHOT_TIMEOUT_MS = 10_000


def _stopped_at(page, out_dir: Path, step_index: int, reason: str) -> _VariantStopped:
    """A stop at `step_index`, with a full-page screenshot of where the flow got to."""
    url = ""
    try:
        url = page.url
    except Exception:  # noqa: BLE001
        pass
    path = out_dir / _STOPS_DIR / f"step-{step_index}.png"
    shot: Optional[str] = None
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        page.screenshot(path=str(path), full_page=True, timeout=_STOP_SHOT_TIMEOUT_MS)
        shot = str(path)
    except Exception:  # noqa: BLE001
        shot = None
    return _VariantStopped(step_index, reason, url, shot)


def _stop_reason(page, step: FlowStep, exc: BaseException) -> str:
    """Why `step` could not run: the element it names is missing, else the browser's first line."""
    if step.selector is not None and matches_nothing(page, step.selector):
        return f"nothing on the page matches {step.selector}"
    lines = str(exc).strip().splitlines()
    return lines[0] if lines else "the step failed"


def matches_nothing(page, selector: str) -> bool:
    """Whether no element on the page matches `selector`; False when that can't be told."""
    try:
        return page.locator(selector).count() == 0
    except Exception:  # noqa: BLE001
        return False


@dataclass
class _SecurityFill:
    """A security payload filled in this context, waiting for its submit."""

    step_index: int
    selector: str
    value: str
    label: Optional[str]
    token: Optional[str]


class _SecurityWatch:
    """What the security oracles need in one context, and where they record.

    `epoch` counts `visit` steps, so a finding on a page reached by a later
    visit than its payload's fill is stored, not reflected. A token never
    filled in this context is stored too: an earlier run or another variant
    left it on the site.
    """

    def __init__(
        self,
        sources: dict[str, TokenSource],
        findings: list[SecurityFinding],
        dialogs: list[DialogRecord],
        *,
        labels: dict[str, str],
        viewport_tag: Optional[str],
        on_event: Optional[EventCallback],
        variant: Optional[str] = None,
    ) -> None:
        self.sources = sources
        self.payload_variant = variant or DEFAULT_VARIANT
        self.findings = findings
        self.dialogs = dialogs
        self.labels = labels
        self.viewport_tag = viewport_tag
        self.on_event = on_event
        self.epoch = 0
        self.step_index = 0
        self.filled: dict[str, int] = {}
        self.literals: list[tuple[str, _SecurityFill, int]] = []
        self.pending: list[_SecurityFill] = []
        self.seen: set[tuple] = set()

    def note_visit(self) -> None:
        self.epoch += 1

    def note_fill(self, step: FlowStep, idx: int, value: str, token: Optional[str]) -> None:
        fill = _SecurityFill(
            step_index=idx,
            selector=step.selector or "",
            value=value,
            label=self.labels.get(step.value or ""),
            token=token,
        )
        self.pending.append(fill)
        if token is not None:
            self.filled[token] = self.epoch
        for arg in dialog_arguments(step.value):
            self.literals.append((arg, fill, self.epoch))

    def token_found(self, kind: str, token: str, url: str, evidence: str) -> None:
        source = self.sources.get(token)
        stored = token not in self.filled or self.epoch > self.filled[token]
        self._record(
            kind,
            url,
            evidence,
            key=token,
            stored=stored,
            token=token,
            selector=source.selector if source else None,
            fill_step_index=source.step_index if source else None,
            payload_variant=source.variant if source else None,
            label=source.label if source else None,
            value=_clip_value(fill_value(source.value, token)) if source else None,
        )

    def dialog_opened(self, kind: str, message: str, url: str) -> None:
        """Judge a dialog: a token or a literal payload's argument is a finding."""
        text = message.strip()
        if is_token(text):
            self.token_found(SCRIPT_EXECUTED, text, url, f"a {kind} dialog showed {text}")
            return
        for arg, fill, epoch in reversed(self.literals):
            if arg == message:
                self._record(
                    SCRIPT_EXECUTED,
                    url,
                    f"a {kind} dialog showed {message!r}",
                    key=("literal", fill.step_index, arg),
                    stored=self.epoch > epoch,
                    selector=fill.selector,
                    fill_step_index=fill.step_index,
                    payload_variant=self.payload_variant,
                    label=fill.label,
                    value=_clip_value(fill.value),
                )
                return
        self.dialogs.append(
            DialogRecord(
                step_index=self.step_index,
                type=kind,
                message=clip(message),
                url=page_url(url),
                viewport=self.viewport_tag,
            )
        )
        _emit(
            self.on_event,
            {
                "event": "dialog",
                "index": self.step_index,
                "type": kind,
                "message": clip(message),
                "viewport": self.viewport_tag,
            },
        )

    def sql_errors(self, matches: list[dict], url: str) -> None:
        """New database errors after a submit that sent the pending payloads."""
        if not matches:
            return
        fill = self.pending[-1] if self.pending else None
        self._record(
            SQL_ERROR,
            url,
            str(matches[0].get("evidence") or ""),
            key=("sql", fill.step_index if fill else None),
            rule=", ".join(str(m.get("rule")) for m in matches),
            token=fill.token if fill else None,
            selector=fill.selector if fill else None,
            fill_step_index=fill.step_index if fill else None,
            payload_variant=self.payload_variant if fill else None,
            label=fill.label if fill else None,
            value=_clip_value(fill.value) if fill else None,
        )

    def _record(self, kind: str, url: str, evidence: str, *, key, **fields) -> None:
        where = page_url(url)
        if (kind, key, where) in self.seen:
            return
        self.seen.add((kind, key, where))
        finding = SecurityFinding(
            kind=kind,
            step_index=self.step_index,
            url=where,
            evidence=clip(evidence),
            viewport=self.viewport_tag,
            **fields,
        )
        self.findings.append(finding)
        event = {"event": "security_finding", "index": self.step_index}
        event.update(
            (k, v)
            for k, v in asdict(finding).items()
            if k not in ("step_index", "variant") and (v is not None or k == "viewport")
        )
        _emit(self.on_event, event)


def _probe_markup(page, watch: _SecurityWatch) -> None:
    """Look for injected markup carrying a token in every frame of the page."""
    from playwright.sync_api import Error as PlaywrightError

    for frame in page.frames:
        try:
            hits = frame.evaluate(MARKUP_PROBE_JS)
        except PlaywrightError:
            continue
        for hit in hits or []:
            token = hit.get("token")
            if not is_token(token):
                continue
            what = "a javascript: link" if hit.get("what") == "link" else "an element"
            watch.token_found(
                MARKUP_INJECTED, token, frame.url, f"{what}: {hit.get('evidence') or ''}"
            )


def _probe_sql(page) -> Optional[list[dict]]:
    """The SQL error rows that match the page's text now, or None if it cannot be read."""
    from playwright.sync_api import Error as PlaywrightError

    try:
        return page.evaluate(SQL_PROBE_JS, sql_probe_arg())
    except PlaywrightError:
        return None


class _ViewportState:
    """What `expect` steps and outcomes read in one viewport: errors since the
    last visit, the last submit's response, expectations waiting for a submit,
    and where to record results.

    `control` judges every submit as if it expected `accepted`.
    `control_refused` are the submit steps where the control was rejected or
    errored, so an unattributed rejection there says nothing about a variant.
    """

    def __init__(
        self,
        console_errors: list[ConsoleMessage],
        page_errors: list[str],
        assertions: list[AssertionResult],
        *,
        watch_clicks: bool = False,
        outcomes: Optional[list[OutcomeResult]] = None,
        outcome_config: Optional[OutcomeConfig] = None,
        novalidate: bool = False,
        control: bool = False,
        control_refused: frozenset[int] = frozenset(),
        test_name: str = "",
        variant: Optional[str] = None,
        payload_tokens: Optional[list[PayloadToken]] = None,
        security: Optional[_SecurityWatch] = None,
    ) -> None:
        self.security = security if security is not None else _SecurityWatch(
            {}, [], [], labels={}, viewport_tag=None, on_event=None
        )
        self.control = control
        self.test_name = test_name
        self.variant = variant
        self.payload_tokens = payload_tokens if payload_tokens is not None else []
        self.control_refused = control_refused
        self.console_errors = console_errors
        self.page_errors = page_errors
        self.assertions = assertions
        self.watch_clicks = watch_clicks
        self.outcomes = outcomes if outcomes is not None else []
        self.outcome_config = outcome_config or OutcomeConfig()
        self.novalidate = novalidate
        self.pending: list[_Pending] = []
        self.console_mark = len(console_errors)
        self.page_error_mark = len(page_errors)
        self.submitted = False
        self.response: Optional[tuple[int, str]] = None
        self.responses = _SubmitResponses()
        self.step_index = 0
        self.vendor_blocked = False
        self.loaded_at = time.monotonic()
        self.unique_mark = new_mark()
        self.marked = False

    def mark_visit(self) -> None:
        self.console_mark = len(self.console_errors)
        self.page_error_mark = len(self.page_errors)

    def errors_since_visit(self) -> list[str]:
        console = [
            c.text for c in self.console_errors[self.console_mark:] if c.level == "error"
        ]
        return console + list(self.page_errors[self.page_error_mark:])

    def expect_control(self, step: FlowStep, idx: int) -> None:
        """Have the control's submit at `idx` judged, anchored on the submit control."""
        if self.control:
            fill = FlowStep(kind=FILL, selector=step.selector, value="", expect=ACCEPTED)
            self.pending.append(_Pending(idx, fill, control=True))

    def fill_value(self, step: FlowStep, idx: int) -> str:
        """The value to fill for `step`, its placeholder replaced by this field's token.

        The first time a step is filled with a token in this variant, the
        token is recorded in `payload_tokens`.
        """
        if not has_placeholder(step.value):
            return step.value or ""
        selector = step.selector or ""
        token = payload_token(self.test_name, self.variant, selector)
        if not any(
            t.step_index == idx and t.variant == self.variant for t in self.payload_tokens
        ):
            self.payload_tokens.append(
                PayloadToken(token=token, step_index=idx, selector=selector, variant=self.variant)
            )
        return fill_value(step.value, token)

    def begin_submit(self) -> None:
        self.responses.open()
        self.vendor_blocked = False

    def end_submit(self) -> None:
        self.submitted = True
        self.response = self.responses.close()


def run_flow(
    test: Test,
    output_dir: str | Path,
    *,
    viewport: tuple[int, int] = (1280, 800),
    wait_until: str = "domcontentloaded",
    timeout_ms: int = 15000,
    headless: bool = True,
    slow_mo_ms: int = 0,
    session: str | None = None,
    on_event: Optional[EventCallback] = None,
    cancel: Optional[threading.Event] = None,
    guard: Optional[Guard] = None,
    outcome_config: Optional[OutcomeConfig] = None,
) -> RunResult:
    """Drive `test` against a fresh browser and return a `RunResult`.

    When the test declares `viewports`, the flow runs once per viewport in its
    own context; the `viewport` argument is ignored in that case. When the test
    declares none, the flow runs once at the supplied `viewport` and capture
    artifacts are untagged.

    When the test has `variants`, the flow as written runs first as the
    control, at every viewport, then each variant's flow. Each submit of the
    control is judged as if it expected `accepted`; where it was rejected or
    errored, a variant's unattributed rejection at that submit is
    undetermined (`control-rejected`). `expect` steps run in the control
    only. A step that cannot run in a variant stops that variant, not the
    run. `RunResult.variants` has a row per variant; pass the test through
    `select_variants` first to run only some.

    When `test.session` is set it overrides `session`; otherwise the kwarg is
    used. The resolved session path is replayed into each per-viewport context
    so authenticated flows reuse the captured cookies and origins.

    A step that cannot run stops the flow in that context: the run records
    the step, why, and a full-page screenshot of the page it stopped on in
    `RunResult.stops`, never compared or approved. When the control stops,
    the variants are not run and are listed in `skipped_runs` as
    `control-stopped`. A cancelled job, a guard refusal, or a browser that
    went away still raises.

    `on_event` (optional) receives progress events as the flow runs — see the
    `event=...` strings below. `cancel` (optional) is a `threading.Event`
    polled between steps; setting it makes the next step raise `JobCancelled`,
    which propagates out of `run_flow` after the browser is closed.

    `expect` steps never stop the run: each records a pass or
    `assertion-failed` result in `RunResult.assertions`, and the flow goes on.

    `guard` (optional) decides what the run may do on a production host; with
    none, a default guard with no allowances judges hosts by the host table
    alone. It checks the whole flow before the browser starts, then each
    submit, submit-button click, and security fill against the live page URL,
    raising `GuardRefused` on a refusal.

    A `fill` with `expect` is judged after the submit that sends it, by the
    ordered outcome rule in `outcomes.py`; `outcome_config` supplies the
    project's success selector and text. Each judgement is recorded in
    `RunResult.outcomes` and, like assertions, never stops the run.

    A test with `novalidate` turns off the browser's form validation: every
    form on the page gets `noValidate` before each submit and interaction, and
    each field loses its `maxlength` before it is filled, so the server's
    validation is what the outcome judges.

    Rate limits carry across contexts. A Honeypot limit stated at a click is
    waited out before that click in every later context, recorded in
    `spam_checks` as `waited_ahead`. A flood-control refusal is recorded as
    `rate_limited`. Once a step's Honeypot limit passes the retry cap or its
    flood limit is hit, later contexts are not started and are listed in
    `RunResult.skipped_runs`.

    Requests that would send data to a known form vendor are aborted on
    every environment unless the guard allows vendor submits, and recorded
    in `RunResult.blocked_requests`. An expectation whose submit had one
    blocked is undetermined, since the vendor's own error is not the
    site's answer. Requests to a portal the project names in
    `vendor_sandboxes` go through and are recorded in
    `RunResult.sandbox_requests`; their outcomes are judged as usual.
    """
    from playwright.sync_api import sync_playwright

    guard = guard if guard is not None else Guard()
    guard.preflight(test)

    out_dir = Path(output_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    viewports: tuple[Viewport, ...] = test.viewports or (
        Viewport(name="", width=viewport[0], height=viewport[1]),
    )
    tag_with_viewport = bool(test.viewports)
    resolved_session = test.session or session

    console_errors: list[ConsoleMessage] = []
    page_errors: list[str] = []
    failed_requests: list[FailedRequest] = []
    captures: list[CaptureArtifact] = []
    spam_checks: list[SpamCheck] = []
    assertions: list[AssertionResult] = []
    outcomes: list[OutcomeResult] = []
    blocked_requests: list[BlockedRequest] = []
    sandbox_requests: list[SandboxRequest] = []
    skipped_runs: list[SkippedRun] = []
    payload_tokens: list[PayloadToken] = []
    security_findings: list[SecurityFinding] = []
    dialogs: list[DialogRecord] = []
    stops: list[StopRecord] = []
    control_stop: list[int] = []
    sources = token_sources(test, guard.security_labels)
    limits = _RateLimits()

    variant_steps = sum(1 for s in test.flow if s.kind != EXPECT)
    started = {
        "event": "started",
        "test_name": test.name,
        "total_steps": len(viewports)
        * (len(test.flow) + len(test.variants) * variant_steps),
        "viewports": [vp.name for vp in viewports] if tag_with_viewport else [],
    }
    if test.has_control:
        started["variants"] = [DEFAULT_VARIANT, *(v.id for v in test.variants)]
    _emit(on_event, started)

    variant_runs: list[VariantRun] = []
    control_refused: dict[str | None, frozenset[int]] = {}
    tagged: tuple[list, ...] = (
        captures, console_errors, failed_requests, spam_checks,
        outcomes, blocked_requests, sandbox_requests, skipped_runs,
        security_findings, dialogs, stops,
    )

    def _run_variant(browser, variant: Optional[Variant]) -> None:
        """Run the control (None) or one variant at every viewport."""
        vid = variant.id if variant is not None else None
        flow_test = test
        emit = on_event
        if variant is not None:
            flow_test = replace(test, flow=resolve_variant(test, variant.id), variants=())
            if on_event is not None:
                emit = lambda event: on_event({**event, "variant": vid})
        marks = [len(items) for items in tagged]
        skips_mark = len(skipped_runs)
        errors_mark = (len(console_errors), len(page_errors), len(failed_requests))
        stopped: Optional[_VariantStopped] = None
        row_id = vid or DEFAULT_VARIANT
        if test.has_control:
            _emit(on_event, {"event": "variant_started", "variant": row_id})

        for vp in viewports:
            viewport_tag = vp.name if tag_with_viewport else None
            spent = limits.blocking()
            if variant is not None and control_stop:
                spent = (control_stop[0], SKIP_CONTROL_STOPPED)
            if spent is not None:
                skip = SkippedRun(step_index=spent[0], reason=spent[1], viewport=viewport_tag)
                skipped_runs.append(skip)
                _emit(
                    emit,
                    {
                        "event": "run_skipped",
                        "index": skip.step_index,
                        "reason": skip.reason,
                        "viewport": skip.viewport,
                    },
                )
                continue
            vp_out = out_dir / vp.name if tag_with_viewport else out_dir
            if vid is not None:
                vp_out = vp_out / f"@{vid}"
            vp_out.mkdir(parents=True, exist_ok=True)
            try:
                _run_one_viewport(
                    browser,
                    flow_test,
                    vp,
                    vp_out,
                    captures,
                    console_errors,
                    page_errors,
                    failed_requests,
                    tag_with_viewport=tag_with_viewport,
                    wait_until=wait_until,
                    timeout_ms=timeout_ms,
                    session=resolved_session,
                    on_event=emit,
                    cancel=cancel,
                    spam_checks=spam_checks,
                    guard=guard,
                    assertions=assertions,
                    outcomes=outcomes,
                    outcome_config=outcome_config,
                    blocked_requests=blocked_requests,
                    sandbox_requests=sandbox_requests,
                    limits=limits,
                    control=variant is None and test.has_control,
                    variant=vid,
                    control_refused=control_refused.get(viewport_tag, frozenset()),
                    payload_tokens=payload_tokens,
                    security_findings=security_findings,
                    dialogs=dialogs,
                    token_sources=sources,
                )
            except _VariantStopped as exc:
                stopped = stopped or exc
                stops.append(
                    StopRecord(
                        step_index=exc.step_index,
                        reason=exc.reason,
                        url=exc.url,
                        screenshot_path=exc.screenshot,
                        viewport=viewport_tag,
                    )
                )
                _emit(
                    emit,
                    {
                        "event": "stopped",
                        "index": exc.step_index,
                        "reason": exc.reason,
                        "url": exc.url,
                        "screenshot_path": exc.screenshot,
                        "viewport": viewport_tag,
                    },
                )
                if variant is None and not control_stop:
                    control_stop.append(exc.step_index)
            except GuardRefused as exc:
                if vid is None:
                    raise
                raise exc.in_variant(vid) from exc
            if variant is None:
                control_refused[viewport_tag] = frozenset(
                    o.submit_index
                    for o in outcomes
                    if o.control
                    and o.viewport == viewport_tag
                    and o.submit_index is not None
                    and o.outcome in (REJECTED, OUTCOME_ERROR)
                )

        if not test.has_control:
            return
        skips = skipped_runs[skips_mark:]
        status, at, reason = VARIANT_RAN, None, None
        if stopped is not None:
            status, at, reason = VARIANT_STOPPED, stopped.step_index, stopped.reason
        elif len(skips) == len(viewports):
            status, at, reason = VARIANT_SKIPPED, skips[0].step_index, skips[0].reason
        if vid is not None:
            for items, mark in zip(tagged, marks):
                items[mark:] = [_tag_variant(item, vid) for item in items[mark:]]
        variant_runs.append(
            VariantRun(
                id=row_id,
                fill={
                    sel: FillOverride(value=_clip_value(o.value), expect=o.expect)
                    for sel, o in (variant.fill.items() if variant is not None else ())
                },
                interact={
                    sel: o if o.value is None else replace(o, value=_clip_value(o.value))
                    for sel, o in (variant.interact.items() if variant is not None else ())
                },
                status=status,
                step_index=at,
                reason=reason,
                console_errors=len(console_errors) - errors_mark[0],
                page_errors=len(page_errors) - errors_mark[1],
                failed_requests=len(failed_requests) - errors_mark[2],
                security=_security_selectors(test, variant, guard),
                screenshot=stopped.screenshot if stopped is not None else None,
            )
        )
        done = {"variant": row_id, "index": at, "reason": reason}
        if status == VARIANT_SKIPPED:
            _emit(on_event, {"event": "variant_skipped", **done})
        else:
            _emit(on_event, {"event": "variant_finished", "status": status, **done})

    with sync_playwright() as pw:
        browser = pw.chromium.launch(
            headless=headless,
            slow_mo=slow_mo_ms if slow_mo_ms > 0 else 0,
        )
        try:
            for variant in (None, *test.variants):
                _run_variant(browser, variant)
        finally:
            browser.close()

    return RunResult(
        test_name=test.name,
        captures=captures,
        console_errors=console_errors,
        page_errors=page_errors,
        failed_requests=failed_requests,
        spam_checks=spam_checks,
        blocked_requests=blocked_requests,
        sandbox_requests=sandbox_requests,
        skipped_runs=skipped_runs,
        environment=guard.describe(test),
        assertions=assertions,
        outcomes=outcomes,
        novalidate=test.novalidate,
        variants=variant_runs,
        payload_tokens=payload_tokens,
        security_findings=security_findings,
        dialogs=dialogs,
        stops=stops,
    )


def _security_selectors(test: Test, variant: Optional[Variant], guard: Guard) -> tuple[str, ...]:
    """The selectors a run fills with a security payload: a variant's overrides, else the flow's fills."""
    if variant is not None:
        pairs = [(sel, o.value) for sel, o in variant.fill.items()]
    else:
        pairs = [(s.selector, s.value) for s in test.flow if s.kind == FILL]
    return tuple(dict.fromkeys(sel for sel, value in pairs if sel and guard.is_security_value(value)))


def _tag_variant(item, variant: str):
    """A copy of one result item that names the variant it came from."""
    if type(item) is ConsoleMessage:
        return VariantConsoleMessage(item.level, item.text, variant=variant)
    if type(item) is FailedRequest:
        return VariantFailedRequest(
            item.url, item.method, item.failure, item.status, variant=variant
        )
    return replace(item, variant=variant)


def _clip_value(value: str) -> str:
    """A fuzzed value as results carry it: long ones cut to a preview."""
    if len(value) <= _OUTCOME_VALUE_MAX:
        return value
    return value[: _OUTCOME_VALUE_MAX - 3] + "..."


def _run_one_viewport(
    browser,
    test: Test,
    vp: Viewport,
    out_dir: Path,
    captures: list[CaptureArtifact],
    console_errors: list[ConsoleMessage],
    page_errors: list[str],
    failed_requests: list[FailedRequest],
    *,
    tag_with_viewport: bool,
    wait_until: str,
    timeout_ms: int,
    session: str | None,
    on_event: Optional[EventCallback] = None,
    cancel: Optional[threading.Event] = None,
    spam_checks: Optional[list[SpamCheck]] = None,
    guard: Optional[Guard] = None,
    assertions: Optional[list[AssertionResult]] = None,
    outcomes: Optional[list[OutcomeResult]] = None,
    outcome_config: Optional[OutcomeConfig] = None,
    blocked_requests: Optional[list[BlockedRequest]] = None,
    sandbox_requests: Optional[list[SandboxRequest]] = None,
    limits: Optional[_RateLimits] = None,
    control: bool = False,
    variant: Optional[str] = None,
    control_refused: frozenset[int] = frozenset(),
    payload_tokens: Optional[list[PayloadToken]] = None,
    security_findings: Optional[list[SecurityFinding]] = None,
    dialogs: Optional[list[DialogRecord]] = None,
    token_sources: Optional[dict[str, TokenSource]] = None,
) -> None:
    """Run the flow once in a fresh context.

    With `variant` set, `expect` steps are left out. A step the browser
    cannot run raises `_VariantStopped` with a screenshot of the page,
    unless the browser itself is gone.
    """
    from playwright.sync_api import Error as PlaywrightError

    guard = guard if guard is not None else Guard()
    blocked_requests = blocked_requests if blocked_requests is not None else []
    sandbox_requests = sandbox_requests if sandbox_requests is not None else []
    blocked: set = set()
    context = browser.new_context(
        viewport={"width": vp.width, "height": vp.height},
        storage_state=session,
    )
    viewport_tag = vp.name if tag_with_viewport else None
    watch = _SecurityWatch(
        token_sources or {},
        security_findings if security_findings is not None else [],
        dialogs if dialogs is not None else [],
        labels=guard.security_labels,
        viewport_tag=viewport_tag,
        on_event=on_event,
        variant=variant,
    )

    def _on_fzm(source, token=None) -> None:
        if not is_token(token):
            return
        frame = source.get("frame") if isinstance(source, dict) else None
        url = frame.url if frame is not None else page.url
        watch.token_found(SCRIPT_EXECUTED, token, url, f"{BINDING_NAME}('{token}') ran")

    context.expose_binding(BINDING_NAME, _on_fzm)
    page = context.new_page()

    def _on_dialog(dialog) -> None:
        try:
            watch.dialog_opened(dialog.type, dialog.message, page.url)
        finally:
            try:
                dialog.dismiss()
            except PlaywrightError:
                pass

    page.on("dialog", _on_dialog)

    def _on_console(msg) -> None:
        if msg.type in _CONSOLE_LEVELS_TRACKED:
            console_errors.append(ConsoleMessage(level=msg.type, text=msg.text))
            _emit(
                on_event,
                {
                    "event": "console_error",
                    "level": msg.type,
                    "text": msg.text,
                    "viewport": viewport_tag,
                },
            )

    def _on_pageerror(exc) -> None:
        message = str(exc)
        page_errors.append(message)
        _emit(
            on_event,
            {"event": "page_error", "message": message, "viewport": viewport_tag},
        )

    def _on_requestfailed(request) -> None:
        if request in blocked:
            return
        failure = request.failure or ""
        failed_requests.append(
            FailedRequest(
                url=request.url,
                method=request.method,
                failure=failure or None,
            )
        )
        _emit(
            on_event,
            {
                "event": "failed_request",
                "url": request.url,
                "method": request.method,
                "failure": failure or None,
                "viewport": viewport_tag,
            },
        )

    def _on_response(response) -> None:
        if response.status >= 400:
            failed_requests.append(
                FailedRequest(
                    url=response.url,
                    method=response.request.method,
                    status=response.status,
                )
            )
            _emit(
                on_event,
                {
                    "event": "failed_request",
                    "url": response.url,
                    "method": response.request.method,
                    "status": response.status,
                    "viewport": viewport_tag,
                },
            )

    page.on("console", _on_console)
    page.on("pageerror", _on_pageerror)
    page.on("requestfailed", _on_requestfailed)
    page.on("response", _on_response)
    tracker = _ActionRequestTracker()
    tracker.attach(page)
    state = _ViewportState(
        console_errors,
        page_errors,
        assertions if assertions is not None else [],
        watch_clicks=any(
            s.kind == EXPECT and s.check == CHECK_RESPONSE_STATUS for s in test.flow
        ),
        outcomes=outcomes,
        outcome_config=outcome_config,
        novalidate=test.novalidate,
        control=control,
        control_refused=control_refused,
        test_name=test.name,
        variant=variant,
        payload_tokens=payload_tokens,
        security=watch,
    )
    state.responses.attach(page)

    def _on_navigated(frame) -> None:
        if frame == page.main_frame:
            state.loaded_at = time.monotonic()

    page.on("framenavigated", _on_navigated)

    def _on_vendor_route(route) -> None:
        request = route.request
        match = guard.vendor_check(request.method, request.url)
        if match is None:
            route.fallback()
            return
        rule = match.rule
        if match.sandbox is not None:
            sandbox_requests.append(
                SandboxRequest(
                    step_index=state.step_index,
                    vendor=rule.vendor,
                    rule=rule.name,
                    pattern=match.sandbox.text,
                    method=request.method,
                    url=request.url,
                    viewport=viewport_tag,
                )
            )
            _emit(
                on_event,
                {
                    "event": "sandbox_request",
                    "index": state.step_index,
                    "vendor": rule.vendor,
                    "pattern": match.sandbox.text,
                    "method": request.method,
                    "url": request.url,
                    "viewport": viewport_tag,
                },
            )
            route.fallback()
            return
        blocked.add(request)
        state.vendor_blocked = True
        blocked_requests.append(
            BlockedRequest(
                step_index=state.step_index,
                vendor=rule.vendor,
                rule=rule.name,
                method=request.method,
                url=request.url,
                viewport=viewport_tag,
            )
        )
        _emit(
            on_event,
            {
                "event": "blocked_request",
                "index": state.step_index,
                "vendor": rule.vendor,
                "method": request.method,
                "url": request.url,
                "viewport": viewport_tag,
            },
        )
        route.abort("blockedbyclient")

    if not guard.allow_vendor_submit:
        context.route(vendor_url_pattern(guard.vendor_rules), _on_vendor_route)

    try:
        for idx, step in enumerate(test.flow):
            if variant is not None and step.kind == EXPECT:
                continue
            _check_cancel(cancel)
            state.step_index = idx
            watch.step_index = idx
            _emit(
                on_event,
                {
                    "event": "step_started",
                    "index": idx,
                    "kind": step.kind,
                    "viewport": viewport_tag,
                },
            )
            _execute_step(
                page,
                step,
                idx,
                out_dir,
                captures,
                viewport_tag=viewport_tag,
                wait_until=wait_until,
                timeout_ms=timeout_ms,
                on_event=on_event,
                cancel=cancel,
                tracker=tracker,
                spam_checks=spam_checks,
                guard=guard,
                state=state,
                limits=limits,
            )
            if step.kind != EXPECT:
                _probe_markup(page, watch)
            _emit(
                on_event,
                {
                    "event": "step_finished",
                    "index": idx,
                    "kind": step.kind,
                    "viewport": viewport_tag,
                },
            )
        _flush_pending(state, REASON_NO_SUBMIT, viewport_tag=viewport_tag, on_event=on_event)
    except PlaywrightError as exc:
        if not browser.is_connected():
            raise
        _flush_pending(state, REASON_NO_SUBMIT, viewport_tag=viewport_tag, on_event=on_event)
        reason = _stop_reason(page, test.flow[state.step_index], exc)
        raise _stopped_at(page, out_dir, state.step_index, reason) from exc
    except _ChoiceRefused as exc:
        _flush_pending(state, REASON_NO_SUBMIT, viewport_tag=viewport_tag, on_event=on_event)
        raise _stopped_at(page, out_dir, state.step_index, exc.reason) from exc
    finally:
        context.close()


def _execute_step(
    page,
    step: FlowStep,
    idx: int,
    out_dir: Path,
    captures: list[CaptureArtifact],
    *,
    viewport_tag: str | None,
    wait_until: str,
    timeout_ms: int,
    on_event: Optional[EventCallback] = None,
    cancel: Optional[threading.Event] = None,
    tracker: Optional[_ActionRequestTracker] = None,
    spam_checks: Optional[list[SpamCheck]] = None,
    guard: Optional[Guard] = None,
    state: Optional[_ViewportState] = None,
    limits: Optional[_RateLimits] = None,
) -> None:
    guard = guard if guard is not None else Guard()
    state = state if state is not None else _ViewportState([], [], [])

    def _before_click() -> None:
        _wait_ahead(
            page, step, idx, state, limits,
            viewport_tag=viewport_tag, spam_checks=spam_checks, on_event=on_event, cancel=cancel,
        )

    def _after_click() -> None:
        _note_rate_limit(
            page, step, idx, limits,
            viewport_tag=viewport_tag, spam_checks=spam_checks, on_event=on_event,
        )

    if step.kind == VISIT:
        _flush_pending(state, REASON_NO_SUBMIT, viewport_tag=viewport_tag, on_event=on_event)
        state.mark_visit()
        state.security.note_visit()
        page.goto(step.url, wait_until=wait_until, timeout=timeout_ms)
        _settle(page, timeout_ms=timeout_ms)
        return

    if step.kind == FILL:
        if guard.is_security_value(step.value):
            guard.check_fill(page.url, step.value, step_index=idx, selector=step.selector)
        locator = page.locator(step.selector)
        _scroll_into_view(locator, timeout_ms=timeout_ms)
        if state.novalidate:
            locator.evaluate(_DROP_MAXLENGTH_JS, timeout=timeout_ms)
        value = state.fill_value(step, idx)
        if step.unique:
            value = with_mark(value, state.unique_mark, _max_length(locator, timeout_ms))
            state.marked = state.marked or value != (step.value or "")
        locator.fill(value, timeout=timeout_ms)
        if guard.is_security_value(step.value):
            token = (
                payload_token(state.test_name, state.variant, step.selector or "")
                if has_placeholder(step.value)
                else None
            )
            state.security.note_fill(step, idx, value, token)
        if step.expect is not None:
            filled = step if value == step.value else replace(step, value=value)
            state.pending.append(_pending_fill(locator, filled, idx, timeout_ms=timeout_ms))
        return

    def _click_again(settle: bool = False) -> None:
        locator = page.locator(step.selector)
        _scroll_into_view(locator, timeout_ms=timeout_ms)
        if state.novalidate:
            _bypass_validation(page)
        _perform_action(
            page,
            tracker,
            lambda: locator.click(timeout=timeout_ms),
            timeout_ms=timeout_ms,
            cancel=cancel,
        )
        if settle:
            _settle(page, timeout_ms=timeout_ms)

    def _resubmit(settle: bool) -> Callable[[], None]:
        def redo() -> None:
            state.begin_submit()
            _click_again(settle=settle)

        return redo

    if step.kind == INTERACT and step.action == SKIP:
        if step.expect is not None:
            state.pending.append(_Pending(idx, step))
        return

    if step.kind == INTERACT:
        locator = page.locator(step.selector)
        _scroll_into_view(locator, timeout_ms=timeout_ms)
        if state.variant is not None:
            _check_choice(page, locator, step, novalidate=state.novalidate, timeout_ms=timeout_ms)
        submits = False
        if step.action == CLICK:
            watching = (
                state.watch_clicks
                or bool(state.pending)
                or state.control
                or bool(state.security.pending)
            )
            if (guard.blocks_submit(page.url) or watching) and _is_submit_control(
                locator, timeout_ms=timeout_ms
            ):
                guard.check_submit(
                    page.url, step_index=idx, selector=step.selector, clicked=True
                )
                submits = True
            action = lambda: locator.click(timeout=timeout_ms)
        elif step.action == SELECT_OPTION:
            action = lambda: locator.select_option(step.value, timeout=timeout_ms)
        else:
            action = lambda: getattr(locator, step.action)(timeout=timeout_ms)
        if state.novalidate:
            _bypass_validation(page)
        if step.action == CLICK:
            _before_click()
        if submits:
            state.expect_control(step, idx)
        before = _snapshot_before(page, state) if submits else None
        sql_before = _sql_before(page, state) if submits else None
        spam = None
        if submits:
            state.begin_submit()
        try:
            _perform_action(page, tracker, action, timeout_ms=timeout_ms, cancel=cancel)
            if step.expect is not None:
                state.pending.append(_Pending(idx, step))
            if step.action == CLICK:
                spam = _honor_spam_wait(
                    page,
                    step,
                    idx,
                    _resubmit(False) if submits else _click_again,
                    timeout_ms=timeout_ms,
                    viewport_tag=viewport_tag,
                    spam_checks=spam_checks,
                    on_event=on_event,
                    cancel=cancel,
                    limits=limits,
                )
                _after_click()
        finally:
            if submits:
                state.end_submit()
        if submits:
            _judge_pending(
                page, idx, before, spam, state, out_dir,
                viewport_tag=viewport_tag, timeout_ms=timeout_ms, on_event=on_event,
            )
            _sql_after(page, state, sql_before)
        return

    if step.kind == SUBMIT:
        guard.check_submit(page.url, step_index=idx, selector=step.selector)
        _before_click()
        state.expect_control(step, idx)
        before = _snapshot_before(page, state)
        sql_before = _sql_before(page, state)
        state.begin_submit()
        try:
            _click_again(settle=True)
            spam = _honor_spam_wait(
                page,
                step,
                idx,
                _resubmit(True),
                timeout_ms=timeout_ms,
                viewport_tag=viewport_tag,
                spam_checks=spam_checks,
                on_event=on_event,
                cancel=cancel,
                limits=limits,
            )
            _after_click()
        finally:
            state.end_submit()
        _judge_pending(
            page, idx, before, spam, state, out_dir,
            viewport_tag=viewport_tag, timeout_ms=timeout_ms, on_event=on_event,
        )
        _sql_after(page, state, sql_before)
        return

    if step.kind == CAPTURE:
        _settle(page, timeout_ms=timeout_ms)
        path = out_dir / f"{step.name}.png"
        page.screenshot(path=str(path), full_page=step.full_page, animations="disabled")
        masks = tuple(step.mask_regions) + tuple(
            _resolve_selector_masks(page, step.mask_selectors, timeout_ms=timeout_ms)
        )
        if state.marked:
            masks += tuple(_mark_masks(page, state.unique_mark, full_page=step.full_page))
        captures.append(
            CaptureArtifact(
                name=step.name,
                step_index=idx,
                screenshot_path=str(path),
                masks=masks,
                viewport=viewport_tag,
                url=page.url,
            )
        )
        _emit(
            on_event,
            {
                "event": "capture",
                "name": step.name,
                "index": idx,
                "screenshot_path": str(path),
                "viewport": viewport_tag,
            },
        )
        return

    if step.kind == WAIT:
        _sleep_cancellable(page, step.seconds or 0, cancel)
        return

    if step.kind == SCROLL:
        if step.selector is not None:
            locator = page.locator(step.selector)
            _perform_action(
                page,
                tracker,
                lambda: locator.scroll_into_view_if_needed(timeout=timeout_ms),
                timeout_ms=timeout_ms,
                cancel=cancel,
            )
        else:
            _scroll_to_bottom(page, tracker, timeout_ms=timeout_ms, cancel=cancel)
        return

    if step.kind == EXPECT:
        result = _run_expect(page, step, idx, state, viewport_tag=viewport_tag, cancel=cancel)
        state.assertions.append(result)
        _emit(
            on_event,
            {
                "event": "assertion",
                "index": idx,
                "check": step.check,
                "verdict": result.verdict,
                "message": result.message,
                "viewport": viewport_tag,
            },
        )
        return

    raise AssertionError(f"unreachable: unknown step kind {step.kind!r}")


_DROP_MAXLENGTH_JS = r"""(el) => el.removeAttribute('maxlength')"""

_OPTION_OFFERED_JS = r"""(el, v) => el.tagName === 'SELECT'
  ? [...el.options].some((o) => o.value === v || o.label.trim() === v)
  : null"""

_ADD_OPTION_JS = r"""(el, v) => {
  const o = document.createElement('option');
  o.value = v;
  o.textContent = v;
  el.appendChild(o);
}"""

_SAME_RADIO_GROUP_JS = r"""(el, first) => el.type === 'radio' && first.type === 'radio'
  && !!el.name && el.name === first.name && el.form === first.form"""


def _check_choice(page, locator, step: FlowStep, *, novalidate: bool, timeout_ms: int) -> None:
    """Hold a variant's select or radio step to what the page offers, before it runs.

    A `select_option` value the list does not offer raises `_ChoiceRefused`,
    unless the test has `novalidate`: then the option is added, as
    `novalidate` drops `maxlength`, so the server's own check is what gets
    tested. A radio chosen in place of the flow's (`replaces`) must be a
    radio in the same `name` group of the same form. A control that is not a
    native select is left to the browser.
    """
    if step.action == SELECT_OPTION:
        value = step.value or ""
        if locator.evaluate(_OPTION_OFFERED_JS, value, timeout=timeout_ms) is not False:
            return
        if not novalidate:
            raise _ChoiceRefused(
                f"{OPTION_NOT_OFFERED}: {step.selector} offers no option {value!r}; "
                "only a test with novalidate sends a value the list does not offer"
            )
        locator.evaluate(_ADD_OPTION_JS, value, timeout=timeout_ms)
    elif step.replaces is not None:
        first = page.locator(step.replaces).element_handle(timeout=timeout_ms)
        if not locator.evaluate(_SAME_RADIO_GROUP_JS, first, timeout=timeout_ms):
            raise _ChoiceRefused(
                f"{RADIO_NOT_IN_GROUP}: {step.selector} is not a radio in the same group "
                f"as {step.replaces}, the radio the flow selects"
            )

_NOVALIDATE_JS = r"""() => document.querySelectorAll('form').forEach((f) => { f.noValidate = true; })"""


def _sql_before(page, state: _ViewportState) -> Optional[list[dict]]:
    """The database errors on the page before a submit that sends security payloads."""
    if not state.security.pending:
        return None
    return _probe_sql(page) or []


def _sql_after(page, state: _ViewportState, before: Optional[list[dict]]) -> None:
    """Record database errors the submit brought, then forget the payloads it sent."""
    watch = state.security
    if before is not None:
        after = _probe_sql(page)
        if after:
            watch.sql_errors(new_sql_errors(before, after), page.url)
    watch.pending.clear()


def _bypass_validation(page) -> None:
    """Turn off the browser's constraint validation on every form on the page.

    Applied just before each submit or interaction, so forms that a page load
    or an AJAX response put on the page are covered too.
    """
    page.evaluate(_NOVALIDATE_JS)


def _max_length(locator, timeout_ms: int) -> Optional[int]:
    """The field's `maxlength`, or None when it has none or can't be read."""
    from playwright.sync_api import Error as PlaywrightError

    try:
        limit = locator.evaluate("el => (typeof el.maxLength === 'number' ? el.maxLength : -1)", timeout=timeout_ms)
    except PlaywrightError:
        return None
    return limit if isinstance(limit, int) and limit >= 0 else None


def _pending_fill(locator, step: FlowStep, idx: int, *, timeout_ms: int) -> _Pending:
    """Record a fill with an expectation and the value the browser kept.

    A browser cuts a value down to the field's `maxlength` and empties a
    whitespace-only email or URL; the site then never sees the fuzzed value,
    so `value_change` holds the comparison back.
    """
    from playwright.sync_api import Error as PlaywrightError

    wanted = step.value or ""
    try:
        held = locator.evaluate(_FIELD_VALUE_JS, timeout=timeout_ms)
    except PlaywrightError:
        held = None
    if held is None or held == wanted:
        return _Pending(idx, step)
    return _Pending(idx, step, browser_value=held, held_back=value_change(wanted, held))


def _read_snapshot(page, selector: str, config: OutcomeConfig, *, before: bool, timeout_ms: int) -> Optional[dict]:
    """Evaluate the outcome snapshot, retrying once if a navigation was under way."""
    from playwright.sync_api import Error as PlaywrightError

    arg = snapshot_arg(selector, config, before=before)
    for attempt in range(2):
        try:
            return page.evaluate(SNAPSHOT_JS, arg)
        except PlaywrightError:
            if attempt == 0:
                _settle(page, timeout_ms=timeout_ms)
    return None


def _snapshot_before(page, state: _ViewportState) -> Optional[dict]:
    """Snapshot the signals on the page just before a submit with one expectation."""
    if len(state.pending) != 1:
        return None
    return _read_snapshot(
        page, state.pending[0].step.selector or "", state.outcome_config, before=True, timeout_ms=3000
    )


def _wait_dom_quiet(page, *, timeout_ms: int) -> None:
    """Wait until the DOM has not changed for a short window, bounded."""
    from playwright.sync_api import Error as PlaywrightError

    for attempt in range(2):
        try:
            page.evaluate(DOM_QUIET_JS, [_OUTCOME_QUIET_MS, _OUTCOME_QUIET_CAP_MS])
            return
        except PlaywrightError:
            if attempt == 0:
                _settle(page, timeout_ms=timeout_ms)


def _judge_pending(
    page,
    submit_index: int,
    before: Optional[dict],
    spam_outcome: Optional[str],
    state: _ViewportState,
    out_dir: Path,
    *,
    viewport_tag: str | None,
    timeout_ms: int,
    on_event: Optional[EventCallback],
) -> None:
    """Judge the expectation the submit at `submit_index` sent, if one is waiting."""
    if not state.pending:
        return
    pending, state.pending = state.pending, []
    if len(pending) > 1:
        for p in pending:
            _record_outcome(
                state, p, Judgement(OUTCOME_UNDETERMINED, reason=REASON_SEVERAL),
                (VERDICT_UNDETERMINED, REASON_SEVERAL), submit_index=submit_index,
                viewport_tag=viewport_tag, on_event=on_event,
            )
        return

    p = pending[0]
    _settle(page, timeout_ms=timeout_ms)
    _wait_dom_quiet(page, timeout_ms=timeout_ms)
    after = _read_snapshot(
        page, p.step.selector or "", state.outcome_config, before=False, timeout_ms=timeout_ms
    )
    server_error = state.responses.server_error
    if server_error is None and (before is None or after is None):
        judgement = Judgement(OUTCOME_UNDETERMINED, reason=REASON_UNREADABLE)
        verdict = (VERDICT_UNDETERMINED, REASON_UNREADABLE)
    else:
        before, after = before or {}, after or {}
        judgement = (judge_control if p.control else judge)(
            before,
            after,
            server_error=server_error,
            spam=spam_outcome in (SPAM_REJECTED_AGAIN, SPAM_OVER_CAP),
        )
        verdict = compare(
            p.step.expect or "",
            judgement,
            held_back=p.held_back,
            other_field=other_field_rejected(before, after),
        )
    if (
        judgement.outcome == REJECTED
        and not judgement.attributed
        and submit_index in state.control_refused
        and (verdict[0] != VERDICT_UNDETERMINED or verdict[1] == REASON_OTHER_FIELD)
    ):
        verdict = (VERDICT_UNDETERMINED, REASON_CONTROL_REJECTED)
    if state.vendor_blocked and verdict[0] != VERDICT_ERROR:
        verdict = (VERDICT_UNDETERMINED, REASON_VENDOR_BLOCKED)
    screenshot = None
    if verdict[0] != VERDICT_PASS:
        screenshot = _outcome_screenshot(page, out_dir, p.step_index)
    _record_outcome(
        state, p, judgement, verdict, submit_index=submit_index, screenshot_path=screenshot,
        viewport_tag=viewport_tag, on_event=on_event,
    )


def _flush_pending(
    state: _ViewportState,
    reason: str,
    *,
    viewport_tag: str | None,
    on_event: Optional[EventCallback],
) -> None:
    """Record every expectation still waiting as undetermined for `reason`."""
    pending, state.pending = state.pending, []
    for p in pending:
        _record_outcome(
            state, p, Judgement(OUTCOME_UNDETERMINED, reason=reason),
            (VERDICT_UNDETERMINED, reason), submit_index=None,
            viewport_tag=viewport_tag, on_event=on_event,
        )


def _outcome_screenshot(page, out_dir: Path, step_index: int) -> Optional[str]:
    from playwright.sync_api import Error as PlaywrightError

    path = out_dir / _OUTCOMES_SUBDIR / f"step-{step_index}.png"
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        page.screenshot(path=str(path), full_page=True)
    except PlaywrightError:
        return None
    return str(path)


def _record_outcome(
    state: _ViewportState,
    p: _Pending,
    judgement: Judgement,
    verdict: tuple[str, Optional[str]],
    *,
    submit_index: Optional[int],
    viewport_tag: str | None,
    on_event: Optional[EventCallback],
    screenshot_path: Optional[str] = None,
) -> None:
    result = OutcomeResult(
        step_index=p.step_index,
        selector=p.step.selector or "",
        value=_clip_value(p.step.value or ""),
        expected=p.step.expect or "",
        outcome=judgement.outcome,
        verdict=verdict[0],
        submit_index=submit_index,
        rule=judgement.rule,
        evidence=judgement.evidence,
        attributed=judgement.attributed,
        reason=verdict[1],
        browser_value=p.browser_value,
        screenshot_path=screenshot_path,
        viewport=viewport_tag,
        control=p.control,
    )
    state.outcomes.append(result)
    event = {
        "event": "outcome",
        "index": p.step_index,
        "submit_index": submit_index,
        "selector": result.selector,
        "expected": result.expected,
        "outcome": result.outcome,
        "verdict": result.verdict,
        "rule": result.rule,
        "reason": result.reason,
        "viewport": viewport_tag,
    }
    if p.control:
        event["control"] = True
    _emit(on_event, event)


def _is_submit_control(locator, *, timeout_ms: int) -> bool:
    """True when the element submits its form when clicked.

    A `<button>` with no `type` defaults to submit, so `el.type` covers it.
    Only asked when the guard would refuse a submit on the current host, or
    when the flow has a `response_status` check that needs the response.
    """
    return bool(locator.evaluate(_SUBMIT_CONTROL_JS, timeout=timeout_ms))


_SUBMIT_CONTROL_JS = r"""(el) => !!(el.form && (el.type === 'submit' || el.type === 'image'))"""


_FIELD_INVALID_JS = r"""(el) => el.matches(':invalid') ? ':invalid'
  : (el.getAttribute('aria-invalid') === 'true' ? 'aria-invalid="true"' : '')"""


def _run_expect(
    page,
    step: FlowStep,
    idx: int,
    state: _ViewportState,
    *,
    viewport_tag: str | None,
    cancel: Optional[threading.Event],
) -> AssertionResult:
    """Evaluate one `expect` step and return its result; never raises on failure."""
    expected = _expected_text(step)
    if step.check == CHECK_RESPONSE_STATUS:
        passed, actual = _check_response_status(step, state)
    elif step.check == CHECK_NO_CONSOLE_ERRORS:
        errors = state.errors_since_visit()
        passed = not errors
        actual = "none" if passed else f"{len(errors)}, first: {errors[0]!r}"
    else:
        passed, actual = _poll_check(page, step, cancel)
    actual = _clip(actual)
    verdict = ASSERTION_PASS if passed else ASSERTION_FAILED
    message = (
        f"{step.check}: {expected}"
        if passed
        else f"{step.check}: expected {expected}; got {actual}"
    )
    return AssertionResult(
        step_index=idx,
        check=step.check,
        verdict=verdict,
        message=message,
        expected=expected,
        actual=actual,
        viewport=viewport_tag,
    )


def _expected_text(step: FlowStep) -> str:
    if step.check == CHECK_URL:
        return f"URL containing {step.value!r}"
    if step.check == CHECK_TEXT_VISIBLE:
        where = f" in {step.selector}" if step.selector else ""
        return f"text {step.text!r} visible{where}"
    if step.check == CHECK_ELEMENT_VISIBLE:
        return f"{step.selector} visible"
    if step.check == CHECK_ELEMENT_HIDDEN:
        return f"{step.selector} hidden"
    if step.check == CHECK_FIELD_INVALID:
        return f"{step.selector} invalid"
    if step.check == CHECK_RESPONSE_STATUS:
        return f"status {step.status}"
    return "no console or page errors since the last visit"


def _check_response_status(step: FlowStep, state: _ViewportState) -> tuple[bool, str]:
    if not state.submitted:
        return False, "no submit has run in this viewport"
    if state.response is None:
        return False, "the last submit got no response"
    status, url = state.response
    want = step.status or ""
    if want.endswith("xx"):
        passed = status // 100 == int(want[0])
    else:
        passed = status == int(want)
    return passed, f"{status} from {url}"


def _poll_check(page, step: FlowStep, cancel: Optional[threading.Event]) -> tuple[bool, str]:
    """Retry a page check until it passes or its timeout runs out."""
    from playwright.sync_api import Error as PlaywrightError

    probe = _PROBES[step.check]
    deadline = time.monotonic() + (step.timeout_s or DEFAULT_EXPECT_TIMEOUT_S)
    while True:
        _check_cancel(cancel)
        try:
            passed, actual = probe(page, step)
        except PlaywrightError as exc:
            passed, actual = False, f"error: {str(exc).splitlines()[0]}"
        if passed or time.monotonic() >= deadline:
            return passed, actual
        try:
            page.wait_for_timeout(_EXPECT_POLL_MS)
        except PlaywrightError:
            time.sleep(_EXPECT_POLL_MS / 1000)


def _visible_count(locator) -> tuple[int, int]:
    """(matches, visible matches), probing at most `_EXPECT_MAX_PROBED` elements."""
    count = locator.count()
    visible = sum(1 for i in range(min(count, _EXPECT_MAX_PROBED)) if locator.nth(i).is_visible())
    return count, visible


def _describe_matches(count: int, visible: int) -> str:
    if count == 0:
        return "no element matches"
    noun = "match" if count == 1 else "matches"
    return f"{count} {noun}, {visible} visible"


def _probe_url(page, step: FlowStep) -> tuple[bool, str]:
    return step.value in page.url, page.url


def _probe_text_visible(page, step: FlowStep) -> tuple[bool, str]:
    scope = page.locator(step.selector) if step.selector else page
    count, visible = _visible_count(scope.get_by_text(step.text))
    if count == 0:
        return False, "text not found"
    return visible > 0, _describe_matches(count, visible)


def _probe_element_visible(page, step: FlowStep) -> tuple[bool, str]:
    count, visible = _visible_count(page.locator(step.selector))
    return visible > 0, _describe_matches(count, visible)


def _probe_element_hidden(page, step: FlowStep) -> tuple[bool, str]:
    count, visible = _visible_count(page.locator(step.selector))
    return visible == 0, _describe_matches(count, visible)


def _probe_field_invalid(page, step: FlowStep) -> tuple[bool, str]:
    locator = page.locator(step.selector)
    if locator.count() == 0:
        return False, "no element matches"
    signal = locator.first.evaluate(_FIELD_INVALID_JS, timeout=1000)
    return bool(signal), signal or "valid"


_PROBES: dict[str, Callable[..., tuple[bool, str]]] = {
    CHECK_URL: _probe_url,
    CHECK_TEXT_VISIBLE: _probe_text_visible,
    CHECK_ELEMENT_VISIBLE: _probe_element_visible,
    CHECK_ELEMENT_HIDDEN: _probe_element_hidden,
    CHECK_FIELD_INVALID: _probe_field_invalid,
}


def _clip(text: str) -> str:
    text = strip_marks(text)
    return text if len(text) <= _EXPECT_ACTUAL_MAX else text[: _EXPECT_ACTUAL_MAX - 3] + "..."


def _mark_masks(page, mark: str, *, full_page: bool) -> list[MaskRegion]:
    """Masks over each place the page shows this run's `unique` mark, which
    differs from run to run; none when the page can't be read."""
    from playwright.sync_api import Error as PlaywrightError

    try:
        boxes = page.evaluate(MARK_BOXES_JS, [mark, full_page])
    except PlaywrightError:
        return []
    regions = []
    for box in boxes or ():
        x, y = int(box["x"]), int(box["y"])
        width = int(round(box["x"] + box["width"])) - x
        height = int(round(box["y"] + box["height"])) - y
        if width > 0 and height > 0:
            regions.append(MaskRegion(x=max(x, 0), y=max(y, 0), width=width, height=height, source="unique"))
    return regions


def _resolve_selector_masks(
    page, selectors: tuple[str, ...], *, timeout_ms: int
) -> list[MaskRegion]:
    """Resolve each selector to bounding boxes for every matching element.

    Missing matches are silently skipped — a selector that resolves to nothing
    contributes no masks but does not fail the capture, because the page may
    legitimately render the volatile region only on some paths.
    """
    regions: list[MaskRegion] = []
    for selector in selectors:
        locator = page.locator(selector)
        try:
            count = locator.count()
        except Exception:
            continue
        for i in range(count):
            try:
                box = locator.nth(i).bounding_box(timeout=timeout_ms)
            except Exception:
                box = None
            if not box:
                continue
            width = int(round(box["width"]))
            height = int(round(box["height"]))
            if width <= 0 or height <= 0:
                continue
            regions.append(
                MaskRegion(
                    x=int(round(box["x"])),
                    y=int(round(box["y"])),
                    width=width,
                    height=height,
                    source=selector,
                )
            )
    return regions
