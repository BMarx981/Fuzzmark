"""Load and validate a Fuzzmark project JSON file (spec §9).

The schema is intentionally small and stable so projects can be hand-edited
and committed to version control. This loader is the only validator; what
passes it is what the rest of the engine sees.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

from .environment import ENVIRONMENTS
from .models import Project, ProjectViewport, ScanSettings
from .vendors import SandboxError, parse_sandbox


class ProjectError(ValueError):
    """Raised when a project file is missing, unreadable, or malformed."""


_OPTIONAL_STR_FIELDS = (
    "session",
    "tables",
    "scan",
    "baselines",
    "success_selector",
    "success_text",
    "login_url",
    "login_landing",
)


def load_project(path: str | Path) -> Project:
    """Read a project JSON file from disk and return a validated `Project`."""
    p = Path(path)
    if not p.exists():
        raise ProjectError(f"project file not found: {p}")
    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise ProjectError(f"project file is not valid JSON: {p}: {exc}") from exc
    return parse_project(raw, source_dir=p.parent)


def parse_project(raw: object, source_dir: str | Path) -> Project:
    """Validate a decoded JSON object and return a `Project`."""
    if not isinstance(raw, dict):
        raise ProjectError("project must be a JSON object")

    name = raw.get("name")
    if not isinstance(name, str) or not name.strip():
        raise ProjectError("project must have a non-empty 'name'")

    base_url = raw.get("base_url")
    if not isinstance(base_url, str) or not base_url.strip():
        raise ProjectError("project must have a non-empty 'base_url'")

    optional: dict[str, str | None] = {}
    for key in _OPTIONAL_STR_FIELDS:
        v = raw.get(key)
        if v is None:
            optional[key] = None
        elif isinstance(v, str) and v.strip():
            optional[key] = v.strip()
        else:
            raise ProjectError(f"'{key}' must be a non-empty string when present")

    tests = _parse_tests(raw.get("tests"))
    viewports = _parse_viewports(raw.get("viewports"))
    environment = parse_environment(raw.get("environment"))
    vendor_sandboxes = parse_vendor_sandboxes(raw.get("vendor_sandboxes"))
    removed_pages = parse_removed_pages(raw.get("removed_pages"))
    start_pages = parse_start_pages(raw.get("start_pages"))
    scan_settings = parse_scan_settings(raw.get("scan_settings"))

    return Project(
        name=name.strip(),
        base_url=base_url.strip(),
        source_dir=Path(source_dir),
        viewports=viewports,
        tests=tests,
        environment=environment,
        vendor_sandboxes=vendor_sandboxes,
        removed_pages=removed_pages,
        start_pages=start_pages,
        scan_settings=scan_settings,
        **optional,
    )


def parse_scan_settings(raw: object) -> ScanSettings | None:
    """Validate optional `scan_settings`: the limits the last scan started
    with. A key left out takes its default."""
    if raw is None:
        return None
    if not isinstance(raw, dict):
        raise ProjectError("'scan_settings' must be a JSON object when present")
    defaults = ScanSettings()
    values: dict = {}
    for key in ("max_depth", "max_pages"):
        v = raw.get(key, getattr(defaults, key))
        if isinstance(v, bool) or not isinstance(v, int):
            raise ProjectError(f"'scan_settings.{key}' must be a whole number")
        values[key] = v
    if values["max_depth"] < 0:
        raise ProjectError("'scan_settings.max_depth' must be 0 or more")
    if values["max_pages"] < 1:
        raise ProjectError("'scan_settings.max_pages' must be 1 or more")
    rate = raw.get("rate_limit", defaults.rate_limit)
    if isinstance(rate, bool) or not isinstance(rate, (int, float)) or rate < 0:
        raise ProjectError("'scan_settings.rate_limit' must be a number of seconds, 0 or more")
    values["rate_limit"] = float(rate)
    for key in ("ignore_robots", "allow_cross_origin", "use_sitemap", "page_pictures"):
        v = raw.get(key, getattr(defaults, key))
        if not isinstance(v, bool):
            raise ProjectError(f"'scan_settings.{key}' must be true or false")
        values[key] = v
    return ScanSettings(**values)


def parse_start_pages(raw: object) -> tuple[str, ...]:
    """Validate an optional `start_pages` list: http or https addresses the
    user added, which every scan visits as well as the base URL."""
    if raw is None:
        return ()
    if not isinstance(raw, list) or not all(
        isinstance(u, str) and re.match(r"(?i)^\s*https?://[^/\s]", u) for u in raw
    ):
        raise ProjectError("'start_pages' must be a list of http:// or https:// addresses when present")
    return tuple(dict.fromkeys(u.strip() for u in raw))


def parse_removed_pages(raw: object) -> tuple[str, ...]:
    """Validate an optional `removed_pages` list: page URLs the user took out
    of the scan's tree, which later scans skip."""
    if raw is None:
        return ()
    if not isinstance(raw, list) or not all(isinstance(u, str) and u.strip() for u in raw):
        raise ProjectError("'removed_pages' must be a list of page URLs when present")
    return tuple(dict.fromkeys(u.strip() for u in raw))


