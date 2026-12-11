"""Agent bridge run tools: run_test, wait_job, cancel_job, render_report, view_capture.

The runner is stubbed through `server_routes._run_flow` with a fake that emits
the real event shapes and writes real PNGs, so reports compare actual images
against baselines approved through the engine's own approve route.
"""

from __future__ import annotations

import base64
import json
import threading
import time
from pathlib import Path

import cv2
import numpy as np
import pytest

from fuzzmark.agent import EngineLocator, McpServer, Toolset, ToolError
from fuzzmark.agent.images import MAX_SIDE, ImageError, prepare_image
from fuzzmark.agent.summaries import report_summary, run_progress
from fuzzmark.capture import ConsoleMessage
from fuzzmark.driver import CaptureArtifact, RunResult
from fuzzmark.jobs import JobCancelled
from fuzzmark.server import RouteError, dispatch, make_server
from fuzzmark.server import routes as server_routes
from fuzzmark.server.app import bound_address
from fuzzmark.server.discovery import make_engine_info, write_discovery


TOKEN = "runs-token"


@pytest.fixture
def engine(tmp_path: Path):
    server = make_server(host="127.0.0.1", port=0, token=TOKEN)
    host, port = bound_address(server)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    discovery = tmp_path / "engine.json"
    write_discovery(discovery, make_engine_info(host, port, TOKEN, "0.1.0"))
    try:
        yield discovery
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)


@pytest.fixture
def project(tmp_path: Path) -> Path:
    root = tmp_path / "site"
    (root / "tests").mkdir(parents=True)
    test = {
        "name": "Signup",
        "flow": [
            {"kind": "visit", "url": "http://x/"},
            {"kind": "fill", "selector": "#email", "value": "a@b.co"},
            {"kind": "capture", "name": "filled"},
        ],
    }
    (root / "tests" / "signup.json").write_text(json.dumps(test), encoding="utf-8")
    path = root / "project.json"
    path.write_text(
        json.dumps(
            {
                "name": "demo",
                "base_url": "http://x/",
                "environment": "staging",
                "baselines": "baselines",
                "tests": ["tests/signup.json"],
            }
        ),
        encoding="utf-8",
    )
    return path


class FakeRunner:
    """Stands in for `driver.run_flow`: emits run events and writes a PNG per capture."""

    def __init__(self) -> None:
        self.image = np.full((300, 400, 3), 240, dtype=np.uint8)
        self.gate: threading.Event | None = None
        self.calls: list[dict] = []

    def __call__(self, test, output_dir, *, viewport, headless, session, slow_mo_ms=0,
                 on_event=None, cancel=None, guard=None, outcome_config=None):
        self.calls.append({"headless": headless, "slow_mo_ms": slow_mo_ms})
        emit = on_event or (lambda e: None)
        emit({"event": "started", "test_name": test.name, "total_steps": len(test.flow),
              "viewports": []})
        captures = []
        for idx, step in enumerate(test.flow):
            emit({"event": "step_started", "index": idx, "kind": step.kind, "viewport": None})
            if self.gate is not None and idx == 1:
                while not self.gate.wait(0.02):
                    if cancel is not None and cancel.is_set():
                        raise JobCancelled()
            if step.kind == "capture":
                shot = Path(output_dir) / f"{step.name}.png"
                shot.parent.mkdir(parents=True, exist_ok=True)
                cv2.imwrite(str(shot), self.image)
                captures.append(CaptureArtifact(name=step.name, step_index=idx,
                                                screenshot_path=str(shot)))
                emit({"event": "capture", "name": step.name, "index": idx,
                      "screenshot_path": str(shot), "viewport": None})
            emit({"event": "step_finished", "index": idx, "kind": step.kind, "viewport": None})
        emit({"event": "console_error", "level": "error", "text": "boom", "viewport": None})
        return RunResult(test_name=test.name, captures=captures,
                         console_errors=[ConsoleMessage(level="error", text="boom")])


@pytest.fixture
def runner(monkeypatch: pytest.MonkeyPatch) -> FakeRunner:
    fake = FakeRunner()
    monkeypatch.setattr(server_routes, "_run_flow", fake)
    return fake


@pytest.fixture
def toolset(engine: Path, project: Path) -> Toolset:
    locator = EngineLocator(discovery_path=engine, allow_spawn=False)
    tools = Toolset(locator)
    tools.call("open_project", {"path": str(project)})
    yield tools
    locator.close()


def _approve_last_run(project: Path) -> None:
    run = json.loads((project.parent / "runs" / "signup" / "result.json").read_text())
    dispatch("POST", "/api/projects/baselines/approve", {"path": str(project), "result": run})


