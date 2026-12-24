"""Shared pytest hooks and fixtures."""

from __future__ import annotations

import html
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlparse

import pytest

from . import journey_pages, outcome_pages, security_pages, sitemap_pages


def pytest_addoption(parser: pytest.Parser) -> None:
    parser.addoption(
        "--run-browser",
        action="store_true",
        default=False,
        help="Run tests marked `browser` (requires a Playwright Chromium install).",
    )
    parser.addoption(
        "--run-gate",
        action="store_true",
        default=False,
        help="Run tests marked `gate`: the definitions of done for the security oracles and journeys.",
    )
    parser.addoption(
        "--run-sim",
        action="store_true",
        default=False,
        help="Run tests marked `simulator` (requires Xcode + iOS Simulator on macOS).",
    )


def pytest_collection_modifyitems(
    config: pytest.Config, items: list[pytest.Item]
) -> None:
    skips: list[tuple[str, pytest.MarkDecorator]] = []
    if not config.getoption("--run-browser"):
        skips.append(("browser", pytest.mark.skip(reason="needs --run-browser")))
    if not config.getoption("--run-gate"):
        skips.append(("gate", pytest.mark.skip(reason="needs --run-gate")))
    if not config.getoption("--run-sim"):
        skips.append(("simulator", pytest.mark.skip(reason="needs --run-sim")))
    if not skips:
        return
    for item in items:
        for keyword, marker in skips:
            if keyword in item.keywords:
                item.add_marker(marker)


@pytest.fixture(scope="session")
def fixture_form_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "form.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_site_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "site" / "index.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_components_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "components.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_components_reveal_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "components_reveal.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_ctas_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "ctas.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_wizard_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "wizard.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_cms_form_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "cms_form.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_cms_selectors_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "cms_selectors.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()


@pytest.fixture(scope="session")
def fixture_link_selectors_url() -> str:
    path = Path(__file__).resolve().parents[1] / "fixtures" / "link_selectors.html"
    assert path.exists(), f"fixture missing: {path}"
    return path.as_uri()

_AJAX_FORM_HTML = b'''<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  body { margin: 0; font-family: sans-serif; }
  #status { position: absolute; left: 0; top: 0; width: 400px; height: 200px;
            background: rgb(128, 128, 128); }
  #status.pending { background: rgb(255, 140, 0); }
  #status.done { background: rgb(0, 160, 0); }
  #status.local { background: rgb(0, 0, 200); }
  #controls { position: absolute; left: 0; top: 220px; }
</style>
</head>
<body>
<div id="status"></div>
<div id="controls">
  <button id="send" type="button">Send</button>
  <button id="local" type="button">Local</button>
</div>
<script>
  const params = new URLSearchParams(location.search);
  const delay = params.get("delay") || "3000";
  const status = document.getElementById("status");
  document.getElementById("send").addEventListener("click", async () => {
    status.className = "pending";
    status.textContent = "Sending";
    const res = await fetch("/slow?ms=" + delay);
    const body = await res.json();
    status.className = "done";
    status.textContent = body.message;
  });
  document.getElementById("local").addEventListener("click", () => {
    status.className = "local";
    status.textContent = "Local";
  });
  if (params.get("longpoll")) {
    fetch("/slow?ms=" + params.get("longpoll")).catch(() => {});
  }
</script>
</body>
</html>
'''


_HONEYPOT_TOKENS: dict[str, float] = {}
_HONEYPOT_LOCK = threading.Lock()
_FLOOD_SENT: dict[str, int] = {}


def _flood_page(key: str, limit: int, message: str, sent: bool) -> bytes:
    error = (
        ""
        if sent or not message
        else f'<div class="messages messages--error"><div role="alert">{html.escape(message)}</div></div>'
    )
    form = (
        ""
        if sent
        else (
            f'<form method="post" action="/flood-submit?key={html.escape(key)}&amp;limit={limit}">'
            '<input id="email" name="email"><button id="send" type="submit">Send message</button></form>'
        )
    )
    done = "<p>Your message has been sent.</p>" if sent else ""
    return f"<!doctype html><html><body>{error}{done}{form}</body></html>".encode()


