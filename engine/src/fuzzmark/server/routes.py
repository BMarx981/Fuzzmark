"""Pure request handlers for the local HTTP API.

Each route is a function `(payload: dict) -> dict`. They never touch
sockets, so they're trivially callable from tests without a server. The
HTTP layer in `app.py` is a thin adapter that parses JSON, dispatches, and
serializes the response.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import threading
from dataclasses import replace
from pathlib import Path
from typing import Callable, Optional

from ..baselines import (
    SOURCE_NOT_FOUND,
    ReplacedBaselines,
    ApprovalResult,
    approval_keys,
    apply_approval,
    baseline_keys,
    conflict_message,
    find_conflicts,
    other_project_tests,
    plan_approval,
)
from ..compare import DEFAULT_THRESHOLD, MaskRegion
from ..driver import (
    CAPTURE,
    DEFAULT_VARIANT,
    Guard,
    GuardRefused,
    OutcomeConfig,
    RunResult,
    VISIT,
    load_test,
    parse_test,
    select_variants,
    run_flow as _real_run_flow,
)
from ..driver.record import RecordResult, record as _real_record
from ..driver.walk import WalkConfig, WalkError, close_walk, get_walk, open_walk, parse_replay
from ..extractor import (
    CTA,
    Field,
    Option,
    Validation,
    extract_ctas as _real_extract_ctas,
    extract_fields as _real_extract_fields,
)
from ..jobs import ORIGINS, TERMINAL_STATES, Job, JobCancelled, create_job, get_job, list_jobs, spawn
from ..naming import safe_name
from ..project import (
    DEFAULT_BASELINES_DIR,
    Project,
    ProjectError,
    ProjectViewport,
    ScanSettings,
    add_test_path,
    clear_login,
    init_project,
    load_project,
    set_base_url,
    set_baselines_path,
    set_login,
    set_removed_pages,
    set_scan_path,
    set_scan_settings,
    set_settings,
    set_start_pages,
)
from ..project.journeys import journey_ideas
from ..project.start import normalize_start_url, saved_scan_at, start_project, summarize_project
from ..suggestions.starter import StarterError, starter_test
from ..project.update import SETTINGS
from ..next_up import LIMIT as NEXT_UP_LIMIT
from ..next_up import is_journey, last_run_path, next_up
from ..report import Report, render_report
from ..verdicts import private_dir, remember_report
from ..scanner import (
    PICTURES_DIR,
    SOURCE_ADDED,
    CrawlBounds,
    SiteMap,
    StartPageError,
    crawl as _real_crawl,
    delete_pictures,
    normalize_url,
    same_origin,
)
from ..scanner.addresses import AddressRefused, check_page_address, never_visited
from ..scanner.pictures import saved_picture
from ..scanner.titles import page_title_suffix, short_title
from ..sessions import (
    LoginResult,
    SessionError,
    capture_login as _real_capture_login,
    delete_project_session,
    validate_session,
    write_project_session,
)
from ..suggestions import (
    CustomTablesError,
    Suggestion,
    load_custom_tables,
    merge_tables,
    suggest_all,
)
from . import review_state
from .run_files import begin_run, end_run, save_result


API_VERSION = "0.1.0"

DEFAULT_SCAN_FILENAME = "scan.json"
DEFAULT_REPORTS_DIR = "reports"


class RouteError(Exception):
    """Raised by a route to signal a non-500 error with an HTTP status."""

    def __init__(self, status: int, message: str) -> None:
        super().__init__(message)
        self.status = status
        self.message = message


_crawl: Callable[..., SiteMap] = _real_crawl
"""Injection seam: tests monkeypatch this to skip the browser."""

_extract_fields: Callable[..., list] = _real_extract_fields
"""Injection seam: tests monkeypatch this to skip the browser."""

_extract_ctas: Callable[..., list[CTA]] = _real_extract_ctas
"""Injection seam: tests monkeypatch this to skip the browser."""

_run_flow: Callable[..., RunResult] = _real_run_flow
"""Injection seam: tests monkeypatch this to skip the browser."""

_capture_login: Callable[..., LoginResult] = _real_capture_login
"""Injection seam: tests monkeypatch this to skip the browser."""

_record: Callable[..., RecordResult] = _real_record
"""Injection seam: tests monkeypatch this to skip the window or drive it."""


def _health(_: dict) -> dict:
    return {"ok": True, "api_version": API_VERSION}


def _require_str(payload: dict, key: str) -> str:
    value = payload.get(key)
    if not isinstance(value, str) or not value.strip():
        raise RouteError(400, f"{key!r} is required")
    return value.strip()


def _projects_load(payload: dict) -> dict:
    path = _require_str(payload, "path")
    project = _load_project(path)
    return _project_payload(path, project)


def _projects_init(payload: dict) -> dict:
    """Write a new project from the app's dialog, with its baselines in `baselines/`.

    The CLI's `fuzzmark init` writes no baselines path; the app's projects get
    one so their captures can be approved. `path` may start with `~`, and an
    address without a scheme gets one as Start gives it.
    """
    path = str(Path(_require_str(payload, "path")).expanduser())
    name = _require_str(payload, "name")
    base_url = _require_str(payload, "base_url")
    overwrite = bool(payload.get("force", False))
    viewports = tuple(_parse_viewport(v) for v in payload.get("viewports") or ())
    try:
        if "://" not in base_url:
            base_url = normalize_start_url(base_url)
        project = init_project(
            path,
            name=name,
            base_url=base_url,
            viewports=viewports,
            overwrite=overwrite,
        )
        project = set_baselines_path(path, DEFAULT_BASELINES_DIR)
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    return _project_payload(path, project)


def _projects_start(payload: dict) -> dict:
    """Open or make the project for a typed URL (item 17, step 7).

    `recent` lists the project files the app opened lately, searched first
    for one testing the same site; `root` is where a new project's folder
    goes, `~/Fuzzmark` when left out. The reply is the project, with
    `created` saying whether it is new, and `scanned` whether a scan has
    found a page of it.
    """
    url = payload.get("url")
    if not isinstance(url, str):
        raise RouteError(400, "'url' is required")
    recent = payload.get("recent") or []
    if not isinstance(recent, list) or not all(isinstance(p, str) for p in recent):
        raise RouteError(400, "'recent' must be a list of project file paths")
    root = payload.get("root")
    if root is not None and (not isinstance(root, str) or not root.strip()):
        raise RouteError(400, "'root' must be a folder path when present")
    try:
        result = start_project(
            url,
            root=Path(root).expanduser() if root else None,
            recent=recent,
        )
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    except OSError as exc:
        raise RouteError(400, f"could not make the project folder: {exc}") from exc
    out = _project_payload(str(result.path), result.project)
    out["created"] = result.created
    out["scanned"] = saved_scan_at(result.project) is not None
    return out


def _projects_summaries(payload: dict) -> dict:
    """Name, base URL, environment, test count, and home page picture of each listed project file."""
    paths = payload.get("paths")
    if not isinstance(paths, list) or not all(isinstance(p, str) for p in paths):
        raise RouteError(400, "'paths' must be a list of project file paths")
    return {"projects": [summarize_project(p) for p in paths]}


def _projects_settings(payload: dict) -> dict:
    """Set the `name`, or set or clear `environment`, the success selector and text, and `vendor_sandboxes`.

    Only keys present in the payload change; null removes one. The MCP
    tools never call this route: whether a host counts as production, and
    which vendor portals are sandboxes, is the user's decision.
    """
    path = _require_str(payload, "path")
    changes = {k: payload[k] for k in SETTINGS if k in payload}
    if not changes:
        raise RouteError(400, f"pass at least one of {list(SETTINGS)}")
    project_file = Path(path)
    if not project_file.exists():
        raise RouteError(400, f"project file not found: {project_file}")
    try:
        project = set_settings(project_file, changes)
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    return _project_payload(path, project)


def _projects_set_base_url(payload: dict) -> dict:
    """Update a project's `base_url` and return the reparsed project."""
    path = _require_str(payload, "path")
    base_url = _require_str(payload, "base_url")
    project_file = Path(path)
    if not project_file.exists():
        raise RouteError(400, f"project file not found: {project_file}")
    try:
        project = set_base_url(project_file, base_url)
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    return _project_payload(path, project)


def _jobs_login_start(payload: dict) -> dict:
    """Open a browser window for the user to log in to the project's site.

    The job waits until `POST /api/jobs/{id}/done`, then checks that the login
    replays, saves it, and points the project at it. Passwords never reach the
    engine: the user types them into the site. The MCP tools never call this,
    since logging in is the user's to do.
    """
    path = _require_str(payload, "path")
    project = _load_project(path)
    login_url = payload.get("login_url") or project.login_url or project.base_url
    if not isinstance(login_url, str) or not re.match(r"(?i)^https?://[^/]", login_url.strip()):
        raise RouteError(400, "'login_url' must be an http:// or https:// address")
    login_url = login_url.strip()
    job = _create_job("login", payload, path, label=login_url)
    spawn(
        job,
        _login_worker,
        project_path=path,
        login_url=login_url,
        site_url=project.base_url,
    )
    return _job_handle(job)


