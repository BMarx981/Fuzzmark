"""Mutate a saved project file in place.

These helpers re-read the raw JSON, mutate one field, validate the result,
and write it back, preserving any keys the loader does not currently model
so hand-edited extras survive a round trip through the engine.
"""

from __future__ import annotations

import json
from pathlib import Path

from .load import ProjectError, parse_project
from .models import Project, ScanSettings

DEFAULT_BASELINES_DIR = "baselines"
"""Where approved captures go when a project names no folder: beside the project file."""


def set_scan_path(project_file: str | Path, scan: str | None) -> Project:
    """Set (or clear) the project's `scan` field and rewrite the file.

    `scan` is stored as written — relative paths resolve against the project
    file's directory at read time, the same as every other path field.
    Returns the reparsed `Project` for the caller's convenience.
    """
    path = Path(project_file)
    raw = _read_raw(path)
    if scan is None:
        raw.pop("scan", None)
    else:
        scan = scan.strip()
        if not scan:
            raise ProjectError("'scan' must be a non-empty string")
        raw["scan"] = scan
    project = parse_project(raw, source_dir=path.parent)
    path.write_text(
        json.dumps(raw, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return project


def set_baselines_path(project_file: str | Path, baselines: str) -> Project:
    """Set the project's `baselines` directory and rewrite the file.

    Stored as written; a relative path resolves against the project file's
    directory. Returns the reparsed `Project`.
    """
    path = Path(project_file)
    raw = _read_raw(path)
    baselines = baselines.strip()
    if not baselines:
        raise ProjectError("'baselines' must be a non-empty string")
    raw["baselines"] = baselines
    project = parse_project(raw, source_dir=path.parent)
    path.write_text(
        json.dumps(raw, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return project


def set_base_url(project_file: str | Path, base_url: str) -> Project:
    """Set the project's `base_url` field and rewrite the file.

    Returns the reparsed `Project` so callers see the same validation the
    loader applies (non-empty string).
    """
    path = Path(project_file)
    raw = _read_raw(path)
    base_url = base_url.strip()
    if not base_url:
        raise ProjectError("'base_url' must be a non-empty string")
    raw["base_url"] = base_url
    project = parse_project(raw, source_dir=path.parent)
    path.write_text(
        json.dumps(raw, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return project


SETTINGS = ("name", "environment", "success_selector", "success_text", "vendor_sandboxes")


def set_settings(project_file: str | Path, changes: dict) -> Project:
    """Set the project's name, or its guard and outcome settings, and rewrite the file.

    `changes` maps keys of `SETTINGS` to a string, or to None to remove the
    key: no `environment` means the host table decides, and no success
    selector or text means outcomes rely on the CMS rules alone.
    `vendor_sandboxes` takes a list of URL patterns; an empty list removes
    it, so every vendor submit is blocked again. Keys left out are kept.
    Returns the reparsed `Project`.
    """
    unknown = sorted(set(changes) - set(SETTINGS))
    if unknown:
        raise ProjectError(f"unknown project setting(s): {', '.join(unknown)}")
    path = Path(project_file)
    raw = _read_raw(path)
    for key, value in changes.items():
        if isinstance(value, list):
            value = [v.strip() if isinstance(v, str) else v for v in value] or None
        if value is None:
            raw.pop(key, None)
        else:
            raw[key] = value.strip() if isinstance(value, str) else value
    project = parse_project(raw, source_dir=path.parent)
    path.write_text(
        json.dumps(raw, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return project


def set_login(
    project_file: str | Path, *, session: str, login_url: str | None, login_landing: str | None
) -> Project:
    """Point the project at a saved login and rewrite the file.

    A None `login_url` keeps the one already there.
    """
    path = Path(project_file)
    raw = _read_raw(path)
    raw["session"] = session
    if login_url is not None:
        raw["login_url"] = login_url
    raw.pop("login_landing", None)
    if login_landing is not None:
        raw["login_landing"] = login_landing
    return _write(path, raw)


def clear_login(project_file: str | Path) -> Project:
    """Drop the project's saved login; `login_url` stays for the next one."""
    path = Path(project_file)
    raw = _read_raw(path)
    raw.pop("session", None)
    raw.pop("login_landing", None)
    return _write(path, raw)


def _write(path: Path, raw: dict) -> Project:
    project = parse_project(raw, source_dir=path.parent)
    path.write_text(
        json.dumps(raw, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return project


def add_test_path(project_file: str | Path, test_path: str) -> Project:
    """Append `test_path` to the project's `tests` list and rewrite the file.

    `test_path` is stored as written, the same as every other path field.
    Duplicates are rejected by `parse_project`; the call is therefore
    idempotent only if the caller has already deduplicated.
    """
    path = Path(project_file)
    raw = _read_raw(path)
    test_path = test_path.strip()
    if not test_path:
        raise ProjectError("test path must be a non-empty string")
    existing = list(raw.get("tests") or [])
    if test_path not in existing:
        existing.append(test_path)
    raw["tests"] = existing
    project = parse_project(raw, source_dir=path.parent)
    path.write_text(
        json.dumps(raw, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    return project


def set_removed_pages(
    project_file: str | Path, *, remove: tuple[str, ...] = (), restore: tuple[str, ...] = ()
) -> Project:
    """Add page URLs to `removed_pages`, or take them out, and rewrite the file.

    URLs are stored as given, so callers normalize them first. An emptied
    list is dropped from the file.
    """
    path = Path(project_file)
    raw = _read_raw(path)
    current = [u for u in raw.get("removed_pages") or [] if isinstance(u, str)]
    gone = set(restore)
    kept = [u for u in current if u not in gone]
    for url in remove:
        if url not in kept and url not in gone:
            kept.append(url)
    if kept:
        raw["removed_pages"] = kept
    else:
        raw.pop("removed_pages", None)
    return _write(path, raw)


def set_start_pages(
    project_file: str | Path, *, add: tuple[str, ...] = (), drop: tuple[str, ...] = ()
) -> Project:
    """Add page URLs to `start_pages`, or take them out, and rewrite the file.

    URLs are stored as given, so callers normalize them first. An emptied
    list is dropped from the file.
    """
    path = Path(project_file)
    raw = _read_raw(path)
    current = [u for u in raw.get("start_pages") or [] if isinstance(u, str)]
    gone = set(drop)
    kept = [u for u in current if u not in gone]
    for url in add:
        if url not in kept and url not in gone:
            kept.append(url)
    if kept:
        raw["start_pages"] = kept
    else:
        raw.pop("start_pages", None)
    return _write(path, raw)


def set_scan_settings(project_file: str | Path, settings: ScanSettings) -> Project:
    """Save the limits a scan started with as `scan_settings` and rewrite the
    file, so the next scan that names no limits starts with them."""
    path = Path(project_file)
    raw = _read_raw(path)
    raw["scan_settings"] = settings.to_dict()
    return _write(path, raw)


def _read_raw(path: Path) -> dict:
    if not path.exists():
        raise ProjectError(f"project file not found: {path}")
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise ProjectError(f"project file is not valid JSON: {path}: {exc}") from exc
    if not isinstance(raw, dict):
        raise ProjectError("project must be a JSON object")
    return raw
