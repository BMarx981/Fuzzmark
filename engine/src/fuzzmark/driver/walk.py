"""Walks: a live browser the journey builder drives one step at a time.

A walk opens a project URL with the project's saved login and first
viewport, then runs one step at a time (visit, fill, interact, submit,
scroll, wait) and answers with the page it reached: its URL, title, a
full-page screenshot, and its links, buttons, and fields as `extract_ctas`
and `extract_fields` give them, each with its box on the screenshot. The
steps come back as a test would save them, so a journey is saved as a test.

Rebuilding replays given steps in a fresh browser context, for an edited
earlier step or a walk that timed out; it stops at the first step that no
longer works and says which. It answers with every page the steps leave, as
it was just before, so the journey builder can show each one. Capture and expect steps are kept but skipped,
since they change nothing in the browser.

A walk follows the environment guard as a run does: on production it
refuses submits and security values. Form vendors are blocked unless the
project names a sandbox. A navigation to another host is answered with
"204 No Content", which leaves the page where it was, so a journey stays on
the project's site. A fill into a password field is refused, since logins
come from the project's saved login, and so is a value with the `{fzm}`
placeholder, which only a test run fills in.

A visit after the start goes to a page by its address. It is refused for the
reasons adding a page to the project is, and when it can't be opened or
redirects to another host, the walk stays on the page it was on. The start
is only checked to be on the project's host.

Playwright objects belong to the thread that made them, so each walk owns a
thread that runs its commands in order. At most `MAX_WALKS` are open:
opening another closes the one used least recently. A walk idle for
`IDLE_S` seconds is closed. Screenshots go under the project's `.fuzzmark/`
folder, which git ignores, because they can show logged-in pages; closing a
walk deletes them.
"""

from __future__ import annotations

import concurrent.futures
import contextlib
import queue
import secrets
import shutil
import struct
import threading
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Iterator, Optional

from ..extractor.ctas import _EXTRACT_CTAS_JS, _to_cta
from ..extractor.fields import _EXTRACT_JS as _EXTRACT_FIELDS_JS, _to_field
from ..extractor.models import CTA, Field
from ..project.environment import same_host
from ..project.vendors import vendor_url_pattern
from .flow import _parse_step
from .guard import Guard
from .models import (
    CAPTURE,
    CLICK,
    EXPECT,
    FILL,
    INTERACT,
    SCROLL,
    SELECT_OPTION,
    SUBMIT,
    VISIT,
    WAIT,
    FlowStep,
)
from .payloads import has_placeholder
from .runner import (
    _ActionRequestTracker,
    _is_submit_control,
    _max_length,
    _perform_action,
    _scroll_to_bottom,
    _settle,
    matches_nothing,
)
from .unique import new_mark, with_mark
from ..scanner.addresses import AddressRefused, check_page_address
from ..scanner.titles import short_title

MAX_WALKS = 2
IDLE_S = 15 * 60
STEP_TIMEOUT_MS = 10_000
CALL_TIMEOUT_S = 120.0
BOX_TIMEOUT_MS = 500

WALK_STEP_KINDS = (VISIT, FILL, INTERACT, SUBMIT, SCROLL, WAIT)
SKIPPED_KINDS = (CAPTURE, EXPECT)

STEP_OK = "ok"
STEP_FAILED = "failed"
STEP_SKIPPED = "skipped"
STEP_NOT_RUN = "not-run"

_WALKS_DIR = ("walks",)
_PASSWORD_JS = "(el) => el.type === 'password'"
_SCROLL_JS = "() => [window.scrollX, window.scrollY]"


class WalkError(Exception):
    """A walk request that can't be carried out, with the HTTP status to answer."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.message = message


@dataclass(frozen=True)
class WalkConfig:
    """What a walk needs from its project."""

    base_url: str
    project_file: str
    viewport: tuple[int, int]
    session: Optional[str]
    guard: Guard
    headless: bool = True
    title_suffix: Optional[str] = None
    """The site name the saved scan's titles end with, left off page titles."""
    login_url: Optional[str] = None
    """The project's own login page, which no visit after the start goes to."""


