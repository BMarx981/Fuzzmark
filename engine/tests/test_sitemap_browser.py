"""A real scan of the sitemap fixture site (item 18, step 2).

Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.jobs import get_job
from fuzzmark.scanner import CrawlBounds, crawl
from fuzzmark.server import dispatch

pytestmark = pytest.mark.browser


def test_the_scan_reads_the_sitemaps_and_fills_gaps(sitemap_site_url: str) -> None:
    root = sitemap_site_url
    site = crawl(root, CrawlBounds())
    by_url = {p.url: p for p in site.pages}
    assert [p.url for p in site.pages][:3] == [root, f"{root}about", f"{root}blog/post-1"]
    assert [u for u, p in by_url.items() if p.source == "sitemap"] == [
        f"{root}hidden?from=map&x=1", f"{root}hidden",
        f"{root}blog/post-2", f"{root}blog/post-3", f"{root}blog/post-4",
    ]
    assert by_url[f"{root}hidden"].field_count == 2
    limited = [s.url for s in site.skipped if s.reason == "sitemap-limit"]
    assert limited == [f"{root}blog/post-{n}" for n in range(5, 21)]
    assert all(p.url.startswith(root) for p in site.pages)
    assert f"{root}private/secret" not in by_url and f"{root}user/logout" not in by_url
    assert site.sitemaps == [
        f"{root}sitemaps/index.xml", f"{root}sitemaps/pages.xml", f"{root}sitemaps/posts.xml.gz"]


def test_with_the_sitemap_off_only_links_count(sitemap_site_url: str) -> None:
    site = crawl(sitemap_site_url, CrawlBounds(use_sitemap=False))
    assert len(site.pages) == 3
    assert site.sitemaps == []
    assert all(p.source is None for p in site.pages)


def test_the_saved_scan_tags_sitemap_pages(tmp_path: Path, sitemap_site_url: str) -> None:
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "maps", "base_url": sitemap_site_url}), encoding="utf-8")
    job = get_job(dispatch("POST", "/api/jobs/scan", {"path": str(path)})["job_id"])
    for _ in job.stream():
        pass
    assert job.snapshot()["state"] == "finished"
    pages = dispatch("POST", "/api/projects/pages", {"path": str(path)})["pages"]
    sources = {p["url"]: p["source"] for p in pages}
    assert sources[f"{sitemap_site_url}hidden"] == "sitemap"
    assert sources[sitemap_site_url] is None
    saved = json.loads((tmp_path / "scan.json").read_text(encoding="utf-8"))
    assert saved["bounds"]["use_sitemap"] is True
    assert len(saved["sitemaps"]) == 3
