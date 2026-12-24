"""Agent bridge authoring tools: save_test, scan_site, approve_baseline.

Shares the engine, project, and fake runner fixtures with the run-tool tests.
The crawler is stubbed through `server_routes._crawl`.
"""

from __future__ import annotations

import json
import threading
from pathlib import Path

import pytest

from fuzzmark.agent import EngineError, EngineLocator, McpServer, Toolset
from fuzzmark.scanner import Page, SiteMap, SkippedUrl
from fuzzmark.server import dispatch
from fuzzmark.server import routes as server_routes

from tests.test_agent_runs import FakeRunner, engine, project, runner, toolset  # noqa: F401


CHECKOUT = {
    "name": "Checkout",
    "flow": [
        {"kind": "visit", "url": "http://x/checkout"},
        {"kind": "fill", "selector": "#card", "value": "4111 1111 1111 1111"},
        {"kind": "submit", "selector": "button[type=submit]"},
        {"kind": "capture", "name": "after-submit", "mask_selectors": [".timestamp"]},
    ],
}


class FakeCrawl:
    def __init__(self) -> None:
        self.calls: list[dict] = []
        self.gate: threading.Event | None = None
        self.pages = ["", "about", "contact"]

    def __call__(self, base_url, bounds, *, headless=True, session=None, landing_url=None, on_event=None, cancel=None,
                 skip_urls=(), on_progress=None, start_pages=(), only=None, pictures=None):
        self.calls.append({"max_pages": bounds.max_pages, "max_depth": bounds.max_depth,
                           "headless": headless})
        emit = on_event or (lambda e: None)
        emit({"event": "started", "base_url": base_url, "max_depth": bounds.max_depth,
              "max_pages": bounds.max_pages})
        pages = []
        for i, suffix in enumerate(self.pages):
            if self.gate is not None and i == 1:
                self.gate.wait(5)
            url = base_url + suffix
            pages.append(Page(url=url, depth=0 if i == 0 else 1, parent_url=None if i == 0 else base_url,
                              title=suffix or "Home"))
            emit({"event": "page_found", "url": url, "depth": 0, "title": suffix, "error": None,
                  "cta_count": 0})
            if on_progress is not None:
                on_progress(SiteMap(base_url=base_url, bounds=bounds, pages=list(pages)))
        emit({"event": "page_skipped", "url": base_url + "logout", "reason": "exclude:logout"})
        return SiteMap(
            base_url=base_url,
            bounds=bounds,
            pages=pages,
            skipped=[SkippedUrl(url=base_url + "logout", reason="exclude:logout", parent_url=base_url),
                     SkippedUrl(url=base_url + "admin", reason="robots", parent_url=base_url)],
        )


@pytest.fixture
def crawl(monkeypatch: pytest.MonkeyPatch) -> FakeCrawl:
    fake = FakeCrawl()
    monkeypatch.setattr(server_routes, "_crawl", fake)
    return fake


