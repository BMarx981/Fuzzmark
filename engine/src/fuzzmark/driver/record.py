"""Recording: the user browses the site in a visible window, and what they do
becomes the steps a walk would write.

A recording opens Chromium at the project's first viewport with its saved
login, replays the journey so far with recording off, then records from the
page that leaves it on. A script in every page matches what the user does
against `extract_ctas` and `extract_fields` at that moment, so each step's
selector is one extraction gives:

- a click on a link or button is an `interact` click (on a list item, this
  item, as the journey builder's default);
- a field left with a new value, or Enter in it, is a `fill`;
- a select, checkbox, or radio is an `interact` with its value or action;
- Enter that sends a form is a click on the button it sends with;
- scrolling is a scroll to the bottom, only when it loads more of the page.

A password or file field is never read and records nothing. A click on
something extraction doesn't find, a typed address, Back, Forward, a
reload, a link that opens a new tab, or a link to another host records
nothing and leaves a note saying why; a new tab is closed.

A recording keeps a walk's rules: a navigation to another host is answered
with "204 No Content", form vendors are blocked unless the project names a
sandbox, and where the guard refuses submits (production) a submit is
stopped in the page before it is sent, and a security value typed into a
field is not recorded. The MCP tools never open a recording: it needs a
person at the window.
"""

from __future__ import annotations

import json
import threading
import time
from collections import deque
from dataclasses import dataclass, field
from typing import Any, Callable, Optional
from urllib.parse import urlsplit

from ..extractor.ctas import _EXTRACT_CTAS_JS
from ..extractor.fields import _EXTRACT_JS as _EXTRACT_FIELDS_JS
from ..jobs import JobCancelled
from .guard import GuardRefused
from .models import CHECK, CLICK, FILL, INTERACT, SCROLL, SCROLL_BOTTOM, SELECT_OPTION, UNCHECK, VISIT
from .payloads import has_placeholder
from .walk import WalkConfig, WalkDriver, WalkError, _parse, parse_replay

EventCallback = Callable[[dict], None]

BINDING = "__fuzzmarkRecord"
POLL_MS = 100
SETTLE_MS = 300
NOTE_REPEAT_S = 2.0
DEFAULT_TIMEOUT_S = 3600.0
WINDOW_CHROME_PX = 88

STOPPED_DONE = "done"
STOPPED_CLOSED = "closed"
STOPPED_TIMEOUT = "timeout"

NOTE_NOT_CLICKABLE = "not-clickable"
NOTE_NEW_TAB = "new-tab"
NOTE_TYPED_ADDRESS = "typed-address"
NOTE_BACK_FORWARD = "back-forward"
NOTE_RELOAD = "reload"
NOTE_OFF_SITE = "off-site"
NOTE_PASSWORD = "password"
NOTE_FILE = "file"
NOTE_SUBMIT_STOPPED = "submit-stopped"
NOTE_SECURITY_REFUSED = "security-refused"
NOTE_PLACEHOLDER = "placeholder"
NOTE_ENTER_NO_BUTTON = "enter-no-button"


@dataclass
class RecordResult:
    """What a recording wrote.

    `steps` are the recorded steps in order, after the journey replayed
    first. `entries` carry each step with what the builder shows beside it:
    the name of what was clicked or filled and, for a list item, its list.
    `replayed` and `failed_at` say how the journey so far replayed, as a
    walk's rebuild does. `stopped` is `done`, `closed` (the window), or
    `timeout`.
    """

    steps: list[dict]
    entries: list[dict]
    replayed: list[dict]
    failed_at: Optional[int]
    stopped: str
    notes: list[dict] = field(default_factory=list)

    def to_dict(self) -> dict:
        return {
            "steps": self.steps,
            "entries": self.entries,
            "replayed": self.replayed,
            "failed_at": self.failed_at,
            "stopped": self.stopped,
            "notes": self.notes,
        }


