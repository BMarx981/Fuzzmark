"""Let the user log in by hand in a visible browser, and prove the login replays.

The engine never asks for, types, or stores a password. A Chromium window
opens at the login page; the user signs in however the site wants (two-factor
and single sign-on included) and says when they are done. The browser state is
then replayed in a fresh headless browser, the way a scan or a test will use
it, and is returned only if the site does not ask for a login again.
"""

from __future__ import annotations

import re
import threading
from dataclasses import dataclass, field
from typing import Callable, Optional
from urllib.parse import urlsplit, urlunsplit

from ..jobs import JobCancelled
from ..scanner.access import HAS_PASSWORD_JS, LOGIN_REQUIRED, classify_access
from ..scanner.normalize import same_origin
from .load import SessionError

EventCallback = Callable[[dict], None]

_POLL_MS = 200


@dataclass(frozen=True)
class LoginResult:
    """A login that was captured and replayed successfully.

    `landing_url` is the page on the site the user ended on, without its query
    string, which can carry one-time codes. It is None when the user ended on
    another origin. `state` is the storage state; it holds live cookies and is
    left out of `to_dict`.
    """

    login_url: str
    landing_url: Optional[str]
    cookies_count: int
    origins_count: int
    state: dict = field(repr=False)

    def to_dict(self) -> dict:
        return {
            "login_url": self.login_url,
            "landing_url": self.landing_url,
            "cookies_count": self.cookies_count,
            "origins_count": self.origins_count,
        }


def capture_login(
    login_url: str,
    *,
    site_url: str,
    done: Optional[threading.Event] = None,
    cancel: Optional[threading.Event] = None,
    wait_for_url: Optional[str] = None,
    timeout_s: float = 900.0,
    headless: bool = False,
    on_event: Optional[EventCallback] = None,
) -> LoginResult:
    """Open `login_url`, wait until the user has logged in, and verify the result.

    With `done`, the login is finished when that event is set. Without it, it
    is finished when the page URL matches the regex `wait_for_url`, or on the
    first navigation away from the login page when no regex is given.

    Raises `JobCancelled` when `cancel` is set, and `SessionError` when the
    window is closed first, the time runs out, or the login does not replay.
    """
    from playwright.sync_api import Error as PlaywrightError, sync_playwright

    def emit(event: dict) -> None:
        if on_event is not None:
            on_event(event)

    with sync_playwright() as pw:
        browser = pw.chromium.launch(headless=headless)
        try:
            context = browser.new_context(no_viewport=True) if not headless else browser.new_context()
            page = context.new_page()
            try:
                page.goto(login_url, wait_until="domcontentloaded", timeout=30000)
            except PlaywrightError as exc:
                raise SessionError(f"could not open {login_url}: {_first_line(exc)}") from exc
            emit({"event": "login_window_opened", "url": page.url})

            finished = _finish_check(done, wait_for_url, start_url=page.url)
            current = _wait(context, finished, cancel, timeout_s)
            emit({"event": "login_checking"})
            try:
                state = _storage_state(context)
            except PlaywrightError as exc:
                raise SessionError(_WINDOW_CLOSED) from exc
            end_url = _end_url(context, current, site_url)
        finally:
            browser.close()

        _check_replay(pw, state, end_url)

    return LoginResult(
        login_url=login_url,
        landing_url=_without_query(end_url) if same_origin(end_url, site_url) else None,
        cookies_count=len(state.get("cookies") or []),
        origins_count=len(state.get("origins") or []),
        state=state,
    )


_WINDOW_CLOSED = "the login window was closed before the login was saved"


def _finish_check(
    done: Optional[threading.Event], wait_for_url: Optional[str], *, start_url: str
) -> Callable[[str], bool]:
    if done is not None:
        return lambda _url: done.is_set()
    if wait_for_url is not None:
        pattern = re.compile(wait_for_url)
        return lambda url: pattern.search(url) is not None
    return lambda url: url != start_url


def _wait(
    context,
    finished: Callable[[str], bool],
    cancel: Optional[threading.Event],
    timeout_s: float,
):
    """Poll until `finished`; return the page the user is on."""
    from playwright.sync_api import Error as PlaywrightError

    waited_ms = 0
    while True:
        if cancel is not None and cancel.is_set():
            raise JobCancelled()
        pages = _open_pages(context)
        if not pages:
            raise SessionError(_WINDOW_CLOSED)
        page = pages[-1]
        if finished(page.url):
            return page
        if waited_ms >= timeout_s * 1000:
            raise SessionError(f"no login after {timeout_s:g} seconds")
        try:
            page.wait_for_timeout(_POLL_MS)
        except PlaywrightError:
            if not context.browser.is_connected():
                raise SessionError(_WINDOW_CLOSED) from None
        waited_ms += _POLL_MS


def _open_pages(context) -> list:
    return [p for p in context.pages if not p.is_closed()]


def _end_url(context, current, site_url: str) -> str:
    """The newest open page on the site under test, else the page the user is on."""
    on_site = [p.url for p in _open_pages(context) if same_origin(p.url, site_url)]
    return on_site[-1] if on_site else current.url


def _storage_state(context) -> dict:
    """Cookies and local storage, plus IndexedDB where Playwright can read it."""
    from playwright.sync_api import Error as PlaywrightError, TimeoutError as PlaywrightTimeoutError

    page = _open_pages(context)[-1] if _open_pages(context) else None
    if page is not None:
        try:
            page.wait_for_load_state("load", timeout=5000)
        except PlaywrightTimeoutError:
            pass
    try:
        return context.storage_state(indexed_db=True)
    except (TypeError, PlaywrightError):
        return context.storage_state()


def _check_replay(pw, state: dict, url: str) -> None:
    """Load `url` with `state` in a fresh browser; raise if it asks for a login."""
    from playwright.sync_api import Error as PlaywrightError, TimeoutError as PlaywrightTimeoutError

    browser = pw.chromium.launch(headless=True)
    try:
        page = browser.new_context(storage_state=state).new_page()
        try:
            response = page.goto(url, wait_until="load", timeout=30000)
            try:
                page.wait_for_load_state("networkidle", timeout=3000)
            except PlaywrightTimeoutError:
                pass
            has_password = bool(page.evaluate(HAS_PASSWORD_JS))
            access = classify_access(
                url,
                page.url,
                status=response.status if response is not None else None,
                has_password=has_password,
            )
        except PlaywrightError as exc:
            raise SessionError(
                f"could not check the login on {_without_query(url)}: {_first_line(exc)}"
            ) from exc
    finally:
        browser.close()
    if has_password or access == LOGIN_REQUIRED:
        raise SessionError(
            f"{_without_query(url)} still asks for a login, so nothing was saved. Finish "
            "logging in and open a page that has no password field before you confirm. If "
            "you were logged in, the site keeps its login where it can't be saved."
        )


def _without_query(url: str) -> str:
    parts = urlsplit(url)
    return urlunsplit((parts.scheme, parts.netloc, parts.path, "", ""))


def _first_line(exc: Exception) -> str:
    return str(exc).splitlines()[0] if str(exc) else exc.__class__.__name__
