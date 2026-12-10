"""Tools the agent bridge exposes, each a thin call onto the engine API.

A tool handler takes the parsed arguments and returns a JSON-safe value; the
MCP layer wraps it as text content. Handlers raise `ToolError` (or let an
`EngineError` through) for failures the model should see and react to;
those become `isError` results, not protocol errors.

The toolset remembers the last project opened, so later calls can omit
`project`.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Optional

from .client import EngineError
from .connect import EngineLocator


PROJECT_FILENAME = "project.json"
EXTRACT_TIMEOUT_S = 180.0


class ToolError(Exception):
    """A tool call failed in a way the model should be told about."""


@dataclass(frozen=True)
class Tool:
    name: str
    title: str
    description: str
    input_schema: dict
    handler: Callable[[dict], Any]
    open_world: bool = False

    def definition(self) -> dict:
        return {
            "name": self.name,
            "title": self.title,
            "description": self.description,
            "inputSchema": self.input_schema,
            "annotations": {
                "title": self.title,
                "readOnlyHint": True,
                "destructiveHint": False,
                "idempotentHint": True,
                "openWorldHint": self.open_world,
            },
        }


_PROJECT_ARG = {
    "type": "string",
    "description": "Path to the project's project.json, or the folder containing it. "
    "Defaults to the project last opened with open_project.",
}


def _schema(properties: dict, required: tuple[str, ...] = ()) -> dict:
    schema: dict = {"type": "object", "properties": properties, "additionalProperties": False}
    if required:
        schema["required"] = list(required)
    return schema


class Toolset:
    def __init__(self, locator: EngineLocator) -> None:
        self.locator = locator
        self.project: Optional[str] = None
        self._tools = {t.name: t for t in self._build()}

    def definitions(self) -> list[dict]:
        return [t.definition() for t in self._tools.values()]

    def has(self, name: str) -> bool:
        return name in self._tools

    def call(self, name: str, args: dict) -> Any:
        """Run a tool; raises KeyError for unknown names, ToolError/EngineError on failure."""
        return self._tools[name].handler(args)

    def _build(self) -> list[Tool]:
        return [
            Tool(
                "engine_status",
                "Engine status",
                "Show which Fuzzmark engine this session is connected to and any jobs "
                "still running on it. source=shared means the engine the desktop app "
                "is using (your jobs appear in the app); source=spawned means a private "
                "engine started because the app isn't open.",
                _schema({}),
                self._engine_status,
            ),
            Tool(
                "open_project",
                "Open project",
                "Load a Fuzzmark project and make it the default for later calls. "
                "Returns its name, base URL, viewports, saved tests, and whether a "
                "scan is saved. Call this first.",
                _schema(
                    {
                        "path": {
                            "type": "string",
                            "description": "Path to project.json, or the folder containing it.",
                        }
                    },
                    ("path",),
                ),
                self._open_project,
            ),
            Tool(
                "list_tests",
                "List tests",
                "List the project's saved tests: name, the path to pass when running "
                "it, step count, capture names, and a load error if the file is broken.",
                _schema({"project": _PROJECT_ARG}),
                self._list_tests,
            ),
            Tool(
                "list_pages",
                "List scanned pages",
                "List the pages found by the project's saved scan: URL, title, crawl "
                "depth, and how many CTAs each has. Fails if the project has never been "
                "scanned.",
                _schema({"project": _PROJECT_ARG}),
                self._list_pages,
            ),
            Tool(
                "extract_fields",
                "Extract form fields",
                "Open a page in a headless browser and list its form fields: a stable "
                "CSS selector, type, name, label, validation rules, and options. Use "
                "these selectors when writing test steps. Takes a few seconds.",
                _schema(
                    {"url": {"type": "string", "description": "Page URL."}, "project": _PROJECT_ARG},
                    ("url",),
                ),
                self._extract_fields,
                open_world=True,
            ),
            Tool(
                "extract_ctas",
                "Extract buttons and links",
                "Open a page in a headless browser and list its clickable calls to "
                "action (buttons, submit inputs, role=button elements, links, and "
                "styled clickables) with stable selectors, labels, and disabled state. "
                "Use these for click and submit steps.",
                _schema(
                    {"url": {"type": "string", "description": "Page URL."}, "project": _PROJECT_ARG},
                    ("url",),
                ),
                self._extract_ctas,
                open_world=True,
            ),
            Tool(
                "suggest_values",
                "Suggest fuzz values",
                "Rule-based fuzzing suggestions per form field, each with a category "
                "(empty, boundary, format-valid, format-invalid, security, i18n, "
                "type-specific), a value, and a label. Pass `url` to extract the page's "
                "fields first, or `fields` exactly as extract_fields returned them.",
                _schema(
                    {
                        "url": {"type": "string", "description": "Page URL to extract fields from."},
                        "fields": {
                            "type": "array",
                            "items": {"type": "object"},
                            "description": "Fields from extract_fields, instead of url.",
                        },
                        "project": _PROJECT_ARG,
                    }
                ),
                self._suggest_values,
                open_world=True,
            ),
            Tool(
                "list_jobs",
                "List jobs",
                "List engine jobs (runs, scans, extracts) newest first, from both the "
                "desktop app and this agent, for the current project unless "
                "all_projects is true.",
                _schema(
                    {
                        "project": _PROJECT_ARG,
                        "all_projects": {"type": "boolean", "default": False},
                        "active_only": {"type": "boolean", "default": False},
                        "origin": {"type": "string", "enum": ["app", "agent"]},
                    }
                ),
                self._list_jobs,
            ),
        ]

    def _engine_status(self, args: dict) -> dict:
        status = self.locator.status()
        jobs = self.locator.client().get("/api/jobs", {"active": "true"})["jobs"]
        status["active_jobs"] = jobs
        status["current_project"] = self.project
        return status

    def _open_project(self, args: dict) -> dict:
        path = _resolve_project_path(_require_str(args, "path"))
        loaded = self.locator.client().post("/api/projects/load", {"path": path})
        self.project = loaded["path"]
        tests = self.locator.client().post("/api/projects/tests/list", {"path": self.project})
        resolved = loaded.get("resolved") or {}
        return _prune(
            {
                "path": loaded["path"],
                "name": loaded.get("name"),
                "base_url": loaded.get("base_url"),
                "viewports": loaded.get("viewports"),
                "session": resolved.get("session"),
                "scan_saved": bool(resolved.get("scan")),
                "baselines_dir": resolved.get("baselines"),
                "tests": [_test_summary(t) for t in tests["tests"]],
            }
        )

    def _list_tests(self, args: dict) -> dict:
        body = self.locator.client().post("/api/projects/tests/list", {"path": self._project(args)})
        return {"project": body["path"], "tests": [_test_summary(t) for t in body["tests"]]}

    def _list_pages(self, args: dict) -> dict:
        body = self.locator.client().post("/api/projects/pages", {"path": self._project(args)})
        pages = [
            _prune(
                {
                    "url": p.get("url"),
                    "title": p.get("title"),
                    "depth": p.get("depth"),
                    "ctas": len(p.get("ctas") or []),
                    "error": p.get("error"),
                }
            )
            for p in body.get("pages") or []
        ]
        return {"base_url": body.get("base_url"), "page_count": len(pages), "pages": pages}

    def _extract_fields(self, args: dict) -> dict:
        url = _require_str(args, "url")
        result = self.locator.client().run_job(
            "extract", {"path": self._project(args), "url": url}, timeout=EXTRACT_TIMEOUT_S
        )
        fields = [_prune(f) for f in result.get("fields") or []]
        return {"url": result.get("url", url), "field_count": len(fields), "fields": fields}

    def _extract_ctas(self, args: dict) -> dict:
        url = _require_str(args, "url")
        result = self.locator.client().run_job(
            "ctas", {"path": self._project(args), "url": url}, timeout=EXTRACT_TIMEOUT_S
        )
        ctas = [_prune(c) for c in result.get("ctas") or []]
        return {"url": result.get("url", url), "cta_count": len(ctas), "ctas": ctas}

    def _suggest_values(self, args: dict) -> dict:
        project = self._project(args)
        client = self.locator.client()
        fields = args.get("fields")
        url = args.get("url")
        if fields is None:
            if not isinstance(url, str) or not url.strip():
                raise ToolError("pass either `url` or `fields`")
            extracted = client.run_job(
                "extract", {"path": project, "url": url.strip()}, timeout=EXTRACT_TIMEOUT_S
            )
            fields = extracted.get("fields") or []
        elif not isinstance(fields, list):
            raise ToolError("`fields` must be a list of field objects")
        result = client.run_job(
            "suggest", {"path": project, "fields": fields}, timeout=EXTRACT_TIMEOUT_S
        )
        by_selector = result.get("suggestions") or {}
        out = []
        for f in fields:
            selector = f.get("selector")
            out.append(
                _prune(
                    {
                        "selector": selector,
                        "type": f.get("type"),
                        "name": f.get("name"),
                        "label": f.get("label"),
                        "suggestions": [
                            _prune({k: v for k, v in s.items() if k != "field_ref"})
                            for s in by_selector.get(selector) or []
                        ],
                    }
                )
            )
        return {"field_count": len(out), "fields": out}

    def _list_jobs(self, args: dict) -> dict:
        query: dict = {}
        if not args.get("all_projects"):
            query["project"] = self._project(args)
        if args.get("active_only"):
            query["active"] = "true"
        if args.get("origin"):
            query["origin"] = args["origin"]
        return self.locator.client().get("/api/jobs", query)

    def _project(self, args: dict) -> str:
        raw = args.get("project")
        if isinstance(raw, str) and raw.strip():
            return _resolve_project_path(raw.strip())
        if self.project is None:
            raise ToolError("no project open: call open_project first or pass `project`")
        return self.project


def _resolve_project_path(raw: str) -> str:
    path = Path(raw).expanduser()
    if path.is_dir():
        path = path / PROJECT_FILENAME
    if not path.exists():
        raise ToolError(f"project file not found: {path}")
    return str(path.resolve())


def _require_str(args: dict, key: str) -> str:
    value = args.get(key)
    if not isinstance(value, str) or not value.strip():
        raise ToolError(f"`{key}` is required")
    return value.strip()


def _test_summary(entry: dict) -> dict:
    return _prune(
        {
            "name": entry.get("name"),
            "path": entry.get("path"),
            "steps": entry.get("steps"),
            "captures": entry.get("captures"),
            "error": entry.get("error"),
        }
    )


def _prune(value: Any) -> Any:
    """Drop null and empty values from nested dicts to keep tool output short."""
    if isinstance(value, dict):
        out = {}
        for k, v in value.items():
            v = _prune(v)
            if v is None or v == [] or v == {}:
                continue
            out[k] = v
        return out
    if isinstance(value, list):
        return [_prune(v) for v in value]
    return value


__all__ = ["EngineError", "Tool", "ToolError", "Toolset"]