class WalkDriver:
    """A walk's browser context and the code that runs one step in it.

    A walk and a recording share it, so a recording replays a journey
    exactly as a walk does. `prepare` runs on each new context before its
    page opens; `on_left` hears each navigation to another host, which is
    answered with "204 No Content".
    """

    def __init__(
        self,
        config: WalkConfig,
        *,
        prepare: Optional[Callable[[Any], None]] = None,
        on_left: Optional[Callable[[str], None]] = None,
    ) -> None:
        self.config = config
        self.browser = None
        self.context = None
        self.page = None
        self.tracker: Optional[_ActionRequestTracker] = None
        self.left_for: Optional[str] = None
        self.mark = new_mark()
        self._prepare = prepare
        self._on_left = on_left

    def new_context(self) -> None:
        self.close_context()
        self.mark = new_mark()
        width, height = self.config.viewport
        kwargs: dict = {"viewport": {"width": width, "height": height}}
        if self.config.session:
            kwargs["storage_state"] = self.config.session
        context = self.browser.new_context(**kwargs)
        guard = self.config.guard

        def _on_navigation(route) -> None:
            request = route.request
            if _leaves_site(request, self.config.base_url):
                self.left_for = request.url
                if self._on_left is not None:
                    self._on_left(request.url)
                route.fulfill(status=204, body="")
                return
            route.fallback()

        def _on_vendor(route) -> None:
            if guard.vendor_block(route.request.method, route.request.url) is not None:
                route.abort()
                return
            route.fallback()

        context.route("**/*", _on_navigation)
        if not guard.allow_vendor_submit:
            context.route(vendor_url_pattern(guard.vendor_rules), _on_vendor)
        if self._prepare is not None:
            self._prepare(context)
        page = context.new_page()
        tracker = _ActionRequestTracker()
        tracker.attach(page)
        self.context, self.page, self.tracker = context, page, tracker

    def close_context(self) -> None:
        if self.context is not None:
            try:
                self.context.close()
            except Exception:  # noqa: BLE001
                pass
        self.context = self.page = self.tracker = None

    def run(self, step: FlowStep, index: int) -> None:
        """Run one step in the page, raising `WalkError` when it can't."""
        from playwright.sync_api import Error as PlaywrightError

        page, tracker = self.page, self.tracker
        guard = self.config.guard
        self.left_for = None
        try:
            if step.kind == VISIT and index > 0:
                self._go_to(step.url, index)
            elif step.kind == VISIT:
                page.goto(step.url, wait_until="domcontentloaded", timeout=STEP_TIMEOUT_MS * 3)
                _settle(page, timeout_ms=STEP_TIMEOUT_MS)
            elif step.kind == FILL:
                if has_placeholder(step.value):
                    raise WalkError(400, f"step {index}: the value carries the {{fzm}} placeholder, which only a test run fills in")
                guard.check_fill(page.url, step.value, step_index=index, selector=step.selector)
                locator = page.locator(step.selector)
                if locator.evaluate(_PASSWORD_JS, timeout=STEP_TIMEOUT_MS):
                    raise WalkError(
                        400,
                        f"step {index}: {step.selector} is a password field; "
                        "logins come from the project's saved login, not from a walk",
                    )
                value = step.value or ""
                if step.unique:
                    value = with_mark(value, self.mark, _max_length(locator, STEP_TIMEOUT_MS))
                _perform_action(
                    page, tracker, lambda: locator.fill(value, timeout=STEP_TIMEOUT_MS),
                    timeout_ms=STEP_TIMEOUT_MS, cancel=None,
                )
            elif step.kind == INTERACT:
                locator = page.locator(step.selector)
                if step.action == CLICK:
                    if _is_submit_control(locator, timeout_ms=STEP_TIMEOUT_MS):
                        guard.check_submit(page.url, step_index=index, selector=step.selector, clicked=True)
                    action = lambda: locator.click(timeout=STEP_TIMEOUT_MS)
                elif step.action == SELECT_OPTION:
                    action = lambda: locator.select_option(step.value, timeout=STEP_TIMEOUT_MS)
                else:
                    action = lambda: getattr(locator, step.action)(timeout=STEP_TIMEOUT_MS)
                _perform_action(page, tracker, action, timeout_ms=STEP_TIMEOUT_MS, cancel=None)
            elif step.kind == SUBMIT:
                guard.check_submit(page.url, step_index=index, selector=step.selector)
                locator = page.locator(step.selector)
                _perform_action(
                    page, tracker, lambda: locator.click(timeout=STEP_TIMEOUT_MS),
                    timeout_ms=STEP_TIMEOUT_MS, cancel=None,
                )
                _settle(page, timeout_ms=STEP_TIMEOUT_MS)
            elif step.kind == SCROLL:
                if step.selector is not None:
                    locator = page.locator(step.selector)
                    _perform_action(
                        page, tracker,
                        lambda: locator.scroll_into_view_if_needed(timeout=STEP_TIMEOUT_MS),
                        timeout_ms=STEP_TIMEOUT_MS, cancel=None,
                    )
                else:
                    _scroll_to_bottom(page, tracker, timeout_ms=STEP_TIMEOUT_MS, cancel=None)
            elif step.kind == WAIT:
                page.wait_for_timeout(int((step.seconds or 0) * 1000))
        except PlaywrightError as exc:
            if self.left_for is not None:
                raise self._left_error(index) from exc
            if step.selector is not None and matches_nothing(page, step.selector):
                raise WalkError(
                    422, f"step {index} could not run: nothing on the page matches {step.selector}"
                ) from exc
            raise WalkError(422, f"step {index} could not run: {_first_line(exc)}") from exc
        if self.left_for is not None:
            raise self._left_error(index)

    def _go_to(self, url: str, index: int) -> None:
        """Go to `url` from the page the walk is on, staying there when it can't be opened."""
        from playwright.sync_api import Error as PlaywrightError

        page = self.page
        with self._keeping_page() as failure:
            try:
                page.goto(url, wait_until="domcontentloaded", timeout=STEP_TIMEOUT_MS * 3)
            except PlaywrightError as exc:
                if self.left_for is not None:
                    raise
                reason = failure.get("reason") or _first_line(exc).removeprefix("Page.goto: ")
                raise WalkError(422, f"step {index} could not open {url}: {reason}") from exc
        _settle(page, timeout_ms=STEP_TIMEOUT_MS)

    @contextlib.contextmanager
    def _keeping_page(self) -> Iterator[dict]:
        """Keep the current page when the page load inside fails or leaves the site.

        Playwright's routes don't see where a redirect leads, and a
        connection that fails replaces the page with Chromium's own error
        page. Pausing the page's own requests over DevTools sees both, and
        aborting one leaves the page as it was, its typed values included.
        Yields a dict that gets the `reason` a connection failed.
        """
        from playwright.sync_api import Error as PlaywrightError

        failure: dict = {}
        cdp = self.context.new_cdp_session(self.page)
        main_frame = cdp.send("Page.getFrameTree")["frameTree"]["frame"]["id"]

        def _on_paused(event: dict) -> None:
            request = {"requestId": event["requestId"]}
            error = event.get("responseErrorReason")
            url = event["request"]["url"]
            abort = False
            if event.get("frameId") == main_frame:
                if not same_host(url, self.config.base_url):
                    self.left_for = url
                    abort = True
                elif error is not None:
                    failure["reason"] = f"the site did not answer ({error})"
                    abort = True
            try:
                if abort:
                    cdp.send("Fetch.failRequest", {**request, "errorReason": "Aborted"})
                else:
                    cdp.send("Fetch.continueRequest", request)
            except PlaywrightError:
                pass

        cdp.on("Fetch.requestPaused", _on_paused)
        cdp.send("Fetch.enable", {"patterns": [
            {"urlPattern": "*", "resourceType": "Document", "requestStage": stage}
            for stage in ("Request", "Response")
        ]})
        try:
            yield failure
        except BaseException:
            with contextlib.suppress(PlaywrightError):
                cdp.send("Page.stopLoading")
            raise
        finally:
            with contextlib.suppress(PlaywrightError):
                cdp.detach()

    def replay(
        self, steps: list[FlowStep], *, look: Optional[Callable[[], Optional[dict]]] = None
    ) -> tuple[list[dict], list[dict], Optional[int]]:
        """Run `steps` in a fresh context, stopping at the first that fails.

        Answers with an entry per step (its status, the `url` it ended on,
        and the error for the one that failed), the steps kept, and the index
        of the failed step. `look`, when given, reads the page before each
        step that may leave it; when the step does, the entry before it gets
        what `look` answered as `page`.
        """
        self.new_context()
        results: list[dict] = []
        kept: list[dict] = []
        failed_at: Optional[int] = None
        for i, step in enumerate(steps):
            entry: dict = {"step": step.to_dict()}
            if failed_at is not None:
                entry["status"] = STEP_NOT_RUN
            elif step.kind in SKIPPED_KINDS:
                entry["status"] = STEP_SKIPPED
                kept.append(step.to_dict())
            else:
                before = self.page.url
                left = look() if look is not None and i > 0 and _may_leave(step) else None
                try:
                    self.run(step, i)
                except WalkError as exc:
                    if i == 0:
                        raise
                    failed_at = i
                    entry["status"] = STEP_FAILED
                    entry["error"] = exc.message
                else:
                    entry["status"] = STEP_OK
                    entry["url"] = self.page.url
                    if left is not None and (step.kind == VISIT or _new_page(before, self.page.url)):
                        results[-1]["page"] = left
                    kept.append(step.to_dict())
            results.append(entry)
        return results, kept, failed_at

    def _left_error(self, index: int) -> WalkError:
        return WalkError(
            422,
            f"step {index} leads off the project's site, to {self.left_for}; "
            f"a journey stays on {self.config.base_url}",
        )


