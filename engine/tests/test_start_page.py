"""A scan whose start page doesn't show the site fails with the reason, and
says how each other page answered (item 26, step 4)."""

from __future__ import annotations

import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.robotparser import RobotFileParser

import pytest

import fuzzmark.server.routes as server_routes
from fuzzmark import cli
from fuzzmark.agent.summaries import scan_summary
from fuzzmark.jobs import get_job
from fuzzmark.project import load_project
from fuzzmark.project.start import saved_scan_at, summarize_project
from fuzzmark.scanner import CrawlBounds, StartPageError, bfs_crawl, crawl
from fuzzmark.scanner.crawler import FetchResult
from fuzzmark.server import RouteError, dispatch

BASE = "http://site.test/"
REFUSED = f"Page.goto: net::ERR_CONNECTION_REFUSED at {BASE}\nCall log:\n  - navigating"


def _scan(pages: dict[str, FetchResult], bounds: CrawlBounds = CrawlBounds(), start: str = BASE, **kw):
    return bfs_crawl(start, bounds, lambda url: pages[url], **kw)


class TestCrawl:
    def test_a_start_page_that_does_not_open_fails_before_anything_is_reported(self) -> None:
        events: list[dict] = []
        saved: list[object] = []
        with pytest.raises(StartPageError) as info:
            _scan({BASE: FetchResult(error=REFUSED)}, on_event=events.append, on_progress=saved.append,
                  start_pages=[f"{BASE}added"], sitemap_urls=[f"{BASE}mapped"])
        assert str(info.value) == (
            f"the start page {BASE} did not open: Page.goto: net::ERR_CONNECTION_REFUSED at {BASE}"
        )
        assert [e["event"] for e in events] == ["started"]
        assert saved == []

    @pytest.mark.parametrize("result, reason", [
        (FetchResult(status=503), "answered 503"),
        (FetchResult(status=404, links=["https://ddev.test/docs", "mailto:a@b.test"]), "answered 404"),
        (FetchResult(status=403, access="access-denied"), "answered 403"),
        (FetchResult(final_url="http://www.site.test/?s=1", links=["http://www.site.test/a"]),
         "leads to http://www.site.test/, which is another site"),
        (FetchResult(final_url="https://site.test/", links=["/a"]), "leads to https://site.test/,"),
    ])
    def test_a_start_page_that_is_not_the_site_and_has_no_way_on_fails(self, result, reason) -> None:
        with pytest.raises(StartPageError, match=reason):
            _scan({BASE: result})

    @pytest.mark.parametrize("extra", [
        {"start_pages": [f"{BASE}a"]},
        {"sitemap_urls": [f"{BASE}a"]},
        {"landing_url": f"{BASE}a"},
    ])
    def test_another_page_to_visit_keeps_the_scan_going(self, extra: dict) -> None:
        site = _scan({BASE: FetchResult(status=404), f"{BASE}a": FetchResult()}, **extra)
        assert [(p.url, p.status) for p in site.pages] == [(BASE, 404), (f"{BASE}a", None)]

    def test_a_start_page_with_links_keeps_the_scan_going(self) -> None:
        site = _scan({BASE: FetchResult(status=404, links=["/a"]), f"{BASE}a": FetchResult(status=500)})
        assert [p.status for p in site.pages] == [404, 500]

    def test_a_start_page_behind_a_login_is_not_a_failure(self) -> None:
        for result in (
            FetchResult(status=401, access="login-required"),
            FetchResult(final_url="https://sso.test/login", access="login-required"),
        ):
            assert [p.access for p in _scan({BASE: result}).pages] == ["login-required"]

    def test_a_site_of_one_page_scans(self) -> None:
        assert len(_scan({BASE: FetchResult(final_url=f"{BASE}home")}).pages) == 1

    def test_other_hosts_allowed_makes_a_redirect_part_of_the_scan(self) -> None:
        site = _scan({BASE: FetchResult(final_url="http://www.site.test/")}, CrawlBounds(same_origin=False))
        assert len(site.pages) == 1

    def test_a_start_page_scans_keep_away_from_says_so(self) -> None:
        robots = RobotFileParser()
        robots.parse(["User-agent: *", "Disallow: /"])
        with pytest.raises(StartPageError, match="robots.txt asks scanners not to visit the start page"):
            _scan({}, robots=robots)
        with pytest.raises(StartPageError, match="scans never visit a page like the start page"):
            _scan({}, start=f"{BASE}logout")

    def test_a_scan_of_one_added_page_records_that_it_did_not_open(self) -> None:
        site = _scan({f"{BASE}a": FetchResult(error="boom")}, only=[f"{BASE}a"])
        assert site.pages[0].error == "boom"
        site = _scan({BASE: FetchResult(error="boom")}, only=[BASE])
        assert site.pages[0].error == "boom"

    def test_the_status_is_in_the_json_only_when_it_is_an_error(self) -> None:
        pages = _scan({BASE: FetchResult(links=["/a"]), f"{BASE}a": FetchResult(status=404)}).to_dict()["pages"]
        assert "status" not in pages[0]
        assert pages[1]["status"] == 404