class TestRunTest:
    def test_first_run_has_no_baseline(self, toolset: Toolset, runner: FakeRunner) -> None:
        out = toolset.call("run_test", {"test": "signup"})
        assert out["state"] == "finished"
        assert out["origin"] == "agent"
        assert out["label"] == "Signup"
        progress = out["progress"]
        assert progress["steps_done"] == 3 and progress["total_steps"] == 3
        assert progress["captures"] == ["filled"]
        assert progress["console_errors"] == 1
        report = out["report"]
        assert report["verdict_counts"] == {"no-baseline": 1}
        assert report["needs_review"] == []
        assert "approved as baselines" in report["note"]
        assert report["console_errors"][0]["text"] == "boom"
        assert Path(report["report_html"]).exists()

    def test_unchanged_page_passes_and_change_is_caught(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        toolset.call("run_test", {"test": "tests/signup.json"})
        _approve_last_run(project)

        same = toolset.call("run_test", {"test": "Signup"})["report"]
        assert same["verdict_counts"] == {"pass": 1}
        assert same["needs_review"] == []

        runner.image[40:260, 40:360] = (0, 0, 200)
        changed = toolset.call("run_test", {"test": "signup"})["report"]
        assert changed["needs_review"] == ["filled"]
        entry = changed["entries"][0]
        assert entry["verdict"] not in ("pass", "no-baseline")
        assert Path(entry["diff_path"]).exists()
        assert Path(entry["baseline_path"]).exists()

    def test_headed_is_passed_through(self, toolset: Toolset, runner: FakeRunner) -> None:
        toolset.call("run_test", {"test": "signup", "headed": True})
        assert runner.calls[-1] == {"headless": False, "slow_mo_ms": 250}

    def test_unknown_test_lists_available(self, toolset: Toolset, runner: FakeRunner) -> None:
        with pytest.raises(ToolError, match=r"available: \['Signup'\]"):
            toolset.call("run_test", {"test": "checkout"})

    def test_progress_then_wait_then_cancel(self, toolset: Toolset, runner: FakeRunner) -> None:
        runner.gate = threading.Event()
        try:
            started = toolset.call("run_test", {"test": "signup", "wait_s": 0.3})
            assert started["state"] == "running"
            assert "wait_job" in started["hint"]
            assert started["progress"]["current_step"] == "#1 fill"
            assert started["progress"]["steps_done"] == 1

            again = toolset.call("wait_job", {"job_id": started["job_id"], "wait_s": 0.1})
            assert again["state"] == "running"
            assert again["progress"]["steps_done"] == 1

            cancelled = toolset.call("cancel_job", {"job_id": started["job_id"]})
            assert cancelled["state"] == "cancelled"
            assert "report" not in cancelled
        finally:
            runner.gate.set()

    def test_wait_job_finishes_and_reuses_report(self, toolset: Toolset, runner: FakeRunner) -> None:
        runner.gate = threading.Event()
        started = toolset.call("run_test", {"test": "signup", "wait_s": 0})
        runner.gate.set()
        done = toolset.call("wait_job", {"job_id": started["job_id"], "wait_s": 10})
        assert done["state"] == "finished"
        assert done["progress"]["steps_done"] == 3
        again = toolset.call("wait_job", {"job_id": started["job_id"], "wait_s": 0})
        assert again["report"] is done["report"]

    def test_wait_job_on_app_started_job(self, toolset: Toolset, runner: FakeRunner, project: Path) -> None:
        handle = dispatch("POST", "/api/jobs/run", {"path": str(project), "test": "tests/signup.json"})
        out = toolset.call("wait_job", {"job_id": handle["job_id"], "wait_s": 10})
        assert out["origin"] == "app"
        assert out["report"]["verdict_counts"] == {"no-baseline": 1}

    def test_failed_run_reports_error(
        self, toolset: Toolset, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def broken(test, output_dir, **kwargs):
            raise RuntimeError("selector #email not found")

        monkeypatch.setattr(server_routes, "_run_flow", broken)
        out = toolset.call("run_test", {"test": "signup"})
        assert out["state"] == "error"
        assert "selector #email not found" in out["error"]


class TestRenderReport:
    def test_rerenders_last_run_against_new_baselines(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        toolset.call("run_test", {"test": "signup"})
        _approve_last_run(project)
        out = toolset.call("render_report", {"test": "signup"})
        assert out["verdict_counts"] == {"pass": 1}

    def test_without_a_run(self, toolset: Toolset) -> None:
        from fuzzmark.agent import EngineError

        with pytest.raises(EngineError, match="run the test first"):
            toolset.call("render_report", {"test": "signup"})

    def test_engine_route_rejects_escaping_test_path(self, project: Path) -> None:
        with pytest.raises(RouteError) as excinfo:
            dispatch("POST", "/api/projects/tests/report", {"path": str(project), "test": "../x.json"})
        assert excinfo.value.status == 400


class TestViewCapture:
    def _decode(self, content) -> tuple[dict, np.ndarray]:
        meta = json.loads(content.blocks[0]["text"])
        image = content.blocks[1]
        assert image["type"] == "image" and image["mimeType"] == "image/png"
        raw = np.frombuffer(base64.b64decode(image["data"]), dtype=np.uint8)
        return meta, cv2.imdecode(raw, cv2.IMREAD_COLOR)

    def test_capture_baseline_and_diff(
        self, toolset: Toolset, runner: FakeRunner, project: Path
    ) -> None:
        toolset.call("run_test", {"test": "signup"})
        _approve_last_run(project)
        runner.image[40:260, 40:360] = (0, 0, 200)
        entry = toolset.call("run_test", {"test": "signup"})["report"]["entries"][0]

        meta, img = self._decode(toolset.call("view_capture", {"test": "signup", "capture": "filled"}))
        assert (meta["width"], meta["height"], meta["scale"]) == (400, 300, 1.0)
        assert tuple(img[150, 200]) == (0, 0, 200)

        _, base = self._decode(
            toolset.call("view_capture", {"test": "signup", "capture": "filled", "kind": "baseline"})
        )
        assert tuple(base[150, 200]) == (240, 240, 240)

        diff_meta, _ = self._decode(
            toolset.call("view_capture", {"test": "signup", "capture": "filled", "kind": "diff"})
        )
        assert diff_meta["path"] == str(Path(entry["diff_path"]).resolve())
        assert diff_meta["path"] != meta["path"]

    def test_uses_last_run_when_no_report_cached(
        self, engine: Path, project: Path, runner: FakeRunner
    ) -> None:
        dispatch("POST", "/api/jobs/run", {"path": str(project), "test": "tests/signup.json"})
        deadline = time.time() + 5
        while not (project.parent / "runs" / "signup" / "result.json").exists():
            assert time.time() < deadline
            time.sleep(0.01)
        time.sleep(0.05)
        fresh = Toolset(EngineLocator(discovery_path=engine, allow_spawn=False))
        content = fresh.call(
            "view_capture", {"project": str(project), "test": "signup", "capture": "filled"}
        )
        assert content.blocks[1]["type"] == "image"

    def test_missing_capture_and_kind_errors(self, toolset: Toolset, runner: FakeRunner) -> None:
        toolset.call("run_test", {"test": "signup"})
        with pytest.raises(ToolError, match=r"captures: \['filled'\]"):
            toolset.call("view_capture", {"test": "signup", "capture": "nope"})
        with pytest.raises(ToolError, match="no baseline image"):
            toolset.call("view_capture", {"test": "signup", "capture": "filled", "kind": "baseline"})

    def test_path_must_stay_inside_project(
        self, toolset: Toolset, project: Path, tmp_path: Path
    ) -> None:
        outside = tmp_path / "secret.png"
        cv2.imwrite(str(outside), np.zeros((5, 5, 3), dtype=np.uint8))
        with pytest.raises(ToolError, match="outside the project"):
            toolset.call("view_capture", {"path": str(outside)})
        with pytest.raises(ToolError, match="outside the project"):
            toolset.call("view_capture", {"path": "../secret.png"})
        inside = project.parent / "shot.png"
        cv2.imwrite(str(inside), np.zeros((5, 5, 3), dtype=np.uint8))
        meta, _ = self._decode(toolset.call("view_capture", {"path": "shot.png"}))
        assert meta["width"] == 5

    def test_image_over_mcp(self, toolset: Toolset, runner: FakeRunner) -> None:
        toolset.call("run_test", {"test": "signup"})
        reply = McpServer(toolset).handle(
            {"jsonrpc": "2.0", "id": 9, "method": "tools/call",
             "params": {"name": "view_capture", "arguments": {"test": "signup", "capture": "filled"}}}
        )
        content = reply["result"]["content"]
        assert [c["type"] for c in content] == ["text", "image"]
        assert reply["result"]["isError"] is False


class TestPrepareImage:
    def test_tall_page_is_scaled_with_hint_and_crop_zooms(self, tmp_path: Path) -> None:
        path = tmp_path / "tall.png"
        img = np.full((6000, 1280, 3), 255, dtype=np.uint8)
        img[5000:5100, 100:300] = (0, 0, 0)
        cv2.imwrite(str(path), img)

        data, mime, meta = prepare_image(path)
        out = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_COLOR)
        assert out.shape[0] == MAX_SIDE
        assert meta["scale"] < 0.5 and "crop" in meta["hint"]

        data, _, meta = prepare_image(path, {"x": 0, "y": 4900, "width": 1280, "height": 400})
        out = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_COLOR)
        assert out.shape[:2] == (400, 1280)
        assert meta["scale"] == 1.0
        assert tuple(out[150, 200]) == (0, 0, 0)

    def test_bad_inputs(self, tmp_path: Path) -> None:
        path = tmp_path / "x.png"
        cv2.imwrite(str(path), np.zeros((10, 10, 3), dtype=np.uint8))
        with pytest.raises(ImageError, match="outside"):
            prepare_image(path, {"x": 20, "y": 0})
        bogus = tmp_path / "bogus.png"
        bogus.write_text("nope")
        with pytest.raises(ImageError, match="not a readable image"):
            prepare_image(bogus)


class TestSummaries:
    def test_run_progress_counts_and_spam(self) -> None:
        progress = run_progress(
            [
                {"event": "job_started"},
                {"event": "started", "total_steps": 4, "viewports": ["desktop", "mobile"]},
                {"event": "step_started", "index": 0, "kind": "visit", "viewport": "desktop"},
                {"event": "step_finished", "index": 0, "kind": "visit", "viewport": "desktop"},
                {"event": "capture", "name": "home", "viewport": "desktop"},
                {"event": "failed_request", "url": "http://x/a.js"},
                {"event": "spam_check", "selector": "#go", "wait_seconds": 5, "outcome": "retrying"},
                {"event": "spam_check", "selector": "#go", "wait_seconds": 5, "outcome": "passed"},
                {"event": "step_started", "index": 1, "kind": "submit", "viewport": "desktop"},
            ]
        )
        assert progress == {
            "steps_done": 1,
            "total_steps": 4,
            "viewports": ["desktop", "mobile"],
            "current_step": "#1 submit @desktop",
            "captures": ["home@desktop"],
            "failed_requests": 1,
            "spam_checks": [{"selector": "#go", "wait_seconds": 5, "outcome": "passed"}],
        }

    def test_report_summary_truncates_long_error_lists(self) -> None:
        body = {
            "report": {
                "test_name": "t",
                "entries": [{"name": "a", "verdict": "layout-break", "score": 0.912345678}],
                "verdict_counts": {"layout-break": 1},
                "failed_requests": [{"url": f"http://x/{i}"} for i in range(25)],
            },
            "index_path": "/r/index.html",
        }
        summary = report_summary(body)
        assert summary["needs_review"] == ["a"]
        assert summary["entries"][0]["score"] == 0.91235
        assert len(summary["failed_requests"]) == 10
        assert summary["failed_requests_total"] == 25
        assert summary["report_html"] == "/r/index.html"

    def test_report_summary_shortens_long_outcome_values(self) -> None:
        body = {
            "report": {
                "test_name": "t",
                "outcomes": [
                    {"selector": "#a", "value": "a" * 5039, "verdict": "undetermined"},
                    {"selector": "#b", "value": "short", "verdict": "rejected-valid"},
                ],
            },
        }
        summary = report_summary(body)
        assert summary["undetermined"][0]["value"] == "a" * 40 + "… (5,039 characters)"
        assert summary["findings"][0]["value"] == "short"


class TestJobLogRoute:
    def test_since_pages_through_events(
        self, project: Path, runner: FakeRunner
    ) -> None:
        handle = dispatch("POST", "/api/jobs/run", {"path": str(project), "test": "tests/signup.json"})
        job_id = handle["job_id"]
        deadline = time.time() + 5
        while dispatch("GET", f"/api/jobs/{job_id}", {})["state"] != "finished":
            assert time.time() < deadline
            time.sleep(0.01)
        first = dispatch("GET", f"/api/jobs/{job_id}/log", {"since": "0"})
        assert first["events"][0]["event"] == "job_started"
        assert first["events"][-1]["event"] == "finished"
        rest = dispatch("GET", f"/api/jobs/{job_id}/log", {"since": str(first["next"] - 2)})
        assert [e["event"] for e in rest["events"]] == ["console_error", "finished"]
        assert rest["next"] == first["next"]
        with pytest.raises(RouteError):
            dispatch("GET", f"/api/jobs/{job_id}/log", {"since": "x"})
        with pytest.raises(RouteError) as excinfo:
            dispatch("GET", "/api/jobs/nope/log", {})
        assert excinfo.value.status == 404
