"""Execute a `Test` flow in a real Playwright session.

One browser launch per run. If the test declares viewports, the flow runs once
per viewport in its own context; otherwise it runs once at the runner's default
viewport (legacy single-viewport behavior). Screenshots from `capture` steps
land at `<out>/<viewport>/<step>.png` when viewports are configured, or flat
`<out>/<step>.png` when not.
"""

from __future__ import annotations

import threading
import time
from pathlib import Path
from typing import Callable, Optional

from ..capture import ConsoleMessage, FailedRequest
from ..compare import MaskRegion
from ..jobs import JobCancelled
from .guard import Guard
from .models import (
    CAPTURE,
    CLICK,
    FILL,
    HONEYPOT,
    INTERACT,
    SELECT_OPTION,
    SPAM_OVER_CAP,
    SPAM_PASSED_ON_RETRY,
    SPAM_REJECTED_AGAIN,
    SUBMIT,
    VISIT,
    WAIT,
    CaptureArtifact,
    FlowStep,
    RunResult,
    SpamCheck,
    Test,
    Viewport,
)


_CONSOLE_LEVELS_TRACKED = {"error", "warning"}

_ACTION_REQUEST_TYPES = {"fetch", "xhr"}
_ACTION_REQUEST_TIMEOUT_MS = 10000
_ACTION_QUIET_MS = 150
_ACTION_POLL_MS = 50

