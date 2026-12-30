"""Tools the agent bridge exposes, each a thin call onto the engine API.

A tool handler takes the parsed arguments and returns a JSON-safe value,
which the MCP layer wraps as text content, or a `Content` of ready-made MCP
content blocks (used for images). Handlers raise `ToolError` (or let an
`EngineError` through) for failures the model should see and react to;
those become `isError` results, not protocol errors.

The toolset remembers the last project opened, so later calls can omit
`project`.
"""

from __future__ import annotations

import base64
import json
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Optional

from ..driver.models import DEFAULT_VARIANT
from ..report.grid import lead_override
from ..scanner.pictures import PICTURES_DIR
from .client import TERMINAL_STATES, EngineError
from .connect import EngineLocator
from .images import ImageError, prepare_image
from .summaries import LIST_LIMIT, report_summary, run_progress, scan_progress, scan_summary
from .values import LONG_VALUE, is_long, preview, ref_for


PROJECT_FILENAME = "project.json"
EXTRACT_TIMEOUT_S = 180.0
DEFAULT_WAIT_S = 45
MAX_WAIT_S = 240
CANCEL_SETTLE_S = 10.0
IMAGE_KINDS = ("capture", "baseline", "diff")
DEFAULT_BASELINES_DIR = "baselines"
WALK_LIST_LIMIT = 80
LOCAL_WALK_KINDS = ("capture", "expect")


class ToolError(Exception):
    """A tool call failed in a way the model should be told about."""


@dataclass(frozen=True)
class Content:
    """Tool output that is already a list of MCP content blocks."""

    blocks: list[dict]


@dataclass(frozen=True)
class Tool:
    name: str
    title: str
    description: str
    input_schema: dict
    handler: Callable[[dict], Any]
    open_world: bool = False
    read_only: bool = True
    idempotent: bool = True
    destructive: bool = False

    def definition(self) -> dict:
        return {
            "name": self.name,
            "title": self.title,
            "description": self.description,
            "inputSchema": self.input_schema,
            "annotations": {
                "title": self.title,
                "readOnlyHint": self.read_only,
                "destructiveHint": self.destructive,
                "idempotentHint": self.idempotent,
                "openWorldHint": self.open_world,
            },
        }


_WAIT_ARG = {
    "type": "integer",
    "minimum": 0,
    "maximum": MAX_WAIT_S,
    "default": DEFAULT_WAIT_S,
    "description": "Seconds to wait for the job to finish before returning its progress.",
}

_TEST_ARG = {
    "type": "string",
    "description": "Test name, or its path as list_tests returns it (e.g. tests/signup.json).",
}

_PROJECT_ARG = {
    "type": "string",
    "description": "Path to the project's project.json, or the folder containing it. "
    "Defaults to the project last opened with open_project.",
}