def _honeypot_page(status: str, message: str, form: str) -> bytes:
    colors = {"idle": "128, 128, 128", "rejected": "200, 0, 0", "sent": "0, 160, 0"}
    return f"""<!doctype html>
<html><head><meta charset="utf-8"><style>
  body {{ margin: 0; font-family: sans-serif; }}
  #status {{ position: absolute; left: 0; top: 0; width: 400px; height: 200px;
            background: rgb({colors[status]}); color: white; }}
  form {{ position: absolute; left: 0; top: 220px; }}
</style></head><body>
<div id="status">{html.escape(message)}</div>
{form}
</body></html>""".encode()


def _honeypot_form(query: dict, token: str, name: str) -> str:
    action = "/honeypot-submit?" + urlencode({k: v[0] for k, v in query.items()})
    return (
        f'<form method="post" action="{html.escape(action)}">'
        f'<input type="hidden" name="token" value="{token}">'
        f'<input id="name" name="name" value="{html.escape(name)}">'
        '<button id="send" type="submit">Send message</button></form>'
    )


def _status_form(code: str, fetch: bool) -> bytes:
    script = (
        "<script>document.querySelector('form').addEventListener('submit', async (e) => {"
        "e.preventDefault();"
        f"const res = await fetch('/status-submit?code={code}', {{method: 'POST'}});"
        "document.getElementById('result').textContent = 'Got ' + res.status;});</script>"
        if fetch
        else ""
    )
    return (
        '<!doctype html><html><body>'
        f'<form method="post" action="/status-submit?code={code}">'
        '<input id="name" name="name" required>'
        '<button id="send" type="submit">Send</button></form>'
        f'<p id="result"></p>{script}</body></html>'
    ).encode()