class Walk:
    """One live browser and the steps it has run so far."""

    def __init__(self, walk_id: str, config: WalkConfig) -> None:
        self.id = walk_id
        self.config = config
        self.steps: list[dict] = []
        self.last_used = time.monotonic()
        self.closed = False
        self.out_dir = _walk_dir(config.project_file, walk_id)
        self._shots = 0
        self._queue: "queue.Queue[Optional[tuple[Callable[[], Any], concurrent.futures.Future]]]" = (
            queue.Queue()
        )
        self._driver = WalkDriver(config)
        self._thread = threading.Thread(target=self._serve, name=f"walk-{walk_id}", daemon=True)
        self._thread.start()

    def start(self, url: str) -> dict:
        """Open `url` in a fresh context and answer with its page."""
        visit = _start_step(url, self.config.base_url)
        return self._call(lambda: self._start(visit))

    def step(self, raw: object) -> dict:
        """Run one step after the steps so far, and answer with it and the new page."""
        index = len(self.steps)
        step = _parse(raw, index)
        if step.kind not in WALK_STEP_KINDS:
            raise WalkError(
                400,
                f"step {index}: a walk runs visit, fill, interact, submit, scroll, and wait steps; "
                f"add {step.kind} steps to the journey without the walk",
            )
        if step.kind == VISIT:
            _check_go_to(step, index, self.config)
        return self._call(lambda: self._step(step, index))

    def rebuild(self, raw_steps: object) -> dict:
        """Replay `raw_steps` in a fresh context, stopping at the first that fails."""
        steps = parse_replay(raw_steps, self.config)
        return self._call(lambda: self._rebuild(steps))

    def controls(self) -> tuple[str, list[Field], list[CTA]]:
        """The URL, fields, and links and buttons of the page the walk is on, as extracted."""
        return self._call(self._controls)

    def close(self) -> None:
        if self.closed:
            return
        self.closed = True
        self._queue.put(None)
        self._thread.join(timeout=30)
        shutil.rmtree(self.out_dir, ignore_errors=True)

    def _call(self, fn: Callable[[], Any]) -> Any:
        if self.closed:
            raise WalkError(404, f"walk {self.id} is closed; rebuild it from its steps")
        self.last_used = time.monotonic()
        future: concurrent.futures.Future = concurrent.futures.Future()
        self._queue.put((fn, future))
        try:
            return future.result(timeout=CALL_TIMEOUT_S)
        except concurrent.futures.TimeoutError as exc:
            raise WalkError(504, "the walk's browser did not answer in time") from exc
        finally:
            self.last_used = time.monotonic()

    def _serve(self) -> None:
        from playwright.sync_api import sync_playwright

        try:
            with sync_playwright() as pw:
                browser = pw.chromium.launch(headless=self.config.headless)
                self._driver.browser = browser
                try:
                    while True:
                        item = self._queue.get()
                        if item is None:
                            break
                        fn, future = item
                        try:
                            future.set_result(fn())
                        except BaseException as exc:  # noqa: BLE001
                            future.set_exception(exc)
                finally:
                    self._driver.close_context()
                    browser.close()
        except BaseException as exc:  # noqa: BLE001
            self.closed = True
            while True:
                try:
                    item = self._queue.get_nowait()
                except queue.Empty:
                    break
                if item is not None:
                    item[1].set_exception(WalkError(500, f"the walk's browser stopped: {exc}"))

    def _start(self, visit: FlowStep) -> dict:
        self._driver.new_context()
        self._driver.run(visit, 0)
        self.steps = [visit.to_dict()]
        return {"walk_id": self.id, "steps": list(self.steps), "page": self._page_state()}

    def _step(self, step: FlowStep, index: int) -> dict:
        if self._driver.page is None:
            raise WalkError(409, f"walk {self.id} has no page; rebuild it from its steps")
        before = self._driver.page.url
        try:
            self._driver.run(step, index)
        except WalkError:
            if step.kind == VISIT and self._driver.page.url != before:
                self._driver.close_context()
            raise
        self.steps.append(step.to_dict())
        return {"index": index, "step": step.to_dict(), "page": self._page_state()}

    def _controls(self) -> tuple[str, list[Field], list[CTA]]:
        page = self._driver.page
        if page is None:
            raise WalkError(409, f"walk {self.id} has no page; rebuild it from its steps")
        _settle(page, timeout_ms=STEP_TIMEOUT_MS)
        fields = [_to_field(raw) for raw in page.evaluate(_EXTRACT_FIELDS_JS)]
        ctas = [_to_cta(raw) for raw in page.evaluate(_EXTRACT_CTAS_JS)]
        return page.url, fields, ctas

    def _rebuild(self, steps: list[FlowStep]) -> dict:
        results, kept, failed_at = self._driver.replay(steps, look=self._look)
        self.steps = kept
        return {
            "walk_id": self.id,
            "steps": results,
            "failed_at": failed_at,
            "page": self._page_state(),
        }

    def _look(self) -> Optional[dict]:
        """The page as it is now, or None when it can't be read: a replay goes on without it."""
        from playwright.sync_api import Error as PlaywrightError

        try:
            return self._page_state()
        except PlaywrightError:
            return None

    def _page_state(self) -> dict:
        """The page the walk is on: URL, title, screenshot, and what can be clicked or filled."""
        page = self._driver.page
        _settle(page, timeout_ms=STEP_TIMEOUT_MS)
        self._shots += 1
        self.out_dir.mkdir(parents=True, exist_ok=True)
        shot = self.out_dir / f"{self._shots:03d}.png"
        page.screenshot(path=str(shot), full_page=True)
        width, height = _png_size(shot)
        scroll_x, scroll_y = page.evaluate(_SCROLL_JS)
        ctas = [_to_cta(raw).to_dict() for raw in page.evaluate(_EXTRACT_CTAS_JS)]
        fields = [_to_field(raw).to_dict() for raw in page.evaluate(_EXTRACT_FIELDS_JS)]
        for item in ctas + fields:
            item["box"] = _box(page, item["selector"], scroll_x, scroll_y)
        return {
            "url": page.url,
            "title": short_title(page.title(), self.config.title_suffix),
            "screenshot": str(shot),
            "size": {"width": width, "height": height},
            "ctas": ctas,
            "fields": fields,
        }


