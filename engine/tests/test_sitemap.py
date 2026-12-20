"""Reading sitemaps and visiting the pages they list (item 18, step 2)."""

from __future__ import annotations

import gzip
import json
from pathlib import Path
from urllib.robotparser import RobotFileParser

import pytest

import fuzzmark.server.routes as server_routes
from fuzzmark.jobs import get_job
from fuzzmark.scanner import CrawlBounds, SiteMap
from fuzzmark.scanner.crawler import FetchResult, bfs_crawl
from fuzzmark.scanner.sitemap import MAX_FILES, Fetched, http_fetch, read_sitemaps, url_pattern
from fuzzmark.server import RouteError, dispatch

BASE = "http://site.test/"


def _urlset(*locs: str) -> bytes:
    items = "".join(f"<url><loc>{loc}</loc></url>" for loc in locs)
    return f'<?xml version="1.0"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">{items}</urlset>'.encode()


def _index(*locs: str) -> bytes:
    items = "".join(f"<sitemap><loc>{loc}</loc></sitemap>" for loc in locs)
    return f"<sitemapindex>{items}</sitemapindex>".encode()


class FakeWeb:
    def __init__(self, files: dict[str, bytes | tuple[int, str, bytes]]) -> None:
        self.files = files
        self.asked: list[str] = []

    def __call__(self, url: str):
        self.asked.append(url)
        got = self.files.get(url)
        if got is None:
            return Fetched(404, url, b"not found")
        if isinstance(got, tuple):
            return Fetched(*got)
        return Fetched(200, url, got)


class TestReadSitemaps:
    def test_named_sitemaps_and_their_index_are_read(self) -> None:
        web = FakeWeb({
            f"{BASE}maps/index.xml": _index(f"{BASE}maps/a.xml", "http://other.test/b.xml", f"{BASE}maps/c.xml.gz"),
            f"{BASE}maps/a.xml": _urlset(f"{BASE}a", "http://other.test/x", f"{BASE}a?x=1&amp;y=2", f"{BASE}a"),
            f"{BASE}maps/c.xml.gz": gzip.compress(_urlset(f"{BASE}c")),
        })
        got = read_sitemaps(BASE, [f"{BASE}maps/index.xml", "http://other.test/sitemap.xml"], web)
        assert got.urls == [f"{BASE}a", f"{BASE}a?x=1&y=2", f"{BASE}c"]
        assert got.files == [f"{BASE}maps/index.xml", f"{BASE}maps/a.xml", f"{BASE}maps/c.xml.gz"]
        assert not any("other.test" in u for u in web.asked)
        assert f"{BASE}sitemap.xml" not in web.asked

    def test_with_none_named_sitemap_xml_is_tried_first(self) -> None:
        web = FakeWeb({f"{BASE}sitemap.xml": _urlset(f"{BASE}a"), f"{BASE}wp-sitemap.xml": _urlset(f"{BASE}b")})
        got = read_sitemaps(BASE, [], web)
        assert (got.urls, web.asked) == ([f"{BASE}a"], [f"{BASE}sitemap.xml"])

    def test_then_wp_sitemap_xml(self) -> None:
        web = FakeWeb({
            f"{BASE}sitemap.xml": (200, f"{BASE}sitemap.xml", b"<html>a theme's 404 page</html>"),
            f"{BASE}wp-sitemap.xml": _index(f"{BASE}wp-sitemap-posts-post-1.xml"),
            f"{BASE}wp-sitemap-posts-post-1.xml": _urlset(f"{BASE}hello-world/"),
        })
        got = read_sitemaps(BASE, [], web)
        assert got.urls == [f"{BASE}hello-world/"]
        assert got.files == [f"{BASE}wp-sitemap.xml", f"{BASE}wp-sitemap-posts-post-1.xml"]

    def test_a_redirect_to_wp_sitemap_is_read_once(self) -> None:
        index = _index(f"{BASE}wp-sitemap-posts-post-1.xml")
        web = FakeWeb({
            f"{BASE}sitemap.xml": (200, f"{BASE}wp-sitemap.xml", index),
            f"{BASE}wp-sitemap.xml": index,
            f"{BASE}wp-sitemap-posts-post-1.xml": _urlset(f"{BASE}p/"),
        })
        got = read_sitemaps(BASE, [], web)
        assert got.files == [f"{BASE}wp-sitemap.xml", f"{BASE}wp-sitemap-posts-post-1.xml"]
        assert f"{BASE}wp-sitemap.xml" not in web.asked

    def test_a_file_that_ended_up_on_another_origin_is_not_read(self) -> None:
        web = FakeWeb({f"{BASE}sitemap.xml": (200, "http://cdn.test/sitemap.xml", _urlset(f"{BASE}a"))})
        assert read_sitemaps(BASE, [], web).urls == []

    def test_no_more_than_max_files_are_read(self) -> None:
        files = {f"{BASE}s{n}.xml": _index(f"{BASE}s{n + 1}.xml") for n in range(30)}
        web = FakeWeb(files)
        got = read_sitemaps(BASE, [f"{BASE}s0.xml"], web)
        assert len(got.files) == MAX_FILES
        assert len(web.asked) == MAX_FILES

    def test_cdata_and_prefixed_locs_are_read(self) -> None:
        body = b'<ns:urlset xmlns:ns="x"><ns:url><ns:loc><![CDATA[ http://site.test/a ]]></ns:loc></ns:url></ns:urlset>'
        assert read_sitemaps(BASE, [f"{BASE}s.xml"], FakeWeb({f"{BASE}s.xml": body})).urls == [f"{BASE}a"]

    def test_entities_are_never_expanded(self) -> None:
        body = (b'<!DOCTYPE x [<!ENTITY e SYSTEM "file:///etc/passwd">]>'
                b"<urlset><url><loc>&e;</loc></url><url><loc>http://site.test/a</loc></url></urlset>")
        assert read_sitemaps(BASE, [f"{BASE}s.xml"], FakeWeb({f"{BASE}s.xml": body})).urls == [f"{BASE}a"]

    def test_a_file_target_has_no_sitemaps(self) -> None:
        web = FakeWeb({})
        assert read_sitemaps("file:///tmp/site/index.html", [], web).urls == []
        assert web.asked == []