def _project(tmp_path: Path, **extra) -> str:
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "site", "base_url": BASE, **extra}), encoding="utf-8")
    return str(path)


def _fails(*_args, **_kw):
    raise StartPageError(f"the start page {BASE} did not open: net::ERR_CONNECTION_REFUSED at {BASE}")


def _scan_job(path: str) -> dict:
    job = get_job(dispatch("POST", "/api/jobs/scan", {"path": path})["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


class TestJob:
    def test_a_first_scan_that_fails_leaves_the_project_unscanned(self, tmp_path: Path, monkeypatch) -> None:
        monkeypatch.setattr(server_routes, "_crawl", _fails)
        path = _project(tmp_path)
        job = _scan_job(path)
        assert job["state"] == "error"
        assert job["error"].startswith(f"the start page {BASE} did not open")
        assert saved_scan_at(load_project(path)) is None
        assert "scanned_at" not in summarize_project(path)
        assert dispatch("GET", "/api/projects/next", {"path": path})["scanned_at"] is None
        again = dispatch("POST", "/api/projects/start", {"url": BASE, "root": str(tmp_path), "recent": [path]})
        assert (again["created"], again["scanned"]) == (False, False)

    def test_a_re_scan_that_fails_keeps_the_saved_scan(self, tmp_path: Path, monkeypatch) -> None:
        monkeypatch.setattr(server_routes, "_crawl", _fails)
        path = _project(tmp_path, scan="scan.json")
        saved = json.dumps({"base_url": BASE, "pages": [{"url": BASE, "depth": 0, "parent_url": None}]})
        (tmp_path / "scan.json").write_text(saved, encoding="utf-8")
        at = summarize_project(path)["scanned_at"]
        assert _scan_job(path)["state"] == "error"
        assert (tmp_path / "scan.json").read_text(encoding="utf-8") == saved
        assert summarize_project(path)["scanned_at"] == at
        body = dispatch("POST", "/api/projects/start", {"url": BASE, "root": str(tmp_path), "recent": [path]})
        assert body["scanned"] is True

    def test_pages_and_the_agent_say_how_a_page_answered(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json")
        pages = [{"url": BASE, "depth": 0}, {"url": f"{BASE}a", "depth": 1, "status": 500}]
        (tmp_path / "scan.json").write_text(json.dumps({"base_url": BASE, "pages": pages}), encoding="utf-8")
        listed = dispatch("POST", "/api/projects/pages", {"path": path})["pages"]
        assert [p["status"] for p in listed] == [None, 500]
        told = scan_summary({"base_url": BASE, "pages": pages})["pages"]
        assert ["status" in p for p in told] == [False, True]

    def test_next_takes_a_limit(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json")
        pages = [{"url": f"{BASE}{n}", "depth": 0, "field_count": 1} for n in range(8)]
        (tmp_path / "scan.json").write_text(json.dumps({"base_url": BASE, "pages": pages}), encoding="utf-8")

        def counts(**extra) -> tuple[int, int]:
            body = dispatch("GET", "/api/projects/next", {"path": path, **extra})
            return len(body["items"]), body["more"]

        assert counts() == (5, 3)
        assert counts(limit="100") == (8, 0)
        for bad in ("0", "x"):
            with pytest.raises(RouteError):
                counts(limit=bad)


def test_init_takes_a_home_folder_and_an_address_without_a_scheme(tmp_path: Path, monkeypatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path))
    body = dispatch("POST", "/api/projects/init", {
        "path": "~/Fuzzmark/shop/project.json", "name": "Shop", "base_url": "localhost:8000",
    })
    assert body["path"] == str((tmp_path / "Fuzzmark" / "shop" / "project.json").resolve())
    assert body["base_url"] == "http://localhost:8000/"


def test_the_cli_says_why_and_exits(monkeypatch, capsys) -> None:
    monkeypatch.setattr(cli, "crawl", _fails)
    with pytest.raises(SystemExit) as info:
        cli.main(["scan", BASE])
    assert str(info.value).startswith(f"scan: the start page {BASE} did not open")
    assert capsys.readouterr().out == ""


class _Site(BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        if self.path == "/moved":
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = b'<title>Home</title><a href="/gone">Gone</a>' if self.path == "/" else b"<h1>No such page</h1>"
        self.send_response(200 if self.path == "/" else 404)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args) -> None:
        pass


@pytest.mark.browser
def test_real_answers() -> None:
    server = ThreadingHTTPServer(("127.0.0.1", 0), _Site)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = f"http://localhost:{server.server_port}/"
    try:
        site = crawl(base)
        assert [(p.url, p.status) for p in site.pages] == [(base, None), (f"{base}gone", 404)]
        with pytest.raises(StartPageError, match="answered 404"):
            crawl(f"{base}gone")
        with pytest.raises(StartPageError, match=r"leads to http://127\.0\.0\.1:\d+/, which is another site"):
            crawl(f"{base}moved")
    finally:
        server.shutdown()
        server.server_close()
    with pytest.raises(StartPageError, match="did not open: .*ERR_CONNECTION_REFUSED"):
        crawl(base)