def _start_step(url: str, base_url: str) -> FlowStep:
    """The visit a walk starts with, refused when `url` is not on the project's site."""
    visit = _parse({"kind": VISIT, "url": url}, 0)
    _check_on_site(visit.url, base_url)
    return visit


def parse_replay(raw_steps: object, config: WalkConfig) -> list[FlowStep]:
    """A journey's steps to replay: a visit on the site, then walk, capture, and expect steps.

    A visit after the start is checked as a new one is.
    """
    if not isinstance(raw_steps, list) or not raw_steps:
        raise WalkError(400, "'steps' must be a non-empty list starting with a visit")
    steps = [_parse(raw, i) for i, raw in enumerate(raw_steps)]
    if steps[0].kind != VISIT:
        raise WalkError(400, "step 0: a walk starts with a visit")
    _check_on_site(steps[0].url, config.base_url)
    for i, step in enumerate(steps[1:], start=1):
        if step.kind not in WALK_STEP_KINDS + SKIPPED_KINDS:
            raise WalkError(400, f"step {i}: a walk can't replay a {step.kind} step after the start")
        if step.kind == VISIT:
            _check_go_to(step, i, config)
    return steps


def _check_go_to(step: FlowStep, index: int, config: WalkConfig) -> None:
    """Refuse a visit after the start for the reasons a page can't be added to the project."""
    try:
        check_page_address(
            step.url, base_url=config.base_url, login_url=config.login_url, journey=True
        )
    except AddressRefused as exc:
        raise WalkError(400, f"step {index}: {exc}") from exc