def record(
    config: WalkConfig,
    url: str,
    *,
    steps: Optional[list] = None,
    done: Optional[threading.Event] = None,
    cancel: Optional[threading.Event] = None,
    on_event: Optional[EventCallback] = None,
    timeout_s: float = DEFAULT_TIMEOUT_S,
    actor: Optional[Callable[[Any], None]] = None,
) -> RecordResult:
    """Replay `steps` (or open `url`), then record until the user is done.

    The recording ends when `done` is set, the window is closed, or
    `timeout_s` runs out; `cancel` raises `JobCancelled`. `actor`, when
    given, is called with the page once recording starts and stands in for
    the user: without `done` the recording ends when it returns, and with
    it the recording goes on as it would for the user.
    """
    journey = parse_replay(steps if steps else [{"kind": VISIT, "url": url}], config.base_url)
    session = _Session(config, on_event)
    return session.run(journey, done=done, cancel=cancel, timeout_s=timeout_s, actor=actor)


class _Session:
    def __init__(self, config: WalkConfig, on_event: Optional[EventCallback]) -> None:
        self.config = config
        self.guard = config.guard
        self.stop_submits = config.guard.blocks_submit(config.base_url)
        self.on_event = on_event
        self.queue: deque = deque()
        self.recording = False
        self.entries: list[dict] = []
        self.notes: list[dict] = []
        self.last_url: Optional[str] = None
        self.last_note: tuple[Optional[str], float] = (None, 0.0)
        self.driver = WalkDriver(config, prepare=self._prepare, on_left=self._left)

    def run(self, journey, *, done, cancel, timeout_s, actor) -> RecordResult:
        from playwright.sync_api import sync_playwright

        width, height = self.config.viewport
        args = [] if self.config.headless else [f"--window-size={width},{height + WINDOW_CHROME_PX}"]
        with sync_playwright() as pw:
            browser = pw.chromium.launch(headless=self.config.headless, args=args)
            self.driver.browser = browser
            try:
                replayed, _kept, failed_at = self.driver.replay(journey)
                page = self.driver.page
                page.on("framenavigated", lambda frame: self._navigated(page, frame))
                self.driver.context.on("page", lambda other: self.queue.append(("tab", other)))
                self._start(page)
                self._emit({
                    "event": "recording_started",
                    "url": page.url,
                    "replayed": replayed,
                    "failed_at": failed_at,
                })
                if actor is not None:
                    actor(page)
                if actor is not None and done is None:
                    stopped = STOPPED_CLOSED if page.is_closed() else STOPPED_DONE
                else:
                    stopped = self._wait(page, browser, done, cancel, timeout_s)
                if stopped == STOPPED_DONE:
                    self._flush(page)
                self._drain()
            finally:
                self.driver.close_context()
                browser.close()
        steps = [e["step"] for e in self.entries]
        return RecordResult(
            steps=steps,
            entries=list(self.entries),
            replayed=replayed,
            failed_at=failed_at,
            stopped=stopped,
            notes=list(self.notes),
        )

    def _prepare(self, context) -> None:
        context.expose_binding(BINDING, self._binding)
        context.add_init_script(recorder_script(stop_submits=self.stop_submits))
        if self.stop_submits:
            def _stop_sends(route) -> None:
                request = route.request
                if request.is_navigation_request() and request.method != "GET":
                    route.abort()
                    return
                route.fallback()

            context.route("**/*", _stop_sends)

    def _binding(self, source: dict, payload: Any) -> None:
        if source.get("page") is self.driver.page and isinstance(payload, dict):
            self.queue.append(("msg", payload))

    def _left(self, url: str) -> None:
        self.queue.append(("msg", {"type": "note", "reason": NOTE_OFF_SITE, "href": url}))

    def _navigated(self, page, frame) -> None:
        if frame == page.main_frame:
            self.queue.append(("nav", frame.url))

    def _start(self, page) -> None:
        """Drop what the replay set off, then start recording on this page."""
        from playwright.sync_api import Error as PlaywrightError

        try:
            page.wait_for_timeout(SETTLE_MS)
            page.evaluate("() => window.__fzmRec && window.__fzmRec.reset()")
        except PlaywrightError:
            pass
        for kind, item in list(self.queue):
            if kind == "tab":
                _close(item)
        self.queue.clear()
        self.last_url = page.url
        self.recording = True

    def _wait(self, page, browser, done, cancel, timeout_s) -> str:
        from playwright.sync_api import Error as PlaywrightError

        deadline = time.monotonic() + timeout_s
        while True:
            self._drain()
            if cancel is not None and cancel.is_set():
                raise JobCancelled()
            if done is not None and done.is_set():
                return STOPPED_DONE
            if page.is_closed() or not browser.is_connected():
                return STOPPED_CLOSED
            if time.monotonic() >= deadline:
                return STOPPED_TIMEOUT
            try:
                page.wait_for_timeout(POLL_MS)
            except PlaywrightError:
                if page.is_closed() or not browser.is_connected():
                    return STOPPED_CLOSED

    def _flush(self, page) -> None:
        """Record a value still being typed and a scroll still settling."""
        from playwright.sync_api import Error as PlaywrightError

        try:
            page.evaluate("() => window.__fzmRec && window.__fzmRec.flush()")
            page.wait_for_timeout(SETTLE_MS)
        except PlaywrightError:
            pass

    def _drain(self) -> None:
        while self.queue:
            kind, item = self.queue.popleft()
            if not self.recording:
                continue
            if kind == "tab":
                _close(item)
                self._note(NOTE_NEW_TAB, {})
            elif kind == "nav":
                if item != self.last_url:
                    self.last_url = item
                    self._emit({"event": "page_changed", "url": item})
            else:
                self._message(item)

    def _message(self, msg: dict) -> None:
        kind = msg.get("type")
        url = msg.get("url") or self.last_url or self.config.base_url
        if kind == "note":
            self._note(str(msg.get("reason")), msg)
        elif kind == "click":
            cta = msg.get("cta") or {}
            if msg.get("submits") and self.guard.blocks_submit(url):
                self._note(NOTE_SUBMIT_STOPPED, {"text": cta.get("label")})
                return
            item_list = cta.get("list")
            self._add(
                {"kind": INTERACT, "selector": cta.get("selector"), "action": CLICK},
                target=cta.get("label"),
                item_list=item_list,
                item_selector=cta.get("selector") if item_list else None,
            )
        elif kind == "fill":
            fld = msg.get("field") or {}
            value = msg.get("value")
            if not isinstance(value, str):
                return
            if has_placeholder(value):
                self._note(NOTE_PLACEHOLDER, {})
                return
            try:
                self.guard.check_fill(url, value, step_index=self._index(), selector=fld.get("selector"))
            except GuardRefused as exc:
                self._note(NOTE_SECURITY_REFUSED, {"message": str(exc)})
                return
            raw = {"kind": FILL, "selector": fld.get("selector"), "value": value}
            if fld.get("kind") == "textarea" and value.strip():
                raw["unique"] = True
            self._add(raw, target=_field_name(fld), replace_fill=True)
        elif kind == "check":
            fld = msg.get("field") or {}
            self._add(
                {"kind": INTERACT, "selector": fld.get("selector"),
                 "action": CHECK if msg.get("checked") else UNCHECK},
                target=_field_name(fld),
            )
        elif kind == "radio":
            fld = msg.get("field") or {}
            self._add(
                {"kind": INTERACT, "selector": fld.get("selector"), "action": CHECK},
                target=_field_name(fld),
            )
        elif kind == "select":
            fld = msg.get("field") or {}
            value = msg.get("value")
            if not isinstance(value, str):
                return
            self._add(
                {"kind": INTERACT, "selector": fld.get("selector"), "action": SELECT_OPTION, "value": value},
                target=_field_name(fld),
            )
        elif kind == "scroll":
            last = self.entries[-1]["step"] if self.entries else None
            if last is not None and last.get("kind") == SCROLL and last.get("to") == SCROLL_BOTTOM:
                return
            self._add({"kind": SCROLL, "to": SCROLL_BOTTOM}, target=None)

    def _index(self) -> int:
        return len(self.entries)

    def _add(
        self,
        raw: dict,
        *,
        target: Optional[str],
        item_list: Optional[dict] = None,
        item_selector: Optional[str] = None,
        replace_fill: bool = False,
    ) -> None:
        try:
            step = _parse(raw, self._index()).to_dict()
        except WalkError:
            return
        replaces: Optional[int] = None
        if replace_fill and self.entries:
            last = self.entries[-1]["step"]
            if last.get("kind") == FILL and last.get("selector") == step.get("selector"):
                replaces = len(self.entries) - 1
        entry: dict = {"step": step, "target": target}
        if item_list:
            entry["list"] = item_list
            entry["item_selector"] = item_selector
        if replaces is not None:
            self.entries[replaces] = entry
            index = replaces
        else:
            self.entries.append(entry)
            index = len(self.entries) - 1
        event = {"event": "step_recorded", "index": index, **entry}
        if replaces is not None:
            event["replaces"] = replaces
        self._emit(event)

    def _note(self, reason: str, msg: dict) -> None:
        now = time.monotonic()
        last_reason, at = self.last_note
        if reason == last_reason and now - at < NOTE_REPEAT_S:
            return
        self.last_note = (reason, now)
        note = {"reason": reason, "message": note_text(reason, msg, self.config.base_url)}
        self.notes.append(note)
        self._emit({"event": "recording_note", "after": len(self.entries), **note})

    def _emit(self, event: dict) -> None:
        if self.on_event is not None:
            self.on_event(event)


