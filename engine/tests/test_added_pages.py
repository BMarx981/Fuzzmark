"""Pages the user adds by address (item 18, step 1)."""

from __future__ import annotations

import json
import threading
from pathlib import Path

import pytest

import fuzzmark.server.routes as server_routes
from fuzzmark.jobs import get_job
from fuzzmark.project import ProjectError, load_project, parse_project, set_start_pages
from fuzzmark.scanner import CrawlBounds, Page, SiteMap, SkippedUrl
from fuzzmark.scanner.crawler import FetchResult, bfs_crawl
from fuzzmark.server import RouteError, dispatch

BASE = "http://site.test/"


def _fetch(pages: dict[str, FetchResult]):
    return lambda url: pages.get(url, FetchResult(error="404"))


def _site() -> dict[str, FetchResult]:
    return {
        BASE: FetchResult(title="Home", links=["/blog"], field_count=0),
        f"{BASE}blog": FetchResult(title="Blog", links=["/blog/a"], field_count=0),
        f"{BASE}blog/a": FetchResult(title="A", field_count=0),
        f"{BASE}account": FetchResult(title="Account", links=["/account/edit"], field_count=0),
        f"{BASE}contact": FetchResult(title="Contact", links=["/thanks", "/blog"], field_count=3),
        f"{BASE}thanks": FetchResult(title="Thanks", field_count=0),
    }


def _urls(site: SiteMap) -> list[str]:
    return [p.url for p in site.pages]


class TestCrawler:
    def test_an_added_page_is_a_start_after_the_base_and_the_landing(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()),
                         landing_url=f"{BASE}account", start_pages=["http://SITE.test/contact"])
        assert _urls(site)[:3] == [BASE, f"{BASE}account", f"{BASE}contact"]
        contact = site.pages[2]
        assert (contact.depth, contact.parent_url, contact.source) == (0, None, "added")
        assert f"{BASE}thanks" in _urls(site)
        thanks = next(p for p in site.pages if p.url == f"{BASE}thanks")
        assert (thanks.parent_url, thanks.source) == (f"{BASE}contact", None)
        assert [p.source for p in site.pages].count("added") == 1

    def test_an_added_page_comes_before_pages_found_by_links(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(max_pages=2), _fetch(_site()),
                         start_pages=[f"{BASE}contact"])
        assert _urls(site) == [BASE, f"{BASE}contact"]

    def test_an_added_page_a_link_also_reaches_stays_added(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), start_pages=[f"{BASE}blog"])
        blog = next(p for p in site.pages if p.url == f"{BASE}blog")
        assert (blog.depth, blog.source) == (0, "added")
        assert _urls(site).count(f"{BASE}blog") == 1

    def test_an_added_page_on_another_origin_or_removed_is_not_visited(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()),
                         start_pages=["http://other.test/contact", f"{BASE}contact", "nonsense:"],
                         skip_urls=[f"{BASE}contact"])
        assert f"{BASE}contact" not in _urls(site)
        assert not any("other.test" in u for u in _urls(site))

    def test_only_visits_just_those_pages_and_records_their_links(self) -> None:
        events: list[dict] = []
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), only=[f"{BASE}contact"],
                         start_pages=[f"{BASE}contact"], landing_url=f"{BASE}account",
                         on_event=events.append)
        assert _urls(site) == [f"{BASE}contact"]
        page = site.pages[0]
        assert (page.depth, page.parent_url, page.source) == (0, None, "added")
        assert page.links == [f"{BASE}thanks", f"{BASE}blog"]
        found = next(e for e in events if e["event"] == "page_found")
        assert found["source"] == "added"

    def test_only_a_page_that_is_not_added_has_no_source(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), only=[f"{BASE}blog"])
        assert site.pages[0].source is None
        assert "source" not in site.pages[0].to_dict()

    def test_a_page_found_by_links_has_no_source_key(self) -> None:
        events: list[dict] = []
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), on_event=events.append)
        assert all("source" not in p for p in site.to_dict()["pages"])
        assert all("source" not in e for e in events)


