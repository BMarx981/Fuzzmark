"""Scans saved as pages arrive, and pages the user removes (item 17, step 8)."""

from __future__ import annotations

import json
import threading
from pathlib import Path

import pytest

import fuzzmark.server.routes as server_routes
from fuzzmark.jobs import get_job
from fuzzmark.project import ProjectError, load_project, parse_project
from fuzzmark.scanner import CrawlBounds, Page, SiteMap
from fuzzmark.scanner.crawler import FetchResult, bfs_crawl
from fuzzmark.server import RouteError, dispatch

BASE = "http://site.test/"


def _fetch(pages: dict[str, FetchResult]):
    return lambda url: pages.get(url, FetchResult(error="404"))


def _site() -> dict[str, FetchResult]:
    return {
        BASE: FetchResult(title="Home", links=["/blog", "/about"], field_count=0),
        f"{BASE}blog": FetchResult(title="Blog", links=["/blog/a", "/blog/b"], field_count=0),
        f"{BASE}blog/a": FetchResult(title="A", field_count=3),
        f"{BASE}blog/b": FetchResult(title="B", field_count=3),
        f"{BASE}about": FetchResult(title="About", field_count=0),
    }


class TestCrawler:
    def test_progress_after_every_page(self) -> None:
        seen: list[list[str]] = []
        bfs_crawl(BASE, CrawlBounds(), _fetch(_site()),
                  on_progress=lambda site: seen.append([p.url for p in site.pages]))
        assert [len(s) for s in seen] == [1, 2, 3, 4, 5]
        assert seen[1] == [BASE, f"{BASE}blog"]

    def test_page_found_events_carry_parent_fields_and_links(self) -> None:
        events: list[dict] = []
        bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), on_event=events.append)
        blog = next(e for e in events if e.get("url") == f"{BASE}blog" and e["event"] == "page_found")
        assert (blog["parent_url"], blog["field_count"], blog["link_count"]) == (BASE, 0, 2)
        a = next(e for e in events if e.get("url") == f"{BASE}blog/a")
        assert (a["parent_url"], a["field_count"]) == (f"{BASE}blog", 3)

    def test_a_removed_page_is_skipped_and_its_links_not_followed(self) -> None:
        events: list[dict] = []
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), on_event=events.append,
                         skip_urls=["http://SITE.test/blog"])
        assert [p.url for p in site.pages] == [BASE, f"{BASE}about"]
        assert [(s.url, s.reason) for s in site.skipped] == [(f"{BASE}blog", "removed")]
        assert {"event": "page_skipped", "url": f"{BASE}blog", "reason": "removed"} in events

    def test_a_removed_start_page_is_still_visited(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), skip_urls=[BASE, "not a url"])
        assert len(site.pages) == 5


def _project(tmp_path: Path, **extra) -> str:
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "site", "base_url": BASE, **extra}), encoding="utf-8")
    return str(path)


def _scan_file(tmp_path: Path, pages: list[dict], **extra) -> None:
    (tmp_path / "scan.json").write_text(
        json.dumps({"base_url": BASE, "pages": pages, **extra}), encoding="utf-8"
    )


def _old(url: str, parent: str | None = None, **extra) -> dict:
    return {"url": url, "depth": 0 if parent is None else 1, "parent_url": parent,
            "title": url, "links": [], "ctas": [], **extra}


class GatedCrawl:
    """Finds `urls` one at a time, saving progress after each, and waits at
    `gate_at` until the test lets it go on."""

    def __init__(self, urls: list[str], gate_at: int | None = None, fail_at: int | None = None) -> None:
        self.urls = urls
        self.gate_at = gate_at
        self.fail_at = fail_at
        self.reached = threading.Event()
        self.go_on = threading.Event()
        self.kwargs: dict = {}

    def __call__(self, base_url, bounds, *, on_event, cancel, skip_urls, on_progress, **kw):
        self.kwargs = {"skip_urls": skip_urls, **kw}
        site = SiteMap(base_url=base_url, bounds=bounds)
        for i, url in enumerate(self.urls):
            if i == self.gate_at:
                self.reached.set()
                assert self.go_on.wait(5)
                if cancel.is_set():
                    from fuzzmark.jobs import JobCancelled

                    raise JobCancelled()
            if i == self.fail_at:
                raise RuntimeError("the browser went away")
            site.pages.append(Page(url=url, depth=0 if i == 0 else 1,
                                   parent_url=None if i == 0 else base_url, title=url,
                                   links=[base_url] * i))
            on_event({"event": "page_found", "url": url})
            on_progress(site)
        return site


def _finish(handle: dict) -> dict:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