def _login_worker(
    job: Job,
    on_event: Callable[[dict], None],
    cancel: threading.Event,
    *,
    project_path: str,
    login_url: str,
    site_url: str,
) -> dict:
    result = _capture_login(
        login_url,
        site_url=site_url,
        done=job.done_event,
        cancel=cancel,
        on_event=on_event,
    )
    if cancel.is_set():
        raise JobCancelled()
    session = write_project_session(project_path, result.state)
    project = set_login(
        project_path,
        session=session,
        login_url=result.login_url,
        login_landing=result.landing_url,
    )
    return {
        "project": _project_payload(project_path, project),
        "login": result.to_dict(),
    }


_record_lock = threading.Lock()


def _jobs_record_start(payload: dict) -> dict:
    """Open a browser window and record what the user does as journey steps.

    `steps` is the journey so far, replayed first in the window; without
    it the window opens on `url`. Each recorded step streams as a
    `step_recorded` event and each note as `recording_note`. The job
    finishes with the steps on `POST /api/jobs/{id}/done` or when the
    user closes the window; cancelling it discards them. A project has one
    recording at a time: a second is refused with the open one's id. The
    MCP tools never call this, since a recording needs a person at the
    window.
    """
    path = _require_str(payload, "path")
    if payload.get("origin") == "agent":
        raise RouteError(403, "a recording needs a person at the window; only the app opens one")
    project = _load_project(path)
    raw_steps = payload.get("steps")
    if raw_steps is None:
        raw_steps = [{"kind": VISIT, "url": _require_str(payload, "url")}]
    config = replace(_walk_config(path, project), headless=False)
    try:
        journey = parse_replay(raw_steps, config)
    except WalkError as exc:
        raise RouteError(exc.status, exc.message) from exc
    start_url = journey[0].url
    with _record_lock:
        open_job = _open_recording(path)
        if open_job is not None:
            raise RouteError(
                409,
                f"this project already has a recording open (job {open_job.id}); "
                "stop it before starting another",
            )
        job = _create_job("record", payload, path, label=start_url)
    spawn(job, _record_worker, config=config, steps=raw_steps, start_url=start_url)
    return _job_handle(job)


def _open_recording(path: str) -> Optional[Job]:
    project_abs = str(Path(path).resolve())
    for job in list_jobs():
        if job.kind == "record" and job.project == project_abs and job.state not in TERMINAL_STATES:
            return job
    return None


def _record_worker(
    job: Job,
    on_event: Callable[[dict], None],
    cancel: threading.Event,
    *,
    config: WalkConfig,
    steps: list,
    start_url: str,
) -> dict:
    on_event({"event": "recording_opening", "url": start_url, "replaying": len(steps)})
    result = _record(
        config,
        start_url,
        steps=steps,
        done=job.done_event,
        cancel=cancel,
        on_event=on_event,
    )
    if cancel.is_set():
        raise JobCancelled()
    return {"start_url": start_url, **result.to_dict()}


def _projects_login_clear(payload: dict) -> dict:
    """Forget the project's login and delete the file the login job saved.

    A session file the user wired in by hand is left on disk.
    """
    path = _require_str(payload, "path")
    _load_project(path)
    project = clear_login(path)
    delete_project_session(path)
    return _project_payload(path, project)


def _session_arg(project: Project) -> Optional[str]:
    """The project's session path for the browser, or None when it has none.

    The file is ignored by git, so a fresh checkout names one that is not there.
    """
    session = project.session_resolved
    if session is None:
        return None
    try:
        validate_session(session)
    except SessionError as exc:
        raise RouteError(
            400, f"the project's saved login can't be used ({exc}); log in again or remove it"
        ) from exc
    return str(session)


def _jobs_scan_start(payload: dict) -> dict:
    """Validate a scan request, spawn a background scan job, return its id.

    The job saves the project's scan file as pages arrive (item 17, step 8),
    so the project screen shows them during the scan and a stopped scan
    keeps them. A project without a scan gets `scan.json`, written empty
    and marked `incomplete` before the job starts. Until the scan finishes,
    pages of the previous scan it has not reached yet stay in the file; a
    finished scan replaces them. Pages the user removed are skipped.
    With `page_pictures`, on by default, a picture of each page goes into
    `thumbnails/` beside the project file; the job's result never names one.
    `save: false` only looks: nothing is written and the result carries the
    pages, as before.

    A limit the request leaves out comes from the project's `scan_settings`,
    else its default (item 20). A saving scan of the whole site stores the
    limits it started with as `scan_settings`, so the next scan, Start on the
    home screen, and the agent's `scan_site` start with them; a project
    without them that scans with the defaults is left as it was.

    The project's `start_pages` are visited as well (item 18). `only: [url,
    ...]` scans just those pages, on the base URL's origin, and merges them
    into the saved scan, keeping every other page.
    """
    path = _require_str(payload, "path")
    project = _load_project(path)
    settings = _parse_scan_settings(payload, project.scan_settings)
    bounds = _bounds_from(settings)
    headed = bool(payload.get("headed", False))
    save = payload.get("save", True)
    if not isinstance(save, bool):
        raise RouteError(400, "'save' must be true or false")
    only = _parse_only(payload.get("only"), project)
    if save and only is None and settings != (project.scan_settings or ScanSettings()):
        try:
            project = set_scan_settings(path, settings)
        except ProjectError as exc:
            raise RouteError(400, str(exc)) from exc
    return _job_handle(
        _start_scan(
            payload, path, project, bounds,
            headed=headed, save=save, only=only, pictures=settings.page_pictures,
        )
    )


def _parse_only(raw: object, project: Project) -> Optional[list[str]]:
    if raw is None:
        return None
    if not isinstance(raw, list) or not raw or not all(isinstance(u, str) and u.strip() for u in raw):
        raise RouteError(400, "'only' must be a non-empty list of page URLs")
    out = []
    for url in raw:
        try:
            normalized = normalize_url(url.strip())
        except ValueError as exc:
            raise RouteError(400, f"not a page URL: {url}") from exc
        if not same_origin(normalized, project.base_url):
            raise RouteError(400, f"{url} is not on {project.base_url}'s site")
        out.append(normalized)
    return out