class TestProjectFile:
    def test_start_pages_load_and_round_trip(self, tmp_path: Path) -> None:
        project = parse_project(
            {"name": "s", "base_url": BASE, "start_pages": [f" {BASE}contact ", f"{BASE}contact"]},
            source_dir=tmp_path,
        )
        assert project.start_pages == (f"{BASE}contact",)
        assert project.to_dict()["start_pages"] == [f"{BASE}contact"]
        assert "start_pages" not in parse_project({"name": "s", "base_url": BASE}, source_dir=tmp_path).to_dict()

    @pytest.mark.parametrize("bad", ["x", [""], ["/contact"], ["ftp://site.test/"], [3]])
    def test_bad_start_pages_are_refused(self, tmp_path: Path, bad) -> None:
        with pytest.raises(ProjectError):
            parse_project({"name": "s", "base_url": BASE, "start_pages": bad}, source_dir=tmp_path)

    def test_set_start_pages_adds_once_and_drops_the_emptied_list(self, tmp_path: Path) -> None:
        path = Path(_project(tmp_path, extra_key="kept"))
        set_start_pages(path, add=(f"{BASE}a", f"{BASE}a", f"{BASE}b"))
        assert load_project(path).start_pages == (f"{BASE}a", f"{BASE}b")
        set_start_pages(path, drop=(f"{BASE}a", f"{BASE}b"))
        raw = json.loads(path.read_text(encoding="utf-8"))
        assert "start_pages" not in raw and raw["extra_key"] == "kept"


def _project(tmp_path: Path, **extra) -> str:
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "site", "base_url": BASE, **extra}), encoding="utf-8")
    return str(path)


def _scan_file(tmp_path: Path, pages: list[dict], **extra) -> None:
    (tmp_path / "scan.json").write_text(
        json.dumps({"base_url": BASE, "bounds": {}, "pages": pages, "skipped": [], **extra}),
        encoding="utf-8",
    )


def _saved(url: str, parent: str | None = None, **extra) -> dict:
    return {"url": url, "depth": 0 if parent is None else 1, "parent_url": parent,
            "title": url, "links": [], "ctas": [], **extra}


class StubCrawl:
    """Answers with fixed pages for whatever the scan job asks for."""

    def __init__(self, found: dict[str, dict] | None = None, skipped: list[SkippedUrl] = ()) -> None:
        self.found = found or {}
        self.skipped = list(skipped)
        self.kwargs: dict = {}
        self.gate: threading.Event | None = None
        self.reached = threading.Event()

    def __call__(self, base_url, bounds, *, on_event, cancel, skip_urls, on_progress,
                 start_pages=(), only=None, **kw):
        self.kwargs = {"start_pages": start_pages, "only": only, "bounds": bounds, **kw}
        site = SiteMap(base_url=base_url, bounds=bounds)
        if self.gate is not None:
            self.reached.set()
            assert self.gate.wait(5)
        urls = list(only) if only is not None else [base_url, *start_pages]
        for url in urls:
            if url in self.found:
                site.pages.append(Page(url=url, depth=0, parent_url=None,
                                       source="added" if url in start_pages else None,
                                       **self.found[url]))
                on_progress(site)
        site.skipped.extend(self.skipped)
        return site


def _finish(handle: dict) -> dict:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


def _add(path: str, url: str) -> dict:
    return dispatch("POST", "/api/projects/pages/add", {"path": path, "url": url})


def _pages(path: str) -> dict:
    return dispatch("POST", "/api/projects/pages", {"path": path})