def _pages(path: str) -> dict:
    return dispatch("POST", "/api/projects/pages", {"path": path})


def _urls(body: dict) -> list[str]:
    return [p["url"] for p in body["pages"]]


class TestScanJob:
    def test_a_first_scan_saves_pages_while_it_runs(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path)
        crawl = GatedCrawl([BASE, f"{BASE}a", f"{BASE}b"], gate_at=2)
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        handle = dispatch("POST", "/api/jobs/scan", {"path": path})
        assert load_project(path).scan == "scan.json"
        assert crawl.reached.wait(5)
        during = _pages(path)
        assert _urls(during) == [BASE, f"{BASE}a"]
        assert during["incomplete"] is True
        assert during["pages"][1]["link_count"] == 1
        crawl.go_on.set()
        assert _finish(handle)["state"] == "finished"
        after = _pages(path)
        assert _urls(after) == [BASE, f"{BASE}a", f"{BASE}b"]
        assert after["incomplete"] is False
        saved = json.loads((tmp_path / "scan.json").read_text(encoding="utf-8"))
        assert "incomplete" not in saved
        assert not list(tmp_path.glob(".scan.json.*"))

    def test_the_empty_file_is_there_before_the_first_page(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path)
        crawl = GatedCrawl([BASE], gate_at=0)
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        handle = dispatch("POST", "/api/jobs/scan", {"path": path})
        assert crawl.reached.wait(5)
        body = _pages(path)
        assert (body["pages"], body["incomplete"]) == ([], True)
        crawl.go_on.set()
        _finish(handle)

    def test_a_stopped_rescan_keeps_new_and_unreached_old_pages(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [_old(BASE), _old(f"{BASE}old", BASE), _old(f"{BASE}a", BASE, title="old a")])
        crawl = GatedCrawl([BASE, f"{BASE}a", f"{BASE}new"], gate_at=2)
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        handle = dispatch("POST", "/api/jobs/scan", {"path": path})
        assert crawl.reached.wait(5)
        dispatch("POST", f"/api/jobs/{handle['job_id']}/cancel", {})
        crawl.go_on.set()
        assert _finish(handle)["state"] == "cancelled"
        body = _pages(path)
        assert _urls(body) == [BASE, f"{BASE}a", f"{BASE}old"]
        assert body["pages"][1]["title"] == f"{BASE}a"
        assert body["incomplete"] is True

    def test_a_finished_rescan_replaces_the_old_pages(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [_old(BASE), _old(f"{BASE}old", BASE)])
        monkeypatch.setattr(server_routes, "_crawl", GatedCrawl([BASE, f"{BASE}new"]))
        _finish(dispatch("POST", "/api/jobs/scan", {"path": path}))
        assert _urls(_pages(path)) == [BASE, f"{BASE}new"]

    def test_a_failed_scan_keeps_what_it_found(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path)
        monkeypatch.setattr(server_routes, "_crawl", GatedCrawl([BASE, f"{BASE}a", f"{BASE}b"], fail_at=2))
        snap = _finish(dispatch("POST", "/api/jobs/scan", {"path": path}))
        assert snap["state"] == "error"
        body = _pages(path)
        assert (_urls(body), body["incomplete"]) == ([BASE, f"{BASE}a"], True)

    def test_save_false_only_looks(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path)
        monkeypatch.setattr(server_routes, "_crawl", GatedCrawl([BASE, f"{BASE}a"]))
        snap = _finish(dispatch("POST", "/api/jobs/scan", {"path": path, "save": False}))
        assert len(snap["result"]["site_map"]["pages"]) == 2
        assert load_project(path).scan is None
        assert not (tmp_path / "scan.json").exists()
        with pytest.raises(RouteError) as info:
            dispatch("POST", "/api/jobs/scan", {"path": path, "save": "no"})
        assert info.value.status == 400

    def test_the_scan_skips_removed_pages(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, removed_pages=[f"{BASE}gone"])
        crawl = GatedCrawl([BASE])
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        _finish(dispatch("POST", "/api/jobs/scan", {"path": path}))
        assert crawl.kwargs["skip_urls"] == frozenset({f"{BASE}gone"})

    def test_the_old_file_s_removed_pages_are_not_carried(self, tmp_path: Path, monkeypatch) -> None:
        path = _project(tmp_path, scan="scan.json", removed_pages=[f"{BASE}gone"])
        _scan_file(tmp_path, [_old(BASE), _old(f"{BASE}gone", BASE)])
        crawl = GatedCrawl([BASE, f"{BASE}a"], gate_at=1)
        monkeypatch.setattr(server_routes, "_crawl", crawl)
        handle = dispatch("POST", "/api/jobs/scan", {"path": path})
        assert crawl.reached.wait(5)
        raw = json.loads((tmp_path / "scan.json").read_text(encoding="utf-8"))
        assert [p["url"] for p in raw["pages"]] == [BASE]
        crawl.go_on.set()
        _finish(handle)