class TestHttpFetch:
    def test_reads_the_gzipped_file_from_the_fixture(self, sitemap_site_url: str) -> None:
        got = read_sitemaps(sitemap_site_url, [f"{sitemap_site_url}sitemaps/posts.xml.gz"], http_fetch("fuzzmark-test"))
        assert len(got.urls) == 20

    def test_a_redirect_to_another_origin_is_not_followed(self, sitemap_site_url: str) -> None:
        assert http_fetch("fuzzmark-test")(f"{sitemap_site_url}redirect-away") is None


@pytest.mark.parametrize(
    ("url", "pattern"),
    [
        (f"{BASE}blog/post-a", f"{BASE}blog/*"),
        (f"{BASE}2024/05/hello/", f"{BASE}2024/05/*"),
        (f"{BASE}about", None),
        (BASE, None),
        (f"{BASE}search?q=a", f"{BASE}search?*"),
        (f"{BASE}?p=1", f"{BASE}?*"),
    ],
)
def test_url_pattern(url: str, pattern: str | None) -> None:
    assert url_pattern(url) == pattern


def _site() -> dict[str, FetchResult]:
    pages = {
        BASE: FetchResult(title="Home", links=["/about", "/blog/post-1"]),
        f"{BASE}about": FetchResult(title="About"),
        f"{BASE}hidden": FetchResult(title="Hidden", links=["/hidden/thanks"]),
        f"{BASE}hidden/thanks": FetchResult(title="Thanks"),
    }
    for n in range(1, 11):
        pages[f"{BASE}blog/post-{n}"] = FetchResult(title=f"post {n}")
    return pages


def _fetch(pages):
    return lambda url: pages.get(url, FetchResult(error="404"))


SITEMAP = [BASE, f"{BASE}about", f"{BASE}hidden", f"{BASE}user/logout", f"{BASE}private/x",
           "http://other.test/y", f"{BASE}gone"] + [f"{BASE}blog/post-{n}" for n in range(1, 11)]