_VARIANTS_HELP = "Variant ids; `default` is the flow as written (the control)."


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
        self._job_logs: dict[str, _JobLog] = {}
        self._entries: dict[tuple[str, str], list[dict]] = {}
        self._values: dict[str, str] = {}
        self._walks: dict[str, dict] = {}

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
                "depth, how many CTAs each has, and, for a page no link led to, its "
                "source: `added` (the user added it) or `sitemap` (the site's sitemap "
                "listed it). Fails if the project has never been scanned.",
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
                "type-specific, layout, choice), a value, and a label. Layout values (long "
                "words and text, invisible and stacked characters, long names) make "
                "pages break where the input is shown again. A suggestion's `expect` "
                "(accepted or rejected) is what a correct form does with the value; copy it "
                "onto the fill step as is, and leave it off where the suggestion has none. "
                f"A value over {LONG_VALUE} characters comes as a `value_ref` and a `preview` "
                "instead of `value`: put {\"value_ref\": ...} on the fill step in place of "
                "`value`, and save_test fills in the full value. "
                "Security values carry a `{fzm}` placeholder that the runner fills with "
                "a token, so the oracles can tell which payload landed: copy them exactly, "
                "and never write or edit a security payload yourself. "
                "Selects, checkboxes, and radios get chips with an `interact` override "
                "(a select's {\"value\"}, a checkbox's {\"action\": check|uncheck}, a "
                "radio's {\"select\": another radio's selector or \"skip\"}; checkbox and "
                "radio chips have category choice): put it, with the chip's `expect`, in "
                "a variant's `interact` under the selector of the flow's interact step "
                "for that control (for a radio, the radio the flow selects). A chip "
                "with `needs_novalidate` tries an option the select does not offer and "
                "runs only on a test with novalidate; ask the user before setting it, "
                "and never write an option yourself. "
                "Pass `url` to extract the page's "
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
                "run_test",
                "Run test",
                "Run a saved test: drive the browser through its steps (visit, fill, "
                "click, submit, capture), then compare each capture with its approved "
                "baseline. Waits up to wait_s; if the run is still going it returns "
                "progress and a job_id for wait_job. When finished it returns the "
                "report: security findings first (script-executed, markup-injected, "
                "sql-error: a security payload that ran, reached the page as markup, or "
                "brought a database error; stored ones fired on a later page), a "
                "verdict per capture (pass, size-shift, content-change, "
                "layout-break, no-baseline), failed expect steps (assertion-failed), "
                "expected outcomes with findings (accepted-invalid, rejected-valid, "
                "error) and undetermined ones, plus console errors, page errors, and "
                "failed requests. Forms are really submitted to the target site. Set "
                "headed to show the browser window to the user. On a production host "
                "the engine refuses tests that submit forms or fill security payloads; "
                "the refusal says how the user can change that. On every environment, "
                "requests that would send data to a known form vendor (HubSpot, Marketo, "
                "and similar) are blocked and listed in blocked_requests, unless the "
                "project names that portal as a sandbox in vendor_sandboxes; those are "
                "sent and listed in sandbox_requests. A test with variants runs its flow "
                "as written first (the control), then once per variant, and submits the "
                "form each time; the report counts its rows in variant_counts (a "
                "security payload row is clean when no oracle fired, which is not proof "
                "the field is safe), caps each "
                "list, and lists only captures that don't pass. Pass variants to run only "
                "some, along with the control; the saved run then covers only those.",
                _schema(
                    {
                        "test": _TEST_ARG,
                        "variants": {
                            "type": "array",
                            "items": {"type": "string"},
                            "description": f"Run only these. {_VARIANTS_HELP}",
                        },
                        "project": _PROJECT_ARG,
                        "headed": {
                            "type": "boolean",
                            "default": False,
                            "description": "Open a visible, slowed-down browser window.",
                        },
                        "wait_s": _WAIT_ARG,
                    },
                    ("test",),
                ),
                self._run_test,
                open_world=True,
                read_only=False,
                idempotent=False,
            ),
            Tool(
                "wait_job",
                "Wait for job",
                "Wait for a job (from run_test, or one the user started in the app) "
                "and return its progress, or its report or result once finished. Call "
                "again with the same job_id while it is still running.",
                _schema(
                    {
                        "job_id": {"type": "string"},
                        "wait_s": _WAIT_ARG,
                    },
                    ("job_id",),
                ),
                self._wait_job,
            ),
            Tool(
                "cancel_job",
                "Cancel job",
                "Stop a running job at its next step and return its final state.",
                _schema({"job_id": {"type": "string"}}, ("job_id",)),
                self._cancel_job,
                read_only=False,
            ),
            Tool(
                "render_report",
                "Render report",
                "Re-compare a test's last run against the current baselines and return "
                "the report, without running the browser again. Use after baselines "
                "change, or to read the result of a run started in the app.",
                _schema(
                    {
                        "test": _TEST_ARG,
                        "project": _PROJECT_ARG,
                        "threshold": {
                            "type": "number",
                            "minimum": 0,
                            "maximum": 1,
                            "description": "Similarity threshold; defaults to the engine's.",
                        },
                    },
                    ("test",),
                ),
                self._render_report,
                read_only=False,
            ),
            Tool(
                "view_capture",
                "View capture",
                "Show a screenshot from a test's latest report so you can look at it: "
                "the capture itself, its approved baseline, or the diff image that "
                "highlights what changed. Large pages are scaled down; pass crop (in "
                "original pixels) to zoom in. Alternatively pass `path` to any image "
                "inside the project or its baselines folder. In a test with variants, "
                "pass variant to see that variant's capture; without it you see the "
                "control's. Passing captures can be viewed too, though the report leaves "
                "them out.",
                _schema(
                    {
                        "test": _TEST_ARG,
                        "capture": {"type": "string", "description": "Capture name."},
                        "variant": {
                            "type": "string",
                            "description": "Variant id; left out or `default`, the control.",
                        },
                        "kind": {"type": "string", "enum": list(IMAGE_KINDS), "default": "capture"},
                        "viewport": {
                            "type": "string",
                            "description": "Viewport name, for tests run at several viewports.",
                        },
                        "path": {"type": "string", "description": "Image path, instead of test+capture."},
                        "crop": {
                            "type": "object",
                            "properties": {
                                "x": {"type": "integer"},
                                "y": {"type": "integer"},
                                "width": {"type": "integer"},
                                "height": {"type": "integer"},
                            },
                            "additionalProperties": False,
                        },
                        "project": _PROJECT_ARG,
                    }
                ),
                self._view_capture,
            ),
            Tool(
                "save_test",
                "Save test",
                "Save a test to the project (tests/<name>.json unless filename is "
                "given) and add it to the project's test list. The engine validates "
                "it; a validation error comes back word for word, so fix the test and "
                "call again. Shape: {\"name\": str, \"flow\": [step, ...], "
                "\"viewports\"?: [{\"name\", \"width\", \"height\"}], \"novalidate\"?: true, "
                "\"variants\"?: [{\"id\": str, \"fill\"?: {selector: {\"value\" or \"value_ref\", "
                "\"expect\"?}}, \"interact\"?: {selector: {\"value\" or \"value_ref\" | "
                "\"action\" | \"select\", \"expect\"?}}}]}. To try several values on a form, save "
                "one test with variants: the flow holds known-good values and no expect, and "
                "each variant (at most 100) runs the flow again with its own values for "
                "fields the flow fills once. A variant needs fill, interact, or both; "
                "interact overrides a select_option, check, uncheck, or radio step the flow "
                "takes once, as a suggest_values chip gives it, and never a click. "
                "novalidate turns off the browser's own form validation so the server's is "
                "tested, when the user wants that. The flow must start with a visit "
                "step and contain a capture, an expect step, or a fill with expect; capture "
                "names are unique, within the flow and across the project's tests, so name "
                "them after the test (contact-email-after-submit). "
                "Steps: {\"kind\": \"visit\", \"url\"}; {\"kind\": \"fill\", "
                "\"selector\", \"value\" or \"value_ref\", \"expect\"?: accepted|rejected, "
                "\"unique\"?: true} where value_ref and expect come "
                "from suggest_values, at most one fill with expect per submit, and a submit "
                "or click must follow it before the next visit; unique (never with expect) "
                "adds a mark (' fz-' and 8 digits, masked in captures), new on every run, to "
                "a known-good value, so a site "
                "that refuses text it has seen (a WordPress comment) judges each variant on its "
                "own value; keep it where starter_test set it; {\"kind\": \"interact\", \"selector\", \"action\": "
                "click|check|uncheck|select_option, \"value\" (select_option only)}; "
                "{\"kind\": \"submit\", \"selector\"} clicks a submit control and waits for "
                "the page to settle; {\"kind\": \"wait\", \"seconds\"}; {\"kind\": "
                "\"capture\", \"name\", \"full_page\"? (default true), \"mask_selectors\"?: "
                "[css], \"mask_regions\"?: [{\"x\", \"y\", \"width\", \"height\"}]} where "
                "masks hide dynamic content from the comparison; {\"kind\": \"expect\", "
                "\"check\": url (\"value\" substring) | text_visible (\"text\") | "
                "element_visible | element_hidden | field_invalid (\"selector\") | "
                "response_status (\"status\": 404 or \"4xx\") | no_console_errors} records "
                "pass or assertion-failed and the run goes on. Take selectors from "
                "extract_fields and extract_ctas.",
                _schema(
                    {
                        "test": {"type": "object", "description": "The test JSON."},
                        "filename": {
                            "type": "string",
                            "description": "Project-relative path, e.g. tests/checkout.json.",
                        },
                        "overwrite": {
                            "type": "boolean",
                            "default": False,
                            "description": "Replace an existing test file of the same path.",
                        },
                        "project": _PROJECT_ARG,
                    },
                    ("test",),
                ),
                self._save_test,
                read_only=False,
                idempotent=False,
            ),
            Tool(
                "scan_site",
                "Scan site",
                "Crawl the project's site from its base URL to discover pages "
                "(same-origin, robots.txt respected, trap-aware limits). Waits up to "
                "wait_s, then returns progress or the pages found. Saves the result as "
                "the project's scan when the project has none yet; pass save=true to "
                "replace an existing scan, or save=false to only look. A limit left out "
                "comes from the project's saved scan settings, else its default; a "
                "saving scan stores the limits it used as the project's scan settings, "
                "so leave them out unless the user asked for different ones.",
                _schema(
                    {
                        "project": _PROJECT_ARG,
                        "max_depth": {
                            "type": "integer",
                            "minimum": 0,
                            "description": "Default: the project's saved setting, else 3.",
                        },
                        "max_pages": {
                            "type": "integer",
                            "minimum": 1,
                            "description": "Default: the project's saved setting, else 50.",
                        },
                        "rate_limit": {
                            "type": "number",
                            "minimum": 0,
                            "description": "Seconds between page visits. Default: the "
                            "project's saved setting, else 0.",
                        },
                        "ignore_robots": {
                            "type": "boolean",
                            "description": "Default: the project's saved setting, else false.",
                        },
                        "allow_cross_origin": {
                            "type": "boolean",
                            "description": "Default: the project's saved setting, else false.",
                        },
                        "use_sitemap": {
                            "type": "boolean",
                            "description": "After following links, visit pages the site's "
                            "sitemap lists that no link reached, at most 3 per URL pattern. "
                            "Default: the project's saved setting, else true.",
                        },
                        "headed": {"type": "boolean", "default": False},
                        "save": {"type": "boolean"},
                        "wait_s": _WAIT_ARG,
                    }
                ),
                self._scan_site,
                open_world=True,
                read_only=False,
                idempotent=False,
            ),
            Tool(
                "add_page",
                "Add a page",
                "Add a page by its address on the project's site and scan that page "
                "alone into the saved scan; every later scan visits it too. Use it when "
                "the user names a page list_pages does not have, such as a landing "
                "page or a form no link reaches. Refuses, saying why, an address on "
                "another site, a login page, or a page scans never visit (a logout or "
                "delete link). Returns status `added` with the page's scan, or "
                "progress to follow with wait_job; `restored` when it puts back a "
                "page the user removed; or `present` when the scan already has it.",
                _schema(
                    {
                        "url": {"type": "string", "description": "The page's full address."},
                        "project": _PROJECT_ARG,
                        "wait_s": _WAIT_ARG,
                    },
                    ("url",),
                ),
                self._add_page,
                open_world=True,
                read_only=False,
                idempotent=False,
            ),
            Tool(
                "journey_ideas",
                "Journey ideas",
                "Up to 5 journeys the project's saved scan suggests, read with no browser: to "
                "each list page and its first item, and to each form page, ending in testing "
                "the form (then: test-form). Each step carries the page it leads to (url) and "
                "the link text (target). To build one, start_walk on its first step's url and "
                "run each later step with walk_step, so every page is seen before saving.",
                _schema({"project": _PROJECT_ARG}),
                self._journey_ideas,
            ),
            Tool(
                "starter_test",
                "Starter test",
                "Draft a test for one form, never saved or run: each field's known-good "
                "control value, the form's submit button, a capture, and a variant (at most "
                "100) for every suggestion with an expected outcome. Reads the page at url "
                "with the project's login, or the page walk_id is on. A page with several "
                "forms answers with `forms`; call again with form set to one's selector "
                "(null for fields in no form). Before running it, show the user the control "
                "values and `submits` (every variant submits the form once more). To save "
                "it, pass `test` to save_test, renamed if you like. In a walk, run its fill, "
                "interact, and click steps with walk_step instead of its visit, then save the "
                "journey with the draft's variants.",
                {
                    "type": "object",
                    "properties": {
                        "url": {"type": "string", "description": "A page of the project's site."},
                        "walk_id": {"type": "string", "description": "A walk from start_walk."},
                        "form": {
                            "type": ["string", "null"],
                            "description": "The form's selector from `forms`; null for fields in no form.",
                        },
                        "project": _PROJECT_ARG,
                    },
                    "additionalProperties": False,
                },
                self._starter_test,
                open_world=True,
            ),
            Tool(
                "start_walk",
                "Start walk",
                "Open a live browser on a page of the project's site, with its saved login, to "
                "build a journey one step at a time. Returns walk_id, the page (url, title, a "
                "screenshot path you can pass to view_capture as `path`), and its links, "
                "buttons, and fields with the selectors walk_step accepts; a list item also "
                "has `position_selector`, which follows whichever item holds that position. "
                "Walks follow the environment guard: on production, links only, no submits "
                "or security values. Close it with close_walk when done.",
                _schema(
                    {
                        "url": {
                            "type": "string",
                            "description": "Where to start; defaults to the project's base URL.",
                        },
                        "project": _PROJECT_ARG,
                    }
                ),
                self._start_walk,
                open_world=True,
                read_only=False,
                idempotent=False,
            ),
            Tool(
                "walk_step",
                "Walk step",
                "Run one step in a walk and see the page it leads to. Browser steps: "
                "{\"kind\": \"visit\", \"url\"} goes to a page of the site by its full address, for "
                "one no link reaches (another origin, a login page, and pages scans never "
                "visit, such as logout, are refused), "
                "{\"kind\": \"interact\", \"selector\", \"action\": click|check|uncheck|"
                "select_option, \"value\"?}, {\"kind\": \"fill\", \"selector\", \"value\" or "
                "\"value_ref\", \"unique\"?: true}, {\"kind\": \"submit\", \"selector\"}, {\"kind\": \"scroll\", "
                "\"to\": \"bottom\"} or {\"kind\": \"scroll\", \"selector\"}, {\"kind\": \"wait\", "
                "\"seconds\"}. A selector must be one the walk's current page listed. Capture "
                "and expect steps are added to the journey without touching the browser: "
                "capture each new page, named after the journey (blog-to-post-2-post). A "
                "submit really sends the form. Returns the journey so far.",
                _schema(
                    {
                        "walk_id": {"type": "string"},
                        "step": {"type": "object", "description": "The step, as a test saves it."},
                    },
                    ("walk_id", "step"),
                ),
                self._walk_step,
                open_world=True,
                read_only=False,
                idempotent=False,
            ),
            Tool(
                "close_walk",
                "Close walk",
                "Close a walk's browser and return its journey: the steps to save as a test's "
                "flow with save_test, under a name of your choosing.",
                _schema({"walk_id": {"type": "string"}}, ("walk_id",)),
                self._close_walk,
                read_only=False,
            ),
            Tool(
                "approve_baseline",
                "Approve baselines",
                "Promote captures from a test's last run to approved baselines, so "
                "later runs are compared against them. This replaces any existing "
                "baseline for those captures. Only call this after the user has seen "
                "the captures (view_capture) and agreed to approve them. Pass captures "
                "to approve only some; omit it to approve every capture of the run. "
                "In a test with variants only the control's captures are approved unless "
                "variants names others; each has its own baselines. "
                "If the project has no baselines folder yet, one is set first "
                "(baselines_dir, default 'baselines'). Returns what was written and "
                "the re-rendered report.",
                _schema(
                    {
                        "test": _TEST_ARG,
                        "captures": {
                            "type": "array",
                            "items": {"type": "string"},
                            "description": "Capture names to approve.",
                        },
                        "variants": {
                            "type": "array",
                            "items": {"type": "string"},
                            "description": f"Whose captures to approve. {_VARIANTS_HELP} "
                            "Defaults to the control alone.",
                        },
                        "baselines_dir": {
                            "type": "string",
                            "description": "Folder to use if the project has none, relative "
                            "to project.json.",
                        },
                        "project": _PROJECT_ARG,
                    },
                    ("test",),
                ),
                self._approve_baseline,
                read_only=False,
                destructive=True,
            ),
            Tool(
                "get_review_state",
                "Get review state",
                "Show what the user is reviewing in the Fuzzmark desktop app: the "
                "test whose report is open, the captures they have selected for "
                "approval, the variants they have selected in its grid "
                "(selected_variants, and selected_rows: each one's field and value, or "
                "what it did to a select, checkbox, or radio), and the verdict filter. "
                "Also lists recent baseline "
                "approvals, newest first, each tagged with who approved it (app or "
                "agent), or undone when the user took one back. Use it when the user refers to what they see or selected "
                "in the app, and to check what was approved there.",
                _schema(
                    {
                        "project": _PROJECT_ARG,
                        "all_projects": {"type": "boolean", "default": False},
                    }
                ),
                self._get_review_state,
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
                "environment": resolved.get("environment"),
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
                    "status": p.get("status"),
                    "source": p.get("source"),
                }
            )
            for p in body.get("pages") or []
        ]
        return {"base_url": body.get("base_url"), "page_count": len(pages), "pages": pages}

    def _add_page(self, args: dict) -> dict:
        project = self._project(args)
        url = _require_str(args, "url")
        body = self.locator.client().post(
            "/api/projects/pages/add", {"path": project, "url": url, "origin": "agent"}
        )
        out: dict = {"status": body.get("status"), "url": body.get("url")}
        if body.get("status") != "added":
            out["next"] = (
                "the saved scan has the page: read it with extract_fields and extract_ctas"
            )
            return out
        job_id = str(body["job_id"])
        self._job_logs[job_id] = _JobLog(save_scan=True)
        out.update(self._job_status(job_id, _wait_seconds(args)))
        out["next"] = (
            "read the page with extract_fields and extract_ctas, as any scanned page"
        )
        return out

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
                            self._agent_suggestion(s) for s in by_selector.get(selector) or []
                        ],
                    }
                )
            )
        return {"field_count": len(out), "fields": out}

    def _agent_suggestion(self, s: dict) -> dict:
        """A suggestion as the agent sees it, a long value swapped for a reference."""
        value = s.get("value")
        if not is_long(value):
            return _prune({k: v for k, v in s.items() if k != "field_ref"})
        ref = ref_for(value)
        self._values[ref] = value
        out: dict = {}
        for k, v in s.items():
            if k == "value":
                out["value_ref"] = ref
                out["preview"] = preview(value)
            elif k == "interact" and isinstance(v, dict) and v.get("value") == value:
                out[k] = {"value_ref": ref}
            elif k != "field_ref":
                out[k] = v
        return _prune(out)

    def _expand_values(self, test: dict) -> dict:
        """Put the full value back in place of each step's and override's `value_ref`."""
        out = dict(test)
        if isinstance(test.get("flow"), list):
            out["flow"] = [self._expand_value(s, f"step {i}") for i, s in enumerate(test["flow"])]
        if isinstance(test.get("variants"), list):
            out["variants"] = [self._expand_variant(v) for v in test["variants"]]
        return out

    def _expand_variant(self, variant: Any) -> Any:
        if not isinstance(variant, dict):
            return variant
        out = dict(variant)
        for key in ("fill", "interact"):
            if isinstance(variant.get(key), dict):
                out[key] = {
                    selector: self._expand_value(override, f"variant {variant.get('id')!r} {selector!r}")
                    for selector, override in variant[key].items()
                }
        return out

    def _expand_value(self, item: Any, where: str) -> Any:
        """A fill step or an override with its `value_ref` swapped for the value."""
        if not isinstance(item, dict) or "value_ref" not in item:
            return item
        if "value" in item:
            raise ToolError(f"{where} has both value and value_ref; give one")
        ref = item["value_ref"]
        value = self._values.get(ref) if isinstance(ref, str) else None
        if value is None:
            raise ToolError(
                f"{where}: unknown value_ref {ref!r}; call suggest_values for "
                "the page again and use a value_ref it returns"
            )
        return {
            ("value" if k == "value_ref" else k): (value if k == "value_ref" else v)
            for k, v in item.items()
        }

    def _get_review_state(self, args: dict) -> dict:
        query = None if args.get("all_projects") else {"project": self._project(args)}
        body = self.locator.client().get("/api/review/state", query)
        now = time.time()
        projects = []
        for entry in body.get("projects") or []:
            view = entry.get("view")
            if view is not None:
                updated = view.pop("updated_at", None)
                view = _prune({**view, "updated_s_ago": _age(updated, now)})
            approvals = []
            for a in entry.get("approvals") or []:
                at = a.pop("at", None)
                ids = a.get("variants") or []
                if len(ids) > LIST_LIMIT:
                    a = {**a, "variants": ids[:LIST_LIMIT], "variants_total": len(ids)}
                approvals.append(_prune({**a, "s_ago": _age(at, now)}))
            if view and view.get("selected_variants") and view.get("test"):
                rows = self._selected_rows(entry.get("project"), view["test"], view["selected_variants"])
                if rows:
                    view["selected_rows"] = rows[:LIST_LIMIT]
                    if len(rows) > LIST_LIMIT:
                        view["selected_rows_total"] = len(rows)
            projects.append({"project": entry.get("project"), "view": view, "approvals": approvals})
        out: dict = {"app_connected": self.locator.status().get("source") == "shared"}
        if not out["app_connected"]:
            out["note"] = (
                "the desktop app isn't open, so there is no app view; approvals "
                "shown were made through this engine"
            )
        elif not any((p["view"] or {}).get("open") for p in projects):
            out["note"] = "the app has no report open for this project"
        if query is not None:
            only = projects[0] if projects else {"view": None, "approvals": []}
            out["view"] = only["view"]
            out["approvals"] = only["approvals"]
        else:
            out["projects"] = projects
        return out

    def _selected_rows(self, project: Any, test_path: str, ids: list) -> list[dict]:
        """Each selected variant as its grid row reads: the field it changes and
        the value it gives, or what it did to a checkbox or radio. Empty when the
        test can't be read."""
        try:
            entry = self._resolve_test(str(project), test_path)
            raw = json.loads(Path(entry["abs_path"]).read_text(encoding="utf-8"))
        except (ToolError, EngineError, KeyError, OSError, ValueError):
            return []
        variants = {
            v.get("id"): v for v in raw.get("variants") or [] if isinstance(v, dict)
        } if isinstance(raw, dict) else {}
        rows = []
        for vid in ids:
            v = variants.get(vid)
            if v is None:
                continue
            fill, interact = v.get("fill") or {}, v.get("interact") or {}
            if not isinstance(fill, dict) or not isinstance(interact, dict):
                continue
            selector, override, change = lead_override(fill, interact)
            value = override.get("value")
            rows.append(
                _prune(
                    {
                        "variant": vid,
                        "field": selector,
                        "value": preview(value) if is_long(value) else value,
                        "change": change,
                        "expected": override.get("expect"),
                    }
                )
            )
        return rows

    def _list_jobs(self, args: dict) -> dict:
        query: dict = {}
        if not args.get("all_projects"):
            query["project"] = self._project(args)
        if args.get("active_only"):
            query["active"] = "true"
        if args.get("origin"):
            query["origin"] = args["origin"]
        return self.locator.client().get("/api/jobs", query)

    def _run_test(self, args: dict) -> dict:
        project = self._project(args)
        test = self._resolve_test(project, _require_str(args, "test"))
        body: dict = {
            "path": project,
            "test": test["path"],
            "headed": bool(args.get("headed", False)),
        }
        variants = _opt_names(args, "variants")
        if variants is not None:
            body["variants"] = variants
        try:
            job_id = self.locator.client().start_job("run", body)
        except EngineError as exc:
            if exc.status == GUARD_REFUSED_STATUS:
                raise ToolError(f"{exc.message} {_GUARD_NOTE}") from None
            raise
        return self._job_status(job_id, _wait_seconds(args))

    def _save_test(self, args: dict) -> dict:
        project = self._project(args)
        test = args.get("test")
        if not isinstance(test, dict):
            raise ToolError("`test` must be a JSON object")
        test = self._expand_values(test)
        body: dict = {"path": project, "test": test, "force": bool(args.get("overwrite", False))}
        if isinstance(args.get("filename"), str) and args["filename"].strip():
            body["filename"] = args["filename"].strip()
        client = self.locator.client()
        saved = client.post("/api/projects/tests/save", body)
        target = Path(saved["test_path"]).resolve()
        tests = client.post("/api/projects/tests/list", {"path": project})["tests"]
        entry = next((t for t in tests if Path(t["abs_path"]).resolve() == target), None)
        if entry is None:
            raise ToolError(f"saved {target} but it is not in the project's test list")
        self._entries.pop((project, str(entry.get("name"))), None)
        return {"saved": _test_summary(entry), "next": "run it with run_test"}

    def _scan_site(self, args: dict) -> dict:
        project = self._project(args)
        client = self.locator.client()
        save = args.get("save")
        not_saved_reason = None
        if save is None:
            loaded = client.post("/api/projects/load", {"path": project})
            save = not (loaded.get("resolved") or {}).get("scan")
            if not save:
                not_saved_reason = (
                    "the project already has a saved scan; run again with save=true to replace it"
                )
        body: dict = {"path": project, "headed": bool(args.get("headed", False)), "save": bool(save)}
        for key in (
            "max_depth", "max_pages", "rate_limit", "ignore_robots", "allow_cross_origin", "use_sitemap",
        ):
            if args.get(key) is not None:
                body[key] = args[key]
        job_id = client.start_job("scan", body)
        self._job_logs[job_id] = _JobLog(save_scan=bool(save), not_saved_reason=not_saved_reason)
        return self._job_status(job_id, _wait_seconds(args))

    def _journey_ideas(self, args: dict) -> dict:
        body = self.locator.client().post("/api/projects/journey-ideas", {"path": self._project(args)})
        ideas = []
        for idea in body.get("ideas") or []:
            steps = []
            for s in idea.get("steps") or []:
                entry: dict = {"step": s.get("step"), "url": s.get("url"), "target": s.get("target")}
                if isinstance(s.get("list"), dict):
                    entry["list"] = s["list"]
                steps.append(_prune(entry))
            ideas.append(
                _prune(
                    {
                        "title": idea.get("title"),
                        "name": idea.get("name"),
                        "kind": idea.get("kind"),
                        "page": idea.get("page"),
                        "then": idea.get("then"),
                        "steps": steps,
                    }
                )
            )
        return {"idea_count": len(ideas), "ideas": ideas}

    def _starter_test(self, args: dict) -> dict:
        project = self._project(args)
        body: dict = {"path": project}
        walk_id, url = args.get("walk_id"), args.get("url")
        if isinstance(walk_id, str) and walk_id.strip():
            body["walk_id"] = walk_id.strip()
        elif isinstance(url, str) and url.strip():
            body["url"] = url.strip()
        else:
            raise ToolError("pass `url` or `walk_id`")
        if "form" in args:
            body["form"] = args["form"]
        draft = self.locator.client().post("/api/starter-test", body)
        if "forms" in draft:
            return {
                "forms": draft["forms"],
                "next": "call starter_test again with form set to the selector of the form to test",
            }
        out = {k: v for k, v in draft.items() if k != "test"}
        out["test"] = self._shorten_test(draft.get("test") or {})
        out["next"] = (
            "show the user the control values and the submit count, then save the test "
            "with save_test and run it with run_test"
        )
        return _prune(out)

    def _shorten_test(self, test: dict) -> dict:
        """A test with each long value swapped for a `value_ref`, as save_test expands it."""

        def short(item: Any) -> Any:
            if not isinstance(item, dict) or not is_long(item.get("value")):
                return item
            ref = ref_for(item["value"])
            self._values[ref] = item["value"]
            return {("value_ref" if k == "value" else k): (ref if k == "value" else v) for k, v in item.items()}

        out = dict(test)
        out["flow"] = [short(s) for s in test.get("flow") or []]
        if test.get("variants"):
            out["variants"] = [
                {
                    **v,
                    **{
                        key: {sel: short(o) for sel, o in v[key].items()}
                        for key in ("fill", "interact")
                        if isinstance(v.get(key), dict)
                    },
                }
                for v in test["variants"]
            ]
        return out

    def _start_walk(self, args: dict) -> dict:
        project = self._project(args)
        client = self.locator.client()
        url = args.get("url")
        if not isinstance(url, str) or not url.strip():
            url = client.post("/api/projects/load", {"path": project})["base_url"]
        opened = client.post("/api/walks", {"path": project, "url": url.strip()})
        walk_id = opened["walk_id"]
        journey = list(opened.get("steps") or [])
        self._walks[walk_id] = {"journey": journey, "selectors": set()}
        return {"walk_id": walk_id, "journey": journey, "page": self._walk_page(walk_id, opened["page"])}

    def _walk_step(self, args: dict) -> dict:
        walk_id = _require_str(args, "walk_id")
        walk = self._walks.get(walk_id)
        if walk is None:
            raise ToolError(f"walk {walk_id} was not started here; open one with start_walk")
        step = args.get("step")
        if not isinstance(step, dict) or not isinstance(step.get("kind"), str):
            raise ToolError("`step` must be a step object with a `kind`")
        if step["kind"] in LOCAL_WALK_KINDS:
            walk["journey"].append(step)
            return {"added": step, "journey": walk["journey"]}
        selector = step.get("selector")
        if selector is not None and selector not in walk["selectors"]:
            raise ToolError(
                f"{selector!r} is not on the walk's current page; use a selector the last "
                "start_walk or walk_step listed"
            )
        step = self._expand_value(step, "step")
        done = self.locator.client().post(f"/api/walks/{walk_id}/steps", {"step": step})
        walk["journey"].append(done["step"])
        return {
            "step": done["step"],
            "journey": walk["journey"],
            "page": self._walk_page(walk_id, done["page"]),
        }

    def _close_walk(self, args: dict) -> dict:
        walk_id = _require_str(args, "walk_id")
        walk = self._walks.pop(walk_id, None)
        closed = self.locator.client().post(f"/api/walks/{walk_id}/close", {}).get("closed", False)
        out: dict = {"closed": bool(closed)}
        if walk is not None:
            out["journey"] = walk["journey"]
            out["next"] = (
                "save the journey as a test: save_test with {\"name\": ..., \"flow\": journey}; "
                "it needs at least one capture"
            )
        return out

    def _walk_page(self, walk_id: str, page: dict) -> dict:
        """The page a walk is on, as the agent sees it, and the selectors it may use next."""
        selectors: set[str] = set()
        links, buttons, fields = [], [], []
        for cta in page.get("ctas") or []:
            selectors.add(cta["selector"])
            item: dict = {
                "selector": cta["selector"],
                "label": cta.get("label"),
                "href": cta.get("href"),
                "form": cta.get("form"),
                "disabled": cta.get("disabled") or None,
                "hidden": True if cta.get("box") is None else None,
            }
            position = cta.get("list")
            if isinstance(position, dict):
                selectors.add(position["selector"])
                item["list"] = f"item {position['index']} of {position['count']}"
                item["position_selector"] = position["selector"]
            (links if cta.get("kind") == "link" else buttons).append(_prune(item))
        for f in page.get("fields") or []:
            selectors.add(f["selector"])
            options = [o.get("value") for o in f.get("options") or []]
            fields.append(
                _prune(
                    {
                        "selector": f["selector"],
                        "kind": f.get("kind"),
                        "type": f.get("type"),
                        "name": f.get("name"),
                        "label": f.get("label"),
                        "required": (f.get("validation") or {}).get("required") or None,
                        "form": f.get("form"),
                        "options": options[:WALK_LIST_LIMIT] or None,
                        "hidden": True if f.get("box") is None else None,
                    }
                )
            )
        self._walks[walk_id]["selectors"] = selectors
        out: dict = {"url": page.get("url"), "title": page.get("title"), "screenshot": page.get("screenshot")}
        for key, items in (("links", links), ("buttons", buttons), ("fields", fields)):
            out[key] = items[:WALK_LIST_LIMIT]
            if len(items) > WALK_LIST_LIMIT:
                out[f"{key}_total"] = len(items)
        return out

    def _approve_baseline(self, args: dict) -> dict:
        project = self._project(args)
        test = self._resolve_test(project, _require_str(args, "test"))
        client = self.locator.client()
        out: dict = {}
        loaded = client.post("/api/projects/load", {"path": project})
        if not (loaded.get("resolved") or {}).get("baselines"):
            folder = args.get("baselines_dir")
            folder = folder.strip() if isinstance(folder, str) and folder.strip() else DEFAULT_BASELINES_DIR
            client.post("/api/projects/baselines/path", {"path": project, "baselines": folder})
            out["baselines_dir_set"] = folder
        variants = _opt_names(args, "variants")
        body: dict = {
            "path": project,
            "test": test["path"],
            "origin": "agent",
            "variants": variants or [DEFAULT_VARIANT],
        }
        captures = _opt_names(args, "captures")
        if captures is not None:
            body["captures"] = captures
        result = client.post("/api/projects/baselines/approve", body)
        out["baselines_dir"] = result.get("baselines_dir")
        approved = [
            _prune(
                {
                    "capture": w.get("capture_name"),
                    "variant": w.get("variant"),
                    "action": w.get("action"),
                }
            )
            for w in result.get("written") or []
        ]
        out["approved"] = approved
        if variants is not None and len(approved) > LIST_LIMIT:
            out["approved"] = approved[:LIST_LIMIT]
            out["approved_total"] = len(approved)
        skipped = result.get("skipped") or []
        left_out = {s.get("variant") for s in skipped} - {None, DEFAULT_VARIANT}
        if variants is None and left_out:
            out["note"] = (
                f"only the control's captures were approved; {len(left_out)} variant(s) were "
                "left out. Pass variants to approve theirs, once the user has seen them"
            )
        unknown = [s.get("capture_name") for s in skipped if s.get("reason") == "unknown"]
        if unknown:
            out["unknown_captures"] = unknown
        problems = [
            _prune(
                {
                    "capture": s.get("capture_name") or None,
                    "variant": s.get("variant"),
                    "reason": s.get("reason"),
                }
            )
            for s in skipped
            if s.get("reason") not in ("unknown", "not-selected")
            and not (variants is None and s.get("variant"))
        ]
        if problems:
            out["skipped"] = problems
        out["report"] = self._render_report({"project": project, "test": test["path"]})
        return out

    def _wait_job(self, args: dict) -> dict:
        return self._job_status(_require_str(args, "job_id"), _wait_seconds(args))

    def _cancel_job(self, args: dict) -> dict:
        job_id = _require_str(args, "job_id")
        self.locator.client().post(f"/api/jobs/{job_id}/cancel", {})
        return self._job_status(job_id, CANCEL_SETTLE_S)

    def _render_report(self, args: dict) -> dict:
        project = self._project(args)
        test = self._resolve_test(project, _require_str(args, "test"))
        body: dict = {"path": project, "test": test["path"]}
        if args.get("threshold") is not None:
            body["threshold"] = args["threshold"]
        return self._store_report(project, self.locator.client().post("/api/projects/tests/report", body))

    def _view_capture(self, args: dict) -> Content:
        project = self._project(args)
        roots = self._image_roots(project)
        variant = None
        if isinstance(args.get("path"), str) and args["path"].strip():
            path = Path(args["path"].strip()).expanduser()
            if not path.is_absolute():
                path = roots[0] / path
        else:
            path, variant = self._report_image(project, args)
        path = path.resolve()
        if not any(path.is_relative_to(root) for root in roots):
            raise ToolError(f"{path} is outside the project and its baselines folder")
        if _in_pictures_folder(path, roots[0]):
            raise ToolError(f"{path} is a page picture, which only the app shows")
        if not path.exists():
            raise ToolError(f"image not found: {path}")
        try:
            data, mime, meta = prepare_image(path, args.get("crop"))
        except ImageError as exc:
            raise ToolError(str(exc)) from None
        if variant is not None:
            meta = {"variant": variant, **meta}
        return Content(
            [
                {"type": "text", "text": json.dumps(meta, indent=2)},
                {"type": "image", "data": base64.b64encode(data).decode("ascii"), "mimeType": mime},
            ]
        )

    def _job_status(self, job_id: str, wait_s: float) -> dict:
        client = self.locator.client()
        snap = client.wait_job(job_id, wait_s)
        log = self._job_logs.setdefault(job_id, _JobLog())
        page = client.get(f"/api/jobs/{job_id}/log", {"since": log.next})
        log.events.extend(page.get("events") or [])
        log.next = page.get("next", log.next)

        state = snap.get("state")
        out: dict = {
            "job_id": job_id,
            "kind": snap.get("kind"),
            "state": state,
            "label": snap.get("label"),
            "origin": snap.get("origin"),
        }
        kind = snap.get("kind")
        if kind == "run":
            out["progress"] = run_progress(log.events)
        elif kind == "scan":
            out["progress"] = scan_progress(log.events)
        if state == "finished":
            if kind == "run":
                out["report"] = self._report_for_job(job_id, snap)
            elif kind == "scan":
                out.update(self._finish_scan(job_id, snap))
            else:
                out["result"] = snap.get("result")
        elif state == "error":
            out["error"] = snap.get("error")
            if str(out["error"] or "").startswith(GUARD_REFUSED_PREFIX):
                out["note"] = _GUARD_NOTE
        elif state not in TERMINAL_STATES:
            out["hint"] = "still running: call wait_job with this job_id"
        return out

    def _finish_scan(self, job_id: str, snap: dict) -> dict:
        log = self._job_logs[job_id]
        site_map = (snap.get("result") or {}).get("site_map") or {}
        out: dict = {"scan": scan_summary(site_map)}
        if log.save_scan and log.saved_to is None:
            loaded = self.locator.client().post("/api/projects/load", {"path": snap.get("project")})
            log.saved_to = (loaded.get("resolved") or {}).get("scan")
        if log.saved_to:
            out["saved_to"] = log.saved_to
        elif log.not_saved_reason:
            out["not_saved"] = log.not_saved_reason
        return out

    def _report_for_job(self, job_id: str, snap: dict) -> dict:
        log = self._job_logs[job_id]
        if log.report is None:
            project = snap.get("project")
            run = (snap.get("result") or {}).get("result")
            if not project or not isinstance(run, dict):
                raise ToolError(f"job {job_id} finished without a run result")
            body = self.locator.client().post(
                "/api/projects/tests/report", {"path": project, "result": run}
            )
            log.report = self._store_report(project, body)
        return log.report

    def _store_report(self, project: str, body: dict) -> dict:
        summary = report_summary(body)
        report = body.get("report") or {}
        self._entries[(project, str(summary.get("test")))] = [
            {**e, "variant": e.get("variant") or (DEFAULT_VARIANT if report.get("variants") else None)}
            for e in report.get("entries") or []
        ]
        return summary

    def _report_image(self, project: str, args: dict) -> tuple[Path, Optional[str]]:
        """The image asked for, and the variant it is from when the test has any."""
        test = self._resolve_test(project, _require_str(args, "test"))
        capture = _require_str(args, "capture")
        kind = args.get("kind") or "capture"
        if kind not in IMAGE_KINDS:
            raise ToolError(f"`kind` must be one of {list(IMAGE_KINDS)}")
        entries = self._entries.get((project, test["name"]))
        if entries is None:
            summary = self._render_report({"project": project, "test": test["path"]})
            entries = self._entries[(project, str(summary.get("test")))]
        variant = args.get("variant") or DEFAULT_VARIANT
        ran = list(dict.fromkeys(e["variant"] or DEFAULT_VARIANT for e in entries))
        if args.get("variant") and variant not in ran:
            raise ToolError(f"no captures from variant {variant!r} in the latest report; it has: {ran}")
        mine = [e for e in entries if (e["variant"] or DEFAULT_VARIANT) == variant]
        viewport = args.get("viewport")
        matches = [
            e
            for e in mine
            if e.get("name") == capture and (viewport is None or e.get("viewport") == viewport)
        ]
        if not matches:
            names = sorted({e.get("name") for e in mine})
            raise ToolError(f"no capture {capture!r} in the latest report; captures: {names}")
        if len(matches) > 1:
            viewports = [m.get("viewport") for m in matches]
            raise ToolError(f"capture {capture!r} exists at several viewports {viewports}; pass `viewport`")
        path = matches[0].get(f"{kind}_path")
        if not path:
            raise ToolError(
                f"capture {capture!r} has no {kind} image (verdict {matches[0].get('verdict')})"
            )
        return Path(path), matches[0]["variant"]

    def _image_roots(self, project: str) -> list[Path]:
        loaded = self.locator.client().post("/api/projects/load", {"path": project})
        resolved = loaded.get("resolved") or {}
        roots = [Path(resolved.get("source_dir") or Path(project).parent).resolve()]
        if resolved.get("baselines"):
            roots.append(Path(resolved["baselines"]).resolve())
        return roots

    def _resolve_test(self, project: str, ref: str) -> dict:
        tests = self.locator.client().post("/api/projects/tests/list", {"path": project})["tests"]
        folded = ref.casefold()
        for t in tests:
            stem = Path(t["path"]).stem
            if ref == t["path"] or folded in ((t.get("name") or "").casefold(), stem.casefold()):
                if t.get("error"):
                    raise ToolError(f"test {t['path']} can't be used: {t['error']}")
                return t
        available = [t.get("name") or t["path"] for t in tests]
        raise ToolError(f"no test matching {ref!r}; available: {available}")

    def _project(self, args: dict) -> str:
        raw = args.get("project")
        if isinstance(raw, str) and raw.strip():
            return _resolve_project_path(raw.strip())
        if self.project is None:
            raise ToolError("no project open: call open_project first or pass `project`")
        return self.project


