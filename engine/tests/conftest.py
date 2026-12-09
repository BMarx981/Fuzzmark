"""Shared pytest hooks and fixtures."""

from __future__ import annotations

import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

import pytest


def pytest_addoption(parser: pytest.Parser) -> None:
    parser.addoption(
        "--run-browser",
        action="store_true",
        default=False,
        help="Run tests marked `browser` (requires a Playwright Chromium install).",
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


class _FixtureHandler(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        parsed = urlparse(self.path)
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

    def _send(self, status: int, content_type: str, body: bytes) -> None:
        try:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def log_message(self, format: str, *args) -> None:
        pass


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
