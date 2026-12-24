"""Page pictures (item 24, step 1): naming, shrinking, and which files a scan touches.

The crawl is stubbed through `server_routes._crawl`; `test_pictures_browser.py`
takes real ones.
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import cv2
import numpy as np
import pytest

import fuzzmark.server.routes as server_routes
from fuzzmark.agent import Toolset
from fuzzmark.agent.tools import ToolError
from fuzzmark.jobs import JobCancelled, get_job
from fuzzmark.scanner import CrawlBounds, Page, SiteMap, SkippedUrl
from fuzzmark.scanner.crawler import FetchResult, bfs_crawl
from fuzzmark.scanner.pictures import delete_pictures, picture_name, save_picture
from fuzzmark.server import RouteError, dispatch

from tests.test_agent_runs import engine, project, toolset  # noqa: F401

BASE = "http://site.test/"


def _shot(width: int = 1280, height: int = 720, shade: int = 200) -> bytes:
    ok, buf = cv2.imencode(".png", np.full((height, width, 3), shade, dtype=np.uint8))
    assert ok
    return buf.tobytes()


class Site:
    """A stub crawl of the pages at `paths`, saving pictures as the real one does."""

    def __init__(self, *paths: str) -> None:
        self.paths = list(paths)
        self.without: set[str] = set()
        self.shade = 200
        self.stop_after: int | None = None
        self.fail = False
        self.pictures: list = []

    def __call__(self, base_url, bounds, *, on_event, on_progress, skip_urls=(), start_pages=(), only=None,
                 pictures=None, **_kw):
        self.pictures.append(pictures)
        site = SiteMap(base_url=base_url, bounds=bounds)
        for url in only or [f"{base_url}{p}" for p in self.paths]:
            if url in skip_urls:
                site.skipped.append(SkippedUrl(url=url, reason="removed"))
                continue
            name = None
            if pictures is not None and url not in self.without:
                name = save_picture(pictures, url, _shot(shade=self.shade))
            site.pages.append(Page(url=url, depth=0, parent_url=None, title=url, thumbnail=name,
                                   source="added" if url in start_pages else None))
            on_event({"event": "page_found", "url": url})
            on_progress(site)
            if self.stop_after == len(site.pages):
                raise JobCancelled()
        if self.fail:
            raise OSError("browser went away")
        return site


@pytest.fixture
def crawl(monkeypatch) -> Site:
    site = Site("", "about", "contact")
    monkeypatch.setattr(server_routes, "_crawl", site)
    return site


@pytest.fixture
def path(tmp_path: Path) -> str:
    file = tmp_path / "project.json"
    file.write_text(json.dumps({"name": "site", "base_url": BASE}), encoding="utf-8")
    return str(file)


def _scan(path: str, **payload) -> dict:
    return _end(dispatch("POST", "/api/jobs/scan", {"path": path, **payload}))


def _end(handle: dict) -> dict:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


def _saved(path: str) -> dict[str, dict]:
    raw = json.loads((Path(path).parent / "scan.json").read_text(encoding="utf-8"))
    return {p["url"].removeprefix(BASE): p for p in raw["pages"]}


def _files(path: str) -> set[str]:
    return {p.name for p in (Path(path).parent / "thumbnails").glob("*") if p.name != ".gitignore"}


def _names(*paths: str) -> set[str]:
    return {picture_name(f"{BASE}{p}") for p in paths}


class TestPicture:
    def test_it_is_a_640_wide_jpeg_named_from_the_url(self, tmp_path: Path) -> None:
        folder = tmp_path / "thumbnails"
        name = save_picture(folder, f"{BASE}a?b=c", _shot())
        assert name == f"thumbnails/{picture_name(f'{BASE}a?b=c')}"
        data = (tmp_path / name).read_bytes()
        assert data[:3] == b"\xff\xd8\xff"
        assert cv2.imread(str(tmp_path / name)).shape[:2] == (360, 640)
        assert picture_name(f"{BASE}a?b=c") != picture_name(f"{BASE}a")
        assert (folder / ".gitignore").read_text(encoding="utf-8") == "*\n"
        assert len(list(folder.iterdir())) == 2

    def test_a_small_page_is_not_enlarged(self, tmp_path: Path) -> None:
        name = save_picture(tmp_path / "thumbnails", BASE, _shot(320, 200))
        assert cv2.imread(str(tmp_path / name)).shape[:2] == (200, 320)

    def test_deleting_touches_only_the_named_pages(self, tmp_path: Path) -> None:
        folder = tmp_path / "thumbnails"
        for p in ("a", "b"):
            save_picture(folder, f"{BASE}{p}", _shot())
        (folder / "mine.jpg").write_bytes(b"x")
        delete_pictures(folder, [f"{BASE}a", f"{BASE}never"])
        assert {p.name for p in folder.iterdir()} == _names("b") | {"mine.jpg", ".gitignore"}
        delete_pictures(tmp_path / "none", [BASE, "http://x/\ud800"])

    def test_the_crawl_puts_it_on_the_page_and_out_of_the_events(self) -> None:
        events: list[dict] = []
        pages = {BASE: FetchResult(title="Home", links=["/a"], thumbnail="thumbnails/x.jpg"),
                 f"{BASE}a": FetchResult(title="A")}
        site = bfs_crawl(BASE, CrawlBounds(), pages.__getitem__, on_event=events.append)
        home, a = site.to_dict()["pages"]
        assert home["thumbnail"] == "thumbnails/x.jpg"
        assert "thumbnail" not in a
        assert "thumbnail" not in json.dumps(events)


class TestScan:
    def test_each_page_has_one_and_the_job_result_names_none(self, path: str, crawl: Site) -> None:
        snap = _scan(path)
        saved = _saved(path)
        assert {p: s["thumbnail"] for p, s in saved.items()} == {
            p: f"thumbnails/{picture_name(BASE + p)}" for p in ("", "about", "contact")}
        assert _files(path) == _names("", "about", "contact")
        assert snap["state"] == "finished"
        job = get_job(snap["id"] if "id" in snap else snap["job_id"])
        assert "thumbnail" not in json.dumps([snap, list(job.stream())])

    def test_with_the_setting_off_none_is_taken(self, path: str, crawl: Site) -> None:
        _scan(path, page_pictures=False)
        assert crawl.pictures == [None]
        assert not (Path(path).parent / "thumbnails").exists()
        assert all("thumbnail" not in p for p in _saved(path).values())
        assert json.loads(Path(path).read_text(encoding="utf-8"))["scan_settings"]["page_pictures"] is False
        _scan(path)
        _end(dispatch("POST", "/api/projects/pages/add", {"path": path, "url": f"{BASE}hidden"}))
        assert crawl.pictures == [None, None, None]

    def test_turning_it_off_deletes_the_old_ones_when_a_scan_finishes(self, path: str, crawl: Site) -> None:
        _scan(path)
        _scan(path, page_pictures=False)
        assert _files(path) == set()

    def test_a_bad_setting_is_refused(self, path: str) -> None:
        with pytest.raises(RouteError, match="page_pictures"):
            dispatch("POST", "/api/jobs/scan", {"path": path, "page_pictures": "yes"})

    def test_a_scan_that_only_looks_writes_none(self, path: str, crawl: Site) -> None:
        _scan(path)
        before = {f: (Path(path).parent / "thumbnails" / f).read_bytes() for f in _files(path)}
        crawl.paths, crawl.shade = [""], 10
        _scan(path, save=False)
        assert crawl.pictures[-1] is None
        assert before == {f: (Path(path).parent / "thumbnails" / f).read_bytes() for f in _files(path)}

    def test_a_rescan_replaces_and_a_finished_one_cleans_up(self, path: str, crawl: Site) -> None:
        _scan(path)
        folder = Path(path).parent / "thumbnails"
        (folder / "mine.jpg").write_bytes(b"x")
        old = (folder / picture_name(BASE)).read_bytes()
        crawl.paths, crawl.shade = ["", "contact", "new"], 10
        crawl.without = {f"{BASE}contact"}
        _scan(path)
        assert _files(path) == _names("", "new") | {"mine.jpg"}
        assert (folder / picture_name(BASE)).read_bytes() != old
        assert "thumbnail" not in _saved(path)["contact"]

    @pytest.mark.parametrize("how", ["stopped", "failed"])
    def test_a_stopped_or_failed_scan_deletes_nothing(self, path: str, crawl: Site, how: str) -> None:
        _scan(path)
        crawl.paths = ["", "new"]
        if how == "stopped":
            crawl.stop_after = 2
        else:
            crawl.fail = True
        assert _scan(path)["state"] == ("cancelled" if how == "stopped" else "error")
        assert _files(path) == _names("", "about", "contact", "new")
        saved = _saved(path)
        assert set(saved) == {"", "about", "contact", "new"}
        assert all((Path(path).parent / p["thumbnail"]).exists() for p in saved.values())

    def test_an_added_page_has_its_picture_and_nothing_is_deleted(self, path: str, crawl: Site) -> None:
        _scan(path)
        stray = f"{BASE}about"
        crawl.without = {stray}
        _scan(path, only=[stray])
        assert "thumbnail" not in _saved(path)["about"]
        _end(dispatch("POST", "/api/projects/pages/add", {"path": path, "url": f"{BASE}hidden"}))
        assert _saved(path)["hidden"]["thumbnail"] == f"thumbnails/{picture_name(f'{BASE}hidden')}"
        assert _files(path) == _names("", "about", "contact", "hidden")

    def test_a_removed_page_keeps_its_picture_until_a_scan_finishes(self, path: str, crawl: Site) -> None:
        _scan(path)
        page = {"path": path, "urls": [f"{BASE}about"]}
        dispatch("POST", "/api/projects/pages/remove", page)
        assert _files(path) == _names("", "about", "contact")
        dispatch("POST", "/api/projects/pages/restore", page)
        assert (Path(path).parent / _saved(path)["about"]["thumbnail"]).exists()

        dispatch("POST", "/api/projects/pages/remove", page)
        crawl.stop_after = 1
        _scan(path)
        assert "about" not in _saved(path)
        assert _files(path) == _names("", "about", "contact")
        crawl.stop_after = None
        _scan(path)
        assert _files(path) == _names("", "contact")
        dispatch("POST", "/api/projects/pages/restore", page)
        _scan(path)
        assert _files(path) == _names("", "about", "contact")

    def test_a_scan_from_before_pictures_loads_and_gains_them(self, path: str, crawl: Site) -> None:
        old = {"base_url": BASE, "skipped": [], "pages": [
            {"url": BASE, "depth": 0, "parent_url": None, "title": "Home", "links": [], "ctas": []}]}
        (Path(path).parent / "scan.json").write_text(json.dumps(old), encoding="utf-8")
        raw = json.loads(Path(path).read_text(encoding="utf-8"))
        Path(path).write_text(json.dumps({**raw, "scan": "scan.json"}), encoding="utf-8")
        body = dispatch("POST", "/api/projects/pages", {"path": path})
        assert [p["url"] for p in body["pages"]] == [BASE]
        assert "thumbnail" not in json.dumps(body)
        _scan(path)
        assert _files(path) == _names("", "about", "contact")


class TestForTheApp:
    def _pictures(self, path: str) -> dict:
        body = dispatch("POST", "/api/projects/pages", {"path": path})
        return {p["url"].removeprefix(BASE): p["picture"] for p in body["pages"]}

    def test_pages_and_recent_projects_say_where_the_picture_is(self, path: str, crawl: Site) -> None:
        crawl.without = {f"{BASE}about"}
        _scan(path)
        home = Path(path).parent.resolve() / "thumbnails" / picture_name(BASE)
        assert self._pictures(path)[""] == {"path": str(home), "at": home.stat().st_mtime}
        assert self._pictures(path)["about"] is None
        row = dispatch("POST", "/api/projects/summaries", {"paths": [path]})["projects"][0]
        assert row["picture"] == {"path": str(home), "at": home.stat().st_mtime}

        os.utime(home, (1000, 1000))
        assert self._pictures(path)[""]["at"] == 1000
        home.unlink()
        assert self._pictures(path)[""] is None
        assert "picture" not in dispatch("POST", "/api/projects/summaries", {"paths": [path]})["projects"][0]

    def test_a_path_in_the_scan_never_leads_out_of_the_folder(self, path: str, crawl: Site) -> None:
        _scan(path)
        (Path(path).parent / "secret.jpg").write_bytes(b"x")
        scan = Path(path).parent / "scan.json"
        raw = json.loads(scan.read_text(encoding="utf-8"))
        for page, name in zip(raw["pages"], ("../secret.jpg", 7, "")):
            page["thumbnail"] = name
        scan.write_text(json.dumps(raw), encoding="utf-8")
        assert set(self._pictures(path).values()) == {None}


class TestAgent:
    def _no_picture(self, out) -> None:
        text = json.dumps(out)
        assert "thumbnail" not in text and ".jpg" not in text

    def test_no_tool_returns_a_picture_or_its_path(self, toolset: Toolset, project: Path, crawl: Site) -> None:
        scan = toolset.call("scan_site", {"save": True})
        assert scan["state"] == "finished"
        folder = project.parent / "thumbnails"
        pictures = [p for p in folder.iterdir() if p.suffix == ".jpg"]
        assert len(pictures) == 3
        self._no_picture(scan)
        self._no_picture(toolset.call("wait_job", {"job_id": scan["job_id"]}))
        self._no_picture(toolset.call("add_page", {"url": "http://x/hidden"}))
        for tool in ("list_pages", "list_jobs", "list_tests", "journey_ideas", "get_review_state", "engine_status"):
            self._no_picture(toolset.call(tool, {}))
        self._no_picture(toolset.call("open_project", {"path": str(project)}))

        (project.parent / "link").symlink_to(folder)
        name = pictures[0].name
        for given in (str(pictures[0]), f"thumbnails/{name}", f"link/{name}", f"tests/../thumbnails/{name}"):
            with pytest.raises(ToolError, match="page picture"):
                toolset.call("view_capture", {"path": given})
        if (project.parent / "THUMBNAILS").exists():
            with pytest.raises(ToolError, match="page picture"):
                toolset.call("view_capture", {"path": f"THUMBNAILS/{name}"})
