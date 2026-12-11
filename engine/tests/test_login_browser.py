"""Log in by hand, then scan what is behind the login, against a real server.

Skipped unless `pytest --run-browser` is passed. The site keeps its sessions on
the server, so following a logout link really does log the scan out.
"""

from __future__ import annotations

import json
import secrets
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import pytest

from fuzzmark.cli import main
from fuzzmark.jobs import JobCancelled
from fuzzmark.project import init_project, load_project
from fuzzmark.scanner import CrawlBounds, crawl
from fuzzmark.sessions import SessionError, capture_login

pytestmark = pytest.mark.browser

_LOGIN = (
    "<title>Log in</title><form method=post action=/login>"
    "<input name=user><input name=pass type=password><button>Go</button></form>"
)
_PRIVATE = {
    "/account": (
        "<title>Account</title><a href=/account/customer-logout/>Out</a>"
        "<a href=/account/orders>Orders</a><a href=/account/address>Address</a>"
    ),
    "/account/orders": "<title>Orders</title><a href=/account/orders/7>Order 7</a>",
    "/account/orders/7": "<title>Order 7</title>",
    "/account/address": "<title>Address</title><form><input name=street></form>",
    "/account/edit": "<title>Edit</title><form><input name=current type=password></form>",
    "/account/password": (
        "<title>Password</title><form><input name=a type=password><input name=b type=password></form>"
    ),
}


@pytest.fixture
def shop():
    """A site whose home page doesn't link to the account area. Yields (url, sessions)."""
    sessions: set[str] = set()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args) -> None:
            return

        def _send(self, body: str, status: int = 200, **headers: str) -> None:
            data = f"<!doctype html><body>{body}".encode()
            self.send_response(status)
            for key, value in headers.items():
                self.send_header(key.replace("_", "-"), value)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def _sid(self) -> str:
            return (self.headers.get("Cookie") or "").partition("sid=")[2].partition(";")[0]

        def do_GET(self) -> None:  # noqa: N802
            path = urlsplit(self.path).path
            if path == "/":
                self._send(
                    "<title>Home</title><a href=/about>About</a><a href=/members>Members</a>"
                    "<a href=/settings>Settings</a>"
                )
            elif path == "/about":
                self._send("<title>About</title>")
            elif path == "/welcome":
                self._send("<title>Welcome</title>" + _LOGIN.replace("<title>Log in</title>", ""))
            elif path == "/login":
                self._send(_LOGIN)
            elif path == "/autologin":
                self._send(
                    _LOGIN + "<script>document.forms[0].pass.value='right';"
                    "document.forms[0].submit()</script>"
                )
            elif self._sid() not in sessions:
                self._send("", 302, Location=f"/login?next={path}")
            elif path == "/account/customer-logout/":
                sessions.discard(self._sid())
                self._send("bye")
            elif path == "/settings":
                self._send("", 302, Location="/account/password")
            elif path == "/members":
                self._send("<title>Members</title>")
            elif path in _PRIVATE:
                self._send(_PRIVATE[path])
            else:
                self._send("missing", 404)

        def do_POST(self) -> None:  # noqa: N802
            form = parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
            if form.get("pass") != ["right"]:
                self._send("", 302, Location="/login?failed=1")
                return
            sid = secrets.token_hex(8)
            sessions.add(sid)
            self._send("", 302, Location="/account?code=abc", Set_Cookie=f"sid={sid}; Path=/")

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_address[1]}", sessions
    finally:
        server.shutdown()
        server.server_close()


def _titles(site) -> set[str]:
    return {p.title for p in site.pages if p.access is None and p.error is None}


BOUNDS = CrawlBounds(respect_robots=False)


def test_without_a_login_protected_pages_are_marked(shop) -> None:
    url, _ = shop
    site = crawl(url, BOUNDS)
    assert _titles(site) == {"Home", "About"}
    assert {p.url: p.access for p in site.pages}[f"{url}/members"] == "login-required"
    assert site.logged_in is False


def test_cli_login_then_scan_reaches_the_whole_site(shop, tmp_path: Path, capsys) -> None:
    url, sessions = shop
    project = tmp_path / "project.json"
    init_project(project, "shop", f"{url}/")

    main(
        ["session", f"{url}/autologin", "--project", str(project), "--headless",
         "--wait-for-url", "/account", "--timeout", "20"]
    )
    out = json.loads(capsys.readouterr().out)
    assert out["landing_url"] == f"{url}/account"
    assert load_project(project).session == out["session"]

    main(["scan", "--project", str(project), "--ignore-robots"])
    site = json.loads(capsys.readouterr().out)
    titles = {p["title"] for p in site["pages"] if p["access"] is None}
    assert titles == {
        "Home", "About", "Members", "Password", "Account", "Orders", "Order 7", "Address",
    }
    assert site["logged_in"] is True and site["login_expired"] is False
    assert [s["reason"] for s in site["skipped"]] == ["exclude:logout"]
    assert len(sessions) == 1, "the scan logged itself out"

    sessions.clear()
    main(["scan", "--project", str(project), "--ignore-robots"])
    captured = capsys.readouterr()
    assert json.loads(captured.out)["login_expired"] is True
    assert "expired" in captured.err


def test_done_before_logging_in_is_refused(shop) -> None:
    url, _ = shop
    done = threading.Event()
    done.set()
    with pytest.raises(SessionError, match="still asks for a login"):
        capture_login(f"{url}/login", site_url=url, done=done, headless=True)


def test_an_account_page_with_a_password_field_is_accepted(shop, monkeypatch) -> None:
    from fuzzmark.sessions import login

    url, _ = shop
    real = login._end_url
    monkeypatch.setattr(login, "_end_url", lambda *a: f"{url}/account/edit")
    result = capture_login(
        f"{url}/autologin", site_url=url, wait_for_url="/account", timeout_s=20, headless=True
    )
    assert result.landing_url == f"{url}/account/edit"
    monkeypatch.setattr(login, "_end_url", real)


def test_a_public_page_with_a_login_box_is_refused(shop) -> None:
    url, _ = shop
    done = threading.Event()
    done.set()
    with pytest.raises(SessionError, match="still asks for a login"):
        capture_login(f"{url}/welcome", site_url=url, done=done, headless=True)


def test_cancel_and_timeout_end_the_wait(shop) -> None:
    url, _ = shop
    cancel = threading.Event()
    cancel.set()
    with pytest.raises(JobCancelled):
        capture_login(f"{url}/login", site_url=url, done=threading.Event(), cancel=cancel, headless=True)
    with pytest.raises(SessionError, match="no login after"):
        capture_login(
            f"{url}/login", site_url=url, done=threading.Event(), timeout_s=0.5, headless=True
        )


def test_closing_the_window_is_explained(shop, monkeypatch: pytest.MonkeyPatch) -> None:
    from fuzzmark.sessions import login

    url, _ = shop
    real = login._open_pages

    def close_then_list(context):
        for page in real(context):
            page.close()
        return real(context)

    monkeypatch.setattr(login, "_open_pages", close_then_list)
    with pytest.raises(SessionError, match="window was closed"):
        capture_login(f"{url}/login", site_url=url, done=threading.Event(), headless=True)