def _robots() -> RobotFileParser:
    rp = RobotFileParser()
    rp.parse(["User-agent: *", "Disallow: /private/"])
    return rp


class TestCrawl:
    def test_unreached_sitemap_pages_come_after_the_link_crawl(self) -> None:
        events: list[dict] = []
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), robots=_robots(), skip_urls=[f"{BASE}gone"],
                         sitemap_urls=SITEMAP, on_event=events.append)
        urls = [p.url for p in site.pages]
        assert urls[:3] == [BASE, f"{BASE}about", f"{BASE}blog/post-1"]
        by_url = {p.url: p for p in site.pages}
        assert [u for u, p in by_url.items() if p.source == "sitemap"] == [
            f"{BASE}hidden", f"{BASE}blog/post-2", f"{BASE}blog/post-3", f"{BASE}blog/post-4"]
        assert (by_url[f"{BASE}hidden"].depth, by_url[f"{BASE}hidden"].parent_url) == (0, None)
        thanks = by_url[f"{BASE}hidden/thanks"]
        assert (thanks.depth, thanks.parent_url, thanks.source) == (1, f"{BASE}hidden", None)
        limited = [s.url for s in site.skipped if s.reason == "sitemap-limit"]
        assert limited == [f"{BASE}blog/post-{n}" for n in range(5, 11)]
        assert not any(u in urls for u in (f"{BASE}user/logout", f"{BASE}private/x", f"{BASE}gone"))
        assert not any("other.test" in u for u in urls)
        assert {"event": "page_skipped", "url": f"{BASE}blog/post-5", "reason": "sitemap-limit"} in events
        found = next(e for e in events if e.get("url") == f"{BASE}hidden" and e["event"] == "page_found")
        assert found["source"] == "sitemap"

    def test_sitemap_pages_stay_within_max_pages(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(max_pages=4), _fetch(_site()), sitemap_urls=SITEMAP)
        assert [p.url for p in site.pages] == [BASE, f"{BASE}about", f"{BASE}blog/post-1", f"{BASE}hidden"]
        assert ("max-pages" in {s.reason for s in site.skipped})

    def test_a_one_page_scan_reads_no_sitemap_pages(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()), only=[f"{BASE}about"], sitemap_urls=SITEMAP)
        assert [p.url for p in site.pages] == [f"{BASE}about"]

    def test_without_sitemap_urls_nothing_changes(self) -> None:
        site = bfs_crawl(BASE, CrawlBounds(), _fetch(_site()))
        assert len(site.pages) == 3
        assert "sitemaps" not in site.to_dict()

    def test_the_site_map_lists_the_files_read(self) -> None:
        site = SiteMap(base_url=BASE, bounds=CrawlBounds(), sitemaps=[f"{BASE}sitemap.xml"])
        assert site.to_dict()["sitemaps"] == [f"{BASE}sitemap.xml"]
        assert site.to_dict()["bounds"]["use_sitemap"] is True


def _finish(handle: dict) -> dict:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


class TestScanRoute:
    def _project(self, tmp_path: Path) -> str:
        path = tmp_path / "project.json"
        path.write_text(json.dumps({"name": "s", "base_url": BASE}), encoding="utf-8")
        return str(path)

    @pytest.mark.parametrize(("payload", "expected"), [({}, True), ({"use_sitemap": False}, False)])
    def test_use_sitemap_reaches_the_crawl(self, tmp_path: Path, monkeypatch, payload, expected) -> None:
        seen = {}

        def fake(base_url, bounds, **kw):
            seen["use_sitemap"] = bounds.use_sitemap
            return SiteMap(base_url=base_url, bounds=bounds)

        monkeypatch.setattr(server_routes, "_crawl", fake)
        _finish(dispatch("POST", "/api/jobs/scan", {"path": self._project(tmp_path), **payload}))
        assert seen["use_sitemap"] is expected

    def test_a_bad_use_sitemap_is_refused(self, tmp_path: Path) -> None:
        with pytest.raises(RouteError) as info:
            dispatch("POST", "/api/jobs/scan", {"path": self._project(tmp_path), "use_sitemap": "yes"})
        assert info.value.status == 400