def _close(page) -> None:
    try:
        page.close()
    except Exception:  # noqa: BLE001
        pass


def _field_name(fld: dict) -> Optional[str]:
    return fld.get("label") or fld.get("name") or fld.get("id")


def _path(url: Optional[str]) -> str:
    if not url:
        return "a page"
    parts = urlsplit(url)
    return (parts.path or "/") + ("?" + parts.query if parts.query else "")


def note_text(reason: str, msg: dict, base_url: str) -> str:
    """What a note says to the user."""
    text = (msg.get("text") or "").strip()
    named = f"“{text}”" if text else "it"
    if reason == NOTE_NOT_CLICKABLE:
        return f"Clicked {named}, which Fuzzmark doesn't find as a link or button, so nothing was recorded."
    if reason == NOTE_NEW_TAB:
        return f"{named[0].upper() + named[1:]} opened a new tab, which a journey can't follow: the tab was closed and nothing was recorded."
    if reason == NOTE_TYPED_ADDRESS:
        return (f"Went to {_path(msg.get('url'))} without a click Fuzzmark recorded (a typed address, a bookmark, "
                "or the page moving on by itself), so a replay won't get there.")
    if reason == NOTE_BACK_FORWARD:
        return f"Went Back or Forward to {_path(msg.get('url'))}, which a replay won't do."
    if reason == NOTE_RELOAD:
        return f"Reloaded {_path(msg.get('url'))}; nothing was recorded."
    if reason == NOTE_OFF_SITE:
        return f"{msg.get('href')} is on another site. A journey stays on {base_url}, so the page stayed where it was."
    if reason == NOTE_PASSWORD:
        return "Password fields aren't recorded: logins come from the project's saved login."
    if reason == NOTE_FILE:
        return "File fields aren't recorded: a journey can't upload files."
    if reason == NOTE_SUBMIT_STOPPED:
        return f"This site is production, so sending the form ({named}) was stopped and not recorded."
    if reason == NOTE_SECURITY_REFUSED:
        return msg.get("message") or "That value is a security payload, which this site refuses; it wasn't recorded."
    if reason == NOTE_PLACEHOLDER:
        return "That value carries the {fzm} placeholder, which only a test run fills in; it wasn't recorded."
    if reason == NOTE_ENTER_NO_BUTTON:
        return "The form was sent with Enter and has no button Fuzzmark can click, so nothing was recorded."
    return reason