class TestSaveTest:
    def test_saves_lists_and_runs(self, toolset: Toolset, runner: FakeRunner, project: Path) -> None:
        out = toolset.call("save_test", {"test": CHECKOUT})
        assert out["saved"] == {
            "name": "Checkout",
            "path": "tests/Checkout.json",
            "steps": 4,
            "captures": ["after-submit"],
        }
        assert (project.parent / "tests" / "Checkout.json").exists()
        names = [t["name"] for t in toolset.call("list_tests", {})["tests"]]
        assert names == ["Signup", "Checkout"]
        ran = toolset.call("run_test", {"test": "checkout"})
        assert ran["state"] == "finished"
        assert ran["report"]["verdict_counts"] == {"no-baseline": 1}

    def test_validation_errors_come_back_verbatim(self, toolset: Toolset) -> None:
        bad = {"name": "x", "flow": [{"kind": "fill", "selector": "#a", "value": "b"},
                                     {"kind": "capture", "name": "c"}]}
        with pytest.raises(EngineError, match="invalid test: flow must begin with a 'visit' step"):
            toolset.call("save_test", {"test": bad})
        missing = {"name": "x", "flow": [{"kind": "visit", "url": "http://x/"},
                                         {"kind": "fill", "selector": "#a"},
                                         {"kind": "capture", "name": "c"}]}
        with pytest.raises(EngineError, match=r"step 1 \(fill\): missing fields \['value'\]"):
            toolset.call("save_test", {"test": missing})

    def test_overwrite_and_filename(self, toolset: Toolset, project: Path) -> None:
        toolset.call("save_test", {"test": CHECKOUT})
        with pytest.raises(EngineError, match="refusing to overwrite"):
            toolset.call("save_test", {"test": CHECKOUT})
        changed = {**CHECKOUT, "flow": CHECKOUT["flow"] + [{"kind": "capture", "name": "end"}]}
        out = toolset.call("save_test", {"test": changed, "overwrite": True})
        assert out["saved"]["captures"] == ["after-submit", "end"]

        pay_flow = [*CHECKOUT["flow"][:-1], {"kind": "capture", "name": "pay-after-submit"}]
        custom = toolset.call("save_test", {"test": {**CHECKOUT, "name": "Pay", "flow": pay_flow},
                                            "filename": "tests/flows/pay.json"})
        assert custom["saved"]["path"] == "tests/flows/pay.json"
        with pytest.raises(EngineError, match="non-escaping"):
            toolset.call("save_test", {"test": CHECKOUT, "filename": "../evil.json"})

        listed = json.loads(project.read_text())["tests"]
        assert listed == ["tests/signup.json", "tests/Checkout.json", "tests/flows/pay.json"]


class TestScanSite:
    def test_first_scan_saves_then_list_pages_works(
        self, toolset: Toolset, crawl: FakeCrawl, project: Path
    ) -> None:
        out = toolset.call("scan_site", {"max_pages": 10, "max_depth": 1})
        assert out["state"] == "finished"
        assert out["origin"] == "agent"
        assert crawl.calls[-1] == {"max_pages": 10, "max_depth": 1, "headless": True}
        scan = out["scan"]
        assert scan["page_count"] == 3
        assert scan["pages"][1] == {"url": "http://x/about", "title": "about", "depth": 1, "ctas": 0}
        assert scan["skipped_by_reason"] == {"exclude:logout": 1, "robots": 1}
        assert out["progress"] == {"pages_found": 3, "pages_skipped": 1, "max_pages": 10,
                                   "max_depth": 1, "last_page": "http://x/contact"}
        assert out["saved_to"] == str((project.parent / "scan.json").resolve())
        pages = toolset.call("list_pages", {})
        assert [p["url"] for p in pages["pages"]] == ["http://x/", "http://x/about", "http://x/contact"]

    def test_a_scan_without_limits_uses_the_project_s_saved_ones(
        self, toolset: Toolset, crawl: FakeCrawl, project: Path
    ) -> None:
        toolset.call("scan_site", {"max_pages": 10, "max_depth": 1})
        saved = json.loads(project.read_text(encoding="utf-8"))["scan_settings"]
        assert (saved["max_pages"], saved["max_depth"]) == (10, 1)
        toolset.call("scan_site", {"save": True})
        assert crawl.calls[-1] == {"max_pages": 10, "max_depth": 1, "headless": True}

    def test_existing_scan_is_kept_unless_save_true(
        self, toolset: Toolset, crawl: FakeCrawl, project: Path
    ) -> None:
        toolset.call("scan_site", {})
        crawl.pages = ["", "new"]
        kept = toolset.call("scan_site", {})
        assert "saved_to" not in kept
        assert "save=true" in kept["not_saved"]
        assert len(toolset.call("list_pages", {})["pages"]) == 3

        replaced = toolset.call("scan_site", {"save": True})
        assert "saved_to" in replaced
        assert len(toolset.call("list_pages", {})["pages"]) == 2

    def test_explicit_save_false_on_new_project(
        self, toolset: Toolset, crawl: FakeCrawl, project: Path
    ) -> None:
        out = toolset.call("scan_site", {"save": False})
        assert out["scan"]["page_count"] == 3
        assert "saved_to" not in out and "not_saved" not in out
        assert not (project.parent / "scan.json").exists()

    def test_progress_while_running(self, toolset: Toolset, crawl: FakeCrawl) -> None:
        crawl.gate = threading.Event()
        try:
            out = toolset.call("scan_site", {"wait_s": 0.3})
            assert out["state"] == "running"
            assert out["progress"]["pages_found"] == 1
        finally:
            crawl.gate.set()
        done = toolset.call("wait_job", {"job_id": out["job_id"], "wait_s": 10})
        assert done["state"] == "finished"
        assert "saved_to" in done
        again = toolset.call("wait_job", {"job_id": out["job_id"], "wait_s": 0})
        assert again["saved_to"] == done["saved_to"]

    def test_app_started_scan_is_not_saved_by_agent(
        self, toolset: Toolset, crawl: FakeCrawl, project: Path
    ) -> None:
        handle = dispatch("POST", "/api/jobs/scan", {"path": str(project)})
        out = toolset.call("wait_job", {"job_id": handle["job_id"], "wait_s": 10})
        assert out["scan"]["page_count"] == 3
        assert "saved_to" not in out and "not_saved" not in out