class TestAddRoute:
    @pytest.mark.parametrize(
        ("url", "words"),
        [
            ("site.test/contact", "full address"),
            ("ftp://site.test/contact", "full address"),
            ("http://other.test/contact", "another site. Add pages on http://site.test"),
            ("https://site.test/contact", "another site"),
            (f"{BASE}user/login", "login page"),
            (f"{BASE}account/sign-in", "login page"),
            (f"{BASE}members", "login page"),
            (f"{BASE}user/logout", "Scans never visit pages like this one: session-destroying links."),
            (f"{BASE}node/1/delete", "Scans never visit"),
        ],
    )
    def test_refused_addresses_say_why(self, tmp_path: Path, url: str, words: str) -> None:
        path = _project(tmp_path, login_url=f"{BASE}members?from=x")
        with pytest.raises(RouteError) as info:
            _add(path, url)
        assert info.value.status == 400
        assert words in str(info.value)
        assert load_project(path).start_pages == ()

    def test_adding_scans_that_page_alone_and_merges_it(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [_saved(BASE), _saved(f"{BASE}blog", BASE)], logged_in=True)
        crawl = StubCrawl({f"{BASE}contact": {"title": "Contact", "field_count": 3, "links": [f"{BASE}thanks"]}})
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        body = _add(path, "http://SITE.test/contact")
        assert (body["status"], body["url"], body["kind"]) == ("added", f"{BASE}contact", "scan")
        assert body["project"]["start_pages"] == [f"{BASE}contact"]
        assert _finish(body)["state"] == "finished"
        assert crawl.kwargs["only"] == [f"{BASE}contact"]
        assert crawl.kwargs["bounds"] == CrawlBounds()
        pages = _pages(path)
        assert [p["url"] for p in pages["pages"]] == [BASE, f"{BASE}blog", f"{BASE}contact"]
        contact = pages["pages"][2]
        assert (contact["source"], contact["field_count"], contact["link_count"]) == ("added", 3, 1)
        assert pages["pages"][0]["source"] is None
        assert pages["start_pages"] == [f"{BASE}contact"]
        saved = json.loads((tmp_path / "scan.json").read_text(encoding="utf-8"))
        assert (saved["logged_in"], saved["page_count"]) == (True, 3)
        assert "incomplete" not in saved

    def test_adding_to_a_project_with_no_scan_saves_one(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path)
        monkeypatch.setattr(server_routes, "_crawl", StubCrawl({f"{BASE}contact": {"title": "Contact"}}))
        _finish(_add(path, f"{BASE}contact"))
        assert load_project(path).scan == "scan.json"
        body = _pages(path)
        assert [p["url"] for p in body["pages"]] == [f"{BASE}contact"]
        assert body["incomplete"] is False

    def test_a_page_the_scan_already_has_is_left_alone(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [_saved(BASE), _saved(f"{BASE}blog", BASE)])
        crawl = StubCrawl()
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        body = _add(path, f"{BASE}blog")
        assert body["status"] == "present"
        assert "job_id" not in body
        assert load_project(path).start_pages == ()

    def test_a_removed_page_still_saved_is_restored_without_a_scan(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json", removed_pages=["http://SITE.test/blog"])
        _scan_file(tmp_path, [_saved(BASE), _saved(f"{BASE}blog", BASE)])
        body = _add(path, f"{BASE}blog")
        assert body["status"] == "restored"
        assert "job_id" not in body
        assert load_project(path).removed_pages == ()
        assert load_project(path).start_pages == ()
        assert len(_pages(path)["pages"]) == 2

    def test_a_removed_added_page_comes_back_added(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json", removed_pages=[f"{BASE}contact"])
        _scan_file(tmp_path, [_saved(BASE), _saved(f"{BASE}contact", source="added")])
        assert _add(path, f"{BASE}contact")["status"] == "restored"
        assert load_project(path).start_pages == (f"{BASE}contact",)

    def test_a_removed_page_a_rescan_dropped_is_restored_and_scanned(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json", removed_pages=[f"{BASE}contact"])
        _scan_file(tmp_path, [_saved(BASE)])
        monkeypatch.setattr(server_routes, "_crawl", StubCrawl({f"{BASE}contact": {"title": "Contact"}}))
        body = _add(path, f"{BASE}contact")
        assert body["status"] == "added"
        _finish(body)
        project = load_project(path)
        assert (project.removed_pages, project.start_pages) == ((), (f"{BASE}contact",))
        assert [p["url"] for p in _pages(path)["pages"]] == [BASE, f"{BASE}contact"]

    def test_no_adding_while_a_scan_of_the_project_runs(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path)
        crawl = StubCrawl({BASE: {"title": "Home"}})
        crawl.gate = threading.Event()
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        handle = dispatch("POST", "/api/jobs/scan", {"path": path})
        assert crawl.reached.wait(5)
        try:
            with pytest.raises(RouteError) as info:
                _add(path, f"{BASE}contact")
            assert info.value.status == 409
        finally:
            crawl.gate.set()
            _finish(handle)
        assert load_project(path).start_pages == ()

    def test_a_page_robots_refuses_is_skipped_and_leaves_start_pages(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json", start_pages=[f"{BASE}contact"])
        _scan_file(tmp_path, [_saved(BASE)], skipped=[{"url": f"{BASE}private", "reason": "max-pages"}])
        monkeypatch.setattr(server_routes, "_crawl",
                            StubCrawl(skipped=[SkippedUrl(url=f"{BASE}private", reason="robots")]))
        done = _finish(_add(path, f"{BASE}private"))
        saved = json.loads((tmp_path / "scan.json").read_text(encoding="utf-8"))
        assert saved["skipped"] == [{"url": f"{BASE}private", "reason": "robots", "parent_url": None}]
        assert [p["url"] for p in saved["pages"]] == [BASE]
        assert "refused_pages" not in saved
        assert load_project(path).start_pages == (f"{BASE}contact",)
        assert done["result"]["site_map"]["refused_pages"] == [{
            "url": f"{BASE}private",
            "reason": "robots",
            "message": "The site's robots.txt asks scanners not to visit this page, so it wasn't added.",
        }]

    def test_a_page_an_exclude_rule_refuses_says_which_in_plain_words(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [_saved(BASE)])
        monkeypatch.setattr(server_routes, "_crawl", StubCrawl(
            skipped=[SkippedUrl(url=f"{BASE}cart", reason="exclude:custom-cart")]))
        done = _finish(_add(path, f"{BASE}cart"))
        assert load_project(path).start_pages == ()
        refused = done["result"]["site_map"]["refused_pages"][0]
        assert refused["message"] == (
            "Scans never visit pages like this one: it matches an exclude rule, so it wasn't added."
        )

    def test_a_page_skipped_for_another_reason_stays_added(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [_saved(BASE)])
        monkeypatch.setattr(server_routes, "_crawl", StubCrawl(
            skipped=[SkippedUrl(url=f"{BASE}big", reason="max-pages")]))
        done = _finish(_add(path, f"{BASE}big"))
        assert load_project(path).start_pages == (f"{BASE}big",)
        assert "refused_pages" not in done["result"]["site_map"]


class TestScanJob:
    def test_a_full_scan_visits_the_added_pages(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, start_pages=["http://SITE.test/contact"])
        crawl = StubCrawl({BASE: {"title": "Home"}, f"{BASE}contact": {"title": "Contact"}})
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        _finish(dispatch("POST", "/api/jobs/scan", {"path": path}))
        assert crawl.kwargs["start_pages"] == (f"{BASE}contact",)
        assert crawl.kwargs["only"] is None
        assert [p["source"] for p in _pages(path)["pages"]] == [None, "added"]

    def test_only_replaces_a_saved_page_in_place_and_keeps_incomplete(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [_saved(BASE), _saved(f"{BASE}blog", BASE, title="old"), _saved(f"{BASE}c", BASE)],
                   incomplete=True)
        monkeypatch.setattr(server_routes, "_crawl", StubCrawl({f"{BASE}blog": {"title": "new"}}))
        _finish(dispatch("POST", "/api/jobs/scan", {"path": path, "only": [f"{BASE}blog"]}))
        body = _pages(path)
        assert [(p["url"], p["title"]) for p in body["pages"]] == [
            (BASE, BASE), (f"{BASE}blog", "new"), (f"{BASE}c", f"{BASE}c")]
        assert body["incomplete"] is True

    @pytest.mark.parametrize("only", [[], "x", [""], ["http://other.test/a"], ["not a url"]])
    def test_bad_only_is_refused(self, tmp_path: Path, only) -> None:
        path = _project(tmp_path)
        with pytest.raises(RouteError) as info:
            dispatch("POST", "/api/jobs/scan", {"path": path, "only": only})
        assert info.value.status == 400


class TestRemoveAndRestore:
    def test_removing_an_added_page_takes_it_out_and_undo_puts_it_back(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json", start_pages=["http://SITE.test/contact"])
        _scan_file(tmp_path, [_saved(BASE), _saved(f"{BASE}contact", source="added")])
        removed = dispatch("POST", "/api/projects/pages/remove", {"path": path, "urls": [f"{BASE}contact"]})
        assert "start_pages" not in removed
        assert load_project(path).removed_pages == (f"{BASE}contact",)
        restored = dispatch("POST", "/api/projects/pages/restore", {"path": path, "urls": [f"{BASE}contact"]})
        assert restored["start_pages"] == [f"{BASE}contact"]
        assert load_project(path).removed_pages == ()

    def test_restoring_a_page_found_by_links_adds_nothing(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json", removed_pages=[f"{BASE}blog"])
        _scan_file(tmp_path, [_saved(BASE), _saved(f"{BASE}blog", BASE)])
        restored = dispatch("POST", "/api/projects/pages/restore", {"path": path, "urls": [f"{BASE}blog"]})
        assert "start_pages" not in restored
