"""Scan settings saved per project (item 20, step 3)."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

import fuzzmark.server.routes as server_routes
from fuzzmark.jobs import get_job
from fuzzmark.project import ProjectError, ScanSettings, load_project, parse_project
from fuzzmark.scanner import CrawlBounds, Page, SiteMap
from fuzzmark.server import RouteError, dispatch

BASE = "http://site.test/"


class RecordingCrawl:
    """Finds the base URL and records the limits each scan started with."""

    def __init__(self) -> None:
        self.bounds: list[CrawlBounds] = []
        self.only: list = []

    def __call__(self, base_url, bounds, *, on_event, cancel, skip_urls, on_progress, only=None, **kw):
        self.bounds.append(bounds)
        self.only.append(only)
        site = SiteMap(base_url=base_url, bounds=bounds)
        site.pages.append(Page(url=base_url, depth=0, parent_url=None, title="Home"))
        on_event({"event": "page_found", "url": base_url})
        on_progress(site)
        return site


@pytest.fixture
def crawl(monkeypatch) -> RecordingCrawl:
    fake = RecordingCrawl()
    monkeypatch.setattr(server_routes, "_crawl", fake)
    return fake


def _project(tmp_path: Path, **extra) -> str:
    path = tmp_path / "project.json"
    path.write_text(json.dumps({"name": "site", "base_url": BASE, **extra}), encoding="utf-8")
    return str(path)


def _scan(payload: dict) -> dict:
    job = get_job(dispatch("POST", "/api/jobs/scan", payload)["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


def _raw(path: str) -> dict:
    return json.loads(Path(path).read_text(encoding="utf-8"))


class TestModel:
    def test_defaults_match_the_crawler(self) -> None:
        s, b = ScanSettings(), CrawlBounds()
        assert (s.max_depth, s.max_pages, s.rate_limit) == (b.max_depth, b.max_pages, b.rate_limit_seconds)
        assert s.ignore_robots is (not b.respect_robots)
        assert s.allow_cross_origin is (not b.same_origin)
        assert s.use_sitemap is b.use_sitemap
        assert s.page_pictures is True
        assert (s.max_depth, s.max_pages) == (3, 50)

    def test_a_project_without_them_has_none_and_writes_none(self, tmp_path: Path) -> None:
        project = parse_project({"name": "s", "base_url": BASE}, tmp_path)
        assert project.scan_settings is None
        assert "scan_settings" not in project.to_dict()

    def test_saved_settings_load_and_round_trip(self, tmp_path: Path) -> None:
        raw = {"max_depth": 5, "max_pages": 200, "rate_limit": 1.5, "ignore_robots": True,
               "allow_cross_origin": False, "use_sitemap": False, "page_pictures": False}
        project = parse_project({"name": "s", "base_url": BASE, "scan_settings": raw}, tmp_path)
        assert project.scan_settings == ScanSettings(5, 200, 1.5, True, False, False, False)
        assert project.to_dict()["scan_settings"] == raw

    def test_a_key_left_out_takes_its_default(self, tmp_path: Path) -> None:
        project = parse_project({"name": "s", "base_url": BASE, "scan_settings": {"max_pages": 10}}, tmp_path)
        assert project.scan_settings == ScanSettings(max_pages=10)

    @pytest.mark.parametrize("bad", [
        [],
        {"max_depth": -1},
        {"max_depth": "3"},
        {"max_depth": True},
        {"max_pages": 0},
        {"max_pages": 2.5},
        {"rate_limit": -1},
        {"rate_limit": "fast"},
        {"ignore_robots": "yes"},
        {"use_sitemap": 1},
        {"page_pictures": "no"},
    ])
    def test_bad_settings_are_refused(self, tmp_path: Path, bad) -> None:
        with pytest.raises(ProjectError, match="scan_settings"):
            parse_project({"name": "s", "base_url": BASE, "scan_settings": bad}, tmp_path)


class TestScanJob:
    def test_a_scan_saves_the_limits_it_started_with(self, tmp_path: Path, crawl: RecordingCrawl) -> None:
        path = _project(tmp_path)
        _scan({"path": path, "max_depth": 5, "max_pages": 200, "rate_limit": 0.5,
               "ignore_robots": True, "allow_cross_origin": False, "use_sitemap": False})
        assert _raw(path)["scan_settings"] == {
            "max_depth": 5, "max_pages": 200, "rate_limit": 0.5, "ignore_robots": True,
            "allow_cross_origin": False, "use_sitemap": False, "page_pictures": True,
        }
        assert load_project(path).scan_settings == ScanSettings(5, 200, 0.5, True, False, False)
        loaded = dispatch("POST", "/api/projects/load", {"path": path})
        assert loaded["scan_settings"]["max_pages"] == 200

    def test_the_next_scan_without_limits_uses_them(self, tmp_path: Path, crawl: RecordingCrawl) -> None:
        path = _project(tmp_path, scan_settings={"max_depth": 1, "max_pages": 7, "ignore_robots": True,
                                                 "use_sitemap": False})
        _scan({"path": path})
        b = crawl.bounds[-1]
        assert (b.max_depth, b.max_pages, b.respect_robots, b.use_sitemap, b.same_origin) == (
            1, 7, False, False, True)

    def test_a_named_limit_wins_and_the_rest_come_from_the_project(
        self, tmp_path: Path, crawl: RecordingCrawl
    ) -> None:
        path = _project(tmp_path, scan_settings={"max_depth": 1, "max_pages": 7})
        _scan({"path": path, "max_pages": 9})
        assert (crawl.bounds[-1].max_depth, crawl.bounds[-1].max_pages) == (1, 9)
        assert _raw(path)["scan_settings"]["max_pages"] == 9
        assert _raw(path)["scan_settings"]["max_depth"] == 1

    def test_a_project_without_them_scans_with_the_defaults_and_is_left_alone(
        self, tmp_path: Path, crawl: RecordingCrawl
    ) -> None:
        path = _project(tmp_path)
        _scan({"path": path})
        assert crawl.bounds[-1] == CrawlBounds()
        assert "scan_settings" not in _raw(path)
        _scan({"path": path, **ScanSettings().to_dict()})
        assert "scan_settings" not in _raw(path)

    def test_going_back_to_the_defaults_is_saved(self, tmp_path: Path, crawl: RecordingCrawl) -> None:
        path = _project(tmp_path, scan_settings={"max_pages": 7})
        _scan({"path": path, **ScanSettings().to_dict()})
        assert _raw(path)["scan_settings"] == ScanSettings().to_dict()
        _scan({"path": path})
        assert crawl.bounds[-1] == CrawlBounds()

    def test_a_look_only_scan_saves_nothing(self, tmp_path: Path, crawl: RecordingCrawl) -> None:
        path = _project(tmp_path)
        _scan({"path": path, "save": False, "max_pages": 9})
        assert crawl.bounds[-1].max_pages == 9
        assert "scan_settings" not in _raw(path)

    def test_adding_a_page_does_not_change_them(self, tmp_path: Path, crawl: RecordingCrawl) -> None:
        path = _project(tmp_path, scan_settings={"max_pages": 7})
        _scan({"path": path, "only": [f"{BASE}contact"], "max_pages": 1})
        assert crawl.only[-1] == [f"{BASE}contact"]
        assert _raw(path)["scan_settings"]["max_pages"] == 7

    def test_a_bad_limit_is_refused_before_anything_is_saved(
        self, tmp_path: Path, crawl: RecordingCrawl
    ) -> None:
        path = _project(tmp_path)
        with pytest.raises(RouteError) as info:
            dispatch("POST", "/api/jobs/scan", {"path": path, "max_pages": 0})
        assert info.value.status == 400
        assert "scan_settings" not in _raw(path)
        assert crawl.bounds == []
