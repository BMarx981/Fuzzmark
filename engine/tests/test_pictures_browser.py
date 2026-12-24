"""Page pictures taken by a real scan (item 24, step 1).

Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import cv2
import pytest

import fuzzmark.scanner.crawler as crawler
from fuzzmark.cli import main
from fuzzmark.jobs import get_job
from fuzzmark.scanner import CrawlBounds, crawl
from fuzzmark.scanner.pictures import picture_name
from fuzzmark.server import dispatch

pytestmark = pytest.mark.browser

_FORM = "<form method=post><input name=user><input name=pass type=password></form>"
_LINKS = "".join(
    f"<a href=/{p}>{p}</a> " for p in ("tall", "members", "login", "refused", "broken", "shop")
)
_PAGES = {
    "/": f"<title>Home</title><body style='background:#0a0'>{_LINKS}",
    "/tall": "<title>Tall</title><body style='background:#00a'><div style='height:5000px'>",
    "/login": f"<title>Log in</title>{_FORM}",
    "/shop": f"<title>Shop</title>{_FORM}<h1>Welcome</h1>",
    "/hidden": "<title>Hidden</title><h1>Landing</h1>",
}


@pytest.fixture
def site():
    """Yields `(url, pages)`; editing `pages` edits the site."""
    pages = dict(_PAGES)

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_args) -> None:
            return

        def do_GET(self) -> None:  # noqa: N802
            if self.path == "/broken":
                self.close_connection = True
                return
            status, body = 200, pages.get(self.path)
            if self.path == "/members":
                status, body = 302, ""
            elif self.path == "/refused":
                status, body = 403, "no"
            elif body is None:
                status, body = 404, "missing"
            data = f"<!doctype html>{body}".encode()
            self.send_response(status)
            if status == 302:
                self.send_header("Location", "/login")
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        yield f"http://127.0.0.1:{server.server_address[1]}/", pages
    finally:
        server.shutdown()
        server.server_close()


def _project(tmp_path: Path, base: str) -> str:
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "s", "base_url": base}), encoding="utf-8")
    return str(path)


def _end(handle: dict) -> None:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    assert job.snapshot()["state"] == "finished", job.snapshot()


def _saved(tmp_path: Path, base: str) -> dict[str, dict]:
    raw = json.loads((tmp_path / "scan.json").read_text(encoding="utf-8"))
    return {p["url"].removeprefix(base): p for p in raw["pages"]}


def test_pages_get_a_picture_but_failed_refused_and_login_pages(tmp_path: Path, site) -> None:
    base, pages = site
    path = _project(tmp_path, base)
    _end(dispatch("POST", "/api/jobs/scan", {"path": path}))
    saved = _saved(tmp_path, base)
    assert saved["broken"]["error"]
    assert (saved["members"]["access"], saved["refused"]["access"]) == ("login-required", "access-denied")
    assert {p for p, s in saved.items() if "thumbnail" in s} == {"", "tall", "shop"}
    files = [p for p in (tmp_path / "thumbnails").iterdir() if p.suffix == ".jpg"]
    assert {p.name for p in files} == {picture_name(base + p) for p in ("", "tall", "shop")}
    for file in files:
        assert cv2.imread(str(file)).shape == (360, 640, 3)
        assert 0 < file.stat().st_size < 100_000
    home = tmp_path / saved[""]["thumbnail"]
    blue, green, red = cv2.imread(str(home))[300, 600]
    assert green > 120 and blue < 60 and red < 60

    pages["/"] = "<title>Home</title><body style='background:#a00'><a href=/shop>x</a>"
    _end(dispatch("POST", "/api/jobs/scan", {"path": path}))
    blue, green, red = cv2.imread(str(home))[300, 600]
    assert red > 120 and green < 60
    assert not (tmp_path / "thumbnails" / picture_name(f"{base}tall")).exists()

    _end(dispatch("POST", "/api/projects/pages/add", {"path": path, "url": f"{base}hidden"}))
    assert (tmp_path / _saved(tmp_path, base)["hidden"]["thumbnail"]).exists()


def test_a_picture_that_fails_leaves_its_page_without(tmp_path: Path, site, monkeypatch) -> None:
    base, _ = site
    real = crawler.save_picture

    def save(folder, url, shot):
        if url.endswith("/tall"):
            raise OSError("disk full")
        return real(folder, url, shot)

    monkeypatch.setattr(crawler, "save_picture", save)
    found = crawl(base, CrawlBounds(respect_robots=False, use_sitemap=False), pictures=tmp_path / "thumbnails")
    pages = {p.url.removeprefix(base): p for p in found.pages}
    assert (pages["tall"].title, pages["tall"].error, pages["tall"].thumbnail) == ("Tall", None, None)
    assert pages["shop"].thumbnail is not None


def test_the_cli_scan_takes_none(tmp_path: Path, site, capsys) -> None:
    base, _ = site
    main(["scan", "--project", _project(tmp_path, base), "--max-pages", "2"])
    out = json.loads(capsys.readouterr().out)
    assert out["page_count"] == 2
    assert all("thumbnail" not in p for p in out["pages"])
    assert [p.name for p in tmp_path.iterdir()] == ["project.json"]