class TestRemovedPages:
    def _saved(self, tmp_path: Path) -> str:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [
            _old(BASE, links=[f"{BASE}blog", f"{BASE}contact"]),
            _old(f"{BASE}blog", BASE),
            _old(f"{BASE}contact", BASE, field_count=2),
        ], logged_in=True, login_expired=False)
        return path

    def test_removing_hides_the_page_at_once_and_restoring_brings_it_back(self, tmp_path: Path) -> None:
        path = self._saved(tmp_path)
        body = dispatch("POST", "/api/projects/pages/remove", {"path": path, "urls": ["http://SITE.test/blog"]})
        assert body["removed_pages"] == [f"{BASE}blog"]
        pages = _pages(path)
        assert _urls(pages) == [BASE, f"{BASE}contact"]
        assert pages["removed_pages"] == [f"{BASE}blog"]
        assert pages["logged_in"] is True and pages["login_expired"] is False
        assert pages["pages"][0]["link_count"] == 2
        restored = dispatch("POST", "/api/projects/pages/restore", {"path": path, "urls": [f"{BASE}blog"]})
        assert "removed_pages" not in restored
        assert "removed_pages" not in json.loads(Path(path).read_text(encoding="utf-8"))
        assert len(_pages(path)["pages"]) == 3

    def test_removing_twice_keeps_one_entry(self, tmp_path: Path) -> None:
        path = self._saved(tmp_path)
        for _ in range(2):
            dispatch("POST", "/api/projects/pages/remove", {"path": path, "urls": [f"{BASE}blog"]})
        assert load_project(path).removed_pages == (f"{BASE}blog",)

    def test_a_hand_written_entry_restores_as_written(self, tmp_path: Path) -> None:
        path = _project(tmp_path, removed_pages=["http://SITE.test/blog"])
        dispatch("POST", "/api/projects/pages/restore", {"path": path, "urls": ["http://SITE.test/blog"]})
        assert load_project(path).removed_pages == ()

    def test_journey_ideas_leave_removed_pages_out(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json")
        posts = [_old(f"{BASE}blog/{n}", f"{BASE}blog") for n in "abc"]
        links = [{"selector": f"a.p{n}", "kind": "link", "label": n, "href": f"{BASE}blog/{n}"} for n in "abc"]
        _scan_file(tmp_path, [
            _old(BASE, ctas=[{"selector": "a.blog", "kind": "link", "label": "Blog", "href": f"{BASE}blog"}]),
            _old(f"{BASE}blog", BASE, ctas=links),
            *posts,
        ])
        before = dispatch("POST", "/api/projects/journey-ideas", {"path": path})["ideas"]
        dispatch("POST", "/api/projects/pages/remove", {"path": path, "urls": [f"{BASE}blog"]})
        after = dispatch("POST", "/api/projects/journey-ideas", {"path": path})["ideas"]
        assert any(i["page"] == f"{BASE}blog" for i in before)
        assert not any(i["page"] == f"{BASE}blog" for i in after)

    @pytest.mark.parametrize("payload", [
        {}, {"urls": []}, {"urls": "x"}, {"urls": [""]}, {"urls": [3]},
    ])
    def test_bad_payloads(self, tmp_path: Path, payload: dict) -> None:
        path = self._saved(tmp_path)
        for route in ("remove", "restore"):
            with pytest.raises(RouteError) as info:
                dispatch("POST", f"/api/projects/pages/{route}", {"path": path, **payload})
            assert info.value.status == 400

    def test_project_file_validation(self, tmp_path: Path) -> None:
        assert parse_project({"name": "s", "base_url": BASE, "removed_pages": ["a", "a", " b "]},
                             source_dir=tmp_path).removed_pages == ("a", "b")
        for bad in ("x", [1], [""]):
            with pytest.raises(ProjectError, match="removed_pages"):
                parse_project({"name": "s", "base_url": BASE, "removed_pages": bad}, source_dir=tmp_path)

    def test_old_scans_read_as_before(self, tmp_path: Path) -> None:
        path = _project(tmp_path, scan="scan.json")
        _scan_file(tmp_path, [{"url": BASE, "depth": 0, "parent_url": None, "title": "Home"}])
        body = _pages(path)
        assert body["pages"][0]["link_count"] is None
        assert (body["incomplete"], body["logged_in"], body["removed_pages"]) == (False, False, [])