def _check_on_site(url: str, base_url: str) -> None:
    if not same_host(url, base_url):
        raise WalkError(400, f"a walk stays on the project's site ({base_url}); {url} is not on it")


def _may_leave(step: FlowStep) -> bool:
    return step.kind in (VISIT, SUBMIT) or (step.kind == INTERACT and step.action == CLICK)


def _new_page(before: str, after: str) -> bool:
    """Whether `after` is another address than `before`, the part after `#` aside."""
    return before.split("#", 1)[0] != after.split("#", 1)[0]


def _leaves_site(request, base_url: str) -> bool:
    """True for a top-level page load to another host than `base_url`'s."""
    if not request.is_navigation_request() or same_host(request.url, base_url):
        return False
    try:
        return request.frame.parent_frame is None
    except Exception:  # noqa: BLE001
        return False


def _parse(raw: object, index: int) -> FlowStep:
    try:
        return _parse_step(raw, index)
    except ValueError as exc:
        raise WalkError(400, str(exc)) from exc


def _box(page, selector: str, scroll_x: float, scroll_y: float) -> Optional[dict]:
    """Where `selector`'s element sits on the full-page screenshot, or None when hidden."""
    try:
        box = page.locator(selector).bounding_box(timeout=BOX_TIMEOUT_MS)
    except Exception:  # noqa: BLE001
        return None
    if box is None or box["width"] <= 0 or box["height"] <= 0:
        return None
    return {
        "x": round(box["x"] + scroll_x),
        "y": round(box["y"] + scroll_y),
        "width": round(box["width"]),
        "height": round(box["height"]),
    }


