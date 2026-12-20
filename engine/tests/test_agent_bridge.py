"""Agent bridge: engine client, locator, toolset, and the stdio MCP server.

The engine runs in-thread with a token and a discovery file pointing at it,
exactly as the desktop app's engine would advertise itself. Browser work is
stubbed through the routes' injection seams, so none of this needs Chromium.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
from pathlib import Path

import pytest

from fuzzmark.agent import (
    EngineError,
    EngineLocator,
    EngineUnavailable,
    McpServer,
    Toolset,
)
from fuzzmark.agent.mcp_server import SUPPORTED_PROTOCOL_VERSIONS
from fuzzmark.extractor import Field, Validation
from fuzzmark.jobs import get_job
from fuzzmark.server import dispatch, make_server
from fuzzmark.server import routes as server_routes
from fuzzmark.server.app import bound_address
from fuzzmark.server.discovery import make_engine_info, write_discovery


TOKEN = "bridge-token"

EMAIL = Field(
    selector="#email",
    kind="input",
    type="email",
    name="email",
    id="email",
    label="Email address",
    validation=Validation(required=True, maxlength=120),
)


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
    path = tmp_path / "site" / "project.json"
    path.parent.mkdir()
    dispatch("POST", "/api/projects/init", {"path": str(path), "name": "demo", "base_url": "http://x/"})
    dispatch(
        "POST",
        "/api/projects/tests/save",
        {
            "path": str(path),
            "test": {
                "name": "signup",
                "flow": [
                    {"kind": "visit", "url": "http://x/"},
                    {"kind": "fill", "selector": "#email", "value": "a@b.co"},
                    {"kind": "capture", "name": "filled"},
                ],
            },
        },
    )
    return path


@pytest.fixture
def stub_browser(monkeypatch: pytest.MonkeyPatch) -> dict:
    seen: dict = {"extract": [], "ctas": []}

    def fake_extract(url, *, session=None):
        seen["extract"].append(url)
        return [EMAIL]

    def fake_ctas(url, *, session=None):
        seen["ctas"].append(url)
        return []

    monkeypatch.setattr(server_routes, "_extract_fields", fake_extract)
    monkeypatch.setattr(server_routes, "_extract_ctas", fake_ctas)
    return seen


@pytest.fixture
def toolset(engine: Path) -> Toolset:
    locator = EngineLocator(discovery_path=engine, allow_spawn=False)
    yield Toolset(locator)
    locator.close()


class TestLocator:
    def test_uses_advertised_engine(self, engine: Path) -> None:
        locator = EngineLocator(discovery_path=engine, allow_spawn=False)
        status = locator.status()
        assert status["source"] == "shared"
        assert status["pid"] == os.getpid()
        assert locator.client().get("/api/jobs")["jobs"] is not None

    def test_without_engine_or_spawn_reports_unavailable(self, tmp_path: Path) -> None:
        locator = EngineLocator(discovery_path=tmp_path / "none.json", allow_spawn=False)
        with pytest.raises(EngineUnavailable) as excinfo:
            locator.client()
        assert "open the Fuzzmark app" in str(excinfo.value)

    def test_spawns_private_engine_then_switches_to_shared(self, tmp_path: Path, engine: Path) -> None:
        shared_slot = tmp_path / "slot.json"
        locator = EngineLocator(
            discovery_path=shared_slot, log_file=tmp_path / "engine-agent.log"
        )
        try:
            spawned = locator.client()
            assert locator.status()["source"] == "spawned"
            proc = locator._proc
            assert proc is not None and proc.poll() is None
            assert spawned.get("/api/jobs")["jobs"] == []
            assert not shared_slot.exists(), "private engine must not claim the shared slot"

            shared_slot.write_bytes(engine.read_bytes())
            assert locator.status()["source"] == "shared"
        finally:
            locator.close()
        assert proc.wait(timeout=10) is not None


class TestToolset:
    def test_open_project_accepts_folder_and_lists_tests(self, toolset: Toolset, project: Path) -> None:
        out = toolset.call("open_project", {"path": str(project.parent)})
        assert out["path"] == str(project.resolve())
        assert out["name"] == "demo"
        assert out["scan_saved"] is False
        assert out["tests"] == [
            {"name": "signup", "path": "tests/signup.json", "steps": 3, "captures": ["filled"]}
        ]
        assert toolset.project == str(project.resolve())

    def test_tools_default_to_open_project(self, toolset: Toolset, project: Path) -> None:
        from fuzzmark.agent import ToolError

        with pytest.raises(ToolError):
            toolset.call("list_tests", {})
        toolset.call("open_project", {"path": str(project)})
        assert toolset.call("list_tests", {})["tests"][0]["name"] == "signup"

    def test_missing_project_file(self, toolset: Toolset, tmp_path: Path) -> None:
        from fuzzmark.agent import ToolError

        with pytest.raises(ToolError, match="project file not found"):
            toolset.call("open_project", {"path": str(tmp_path / "nowhere")})

    def test_list_pages_without_scan_surfaces_engine_message(
        self, toolset: Toolset, project: Path
    ) -> None:
        toolset.call("open_project", {"path": str(project)})
        with pytest.raises(EngineError, match="run a scan first"):
            toolset.call("list_pages", {})

    def test_extract_runs_as_agent_job(
        self, toolset: Toolset, project: Path, stub_browser: dict
    ) -> None:
        toolset.call("open_project", {"path": str(project)})
        out = toolset.call("extract_fields", {"url": "http://x/signup"})
        assert stub_browser["extract"] == ["http://x/signup"]
        assert out["field_count"] == 1
        field = out["fields"][0]
        assert field["selector"] == "#email"
        assert field["validation"] == {"required": True, "maxlength": 120}
        assert "options" not in field

        jobs = toolset.call("list_jobs", {"origin": "agent"})["jobs"]
        assert jobs[0]["kind"] == "extract"
        assert jobs[0]["label"] == "http://x/signup"
        assert get_job(jobs[0]["job_id"]).origin == "agent"

    def test_extract_ctas(self, toolset: Toolset, project: Path, stub_browser: dict) -> None:
        out = toolset.call("extract_ctas", {"url": "http://x/", "project": str(project)})
        assert out == {"url": "http://x/", "cta_count": 0, "ctas": []}

    def test_suggest_from_url_and_from_fields(
        self, toolset: Toolset, project: Path, stub_browser: dict
    ) -> None:
        toolset.call("open_project", {"path": str(project)})
        from_url = toolset.call("suggest_values", {"url": "http://x/"})
        assert from_url["field_count"] == 1
        entry = from_url["fields"][0]
        assert entry["selector"] == "#email"
        categories = {s["category"] for s in entry["suggestions"]}
        assert {"empty", "format-invalid", "security"} <= categories
        assert all("field_ref" not in s for s in entry["suggestions"])

        extracted = toolset.call("extract_fields", {"url": "http://x/"})["fields"]
        from_fields = toolset.call("suggest_values", {"fields": extracted})
        assert from_fields == from_url

    def test_long_values_come_as_refs_that_save_test_expands(
        self, toolset: Toolset, project: Path, stub_browser: dict
    ) -> None:
        from fuzzmark.agent import ToolError

        toolset.call("open_project", {"path": str(project)})
        rows = toolset.call("suggest_values", {"url": "http://x/"})["fields"][0]["suggestions"]
        long_rows = [s for s in rows if "value_ref" in s]
        assert long_rows
        assert all("value" not in s for s in long_rows)
        assert all(len(s["value"]) <= 80 for s in rows if "value" in s)
        row = next(s for s in long_rows if s["label"] == "exactly maxlength (120)")
        assert row["preview"].endswith("… (120 characters)")
        over = next(s for s in long_rows if s["label"] == "one over maxlength (121)")
        assert over["expect"] == "rejected"

        def test(fill: dict) -> dict:
            return {"name": "Long", "flow": [
                {"kind": "visit", "url": "http://x/"},
                {"kind": "fill", "selector": "#email", **fill},
                {"kind": "capture", "name": "long-filled"},
            ]}

        toolset.call("save_test", {"test": test({"value_ref": row["value_ref"]})})
        saved = json.loads((project.parent / "tests" / "Long.json").read_text())
        fill = saved["flow"][1]
        assert "value_ref" not in fill
        assert len(fill["value"]) == 120

        with pytest.raises(ToolError, match="unknown value_ref 'vnope'"):
            toolset.call("save_test", {"test": test({"value_ref": "vnope"}), "overwrite": True})
        with pytest.raises(ToolError, match="both value and value_ref"):
            toolset.call("save_test", {"test": test({"value": "a", "value_ref": row["value_ref"]}),
                                       "overwrite": True})

    def test_suggest_needs_url_or_fields(self, toolset: Toolset, project: Path) -> None:
        from fuzzmark.agent import ToolError

        toolset.call("open_project", {"path": str(project)})
        with pytest.raises(ToolError, match="either `url` or `fields`"):
            toolset.call("suggest_values", {})

    def test_engine_status(self, toolset: Toolset, project: Path) -> None:
        toolset.call("open_project", {"path": str(project)})
        status = toolset.call("engine_status", {})
        assert status["source"] == "shared"
        assert status["current_project"] == str(project.resolve())
        assert isinstance(status["active_jobs"], list)


def _rpc(server: McpServer, method: str, params: dict | None = None, msg_id: int = 1) -> dict:
    msg = {"jsonrpc": "2.0", "id": msg_id, "method": method}
    if params is not None:
        msg["params"] = params
    return server.handle(msg)


class TestMcpProtocol:
    def test_initialize_negotiates_version(self, toolset: Toolset) -> None:
        server = McpServer(toolset)
        for version in SUPPORTED_PROTOCOL_VERSIONS:
            reply = _rpc(server, "initialize", {"protocolVersion": version, "capabilities": {}})
            assert reply["result"]["protocolVersion"] == version
        reply = _rpc(server, "initialize", {"protocolVersion": "1999-01-01"})
        result = reply["result"]
        assert result["protocolVersion"] == SUPPORTED_PROTOCOL_VERSIONS[0]
        assert result["capabilities"] == {"tools": {"listChanged": False}}
        assert result["serverInfo"]["name"] == "fuzzmark"
        assert "open_project" in result["instructions"]

    def test_tools_list(self, toolset: Toolset) -> None:
        tools = _rpc(McpServer(toolset), "tools/list")["result"]["tools"]
        names = [t["name"] for t in tools]
        assert names == [
            "engine_status",
            "open_project",
            "list_tests",
            "list_pages",
            "extract_fields",
            "extract_ctas",
            "suggest_values",
            "run_test",
            "wait_job",
            "cancel_job",
            "render_report",
            "view_capture",
            "save_test",
            "scan_site",
            "add_page",
            "journey_ideas",
            "starter_test",
            "start_walk",
            "walk_step",
            "close_walk",
            "approve_baseline",
            "get_review_state",
            "list_jobs",
        ]
        writers = {t["name"] for t in tools if not t["annotations"]["readOnlyHint"]}
        assert writers == {
            "run_test",
            "cancel_job",
            "render_report",
            "save_test",
            "scan_site",
            "add_page",
            "start_walk",
            "walk_step",
            "close_walk",
            "approve_baseline",
        }
        for tool in tools:
            assert tool["inputSchema"]["type"] == "object"
            assert tool["description"]

    def test_the_allowlist_names_exactly_the_read_only_tools(self, toolset: Toolset) -> None:
        settings = json.loads(
            (Path(__file__).resolve().parents[2] / ".claude" / "settings.json").read_text()
        )
        prefix = "mcp__fuzzmark__"
        allowed = {n[len(prefix):] for n in settings["permissions"]["allow"] if n.startswith(prefix)}
        tools = _rpc(McpServer(toolset), "tools/list")["result"]["tools"]
        assert allowed == {t["name"] for t in tools if t["annotations"]["readOnlyHint"]}
        assert f"{prefix}approve_baseline" in settings["permissions"]["ask"]

    def test_tools_call_success_and_tool_errors(self, toolset: Toolset, project: Path) -> None:
        server = McpServer(toolset)
        ok = _rpc(server, "tools/call", {"name": "open_project", "arguments": {"path": str(project)}})
        assert ok["result"]["isError"] is False
        assert json.loads(ok["result"]["content"][0]["text"])["name"] == "demo"

        bad = _rpc(server, "tools/call", {"name": "open_project", "arguments": {}})
        assert bad["result"]["isError"] is True
        assert "`path` is required" in bad["result"]["content"][0]["text"]

        engine_err = _rpc(server, "tools/call", {"name": "list_pages", "arguments": {}})
        assert engine_err["result"]["isError"] is True
        assert "run a scan first" in engine_err["result"]["content"][0]["text"]

    def test_protocol_errors(self, toolset: Toolset) -> None:
        server = McpServer(toolset)
        assert _rpc(server, "tools/call", {"name": "nope"})["error"]["code"] == -32602
        assert _rpc(server, "resources/list")["error"]["code"] == -32601
        assert _rpc(server, "ping") == {"jsonrpc": "2.0", "id": 1, "result": {}}
        assert server.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}) is None
        assert server.handle_line("{nope")["error"]["code"] == -32700
        assert server.handle({"id": 3, "method": "ping"})["error"]["code"] == -32600


class TestStdioProcess:
    def test_fuzzmark_mcp_over_pipes(self, engine: Path, project: Path, tmp_path: Path) -> None:
        proc = subprocess.Popen(
            [
                sys.executable,
                "-m",
                "fuzzmark",
                "mcp",
                "--no-spawn",
                "--discovery-file",
                str(engine),
                "--log-file",
                str(tmp_path / "agent.log"),
            ],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        messages = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize",
             "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                        "clientInfo": {"name": "pytest", "version": "0"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
             "params": {"name": "open_project", "arguments": {"path": str(project)}}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call",
             "params": {"name": "list_tests", "arguments": {}}},
        ]
        try:
            stdout, _ = proc.communicate(
                "".join(json.dumps(m) + "\n" for m in messages), timeout=30
            )
        finally:
            if proc.poll() is None:
                proc.kill()
        assert proc.returncode == 0
        replies = [json.loads(line) for line in stdout.splitlines()]
        assert [r["id"] for r in replies] == [1, 2, 3, 4]
        assert replies[0]["result"]["protocolVersion"] == "2025-06-18"
        assert len(replies[1]["result"]["tools"]) == 23
        assert replies[2]["result"]["isError"] is False
        listed = json.loads(replies[3]["result"]["content"][0]["text"])
        assert listed["tests"][0]["path"] == "tests/signup.json"