def parse_vendor_sandboxes(raw: object) -> tuple[str, ...]:
    """Validate an optional `vendor_sandboxes` list against the vendor table."""
    if raw is None:
        return ()
    if not isinstance(raw, list):
        raise ProjectError("'vendor_sandboxes' must be a list of URL patterns when present")
    out: list[str] = []
    for i, item in enumerate(raw):
        try:
            out.append(parse_sandbox(item).text)
        except SandboxError as exc:
            raise ProjectError(f"vendor_sandboxes[{i}]: {exc}") from exc
    if len(set(out)) != len(out):
        raise ProjectError("'vendor_sandboxes' must not repeat a pattern")
    return tuple(out)


def parse_environment(raw: object) -> str | None:
    """Validate an optional `environment` value: one of `ENVIRONMENTS`, or absent."""
    if raw is None:
        return None
    if not isinstance(raw, str) or raw.strip() not in ENVIRONMENTS:
        raise ProjectError(
            f"'environment' must be one of {list(ENVIRONMENTS)} when present"
        )
    return raw.strip()


def _parse_tests(raw: object) -> tuple[str, ...]:
    if raw is None:
        return ()
    if not isinstance(raw, list):
        raise ProjectError("'tests' must be a list of path strings when present")
    out: list[str] = []
    for i, item in enumerate(raw):
        if not isinstance(item, str) or not item.strip():
            raise ProjectError(f"tests[{i}]: must be a non-empty path string")
        out.append(item.strip())
    if len(set(out)) != len(out):
        raise ProjectError("'tests' must not contain duplicate paths")
    return tuple(out)


def _parse_viewports(raw: object) -> tuple[ProjectViewport, ...]:
    if raw is None:
        return ()
    if not isinstance(raw, list) or not raw:
        raise ProjectError("'viewports' must be a non-empty list when present")
    parsed: list[ProjectViewport] = []
    for i, item in enumerate(raw):
        if not isinstance(item, dict):
            raise ProjectError(f"viewports[{i}]: must be an object")
        name = item.get("name")
        if not isinstance(name, str) or not name.strip():
            raise ProjectError(f"viewports[{i}]: 'name' must be a non-empty string")
        try:
            width = int(item["width"])
            height = int(item["height"])
        except KeyError as exc:
            raise ProjectError(
                f"viewports[{i}]: missing field {exc.args[0]!r}"
            ) from exc
        except (TypeError, ValueError) as exc:
            raise ProjectError(
                f"viewports[{i}]: width/height must be integers"
            ) from exc
        if width <= 0 or height <= 0:
            raise ProjectError(f"viewports[{i}]: width and height must be positive")
        parsed.append(ProjectViewport(name=name.strip(), width=width, height=height))
    names = [v.name for v in parsed]
    if len(set(names)) != len(names):
        raise ProjectError("viewport names must be unique within a project")
    return tuple(parsed)