def recorder_script(*, stop_submits: bool) -> str:
    """The script every page of a recording runs before its own."""
    config = json.dumps({"stopSubmits": stop_submits})
    return (
        _RECORDER_JS
        .replace("__CONFIG__", config)
        .replace("__CTAS__", _EXTRACT_CTAS_JS)
        .replace("__FIELDS__", _EXTRACT_FIELDS_JS)
    )


_RECORDER_JS = r"""
(() => {
  if (window.__fzmRecFrame) return;
  window.__fzmRecFrame = true;
  const isTop = window === window.top;
  const EXPECT_KEY = '__fzmExpectNav';
  const now = () => Date.now();

  const send = (msg, tries = 0) => {
    const fn = window.__fuzzmarkRecord;
    if (typeof fn === 'function') { fn(msg); return; }
    if (tries < 100) setTimeout(() => send(msg, tries + 1), 50);
  };
  const expectNav = () => { try { sessionStorage.setItem(EXPECT_KEY, String(now())); } catch (_) {} };
  const host = () => { try { return window.top.__fzmRec || null; } catch (_) { return null; } };
  const realTarget = (e) => (e.composedPath && e.composedPath()[0]) || e.target;
  const pathOf = (e) => (e.composedPath ? e.composedPath() : [e.target]);

  if (isTop) {
    const CONFIG = __CONFIG__;
    const extractCtas = __CTAS__;
    const extractFields = __FIELDS__;
    const BUTTON_TYPES = new Set(['submit', 'button', 'image', 'reset']);
    const TEXT_TYPES_SKIP = new Set(['password', 'file', 'checkbox', 'radio', 'submit', 'button', 'image', 'reset', 'hidden']);
    const focusValues = new WeakMap();
    const recorded = new WeakMap();
    let lastClick = { el: null, at: 0 };
    let lastStopNote = 0;
    let scrollStart = null;
    let scrollTimer = null;

    const resolve = (sel) => {
      const hops = String(sel).split(' >>> ');
      let scope = document;
      let el = null;
      for (let i = 0; i < hops.length; i++) {
        let part = hops[i];
        const nth = part.match(/ >> nth=(\d+)$/);
        try {
          if (nth) {
            part = part.slice(0, nth.index);
            el = scope.querySelectorAll(part)[Number(nth[1])] || null;
          } else {
            el = scope.querySelector(part);
          }
        } catch (_) { return null; }
        if (!el) return null;
        if (i < hops.length - 1) {
          let next = el.shadowRoot || null;
          if (!next && el.tagName === 'IFRAME') { try { next = el.contentDocument; } catch (_) { next = null; } }
          if (!next) return null;
          scope = next;
        }
      }
      return el;
    };

    const textOf = (el) => {
      const t = ((el && (el.innerText || el.textContent || el.value || el.getAttribute && el.getAttribute('aria-label'))) || '');
      return String(t).replace(/\s+/g, ' ').trim().slice(0, 60);
    };

    const matchCta = (path, target) => {
      let best = null;
      let bestEl = null;
      for (const c of extractCtas()) {
        const el = resolve(c.selector);
        if (!el) continue;
        if (path.includes(el) || (el.contains && target && el.contains(target))) {
          if (!bestEl || (bestEl.contains && bestEl.contains(el))) { best = c; bestEl = el; }
        }
      }
      return best ? { cta: best, el: bestEl } : null;
    };

    const matchField = (target) => {
      for (const f of extractFields()) {
        if (resolve(f.selector) === target) return f;
      }
      return null;
    };

    const inField = (path) => path.some((n) => n && n.tagName && (
      (n.tagName === 'INPUT' && !BUTTON_TYPES.has((n.type || '').toLowerCase()))
      || n.tagName === 'SELECT' || n.tagName === 'TEXTAREA' || n.tagName === 'OPTION' || n.tagName === 'LABEL'
    ));

    const looksClickable = (path, target) => {
      if (path.some((n) => n && n.nodeType === 1 && (
        n.tagName === 'A' || n.tagName === 'BUTTON' || n.hasAttribute('onclick')
        || ['button', 'link', 'menuitem', 'tab', 'option'].includes((n.getAttribute('role') || '').toLowerCase())
      ))) return true;
      try { return target && target.nodeType === 1 && getComputedStyle(target).cursor === 'pointer'; } catch (_) { return false; }
    };

    const sendsForm = (el) => {
      if (!el || !el.tagName) return false;
      const type = (el.getAttribute('type') || '').toLowerCase();
      if (el.tagName === 'BUTTON') return !!el.form && (type === '' || type === 'submit');
      if (el.tagName === 'INPUT') return !!el.form && (type === 'submit' || type === 'image');
      return false;
    };

    const offSite = (el) => {
      const a = el && el.closest ? el.closest('a[href]') : null;
      if (!a) return null;
      try {
        const to = new URL(a.href, location.href);
        if ((to.protocol === 'http:' || to.protocol === 'https:') && to.hostname !== location.hostname) return to.href;
      } catch (_) {}
      return null;
    };

    const opensNewTab = (e, el) => {
      if (e.metaKey || e.ctrlKey || e.shiftKey || e.button === 1) return true;
      const a = el && el.closest ? el.closest('a[href]') : null;
      const target = a ? (a.getAttribute('target') || '').toLowerCase() : '';
      return !!target && !['_self', '_top', '_parent'].includes(target);
    };

    const height = () => Math.max(
      document.documentElement ? document.documentElement.scrollHeight : 0,
      document.body ? document.body.scrollHeight : 0,
    );

    const flushScroll = () => {
      if (scrollTimer) { clearTimeout(scrollTimer); scrollTimer = null; }
      if (scrollStart !== null && height() > scrollStart + 4) send({ type: 'scroll', url: location.href });
      scrollStart = null;
    };

    const stopNote = (text) => {
      if (now() - lastStopNote < 500) return;
      lastStopNote = now();
      send({ type: 'note', reason: 'submit-stopped', text: text, url: location.href });
    };

    const recordValue = (t, f) => {
      const field = f || matchField(t);
      if (!field) return;
      const v = t.value;
      const before = recorded.has(t) ? recorded.get(t) : focusValues.get(t);
      if (v === before) return;
      recorded.set(t, v);
      send({ type: 'fill', field: field, value: v, url: location.href });
    };

    const isTextEntry = (t) => t && (
      t.tagName === 'TEXTAREA'
      || (t.tagName === 'INPUT' && !TEXT_TYPES_SKIP.has((t.type || 'text').toLowerCase()))
    );

    const rec = {
      click(e, path, target) {
        if (e.button !== undefined && e.button !== 0 && e.button !== 1) return;
        flushScroll();
        if (inField(path)) return;
        const hit = matchCta(path, target);
        if (!hit) {
          if (looksClickable(path, target)) send({ type: 'note', reason: 'not-clickable', text: textOf(target), url: location.href });
          return;
        }
        const away = offSite(hit.el);
        if (away) {
          send({ type: 'note', reason: 'off-site', href: away, url: location.href });
          return;
        }
        if (opensNewTab(e, hit.el)) {
          send({ type: 'note', reason: 'new-tab', text: hit.cta.label || textOf(hit.el), url: location.href });
          return;
        }
        const submits = !!hit.cta.form || sendsForm(hit.el);
        if (submits && CONFIG.stopSubmits) {
          e.preventDefault();
          e.stopImmediatePropagation();
          stopNote(hit.cta.label || textOf(hit.el));
          return;
        }
        lastClick = { el: hit.el, at: now() };
        expectNav();
        send({ type: 'click', cta: hit.cta, submits: submits, url: location.href });
      },
      submit(e) {
        expectNav();
        if (CONFIG.stopSubmits) {
          e.preventDefault();
          e.stopImmediatePropagation();
          stopNote(e.submitter ? textOf(e.submitter) : '');
          return;
        }
        const submitter = e.submitter || null;
        if (submitter && lastClick.el === submitter && now() - lastClick.at < 2000) return;
        if (submitter) {
          const hit = matchCta([submitter], submitter);
          if (hit) { send({ type: 'click', cta: hit.cta, submits: true, url: location.href }); return; }
        }
        send({ type: 'note', reason: 'enter-no-button', url: location.href });
      },
      focusin(target) {
        if (isTextEntry(target)) focusValues.set(target, target.value);
      },
      keydown(e, target) {
        if (e.key !== 'Enter') return;
        expectNav();
        if (target && target.tagName === 'INPUT' && isTextEntry(target)) recordValue(target);
      },
      change(target) {
        if (!target || !target.tagName) return;
        if (target.tagName === 'INPUT') {
          const type = (target.type || 'text').toLowerCase();
          if (type === 'password') { send({ type: 'note', reason: 'password', url: location.href }); return; }
          if (type === 'file') { send({ type: 'note', reason: 'file', url: location.href }); return; }
          const f = matchField(target);
          if (!f) return;
          if (type === 'checkbox') { send({ type: 'check', field: f, checked: !!target.checked, url: location.href }); return; }
          if (type === 'radio') { if (target.checked) send({ type: 'radio', field: f, url: location.href }); return; }
          recordValue(target, f);
        } else if (target.tagName === 'SELECT') {
          const f = matchField(target);
          if (f) send({ type: 'select', field: f, value: target.value, url: location.href });
        } else if (target.tagName === 'TEXTAREA') {
          recordValue(target);
        }
      },
      scrolled() {
        if (scrollStart === null) scrollStart = height();
        if (scrollTimer) clearTimeout(scrollTimer);
        scrollTimer = setTimeout(flushScroll, 1500);
      },
      flush() {
        flushScroll();
        let a = document.activeElement;
        while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement;
        if (a && a.tagName === 'IFRAME') { try { a = a.contentDocument.activeElement; } catch (_) { a = null; } }
        if (isTextEntry(a)) recordValue(a);
      },
      reset() {
        if (scrollTimer) clearTimeout(scrollTimer);
        scrollTimer = null;
        scrollStart = null;
      },
    };
    window.__fzmRec = rec;

    window.addEventListener('scroll', () => rec.scrolled(), { capture: true, passive: true });

    let navType = 'navigate';
    try {
      const nav = performance.getEntriesByType('navigation')[0];
      if (nav && nav.type) navType = nav.type;
    } catch (_) {}
    let expected = false;
    try {
      expected = now() - Number(sessionStorage.getItem(EXPECT_KEY) || 0) < 15000;
    } catch (_) {}
    if (navType === 'reload') send({ type: 'note', reason: 'reload', url: location.href });
    else if (navType === 'back_forward') send({ type: 'note', reason: 'back-forward', url: location.href });
    else if (!expected) send({ type: 'note', reason: 'typed-address', url: location.href });
    window.addEventListener('pageshow', (e) => {
      if (e.persisted) send({ type: 'note', reason: 'back-forward', url: location.href });
    }, true);
    window.addEventListener('popstate', () => {
      send({ type: 'note', reason: 'back-forward', url: location.href });
    }, true);
  }

  window.addEventListener('click', (e) => { const r = host(); if (r) r.click(e, pathOf(e), realTarget(e)); }, true);
  window.addEventListener('auxclick', (e) => { const r = host(); if (r && e.button === 1) r.click(e, pathOf(e), realTarget(e)); }, true);
  window.addEventListener('submit', (e) => { const r = host(); if (r) r.submit(e); }, true);
  window.addEventListener('focusin', (e) => { const r = host(); if (r) r.focusin(realTarget(e)); }, true);
  window.addEventListener('keydown', (e) => { const r = host(); if (r) r.keydown(e, realTarget(e)); }, true);
  window.addEventListener('change', (e) => { const r = host(); if (r) r.change(realTarget(e)); }, true);
})();
"""