GUARD_REFUSED_STATUS = 403
GUARD_REFUSED_PREFIX = "Refused: "

_GUARD_NOTE = (
    "Tell the user this refusal as written. Do not change the project's "
    "environment or run the CLI with an allow flag yourself; those are the "
    "user's decisions."
)


def _in_pictures_folder(path: Path, project_dir: Path) -> bool:
    """True when `path` is in the project's page pictures, by whatever name
    or letter case it was given."""
    folder = project_dir / PICTURES_DIR
    if not folder.exists():
        return False
    return any(p.exists() and p.samefile(folder) for p in path.parents)


def _resolve_project_path(raw: str) -> str:
    path = Path(raw).expanduser()
    if path.is_dir():
        path = path / PROJECT_FILENAME
    if not path.exists():
        raise ToolError(f"project file not found: {path}")
    return str(path.resolve())


@dataclass
class _JobLog:
    """Events fetched so far for one job, its report once rendered, and scan-save state."""

    events: list[dict] = field(default_factory=list)
    next: int = 0
    report: Optional[dict] = None
    save_scan: Optional[bool] = None
    saved_to: Optional[str] = None
    not_saved_reason: Optional[str] = None


def _wait_seconds(args: dict) -> float:
    raw = args.get("wait_s", DEFAULT_WAIT_S)
    try:
        value = float(raw)
    except (TypeError, ValueError):
        raise ToolError("`wait_s` must be a number") from None
    return min(max(value, 0.0), float(MAX_WAIT_S))


def _opt_names(args: dict, key: str) -> Optional[list[str]]:
    value = args.get(key)
    if value is None:
        return None
    if not isinstance(value, list) or not value:
        raise ToolError(f"`{key}` must be a non-empty list of names")
    return value


def _age(timestamp: Any, now: float) -> Optional[int]:
    return round(now - timestamp) if isinstance(timestamp, (int, float)) else None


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
            "variants": entry.get("variants"),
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


__all__ = ["Content", "EngineError", "Tool", "ToolError", "Toolset"]