_SPAM_RETRY_MAX_S = 60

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
) -> None:
    """Retry a click once after the delay a spam time-limit rejection asks for.

    Drupal Honeypot raises its limit with each failed submission from the same
    visitor and states the new limit in its error, so a fixed `wait` step that
    once sufficed starts failing. Honoring the stated delay (plus one second
    for its whole-second clock) and clicking again gets the real submission
    result. Each rejection is recorded, and delays over `_SPAM_RETRY_MAX_S`
    are recorded without a retry.
    """
    wait_s = _honeypot_wait_seconds(page, timeout_ms=timeout_ms)
    if wait_s is None:
        return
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
) -> RunResult:
    """Drive `test` against a fresh browser and return a `RunResult`.

    When the test declares `viewports`, the flow runs once per viewport in its
    own context; the `viewport` argument is ignored in that case. When the test
    declares none, the flow runs once at the supplied `viewport` and capture
    artifacts are untagged.

    When `test.session` is set it overrides `session`; otherwise the kwarg is
    used. The resolved session path is replayed into each per-viewport context
    so authenticated flows reuse the captured cookies and origins.

    `on_event` (optional) receives progress events as the flow runs — see the
    `event=...` strings below. `cancel` (optional) is a `threading.Event`
    polled between steps; setting it makes the next step raise `JobCancelled`,
    which propagates out of `run_flow` after the browser is closed.

    `guard` (optional) decides what the run may do on a production host; with
    none, a default guard with no allowances judges hosts by the host table
    alone. It checks the whole flow before the browser starts, then each
    submit, submit-button click, and security fill against the live page URL,
    raising `GuardRefused` on a refusal.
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

    _emit(
        on_event,
        {
            "event": "started",
            "test_name": test.name,
            "total_steps": len(viewports) * len(test.flow),
            "viewports": [vp.name for vp in viewports] if tag_with_viewport else [],
        },
    )

    with sync_playwright() as pw:
        browser = pw.chromium.launch(
            headless=headless,
            slow_mo=slow_mo_ms if slow_mo_ms > 0 else 0,
        )
        try:
            for vp in viewports:
                vp_out = out_dir / vp.name if tag_with_viewport else out_dir
                vp_out.mkdir(parents=True, exist_ok=True)
                _run_one_viewport(
                    browser,
                    test,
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
                    on_event=on_event,
                    cancel=cancel,
                    spam_checks=spam_checks,
                    guard=guard,
                )
        finally:
            browser.close()

    return RunResult(
        test_name=test.name,
        captures=captures,
        console_errors=console_errors,
        page_errors=page_errors,
        failed_requests=failed_requests,
        spam_checks=spam_checks,
        environment=guard.describe(test),
    )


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
) -> None:
    context = browser.new_context(
        viewport={"width": vp.width, "height": vp.height},
        storage_state=session,
    )
    page = context.new_page()
    viewport_tag = vp.name if tag_with_viewport else None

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

    try:
        for idx, step in enumerate(test.flow):
            _check_cancel(cancel)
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
            )
            _emit(
                on_event,
                {
                    "event": "step_finished",
                    "index": idx,
                    "kind": step.kind,
                    "viewport": viewport_tag,
                },
            )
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
) -> None:
    guard = guard if guard is not None else Guard()

    if step.kind == VISIT:
        page.goto(step.url, wait_until=wait_until, timeout=timeout_ms)
        _settle(page, timeout_ms=timeout_ms)
        return

    if step.kind == FILL:
        if guard.is_security_value(step.value):
            guard.check_fill(page.url, step.value, step_index=idx, selector=step.selector)
        locator = page.locator(step.selector)
        _scroll_into_view(locator, timeout_ms=timeout_ms)
        locator.fill(step.value or "", timeout=timeout_ms)
        return

    def _click_again(settle: bool = False) -> None:
        locator = page.locator(step.selector)
        _scroll_into_view(locator, timeout_ms=timeout_ms)
        _perform_action(
            page,
            tracker,
            lambda: locator.click(timeout=timeout_ms),
            timeout_ms=timeout_ms,
            cancel=cancel,
        )
        if settle:
            _settle(page, timeout_ms=timeout_ms)

    if step.kind == INTERACT:
        locator = page.locator(step.selector)
        _scroll_into_view(locator, timeout_ms=timeout_ms)
        if step.action == CLICK:
            if guard.blocks_submit(page.url) and _is_submit_control(
                locator, timeout_ms=timeout_ms
            ):
                guard.check_submit(
                    page.url, step_index=idx, selector=step.selector, clicked=True
                )
            action = lambda: locator.click(timeout=timeout_ms)
        elif step.action == SELECT_OPTION:
            action = lambda: locator.select_option(step.value, timeout=timeout_ms)
        else:
            action = lambda: getattr(locator, step.action)(timeout=timeout_ms)
        _perform_action(page, tracker, action, timeout_ms=timeout_ms, cancel=cancel)
        if step.action == CLICK:
            _honor_spam_wait(
                page,
                step,
                idx,
                _click_again,
                timeout_ms=timeout_ms,
                viewport_tag=viewport_tag,
                spam_checks=spam_checks,
                on_event=on_event,
                cancel=cancel,
            )
        return

    if step.kind == SUBMIT:
        guard.check_submit(page.url, step_index=idx, selector=step.selector)
        _click_again(settle=True)
        _honor_spam_wait(
            page,
            step,
            idx,
            lambda: _click_again(settle=True),
            timeout_ms=timeout_ms,
            viewport_tag=viewport_tag,
            spam_checks=spam_checks,
            on_event=on_event,
            cancel=cancel,
        )
        return

    if step.kind == CAPTURE:
        _settle(page, timeout_ms=timeout_ms)
        path = out_dir / f"{step.name}.png"
        page.screenshot(path=str(path), full_page=step.full_page)
        masks = tuple(step.mask_regions) + tuple(
            _resolve_selector_masks(page, step.mask_selectors, timeout_ms=timeout_ms)
        )
        captures.append(
            CaptureArtifact(
                name=step.name,
                step_index=idx,
                screenshot_path=str(path),
                masks=masks,
                viewport=viewport_tag,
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

    raise AssertionError(f"unreachable: unknown step kind {step.kind!r}")


def _is_submit_control(locator, *, timeout_ms: int) -> bool:
    """True when the element submits its form when clicked.

    A `<button>` with no `type` defaults to submit, so `el.type` covers it.
    Only asked when the guard would refuse a submit on the current host.
    """
    return bool(locator.evaluate(_SUBMIT_CONTROL_JS, timeout=timeout_ms))


_SUBMIT_CONTROL_JS = r"""(el) => !!(el.form && (el.type === 'submit' || el.type === 'image'))"""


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