class _FixtureHandler(BaseHTTPRequestHandler):
    """Serves the AJAX form, a status-code form, a Drupal Honeypot-style time-limited
    form, the expected-outcome pages in `outcome_pages.py` under `/outcome/`,
    the security oracle pages in `security_pages.py` under `/security/`, and
    the journey pages in `journey_pages.py` under `/journey/`.

    The status-code form posts to `/status-submit?code=N`, which answers with
    status N; with `mode=fetch` the form posts by fetch and stays on the page.

    The flood form (`/flood-form.html?key=K&limit=N`) sends N messages per
    key and then answers with Drupal's contact flood-control error.

    The Honeypot form issues a token on GET and rejects a POST that arrives
    sooner than `wait` seconds after it (or every POST when `always=1`). A
    rejection restarts the token's clock and re-renders the form with the
    submitted value and Honeypot's own error text, as Drupal does.
    """

    def do_POST(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path.startswith("/outcome/"):
            length = int(self.headers.get("Content-Length") or 0)
            answer = outcome_pages.handle_post(parsed.path, parsed.query, self.rfile.read(length))
            self._answer(answer)
            return
        if parsed.path.startswith("/security/"):
            length = int(self.headers.get("Content-Length") or 0)
            answer = security_pages.handle_post(parsed.path, parsed.query, self.rfile.read(length))
            self._answer(answer)
            return
        if parsed.path.startswith("/journey/"):
            length = int(self.headers.get("Content-Length") or 0)
            answer = journey_pages.handle_post(parsed.path, parsed.query, self.rfile.read(length))
            self._answer(answer)
            return
        if parsed.path == "/status-submit":
            code = int(parse_qs(parsed.query).get("code", ["200"])[0])
            length = int(self.headers.get("Content-Length") or 0)
            self.rfile.read(length)
            self._send(code, "text/html; charset=utf-8", f"<p>Status {code}</p>".encode())
            return
        if parsed.path == "/flood-submit":
            query = parse_qs(parsed.query)
            key = query.get("key", [""])[0]
            limit = int(query.get("limit", ["5"])[0])
            length = int(self.headers.get("Content-Length") or 0)
            self.rfile.read(length)
            with _HONEYPOT_LOCK:
                sent = _FLOOD_SENT.get(key, 0) < limit
                if sent:
                    _FLOOD_SENT[key] = _FLOOD_SENT.get(key, 0) + 1
            message = (
                ""
                if sent
                else f"You cannot send more than {limit} messages in 1 hour. Try again later."
            )
            self._send(200, "text/html; charset=utf-8", _flood_page(key, limit, message, sent))
            return
        if parsed.path != "/honeypot-submit":
            self._send(404, "text/plain", b"not found")
            return
        query = parse_qs(parsed.query)
        wait = int(query.get("wait", ["0"])[0])
        always = query.get("always", ["0"])[0] == "1"
        length = int(self.headers.get("Content-Length") or 0)
        body = parse_qs(self.rfile.read(length).decode())
        token = body.get("token", [""])[0]
        name = body.get("name", [""])[0]
        now = time.time()
        with _HONEYPOT_LOCK:
            issued = _HONEYPOT_TOKENS.get(token)
            rejected = always or issued is None or now < issued + wait
            if rejected:
                _HONEYPOT_TOKENS[token] = now
        if rejected:
            page = _honeypot_page(
                "rejected",
                "There was a problem with your form submission. "
                f"Please wait {wait} seconds and try again.",
                _honeypot_form(query, token, name),
            )
        else:
            page = _honeypot_page("sent", f"Your message has been sent, {name}.", "")
        self._send(200, "text/html; charset=utf-8", page)

    def do_GET(self) -> None:
        parsed = urlparse(self.path)
        if parsed.path.startswith("/outcome/"):
            self._answer(outcome_pages.handle_get(parsed.path, parsed.query))
            return
        if parsed.path.startswith("/security/"):
            self._answer(security_pages.handle_get(parsed.path, parsed.query))
            return
        if parsed.path == "/journey/drop":
            self.close_connection = True
            return
        if parsed.path == "/journey" or parsed.path.startswith("/journey/"):
            self._answer(journey_pages.handle_get(parsed.path, parsed.query))
            return
        if parsed.path == "/honeypot-form.html":
            token = secrets.token_hex(8)
            with _HONEYPOT_LOCK:
                _HONEYPOT_TOKENS[token] = time.time()
            form = _honeypot_form(parse_qs(parsed.query), token, "")
            self._send(200, "text/html; charset=utf-8", _honeypot_page("idle", "", form))
            return
        if parsed.path == "/flood-form.html":
            query = parse_qs(parsed.query)
            key = query.get("key", [""])[0]
            limit = int(query.get("limit", ["5"])[0])
            self._send(200, "text/html; charset=utf-8", _flood_page(key, limit, "", False))
            return
        if parsed.path == "/status-form.html":
            query = parse_qs(parsed.query)
            code = query.get("code", ["200"])[0]
            fetch = query.get("mode", ["post"])[0] == "fetch"
            self._send(200, "text/html; charset=utf-8", _status_form(code, fetch))
            return
        if parsed.path == "/ajax-form.html":
            self._send(200, "text/html; charset=utf-8", _AJAX_FORM_HTML)
            return
        if parsed.path == "/slow":
            ms = int(parse_qs(parsed.query).get("ms", ["0"])[0])
            time.sleep(ms / 1000)
            self._send(
                200, "application/json", b'{"message": "Thank you"}'
            )
            return
        self._send(404, "text/plain", b"not found")

    def _answer(self, answer) -> None:
        if answer is None:
            self._send(404, "text/plain", b"not found")
            return
        status, content_type, body, headers = answer
        self._send(status, content_type, body, headers)

    def _send(self, status: int, content_type: str, body: bytes, headers: dict | None = None) -> None:
        try:
            self.send_response(status)
            for key, value in (headers or {}).items():
                self.send_header(key, value)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, format: str, *args) -> None:
        pass


class _SitemapHandler(BaseHTTPRequestHandler):
    """Serves the site in `sitemap_pages.py`."""

    def do_GET(self) -> None:
        port = self.server.server_address[1]
        answer = sitemap_pages.handle_get(urlparse(self.path).path, f"http://127.0.0.1:{port}", port)
        if answer is None:
            answer = (404, "text/plain", b"not found", {})
        status, content_type, body, headers = answer
        try:
            self.send_response(status)
            for key, value in headers.items():
                self.send_header(key, value)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, format: str, *args) -> None:
        pass


@pytest.fixture(scope="session")
def sitemap_site_url():
    """The sitemap site, on a server of its own so no other fixture site has a sitemap."""
    server = ThreadingHTTPServer(("127.0.0.1", 0), _SitemapHandler)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_address[1]}/"
    finally:
        server.shutdown()
        server.server_close()


@pytest.fixture(scope="session")
def fixture_http_url():
    server = ThreadingHTTPServer(("127.0.0.1", 0), _FixtureHandler)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield f"http://127.0.0.1:{server.server_address[1]}"
    finally:
        server.shutdown()
        server.server_close()