def _start_scan(
    payload: dict,
    path: str,
    project: Project,
    bounds: CrawlBounds,
    *,
    headed: bool,
    save: bool,
    only: Optional[list[str]],
    pictures: bool,
    label: Optional[str] = None,
) -> Job:
    session = _session_arg(project)
    removed = _removed_urls(project)
    crawl_args = dict(
        base_url=project.base_url,
        bounds=bounds,
        headed=headed,
        session=session,
        landing_url=project.login_landing,
        removed=removed,
        start_pages=_start_urls(project),
        only=only,
        project_file=Path(path) if only is not None else None,
    )
    if not save:
        job = _create_job("scan", payload, path, label=label or project.base_url)
        spawn(job, _scan_worker, scan_file=None, old_site={}, **crawl_args)
        return job
    scan_file = project.scan_resolved
    old: dict = {}
    if scan_file is not None and scan_file.exists():
        try:
            old = json.loads(scan_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            old = {}
        if not isinstance(old, dict):
            old = {}
    old_pages = [
        p for p in (old.get("pages") if isinstance(old.get("pages"), list) else [])
        if isinstance(p, dict) and isinstance(p.get("url"), str)
    ]
    old["pages"] = [p for p in old_pages if p["url"] not in removed]
    pictures_dir = Path(path).parent / PICTURES_DIR
    known = removed.union(crawl_args["start_pages"], (p["url"] for p in old_pages))
    if scan_file is None:
        project_file = Path(path)
        scan_file = project_file.parent / DEFAULT_SCAN_FILENAME
        empty = SiteMap(base_url=project.base_url, bounds=bounds).to_dict()
        try:
            _write_scan_file(scan_file, empty if only else {**empty, "incomplete": True})
            set_scan_path(project_file, DEFAULT_SCAN_FILENAME)
        except (OSError, ProjectError) as exc:
            raise RouteError(400, f"could not save the scan: {exc}") from exc
    job = _create_job("scan", payload, path, label=label or project.base_url)
    spawn(
        job, _scan_worker, scan_file=scan_file, old_site=old,
        pictures_dir=pictures_dir, take_pictures=pictures, known_urls=known, **crawl_args,
    )
    return job


def _start_urls(project: Project) -> tuple[str, ...]:
    """The project's added pages, normalized as the scanner writes URLs."""
    out = []
    for url in project.start_pages:
        try:
            out.append(normalize_url(url))
        except ValueError:
            continue
    return tuple(out)


def _removed_urls(project: Project) -> frozenset[str]:
    """The project's removed pages, normalized as the scanner writes URLs."""
    out = set()
    for url in project.removed_pages:
        try:
            out.add(normalize_url(url))
        except ValueError:
            out.add(url)
    return frozenset(out)


def _write_scan_file(scan_file: Path, site_map: dict) -> None:
    """Replace the scan file in one step, so a reader never sees half of it."""
    scan_file.parent.mkdir(parents=True, exist_ok=True)
    tmp = scan_file.with_name(f".{scan_file.name}.{threading.get_ident()}.tmp")
    tmp.write_text(json.dumps(site_map, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    os.replace(tmp, scan_file)


def _scan_worker(
    job: Job,
    on_event: Callable[[dict], None],
    cancel: threading.Event,
    *,
    base_url: str,
    bounds: CrawlBounds,
    headed: bool,
    session: Optional[str],
    landing_url: Optional[str],
    scan_file: Optional[Path],
    old_site: dict,
    removed: frozenset[str],
    start_pages: tuple[str, ...] = (),
    only: Optional[list[str]] = None,
    project_file: Optional[Path] = None,
    pictures_dir: Optional[Path] = None,
    take_pictures: bool = False,
    known_urls: frozenset[str] = frozenset(),
) -> dict:
    """Crawl and save the site, or with `only` scan those pages alone and
    merge them into the saved scan.

    An added page that robots.txt or an exclude rule keeps the one-page scan
    from leaves the project's `start_pages`, and the result's site map lists
    it in `refused_pages` with the reason in plain words.

    With `take_pictures`, page pictures go into `pictures_dir`. A finished
    scan of the whole site then deletes the pictures its map doesn't name,
    of the pages it met and of `known_urls`: the pages of the scan it
    replaces, and those the user removed or added.

    A start page that doesn't open fails the job with the reason, and the
    saved scan stays as it was.
    """
    old_pages: list[dict] = old_site.get("pages") or []

    def save_progress(site: SiteMap) -> None:
        if scan_file is None:
            return
        found = site.to_dict()
        if only is not None:
            _write_scan_file(scan_file, _merge_found(old_site, found))
            return
        urls = {p["url"] for p in found["pages"]}
        pages = found["pages"] + [p for p in old_pages if p["url"] not in urls]
        _write_scan_file(
            scan_file, {**found, "page_count": len(pages), "pages": pages, "incomplete": True}
        )

    try:
        site = _crawl(
            base_url,
            bounds,
            headless=not headed,
            session=session,
            landing_url=landing_url,
            on_event=on_event,
            cancel=cancel,
            skip_urls=removed,
            on_progress=save_progress,
            start_pages=start_pages,
            only=only,
            pictures=pictures_dir if take_pictures else None,
        )
    except (JobCancelled, StartPageError):
        raise
    except Exception as exc:  # noqa: BLE001 — surfaces as job error event
        raise RuntimeError(f"scan failed: {exc}") from exc
    site_map = site.to_dict()
    if scan_file is not None:
        _write_scan_file(scan_file, _merge_found(old_site, site_map) if only is not None else site_map)
    if pictures_dir is not None and only is None:
        met = {p.url for p in site.pages} | {s.url for s in site.skipped}
        named = {p.url for p in site.pages if p.thumbnail is not None}
        delete_pictures(pictures_dir, (known_urls | met) - named)
    site_map = {
        **site_map,
        "pages": [{k: v for k, v in p.items() if k != "thumbnail"} for p in site_map["pages"]],
    }
    refused = _refused_added(site_map, only) if only is not None else []
    if refused and project_file is not None:
        try:
            set_start_pages(project_file, drop=tuple(r["url"] for r in refused))
        except ProjectError:
            pass
        site_map = {**site_map, "refused_pages": refused}
    return {"site_map": site_map}


def _merge_found(old_site: dict, found: dict) -> dict:
    """The saved scan with a one-page scan's pages put in.

    A found page replaces the saved page with its URL, in place, or else
    comes last; a skipped one replaces any skip recorded for its URL. The
    saved scan's other keys, `incomplete` included, are kept.
    """
    if not old_site.get("base_url"):
        return found
    by_url = {p["url"]: p for p in found["pages"]}
    pages = [by_url.pop(p["url"], p) for p in old_site.get("pages") or []]
    pages += list(by_url.values())
    touched = {p["url"] for p in found["pages"]} | {s["url"] for s in found["skipped"]}
    skipped = [
        s for s in old_site.get("skipped") or []
        if isinstance(s, dict) and s.get("url") not in touched
    ] + found["skipped"]
    return {
        **old_site,
        "pages": pages,
        "page_count": len(pages),
        "skipped": skipped,
        "skipped_count": len(skipped),
    }


def _projects_scan_save(payload: dict) -> dict:
    """Persist a (possibly filtered) site map and wire it into the project.

    Writes the JSON to `<source_dir>/<scan_filename>` (default `scan.json`)
    and updates the project file's `scan` field so the next load sees it.
    The site_map payload is written verbatim — filtering of pages happens
    on the client before save.
    """
    path = _require_str(payload, "path")
    site_map = payload.get("site_map")
    if not isinstance(site_map, dict):
        raise RouteError(400, "'site_map' must be a JSON object")
    filename = (payload.get("filename") or DEFAULT_SCAN_FILENAME).strip()
    if not filename or "/" in filename or "\\" in filename:
        raise RouteError(400, "'filename' must be a single path segment")

    project_file = Path(path)
    if not project_file.exists():
        raise RouteError(400, f"project file not found: {project_file}")
    scan_path = project_file.parent / filename
    try:
        scan_path.write_text(
            json.dumps(site_map, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
        project = set_scan_path(project_file, filename)
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    out = _project_payload(path, project)
    out["scan_path"] = str(scan_path.resolve())
    return out


def _projects_pages(payload: dict) -> dict:
    """Return the pages of a project's saved scan, sans the link graph.

    The Test builder uses this to populate its page picker without re-running
    the crawl, and the project screen to show the site as a tree. Each page
    lists the project-relative paths of the `tests` that visit it, and its
    `picture`: the file's absolute path and when it was written, or null. Titles
    come without the site name they share, which `title_suffix` gives (null
    when they share none); the saved scan keeps them whole. Its
    `field_count` is null when the scan did not count fields, as in scans
    saved before counts were recorded. Returns 400 when the project has no scan saved or the file
    referenced by the project no longer exists.
    """
    path = _require_str(payload, "path")
    project = _load_project(path)
    site_map = _load_scan(project)
    suffix = page_title_suffix(site_map)
    pages = []
    for raw in site_map.get("pages") or ():
        if not isinstance(raw, dict):
            continue
        raw_ctas = raw.get("ctas")
        ctas = list(raw_ctas) if isinstance(raw_ctas, list) else []
        raw_links = raw.get("links")
        pages.append(
            {
                "url": raw.get("url"),
                "depth": raw.get("depth"),
                "title": short_title(raw.get("title"), suffix),
                "parent_url": raw.get("parent_url"),
                "field_count": raw.get("field_count"),
                "link_count": len(raw_links) if isinstance(raw_links, list) else None,
                "access": raw.get("access"),
                "ctas": ctas,
                "error": raw.get("error"),
                "status": raw.get("status"),
                "source": raw.get("source"),
                "picture": saved_picture(project.source_dir, raw),
                "tests": [],
            }
        )
    _attach_tests(project, pages)
    return {
        "base_url": site_map.get("base_url", project.base_url),
        "pages": pages,
        "logged_in": bool(site_map.get("logged_in")),
        "login_expired": bool(site_map.get("login_expired")),
        "incomplete": bool(site_map.get("incomplete")),
        "removed_pages": list(project.removed_pages),
        "start_pages": list(project.start_pages),
        "title_suffix": suffix,
    }


def _projects_pages_remove(payload: dict) -> dict:
    """Take pages out of the tree: the saved scan hides them and later scans skip them.

    An added page also leaves the project's `start_pages`.
    """
    return _change_removed(payload, remove=True)


def _projects_pages_restore(payload: dict) -> dict:
    """Put removed pages back; a page a later scan skipped returns on the next scan.

    A page the saved scan has as added goes back into `start_pages`, so
    undoing a removal keeps it in later scans.
    """
    return _change_removed(payload, remove=False)


def _change_removed(payload: dict, *, remove: bool) -> dict:
    path = _require_str(payload, "path")
    urls = payload.get("urls")
    if not isinstance(urls, list) or not urls or not all(isinstance(u, str) and u.strip() for u in urls):
        raise RouteError(400, "'urls' must be a non-empty list of page URLs")
    project = _load_project(path)
    normalized = []
    for url in urls:
        try:
            normalized.append(normalize_url(url.strip()))
        except ValueError as exc:
            raise RouteError(400, f"not a page URL: {url}") from exc
    as_written = tuple(u.strip() for u in urls)
    try:
        if remove:
            updated = set_removed_pages(Path(path), remove=tuple(normalized))
            drop = _written_start_pages(updated, normalized)
            if drop:
                updated = set_start_pages(Path(path), drop=tuple(drop))
        else:
            updated = set_removed_pages(Path(path), restore=tuple(normalized) + as_written)
            added = [u for u in normalized if _saved_source(project, u) == SOURCE_ADDED]
            if added:
                updated = set_start_pages(Path(path), add=tuple(added))
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    return _project_payload(path, updated)


def _written_start_pages(project: Project, normalized: list[str]) -> list[str]:
    """The project's `start_pages` entries, as written, that name one of `normalized`."""
    out = []
    for url in project.start_pages:
        try:
            if normalize_url(url) in normalized:
                out.append(url)
        except ValueError:
            continue
    return out


def _saved_source(project: Project, url: str) -> Optional[str]:
    """How the saved scan found `url`, or None when it has no such page."""
    page = _saved_page(project, url)
    return page.get("source") if page else None


def _saved_page(project: Project, url: str) -> Optional[dict]:
    """The saved scan's page at `url`, removed or not; None when there is none."""
    scan_path = project.scan_resolved
    if scan_path is None or not scan_path.exists():
        return None
    try:
        site_map = json.loads(scan_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    pages = site_map.get("pages") if isinstance(site_map, dict) else None
    for page in pages if isinstance(pages, list) else ():
        if isinstance(page, dict) and page.get("url") == url:
            return page
    return None


def _projects_pages_add(payload: dict) -> dict:
    """Add a page nothing links to, by its address, and scan that page alone.

    The address must be http or https on the base URL's origin, and neither
    a login page nor one the scanner never visits (a logout or delete link).
    A removed page is restored instead; when the saved scan still has it,
    nothing is scanned. A page the saved scan already shows is left as it
    is. Otherwise the page joins `start_pages`, so every later scan visits
    it, and a one-page scan job puts it in the saved scan. `status` says
    which: `added` (with the job), `restored`, or `present`.
    """
    path = _require_str(payload, "path")
    project = _load_project(path)
    raw = _require_str(payload, "url").strip()
    try:
        url = check_page_address(raw, base_url=project.base_url, login_url=project.login_url)
    except AddressRefused as exc:
        raise RouteError(400, str(exc)) from exc
    resolved = str(Path(path).resolve())
    if any(
        job.kind == "scan" and job.project == resolved and job.state not in TERMINAL_STATES
        for job in list_jobs()
    ):
        raise RouteError(409, "A scan of this project is running. Add the page when it finishes.")
    try:
        if url in _removed_urls(project):
            updated = set_removed_pages(
                Path(path), restore=(url,) + tuple(_written_removed(project, url))
            )
            saved = _saved_page(project, url)
            if saved is not None:
                if saved.get("source") == SOURCE_ADDED:
                    updated = set_start_pages(Path(path), add=(url,))
                return {"status": "restored", "url": url, "project": _project_payload(path, updated)}
        elif _saved_page(project, url) is not None:
            return {"status": "present", "url": url, "project": _project_payload(path, project)}
        updated = set_start_pages(Path(path), add=(url,))
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    job = _start_scan(
        payload, path, updated, CrawlBounds(),
        headed=bool(payload.get("headed", False)), save=True, only=[url], label=url,
        pictures=(updated.scan_settings or ScanSettings()).page_pictures,
    )
    return {
        "status": "added",
        "url": url,
        "project": _project_payload(path, updated),
        **_job_handle(job),
    }


def _refused_added(site_map: dict, only: list[str]) -> list[dict]:
    """The pages a one-page scan was asked for that robots.txt or an
    exclude rule kept it from, each with the reason in plain words."""
    wanted = set(only)
    out = []
    for skip in site_map.get("skipped") or ():
        reason = skip.get("reason") or ""
        if skip.get("url") not in wanted:
            continue
        if reason == "robots":
            message = "The site's robots.txt asks scanners not to visit this page, so it wasn't added"
        elif reason.startswith("exclude:"):
            message = f"{never_visited(reason.split(':', 1)[1])}, so it wasn't added"
        else:
            continue
        out.append({"url": skip["url"], "reason": reason, "message": f"{message}."})
    return out


def _written_removed(project: Project, url: str) -> list[str]:
    out = []
    for entry in project.removed_pages:
        try:
            if normalize_url(entry) == url:
                out.append(entry)
        except ValueError:
            continue
    return out


def _load_scan(project: Project) -> dict:
    """The project's saved scan; 400 when it has none or the file can't be read."""
    scan_path = project.scan_resolved
    if scan_path is None:
        raise RouteError(400, "project has no saved scan; run a scan first")
    if not scan_path.exists():
        raise RouteError(400, f"scan file not found: {scan_path}")
    try:
        site_map = json.loads(scan_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise RouteError(400, f"scan file is not valid JSON: {exc}") from exc
    if not isinstance(site_map, dict):
        raise RouteError(400, "scan file must be a JSON object")
    removed = _removed_urls(project)
    if removed and isinstance(site_map.get("pages"), list):
        site_map["pages"] = [
            p for p in site_map["pages"] if not (isinstance(p, dict) and p.get("url") in removed)
        ]
    return site_map


def _projects_journey_ideas(payload: dict) -> dict:
    """Journeys the saved scan suggests, up to 5: to list pages, then to forms.

    Read from the scan with no browser; see `project/journeys.py`. Each idea
    has its steps as a walk rebuilds them, so opening one shows every page
    before anything is saved.
    """
    project = _load_project(_require_str(payload, "path"))
    return {"ideas": journey_ideas(_load_scan(project))}


def _attach_tests(project: Project, pages: list[dict]) -> None:
    """List each test under the scanned pages its flow visits.

    URLs are compared the way the crawl de-duplicates them. A URL that matches
    no page is tried again without its trailing slash, since a site usually
    redirects one form to the other and the scan holds only one. A test that
    does not load, or visits no scanned page, is listed nowhere.
    """
    exact: dict[str, dict] = {}
    loose: dict[str, dict] = {}
    for page in pages:
        url = _page_key(page["url"])
        if url is not None:
            exact.setdefault(url, page)
            loose.setdefault(url.rstrip("/"), page)
    for rel, resolved in zip(project.tests, project.tests_resolved):
        try:
            test = load_test(resolved)
        except (ValueError, OSError):
            continue
        for step in test.flow:
            url = _page_key(step.url) if step.kind == VISIT else None
            if url is None:
                continue
            page = exact.get(url) or loose.get(url.rstrip("/"))
            if page is not None and rel not in page["tests"]:
                page["tests"].append(rel)


def _page_key(url: object) -> Optional[str]:
    if not isinstance(url, str):
        return None
    try:
        return normalize_url(url)
    except ValueError:
        return None


def _jobs_extract_start(payload: dict) -> dict:
    """Validate an extract request, spawn a background job, return its id."""
    path = _require_str(payload, "path")
    url = _require_str(payload, "url")
    project = _load_project(path)
    session = _session_arg(project)
    job = _create_job("extract", payload, path, label=url)
    spawn(
        job,
        _extract_worker,
        url=url,
        session=session,
    )
    return _job_handle(job)


def _extract_worker(
    job: Job,
    on_event: Callable[[dict], None],
    cancel: threading.Event,
    *,
    url: str,
    session: Optional[str],
) -> dict:
    try:
        fields = _extract_fields(url, session=session)
    except JobCancelled:
        raise
    except Exception as exc:  # noqa: BLE001
        raise RuntimeError(f"extract failed: {exc}") from exc
    return {"url": url, "fields": [_field_to_dict(f) for f in fields]}


def _jobs_ctas_start(payload: dict) -> dict:
    """Validate a CTAs request, spawn a background job, return its id."""
    path = _require_str(payload, "path")
    url = _require_str(payload, "url")
    project = _load_project(path)
    session = _session_arg(project)
    job = _create_job("ctas", payload, path, label=url)
    spawn(
        job,
        _ctas_worker,
        url=url,
        session=session,
    )
    return _job_handle(job)


def _ctas_worker(
    job: Job,
    on_event: Callable[[dict], None],
    cancel: threading.Event,
    *,
    url: str,
    session: Optional[str],
) -> dict:
    try:
        ctas = _extract_ctas(url, session=session)
    except JobCancelled:
        raise
    except Exception as exc:  # noqa: BLE001
        raise RuntimeError(f"ctas failed: {exc}") from exc
    return {"url": url, "ctas": [c.to_dict() for c in ctas]}


def _jobs_suggest_start(payload: dict) -> dict:
    """Validate suggestions request, spawn job, return id. (Suggest is CPU-only
    but follows the same job pattern for uniformity in the client.)
    """
    path = _require_str(payload, "path")
    raw_fields = payload.get("fields")
    if not isinstance(raw_fields, list):
        raise RouteError(400, "'fields' must be a list")
    project = _load_project(path)
    fields = [_field_from_dict(item, idx) for idx, item in enumerate(raw_fields)]
    tables = _project_tables(project)
    job = _create_job("suggest", payload, path, label=None)
    spawn(job, _suggest_worker, fields=fields, tables=tables)
    return _job_handle(job)


def _project_tables(project: Project) -> object:
    """The project's custom suggestion tables merged over the built-in ones, or None."""
    tables_path = project.tables_resolved
    if tables_path is None:
        return None
    try:
        return merge_tables(load_custom_tables(tables_path))
    except (CustomTablesError, OSError) as exc:
        raise RouteError(400, f"custom tables load failed: {exc}") from exc


def _starter_test(payload: dict) -> dict:
    """A starter test for a form: a draft, never saved or run.

    Reads the page at `url`, with the project's login, or the page the walk
    `walk_id` is on. A page with more than one form answers with `forms` to
    choose from; pass `form` (a form's selector, or null for the fields in
    no form) to choose. See `suggestions/starter.py` for the draft.
    """
    path = _require_str(payload, "path")
    project = _load_project(path)
    tables = _project_tables(project)
    choose: dict = {}
    if "form" in payload:
        if payload["form"] is not None and not isinstance(payload["form"], str):
            raise RouteError(400, "'form' must be a form's selector or null")
        choose["form"] = payload["form"]
    walk_id = payload.get("walk_id")
    if walk_id is not None:
        if not isinstance(walk_id, str) or not walk_id:
            raise RouteError(400, "'walk_id' must be a walk's id")
        url, fields, ctas = _walk_call(lambda: get_walk(walk_id).controls())
    else:
        url = _require_str(payload, "url")
        session = _session_arg(project)
        try:
            fields = _extract_fields(url, session=session)
            ctas = _extract_ctas(url, session=session)
        except Exception as exc:  # noqa: BLE001
            raise RouteError(502, f"could not read {url}: {exc}") from exc
    try:
        return starter_test(url, fields, ctas, tables=tables, **choose)
    except StarterError as exc:
        raise RouteError(422, str(exc)) from exc


def _suggest_worker(
    job: Job,
    on_event: Callable[[dict], None],
    cancel: threading.Event,
    *,
    fields: list[Field],
    tables: object,
) -> dict:
    suggestions = suggest_all(fields, tables=tables)
    return {
        "suggestions": {
            selector: [s.to_dict() for s in items]
            for selector, items in suggestions.items()
        }
    }


def _file_version(path: Path) -> str:
    """What a file holds, as a short text that changes when it does."""
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _projects_tests_load(payload: dict) -> dict:
    """A saved test, to change it in its builder.

    `test` is the project-relative test path. Answers with the test as
    saving would write it, whether it is a `journey`, and the `version` of
    its file, which saving takes to refuse a file changed since.
    """
    project = _load_project(_require_str(payload, "path"))
    test_rel = _require_str(payload, "test")
    test_path = _resolve_project_relative(project, test_rel, "test")
    if not test_path.exists():
        raise RouteError(400, f"test file not found: {test_path}")
    try:
        version = _file_version(test_path)
        test = load_test(test_path)
    except (ValueError, OSError) as exc:
        raise RouteError(400, f"invalid test: {exc}") from exc
    return {
        "test": test.to_dict(),
        "test_path": test_rel,
        "journey": is_journey(test),
        "version": version,
    }


def _projects_tests_save(payload: dict) -> dict:
    """Persist a Test JSON file under the project and link it into the manifest.

    Validates the test body via `driver.parse_test` so what the engine writes
    is guaranteed loadable. The file is placed at `<source_dir>/<filename>`
    (default `tests/<sanitized-name>.json`). The project file's `tests` list
    is updated to include the relative path, which comes back as `test` (the
    form the run route takes) beside the absolute `test_path`.

    A test that would share a baseline file with another test in the project
    answers 409; with `force`, the file it replaces does not count. With the
    `version` the test was loaded at, a file changed since answers 412.
    """
    path = _require_str(payload, "path")
    test_raw = payload.get("test")
    if not isinstance(test_raw, dict):
        raise RouteError(400, "'test' must be a JSON object")
    try:
        validated = parse_test(test_raw)
    except ValueError as exc:
        raise RouteError(400, f"invalid test: {exc}") from exc

    project_file = Path(path)
    if not project_file.exists():
        raise RouteError(400, f"project file not found: {project_file}")

    filename = payload.get("filename")
    if filename is None:
        filename = f"tests/{safe_name(validated.name)}.json"
    if not isinstance(filename, str) or not filename.strip():
        raise RouteError(400, "'filename' must be a non-empty string")
    filename = filename.strip()
    if filename.startswith("/") or ".." in Path(filename).parts:
        raise RouteError(400, "'filename' must be a relative, non-escaping path")
    overwrite = bool(payload.get("force", False))

    target = project_file.parent / filename
    if target.exists() and not overwrite:
        raise RouteError(400, f"refusing to overwrite existing file: {target}")
    version = payload.get("version")
    if version is not None and target.exists() and _file_version(target) != version:
        raise RouteError(412, f"the test's file changed since it was opened: {target}")
    _refuse_shared_baselines(
        _load_project(path), baseline_keys(validated), validated.name, exclude_path=target
    )

    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(
        json.dumps(validated.to_dict(), indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    try:
        project = add_test_path(project_file, filename)
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc

    out = _project_payload(path, project)
    out["test_path"] = str(target.resolve())
    out["test"] = filename
    return out


def _jobs_run_start(payload: dict) -> dict:
    """Validate a test-run request, spawn a background run job, return its id.

    The run's `result.json` is saved in `<source_dir>/runs/<test-stem>/` when
    it finishes, in place of the last one, and its screenshots in a folder of
    its own there; see `run_files.py`. The injection seam for the flow itself
    stays `_run_flow`; tests stub it to skip Playwright.

    The environment guard checks the flow first and answers 403 with its
    message when the test would submit or send security payloads to a
    production host. The route takes no allow flags: overriding the guard
    is a CLI decision.

    `variants: [id, ...]` runs only those of the test's variants; the control
    always runs. An unknown id answers 400.

    When the project has a baselines folder, a test that would share a
    baseline file with another of its tests answers 409.
    """
    path = _require_str(payload, "path")
    test_rel = _require_str(payload, "test")
    project = _load_project(path)

    test_path = _resolve_project_relative(project, test_rel, "test")
    if not test_path.exists():
        raise RouteError(400, f"test file not found: {test_path}")
    try:
        test = load_test(test_path)
    except (ValueError, OSError) as exc:
        raise RouteError(400, f"invalid test: {exc}") from exc
    variants = _opt_names(payload, "variants")
    if variants is not None:
        try:
            test = select_variants(test, variants)
        except ValueError as exc:
            raise RouteError(400, str(exc)) from exc

    guard = Guard.for_project(project, project_file=str(Path(path).resolve()))
    try:
        guard.preflight(test)
    except GuardRefused as exc:
        raise RouteError(403, str(exc)) from exc
    if project.baselines_resolved is not None:
        _refuse_shared_baselines(project, baseline_keys(test), test.name, exclude_path=test_path)

    run_dir = last_run_path(project, test_path).parent
    run_dir.mkdir(parents=True, exist_ok=True)

    session = _session_arg(project)
    viewport = _resolve_viewport(project)
    headed = bool(payload.get("headed", False))
    slow_mo_raw = payload.get("slow_mo_ms")
    if slow_mo_raw is None:
        slow_mo_ms = 250 if headed else 0
    else:
        try:
            slow_mo_ms = max(0, int(slow_mo_raw))
        except (TypeError, ValueError) as exc:
            raise RouteError(400, f"'slow_mo_ms' must be an integer: {exc}") from exc

    test_rel_posix = test_path.relative_to(project.source_dir.resolve()).as_posix()
    job = _create_job("run", payload, path, label=test.name, test=test_rel_posix)
    spawn(
        job,
        _run_worker,
        test=test,
        run_dir=run_dir,
        viewport=viewport,
        headed=headed,
        slow_mo_ms=slow_mo_ms,
        session=session,
        guard=guard,
        outcome_config=OutcomeConfig.for_project(project),
    )
    return _job_handle(job)


def _run_worker(
    job: Job,
    on_event: Callable[[dict], None],
    cancel: threading.Event,
    *,
    test,
    run_dir: Path,
    viewport: tuple[int, int],
    headed: bool,
    slow_mo_ms: int,
    session: Optional[str],
    guard: Guard,
    outcome_config: Optional[OutcomeConfig] = None,
) -> dict:
    folder = begin_run(run_dir, job.id)
    try:
        result = _run_flow(
            test,
            folder,
            viewport=viewport,
            headless=not headed,
            slow_mo_ms=slow_mo_ms,
            session=session,
            on_event=on_event,
            cancel=cancel,
            guard=guard,
            outcome_config=outcome_config,
        )
        result_dict = result.to_dict()
        result_path = save_result(run_dir, folder, result_dict)
    finally:
        end_run(folder)
    return {
        "result": result_dict,
        "run_dir": str(run_dir.resolve()),
        "result_path": str(result_path.resolve()),
    }


def _projects_tests_report(payload: dict) -> dict:
    """Render a report from a run result and return the populated Report dict.

    The run result comes from `result` (a RunResult dict) or, when `test` (a
    project-relative test path) is given instead, from that test's last saved
    run at `<source_dir>/runs/<test-stem>/result.json`. The HTML index + copied
    images land at `<source_dir>/reports/<test-stem>/`, overwritten on each
    call. `baselines_dir` defaults to the project's `baselines_resolved` so
    per-step diffs surface as soon as baselines exist. A run whose pictures a
    newer run has replaced answers 409.
    """
    path = _require_str(payload, "path")
    project = _load_project(path)
    run_result = payload.get("result")
    if run_result is None and payload.get("test") is not None:
        run_result = _last_run_result(project, _require_str(payload, "test"))
    if not isinstance(run_result, dict):
        raise RouteError(400, "'result' must be a JSON object (a RunResult dict), or pass 'test'")

    threshold = _opt_threshold(payload.get("threshold"))
    masks = _parse_named_masks(payload.get("masks"))
    for capture in run_result.get("captures") or []:
        shot = capture.get("screenshot_path")
        if shot and not Path(shot).is_file():
            raise RouteError(409, _PICTURES_GONE)

    test_name = (run_result.get("test_name") or "report").strip() or "report"
    out_dir = project.source_dir / DEFAULT_REPORTS_DIR / safe_name(test_name)
    out_dir.mkdir(parents=True, exist_ok=True)

    baselines = project.baselines_resolved
    try:
        report = render_report(
            run_result,
            out_dir,
            baselines_dir=str(baselines) if baselines is not None else None,
            threshold=threshold,
            masks=masks,
        )
    except (FileNotFoundError, ValueError) as exc:
        raise RouteError(400, f"render report failed: {exc}") from exc
    if threshold == DEFAULT_THRESHOLD and masks is None:
        try:
            remember_report(path, run_result, [e.to_dict() for e in report.entries], baselines)
        except OSError:
            pass

    return {
        "report": report.to_dict(),
        "report_dir": str(out_dir.resolve()),
        "index_path": report.index_path,
        "baselines_dir": str(baselines.resolve()) if baselines is not None else None,
    }


def _projects_tests_last_run(payload: dict) -> dict:
    """The saved result of a test's latest run, to open its report.

    `test` is the project-relative test path; 400 when it has never run.
    Answers as a finished run job does: `result`, `run_dir`, `result_path`.
    """
    project = _load_project(_require_str(payload, "path"))
    test_rel = _require_str(payload, "test")
    result = _last_run_result(project, test_rel)
    result_path = last_run_path(project, _resolve_project_relative(project, test_rel, "test"))
    return {
        "result": result,
        "run_dir": str(result_path.parent.resolve()),
        "result_path": str(result_path.resolve()),
    }


def _projects_next(payload: dict) -> dict:
    """What to do next in the project, up to 5 things, or `limit`; see `next_up.py`.

    Read from the project's files with no browser: the latest run of each
    test, the baselines, and the saved scan. `path` is the project file,
    from the query string.
    """
    path = _require_str(payload, "path")
    try:
        limit = int(payload.get("limit", NEXT_UP_LIMIT))
    except (TypeError, ValueError):
        limit = 0
    if limit < 1:
        raise RouteError(400, "'limit' must be a whole number, 1 or more")
    project = _load_project(path)
    return next_up(project, path, limit=limit)


_PICTURES_GONE = (
    "the pictures of this run are gone: a newer run of the test replaced them, or they were "
    "deleted. Use the test's latest run, or run it again."
)


def _last_run_result(project: Project, test_rel: str) -> dict:
    test_path = _resolve_project_relative(project, test_rel, "test")
    result_path = last_run_path(project, test_path)
    if not result_path.exists():
        raise RouteError(400, f"no saved run for {test_rel}; run the test first")
    try:
        raw = json.loads(result_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise RouteError(400, f"saved run is unreadable: {result_path}: {exc}") from exc
    if not isinstance(raw, dict):
        raise RouteError(400, f"saved run is not a JSON object: {result_path}")
    return raw


def _projects_baselines_approve(payload: dict) -> dict:
    """Promote captures from a run result into the project's baselines directory.

    The run result comes from `result`, or from the last saved run of `test`
    (a project-relative test path). Requires the project to declare a
    `baselines` path. Accepts optional `captures: [name, ...]` and
    `variants: [id, ...]` whitelists (`default` is the control) and a
    `dry_run` flag, mirroring the CLI. `origin` (`app` | `agent`, default
    `app`) is recorded with the approval for the review state.

    A run whose pictures a newer run has replaced answers 409, so what is
    approved is always what the result showed. So do captures that would
    overwrite another test's baseline. The run's own test is `test` when
    given, else the project's test of the run's name.

    A project with no `baselines` path gets `baselines` (a folder beside the
    project file) before the captures are written, as the agent's approval
    does, and the answer says so in `baselines_dir_set`. A dry run plans
    against that folder and writes nothing.
    """
    path = _require_str(payload, "path")
    origin = payload.get("origin", "app")
    if origin not in ORIGINS:
        raise RouteError(400, f"'origin' must be one of {sorted(ORIGINS)}")
    project = _load_project(path)
    run_result = payload.get("result")
    if run_result is None and payload.get("test") is not None:
        run_result = _last_run_result(project, _require_str(payload, "test"))
    if not isinstance(run_result, dict):
        raise RouteError(400, "'result' must be a JSON object (a RunResult dict), or pass 'test'")

    capture_names = _opt_names(payload, "captures")
    variants = _opt_names(payload, "variants")
    dry_run = bool(payload.get("dry_run", False))

    baselines = project.baselines_resolved
    set_default = baselines is None
    if set_default:
        baselines = (project.source_dir / DEFAULT_BASELINES_DIR).resolve()

    plan = plan_approval(run_result, baselines, capture_names=capture_names, variants=variants)
    if any(s.reason == SOURCE_NOT_FOUND for s in plan.skipped):
        raise RouteError(409, _PICTURES_GONE)
    test_rel = payload.get("test")
    _refuse_shared_baselines(
        project,
        approval_keys(run_result, plan),
        str(run_result.get("test_name") or ""),
        exclude_path=(
            _resolve_project_relative(project, test_rel, "test")
            if isinstance(test_rel, str) and test_rel
            else None
        ),
        exclude_name=str(run_result.get("test_name") or ""),
    )
    if set_default and not dry_run:
        try:
            set_baselines_path(Path(path), DEFAULT_BASELINES_DIR)
        except ProjectError as exc:
            raise RouteError(400, str(exc)) from exc
    result = apply_approval(
        plan, dry_run=dry_run, replaced=None if dry_run else _replaced_baselines(path)
    )
    if not dry_run:
        review_state.record_approval(
            path,
            test_name=run_result.get("test_name"),
            captures=[w.capture_name for w in result.written],
            variants=[w.variant or DEFAULT_VARIANT for w in result.written],
            origin=origin,
        )
    out = result.to_dict()
    if set_default and not dry_run:
        out["baselines_dir_set"] = DEFAULT_BASELINES_DIR
    return out


def _replaced_baselines(path: str) -> ReplacedBaselines:
    return ReplacedBaselines(private_dir(path) / "replaced")


def _projects_baselines_undo(payload: dict) -> dict:
    """Take back the latest approval of some baselines.

    `approvals` lists what an approval answered under `written`, each with
    its `target_path`, `capture_name`, and optional `variant`. Each baseline
    goes back to the one it had before, or is removed when it had none.
    `skipped` lists those left alone: `nothing-kept` when no approval here
    wrote it, `changed-since` when something else has changed it. Only the
    app calls this; a run or an approval from the CLI keeps nothing.
    """
    path = _require_str(payload, "path")
    _load_project(path)
    approvals = payload.get("approvals")
    if not isinstance(approvals, list) or not all(
        isinstance(a, dict) and isinstance(a.get("target_path"), str) and a["target_path"]
        for a in approvals
    ):
        raise RouteError(400, "'approvals' must be a list of approvals, each with a target_path")
    undone, skipped = _replaced_baselines(path).undo([a["target_path"] for a in approvals])
    targets = {u["target_path"] for u in undone}
    taken_back = [a for a in approvals if a["target_path"] in targets]
    review_state.record_approval(
        path,
        test_name=payload.get("test_name"),
        captures=[str(a.get("capture_name") or "") for a in taken_back],
        variants=[str(a.get("variant") or DEFAULT_VARIANT) for a in taken_back],
        origin="app",
        undone=True,
    )
    return {"undone": undone, "skipped": skipped}


def _refuse_shared_baselines(
    project: Project,
    keys: list,
    test_name: str,
    *,
    exclude_path: Path | None = None,
    exclude_name: str | None = None,
) -> None:
    """Answer 409 when `keys` include a baseline another test in the project uses."""
    if not keys:
        return
    others = other_project_tests(project, exclude_path=exclude_path, exclude_name=exclude_name)
    conflicts = find_conflicts(keys, others)
    if conflicts:
        raise RouteError(409, conflict_message(test_name, conflicts))


def _opt_names(payload: dict, key: str) -> list[str] | None:
    raw = payload.get(key)
    if raw is None:
        return None
    if not isinstance(raw, list) or not all(isinstance(n, str) and n.strip() for n in raw):
        raise RouteError(400, f"'{key}' must be a list of non-empty strings when present")
    return [n.strip() for n in raw]


def _projects_baselines_path(payload: dict) -> dict:
    """Set the project's baselines directory (relative to the project file)."""
    path = _require_str(payload, "path")
    baselines = _require_str(payload, "baselines")
    project_file = Path(path)
    if not project_file.exists():
        raise RouteError(400, f"project file not found: {project_file}")
    try:
        project = set_baselines_path(project_file, baselines)
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc
    return _project_payload(path, project)


def _opt_threshold(value: object) -> float:
    if value is None:
        return DEFAULT_THRESHOLD
    if isinstance(value, bool):
        raise RouteError(400, "'threshold' must be a number")
    try:
        return float(value)
    except (TypeError, ValueError) as exc:
        raise RouteError(400, f"'threshold' must be a number: {exc}") from exc


def _parse_named_masks(
    raw: object,
) -> dict[str, list[MaskRegion]] | None:
    if raw is None:
        return None
    if not isinstance(raw, dict):
        raise RouteError(400, "'masks' must be an object keyed by capture name")
    out: dict[str, list[MaskRegion]] = {}
    for name, regions in raw.items():
        if not isinstance(name, str) or not name.strip():
            raise RouteError(400, "'masks' keys must be non-empty strings")
        if not isinstance(regions, list):
            raise RouteError(
                400, f"masks[{name!r}] must be a list of mask regions"
            )
        parsed: list[MaskRegion] = []
        for idx, region in enumerate(regions):
            if not isinstance(region, dict):
                raise RouteError(400, f"masks[{name!r}][{idx}] must be an object")
            try:
                parsed.append(
                    MaskRegion(
                        x=int(region["x"]),
                        y=int(region["y"]),
                        width=int(region["width"]),
                        height=int(region["height"]),
                        source=str(region.get("source", "region")),
                    )
                )
            except (KeyError, TypeError, ValueError) as exc:
                raise RouteError(
                    400, f"masks[{name!r}][{idx}]: {exc}"
                ) from exc
        out[name] = parsed
    return out


def _resolve_project_relative(project: Project, raw: str, label: str) -> Path:
    candidate = Path(raw)
    if candidate.is_absolute():
        resolved = candidate.resolve()
    else:
        resolved = (project.source_dir / candidate).resolve()
    try:
        resolved.relative_to(project.source_dir.resolve())
    except ValueError as exc:
        raise RouteError(400, f"{label!r} must resolve inside the project directory") from exc
    return resolved


def _resolve_viewport(project: Project) -> tuple[int, int]:
    if project.viewports:
        first = project.viewports[0]
        return (first.width, first.height)
    return (1280, 800)


def _field_to_dict(field: Field) -> dict:
    return field.to_dict()


def _field_from_dict(raw: object, idx: int) -> Field:
    if not isinstance(raw, dict):
        raise RouteError(400, f"fields[{idx}] must be a JSON object")
    try:
        validation_raw = raw.get("validation") or {}
        if not isinstance(validation_raw, dict):
            raise RouteError(400, f"fields[{idx}].validation must be a JSON object")
        validation = Validation(
            required=bool(validation_raw.get("required", False)),
            maxlength=_opt_int(validation_raw.get("maxlength")),
            minlength=_opt_int(validation_raw.get("minlength")),
            min=_opt_str(validation_raw.get("min")),
            max=_opt_str(validation_raw.get("max")),
            step=_opt_str(validation_raw.get("step")),
            pattern=_opt_str(validation_raw.get("pattern")),
            accept=_opt_str(validation_raw.get("accept")),
        )
        options_raw = raw.get("options") or []
        if not isinstance(options_raw, list):
            raise RouteError(400, f"fields[{idx}].options must be a list")
        options = [
            Option(value=str(o.get("value", "")), label=str(o.get("label", "")))
            for o in options_raw
            if isinstance(o, dict)
        ]
        return Field(
            selector=_require_field(raw, "selector", idx),
            kind=_require_field(raw, "kind", idx),
            type=_opt_str(raw.get("type")),
            name=_opt_str(raw.get("name")),
            id=_opt_str(raw.get("id")),
            label=_opt_str(raw.get("label")),
            validation=validation,
            options=options,
            form=_opt_str(raw.get("form")),
        )
    except (TypeError, ValueError) as exc:
        raise RouteError(400, f"fields[{idx}]: {exc}") from exc


def _require_field(raw: dict, key: str, idx: int) -> str:
    value = raw.get(key)
    if not isinstance(value, str) or not value:
        raise RouteError(400, f"fields[{idx}].{key} must be a non-empty string")
    return value


def _opt_int(value: object) -> int | None:
    if value is None:
        return None
    if isinstance(value, bool):
        raise ValueError("bool is not a valid integer")
    return int(value)


def _opt_str(value: object) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError("expected a string")
    return value


def _parse_scan_settings(payload: dict, saved: Optional[ScanSettings]) -> ScanSettings:
    """The limits a scan starts with: each one the request names, else the
    project's saved one, else the default."""
    base = saved or ScanSettings()
    try:
        max_depth = int(payload.get("max_depth", base.max_depth))
        max_pages = int(payload.get("max_pages", base.max_pages))
        rate_limit = float(payload.get("rate_limit", base.rate_limit))
    except (TypeError, ValueError) as exc:
        raise RouteError(400, f"invalid crawl bound: {exc}") from exc
    if max_depth < 0:
        raise RouteError(400, "'max_depth' must be >= 0")
    if max_pages <= 0:
        raise RouteError(400, "'max_pages' must be > 0")
    if rate_limit < 0:
        raise RouteError(400, "'rate_limit' must be >= 0")
    use_sitemap = payload.get("use_sitemap", base.use_sitemap)
    if not isinstance(use_sitemap, bool):
        raise RouteError(400, "'use_sitemap' must be true or false")
    page_pictures = payload.get("page_pictures", base.page_pictures)
    if not isinstance(page_pictures, bool):
        raise RouteError(400, "'page_pictures' must be true or false")
    return ScanSettings(
        max_depth=max_depth,
        max_pages=max_pages,
        rate_limit=rate_limit,
        ignore_robots=bool(payload.get("ignore_robots", base.ignore_robots)),
        allow_cross_origin=bool(payload.get("allow_cross_origin", base.allow_cross_origin)),
        use_sitemap=use_sitemap,
        page_pictures=page_pictures,
    )


def _bounds_from(settings: ScanSettings) -> CrawlBounds:
    return CrawlBounds(
        max_depth=settings.max_depth,
        max_pages=settings.max_pages,
        same_origin=not settings.allow_cross_origin,
        respect_robots=not settings.ignore_robots,
        rate_limit_seconds=settings.rate_limit,
        user_agent=CrawlBounds().user_agent,
        use_sitemap=settings.use_sitemap,
    )


def _parse_viewport(spec: object) -> ProjectViewport:
    if not isinstance(spec, dict):
        raise RouteError(400, "each viewport must be a JSON object")
    try:
        name = str(spec["name"]).strip()
        width = int(spec["width"])
        height = int(spec["height"])
    except (KeyError, TypeError, ValueError) as exc:
        raise RouteError(
            400, "viewport requires 'name' (str), 'width' (int), 'height' (int)"
        ) from exc
    if not name:
        raise RouteError(400, "viewport 'name' must be non-empty")
    if width <= 0 or height <= 0:
        raise RouteError(400, "viewport width/height must be positive")
    return ProjectViewport(name=name, width=width, height=height)


def _load_project(path: str) -> Project:
    try:
        return load_project(path)
    except ProjectError as exc:
        raise RouteError(400, str(exc)) from exc


def _projects_tests_list(payload: dict) -> dict:
    """List the project's tests with enough detail to pick one to run.

    Each entry's `path` is the project-relative value `/api/jobs/run` takes as
    `test`. A test that fails to load is still listed, with `error` set.
    `variants` is how many a test has, and is absent when it has none.
    """
    path = _require_str(payload, "path")
    project = _load_project(path)
    tests = []
    for rel, resolved in zip(project.tests, project.tests_resolved):
        entry: dict = {
            "path": rel,
            "abs_path": str(resolved),
            "name": None,
            "steps": None,
            "captures": [],
            "error": None,
        }
        if not resolved.exists():
            entry["error"] = f"test file not found: {resolved}"
        else:
            try:
                test = load_test(resolved)
            except (ValueError, OSError) as exc:
                entry["error"] = f"invalid test: {exc}"
            else:
                entry["name"] = test.name
                entry["steps"] = len(test.flow)
                entry["captures"] = [s.name for s in test.flow if s.kind == CAPTURE]
                if test.variants:
                    entry["variants"] = len(test.variants)
        tests.append(entry)
    return {"path": str(Path(path).resolve()), "tests": tests}


def _project_payload(path: str, project: Project) -> dict:
    out = project.to_dict()
    out["path"] = str(Path(path).resolve())
    out["resolved"] = {
        "source_dir": str(project.source_dir),
        "session": _path_or_none(project.session_resolved),
        "tables": _path_or_none(project.tables_resolved),
        "scan": _path_or_none(project.scan_resolved),
        "baselines": _path_or_none(project.baselines_resolved),
        "tests": [str(p) for p in project.tests_resolved],
        "environment": project.environment_resolved.to_dict(),
    }
    return out


def _path_or_none(p: Path | None) -> str | None:
    return str(p) if p is not None else None


def _job_handle(job: Job) -> dict:
    """Compact response a job-start route returns to the caller."""
    return {"job_id": job.id, "kind": job.kind}


def _create_job(
    kind: str,
    payload: dict,
    project_path: str,
    *,
    label: Optional[str],
    test: Optional[str] = None,
) -> Job:
    """Register a job tagged with its origin, project, display label, and test path."""
    origin = payload.get("origin", "app")
    if origin not in ORIGINS:
        raise RouteError(400, f"'origin' must be one of {sorted(ORIGINS)}")
    return create_job(
        kind,
        origin=origin,
        project=str(Path(project_path).resolve()),
        label=label,
        test=test,
    )


def _review_state_update(payload: dict) -> dict:
    """Store what the app's report screen is showing (see `review_state`)."""
    path = _require_str(payload, "path")
    try:
        view = review_state.update_view(path, payload)
    except review_state.ReviewStateError as exc:
        raise RouteError(400, str(exc)) from exc
    return {"project": review_state.project_key(path), "view": view}


def _review_state_get(payload: dict) -> dict:
    """Return the app's review view and recent approvals, for `project` or all."""
    project = payload.get("project")
    if project is not None and (not isinstance(project, str) or not project.strip()):
        raise RouteError(400, "'project' must be a non-empty string")
    return review_state.read(project.strip() if project else None)


def _jobs_list(payload: dict) -> dict:
    """List jobs newest first, without result payloads.

    Optional filters (query string on GET): `project` (project-file path),
    `origin` (`app` | `agent`), `active` (`true` for unfinished jobs only).
    """
    project = payload.get("project")
    project_abs = str(Path(project).resolve()) if isinstance(project, str) and project else None
    origin = payload.get("origin")
    if origin is not None and origin not in ORIGINS:
        raise RouteError(400, f"'origin' must be one of {sorted(ORIGINS)}")
    active = str(payload.get("active", "")).lower() in ("1", "true", "yes")
    jobs = []
    for job in list_jobs():
        if project_abs is not None and job.project != project_abs:
            continue
        if origin is not None and job.origin != origin:
            continue
        if active and job.state in TERMINAL_STATES:
            continue
        jobs.append(job.snapshot(include_result=False))
    return {"jobs": jobs}


def _jobs_get(job_id: str, _payload: dict) -> dict:
    """Return the current snapshot of a job, or 404."""
    job = get_job(job_id)
    if job is None:
        raise RouteError(404, f"job not found: {job_id}")
    return job.snapshot()


def _jobs_log(job_id: str, payload: dict) -> dict:
    """Return a job's events from index `since` on, without streaming.

    For pollers that can't hold an SSE connection open. `next` is the index to
    pass as `since` on the following call.
    """
    job = get_job(job_id)
    if job is None:
        raise RouteError(404, f"job not found: {job_id}")
    try:
        since = max(0, int(payload.get("since", 0)))
    except (TypeError, ValueError) as exc:
        raise RouteError(400, f"'since' must be an integer: {exc}") from exc
    events = job.events[since:]
    return {
        "job_id": job.id,
        "kind": job.kind,
        "state": job.state,
        "events": events,
        "next": since + len(events),
    }


def _jobs_done(job_id: str, _payload: dict) -> dict:
    """Tell a login or record job that the user has finished in the window."""
    job = get_job(job_id)
    if job is None:
        raise RouteError(404, f"job not found: {job_id}")
    if job.kind not in ("login", "record"):
        raise RouteError(400, f"a {job.kind} job finishes on its own")
    job.done_event.set()
    return {"ok": True, "job_id": job_id}


def _jobs_cancel(job_id: str, _payload: dict) -> dict:
    """Set the cancel flag on a job; the worker stops at the next checkpoint."""
    job = get_job(job_id)
    if job is None:
        raise RouteError(404, f"job not found: {job_id}")
    job.cancel_event.set()
    return {"ok": True, "job_id": job_id}


def _walk_config(path: str, project: Project) -> WalkConfig:
    """A walk's view of the project: its site, first viewport, login, and guard."""
    viewport = project.viewports[0] if project.viewports else None
    return WalkConfig(
        base_url=project.base_url,
        project_file=path,
        viewport=(viewport.width, viewport.height) if viewport else (1280, 800),
        session=_session_arg(project),
        guard=Guard.for_project(project, project_file=path),
        title_suffix=_saved_title_suffix(project),
        login_url=project.login_url,
    )


def _saved_title_suffix(project: Project) -> Optional[str]:
    """The site name the saved scan's titles share, or None with no readable scan."""
    try:
        return page_title_suffix(_load_scan(project))
    except RouteError:
        return None


def _walk_call(fn: Callable[[], dict]) -> dict:
    """Run a walk call, answering a refusal or a failed step with its status."""
    try:
        return fn()
    except WalkError as exc:
        raise RouteError(exc.status, exc.message) from exc
    except GuardRefused as exc:
        raise RouteError(403, str(exc)) from exc


def _walks_open(payload: dict) -> dict:
    """Open a walk on `url`, a page of the project's site.

    Answers with `walk_id`, the `steps` so far (the visit), and `page`: its
    `url`, `title`, `screenshot` path and `size`, and its `ctas` and
    `fields` as the extractors give them, each with a `box` on the
    screenshot, or null when it has no visible box.
    """
    path = _require_str(payload, "path")
    url = _require_str(payload, "url")
    config = _walk_config(path, _load_project(path))
    return _walk_call(lambda: open_walk(config, url))


def _walks_step(walk_id: str, payload: dict) -> dict:
    """Run one step in the walk: the step as saved, its index, and the new page."""
    if "step" not in payload:
        raise RouteError(400, "missing 'step'")
    return _walk_call(lambda: get_walk(walk_id).step(payload["step"]))


def _walks_rebuild(walk_id: str, payload: dict) -> dict:
    """Replay `steps` in a fresh browser; each step gets a status, and
    `failed_at` names the first that no longer works.

    A step that ran has the `url` it ended on, and the last step before the
    journey leaves a page has that page as `page`, shaped like the answer's
    own, which is the page the replay ended on."""
    return _walk_call(lambda: get_walk(walk_id).rebuild(payload.get("steps")))


def _walks_close(walk_id: str, _payload: dict) -> dict:
    return {"ok": True, "closed": close_walk(walk_id)}


Route = Callable[[dict], dict]
TemplatedRoute = Callable[[str, dict], dict]

ROUTES: dict[tuple[str, str], Route] = {
    ("GET", "/api/health"): _health,
    ("POST", "/api/projects/load"): _projects_load,
    ("POST", "/api/projects/init"): _projects_init,
    ("POST", "/api/projects/start"): _projects_start,
    ("POST", "/api/projects/summaries"): _projects_summaries,
    ("POST", "/api/projects/base_url"): _projects_set_base_url,
    ("POST", "/api/projects/settings"): _projects_settings,
    ("POST", "/api/projects/login/clear"): _projects_login_clear,
    ("POST", "/api/projects/scan/save"): _projects_scan_save,
    ("POST", "/api/projects/pages"): _projects_pages,
    ("POST", "/api/projects/pages/remove"): _projects_pages_remove,
    ("POST", "/api/projects/pages/restore"): _projects_pages_restore,
    ("POST", "/api/projects/pages/add"): _projects_pages_add,
    ("POST", "/api/projects/journey-ideas"): _projects_journey_ideas,
    ("POST", "/api/projects/tests/load"): _projects_tests_load,
    ("POST", "/api/projects/tests/save"): _projects_tests_save,
    ("POST", "/api/projects/tests/list"): _projects_tests_list,
    ("POST", "/api/projects/tests/report"): _projects_tests_report,
    ("POST", "/api/projects/tests/last-run"): _projects_tests_last_run,
    ("GET", "/api/projects/next"): _projects_next,
    ("POST", "/api/projects/baselines/approve"): _projects_baselines_approve,
    ("POST", "/api/projects/baselines/undo"): _projects_baselines_undo,
    ("POST", "/api/projects/baselines/path"): _projects_baselines_path,
    ("GET", "/api/review/state"): _review_state_get,
    ("POST", "/api/review/state"): _review_state_update,
    ("GET", "/api/jobs"): _jobs_list,
    ("POST", "/api/jobs/run"): _jobs_run_start,
    ("POST", "/api/jobs/login"): _jobs_login_start,
    ("POST", "/api/jobs/record"): _jobs_record_start,
    ("POST", "/api/jobs/scan"): _jobs_scan_start,
    ("POST", "/api/jobs/extract"): _jobs_extract_start,
    ("POST", "/api/jobs/ctas"): _jobs_ctas_start,
    ("POST", "/api/jobs/suggest"): _jobs_suggest_start,
    ("POST", "/api/starter-test"): _starter_test,
    ("POST", "/api/walks"): _walks_open,
}


_JOB_GET_RE = re.compile(r"^/api/jobs/(?P<id>[a-zA-Z0-9_-]+)$")
_JOB_CANCEL_RE = re.compile(r"^/api/jobs/(?P<id>[a-zA-Z0-9_-]+)/cancel$")
_JOB_DONE_RE = re.compile(r"^/api/jobs/(?P<id>[a-zA-Z0-9_-]+)/done$")
_JOB_EVENTS_RE = re.compile(r"^/api/jobs/(?P<id>[a-zA-Z0-9_-]+)/events$")
_JOB_LOG_RE = re.compile(r"^/api/jobs/(?P<id>[a-zA-Z0-9_-]+)/log$")
_WALK_STEPS_RE = re.compile(r"^/api/walks/(?P<id>[a-zA-Z0-9_-]+)/steps$")
_WALK_REBUILD_RE = re.compile(r"^/api/walks/(?P<id>[a-zA-Z0-9_-]+)/rebuild$")
_WALK_CLOSE_RE = re.compile(r"^/api/walks/(?P<id>[a-zA-Z0-9_-]+)/close$")

TEMPLATED_ROUTES: list[tuple[str, "re.Pattern[str]", TemplatedRoute]] = [
    ("GET", _JOB_GET_RE, _jobs_get),
    ("GET", _JOB_LOG_RE, _jobs_log),
    ("POST", _JOB_CANCEL_RE, _jobs_cancel),
    ("POST", _JOB_DONE_RE, _jobs_done),
    ("POST", _WALK_STEPS_RE, _walks_step),
    ("POST", _WALK_REBUILD_RE, _walks_rebuild),
    ("POST", _WALK_CLOSE_RE, _walks_close),
]


def parse_job_events_path(path: str) -> Optional[str]:
    """Return the job id when `path` matches `/api/jobs/{id}/events`, else None."""
    m = _JOB_EVENTS_RE.match(path)
    return m.group("id") if m else None


def dispatch(method: str, path: str, payload: dict) -> dict:
    """Find and invoke the route for (method, path).

    Raises `RouteError(404)` when no route matches. Route exceptions
    propagate as-is.
    """
    method_u = method.upper()
    handler = ROUTES.get((method_u, path))
    if handler is not None:
        return handler(payload)
    for tmethod, regex, thandler in TEMPLATED_ROUTES:
        if tmethod != method_u:
            continue
        m = regex.match(path)
        if m:
            return thandler(m.group("id"), payload)
    raise RouteError(404, f"no route for {method} {path}")