def _png_size(path: Path) -> tuple[int, int]:
    with open(path, "rb") as fh:
        head = fh.read(24)
    width, height = struct.unpack(">II", head[16:24])
    return width, height


def _first_line(exc: BaseException) -> str:
    return (str(exc).strip().splitlines() or [exc.__class__.__name__])[0]


def _walk_dir(project_file: str, walk_id: str) -> Path:
    root = Path(project_file).parent / ".fuzzmark"
    root.mkdir(parents=True, exist_ok=True)
    ignore = root / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")
    return root.joinpath(*_WALKS_DIR, walk_id)


_WALKS: dict[str, Walk] = {}
_LOCK = threading.Lock()
_REAPER: Optional[threading.Thread] = None


def open_walk(config: WalkConfig, url: str) -> dict:
    """Open a walk on `url` and answer with its id, steps, and first page."""
    _start_step(url, config.base_url)
    _start_reaper()
    with _LOCK:
        _reap_locked()
        stale: list[Walk] = []
        while len(_WALKS) >= MAX_WALKS:
            oldest = min(_WALKS.values(), key=lambda w: w.last_used)
            stale.append(_WALKS.pop(oldest.id))
        walk = Walk(secrets.token_hex(6), config)
        _WALKS[walk.id] = walk
    for old in stale:
        old.close()
    try:
        return walk.start(url)
    except BaseException:
        close_walk(walk.id)
        raise


def get_walk(walk_id: str) -> Walk:
    with _LOCK:
        _reap_locked()
        walk = _WALKS.get(walk_id)
    if walk is None or walk.closed:
        raise WalkError(404, f"walk {walk_id} is closed or unknown; rebuild it from its steps")
    return walk


def close_walk(walk_id: str) -> bool:
    with _LOCK:
        walk = _WALKS.pop(walk_id, None)
    if walk is None:
        return False
    walk.close()
    return True


def close_all_walks() -> None:
    with _LOCK:
        walks = list(_WALKS.values())
        _WALKS.clear()
    for walk in walks:
        walk.close()


def open_walk_ids() -> list[str]:
    with _LOCK:
        return list(_WALKS)


def _reap_locked() -> None:
    now = time.monotonic()
    for walk_id, walk in list(_WALKS.items()):
        if walk.closed or now - walk.last_used > IDLE_S:
            _WALKS.pop(walk_id)
            threading.Thread(target=walk.close, daemon=True).start()


def _start_reaper() -> None:
    global _REAPER
    if _REAPER is not None and _REAPER.is_alive():
        return

    def _loop() -> None:
        while True:
            time.sleep(60)
            with _LOCK:
                _reap_locked()

    _REAPER = threading.Thread(target=_loop, name="walk-reaper", daemon=True)
    _REAPER.start()