def _project_without_baselines(project: Path) -> None:
    raw = json.loads(project.read_text())
    raw.pop("baselines")
    project.write_text(json.dumps(raw))


class TestApproveBaseline:
    def test_sets_folder_when_missing_then_approves(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        _project_without_baselines(project)
        toolset.call("run_test", {"test": "signup"})
        out = toolset.call("approve_baseline", {"test": "signup"})
        assert out["baselines_dir_set"] == "baselines"
        assert json.loads(project.read_text())["baselines"] == "baselines"
        assert out["approved"] == [{"capture": "filled", "action": "new"}]
        assert out["report"]["verdict_counts"] == {"pass": 1}

        runner.image[0:100, 0:100] = (10, 200, 10)
        changed = toolset.call("run_test", {"test": "signup"})["report"]
        assert changed["needs_review"] == ["filled"]
        accepted = toolset.call("approve_baseline", {"test": "signup", "captures": ["filled"]})
        assert "baselines_dir_set" not in accepted
        assert accepted["approved"] == [{"capture": "filled", "action": "updated"}]
        assert accepted["report"]["verdict_counts"] == {"pass": 1}

    def test_custom_folder_and_unknown_capture(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        _project_without_baselines(project)
        toolset.call("run_test", {"test": "signup"})
        out = toolset.call("approve_baseline", {"test": "signup", "captures": ["nope"],
                                                "baselines_dir": "approved"})
        assert out["baselines_dir_set"] == "approved"
        assert out["approved"] == []
        assert out["unknown_captures"] == ["nope"]
        assert "skipped" not in out
        assert out["report"]["verdict_counts"] == {"no-baseline": 1}

    def test_variant_captures_are_left_out_and_said_so(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        toolset.call("run_test", {"test": "signup"})
        saved = project.parent / "runs" / "signup" / "result.json"
        run = json.loads(saved.read_text())
        run["captures"].append({**run["captures"][0], "variant": "bad"})
        saved.write_text(json.dumps(run))
        out = toolset.call("approve_baseline", {"test": "signup"})
        assert out["approved"] == [{"capture": "filled", "action": "new"}]
        assert "1 variant(s) were left out" in out["note"]
        assert "skipped" not in out
        assert not list((project.parent / "baselines").glob("@*"))

    def test_needs_a_run(self, toolset: Toolset) -> None:
        with pytest.raises(EngineError, match="run the test first"):
            toolset.call("approve_baseline", {"test": "signup"})

    def test_view_capture_sees_new_baseline(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        toolset.call("run_test", {"test": "signup"})
        toolset.call("approve_baseline", {"test": "signup"})
        content = toolset.call("view_capture", {"test": "signup", "capture": "filled", "kind": "baseline"})
        assert content.blocks[1]["type"] == "image"


def test_authoring_annotations(engine: Path) -> None:
    tools = {t["name"]: t for t in McpServer(Toolset(EngineLocator(discovery_path=engine, allow_spawn=False))).toolset.definitions()}
    assert tools["approve_baseline"]["annotations"]["destructiveHint"] is True
    for name in ("save_test", "scan_site"):
        ann = tools[name]["annotations"]
        assert ann["readOnlyHint"] is False and ann["destructiveHint"] is False
    assert tools["scan_site"]["annotations"]["openWorldHint"] is True
