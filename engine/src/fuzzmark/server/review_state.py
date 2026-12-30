"""What the user is reviewing in the desktop app, and recent baseline approvals.

The app's report screen pushes its view whenever it changes: the test whose
report is open, the captures and variants selected for approval, and the
verdict filter.
It pushes `open: false` when the screen closes. The approve route records
every approval with the client that made it (`app` or `agent`). The agent
bridge reads both back, so Claude can see what the user is looking at and
what was approved without asking.

Everything is in memory and per engine; it is gone when the engine stops.
"""

from __future__ import annotations

import threading
import time
from pathlib import Path
from typing import Any, Iterable, Optional

from ..driver.models import DEFAULT_VARIANT


MAX_NAMES = 500
MAX_APPROVALS = 50


class ReviewStateError(ValueError):
    """A pushed review state is malformed."""


_lock = threading.Lock()
_views: dict[str, dict] = {}
_approvals: dict[str, list[dict]] = {}


def project_key(path: str) -> str:
    return str(Path(path).expanduser().resolve())


def update_view(project: str, payload: dict) -> dict:
    """Replace the app's review view for `project` and return the stored copy."""
    is_open = payload.get("open", True)
    if not isinstance(is_open, bool):
        raise ReviewStateError("'open' must be a boolean")
    key = project_key(project)
    now = time.time()
    with _lock:
        previous = _views.get(key) or {}
        if is_open:
            view = {
                "open": True,
                "screen": _opt_str(payload, "screen") or "report",
                "test": _opt_str(payload, "test"),
                "test_name": _opt_str(payload, "test_name"),
                "selected": _names(payload, "selected"),
                "verdict_filter": _names(payload, "verdict_filter"),
                "updated_at": now,
            }
            variants = _names(payload, "selected_variants")
            if variants:
                view["selected_variants"] = variants
        else:
            view = {**previous, "open": False, "updated_at": now}
            view.setdefault("screen", _opt_str(payload, "screen") or "report")
        _views[key] = view
        return dict(view)


def record_approval(
    project: str,
    *,
    test_name: Optional[str],
    captures: list[str],
    origin: str,
    variants: Iterable[str] = (),
    undone: bool = False,
) -> None:
    """Remember that `captures` of `test_name` were approved by `origin`.

    With `undone`, that the user took back their approval instead.

    `variants` names the variant each capture came from, `default` for the
    control. They are recorded, each name once, only when a variant's capture
    was among them.
    """
    if not captures:
        return
    key = project_key(project)
    entry = {
        "test_name": test_name,
        "captures": list(captures),
        "origin": origin,
        "at": time.time(),
    }
    if undone:
        entry["undone"] = True
    ids = list(dict.fromkeys(variants))
    if any(v != DEFAULT_VARIANT for v in ids):
        entry["captures"] = list(dict.fromkeys(captures))
        entry["variants"] = ids
    with _lock:
        history = _approvals.setdefault(key, [])
        history.append(entry)
        del history[:-MAX_APPROVALS]


def read(project: Optional[str] = None) -> dict:
    """Return the app's view and approvals (newest first) for one or every project."""
    with _lock:
        keys = [project_key(project)] if project else sorted(set(_views) | set(_approvals))
        projects = []
        for key in keys:
            projects.append(
                {
                    "project": key,
                    "view": dict(_views[key]) if key in _views else None,
                    "approvals": [dict(a) for a in reversed(_approvals.get(key, []))],
                }
            )
    return {"projects": projects}


def clear() -> None:
    """Forget every view and approval."""
    with _lock:
        _views.clear()
        _approvals.clear()


def _opt_str(payload: dict, key: str) -> Optional[str]:
    value = payload.get(key)
    if value is None:
        return None
    if not isinstance(value, str):
        raise ReviewStateError(f"'{key}' must be a string")
    return value.strip() or None


def _names(payload: dict, key: str) -> list[str]:
    value: Any = payload.get(key)
    if value is None:
        return []
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise ReviewStateError(f"'{key}' must be a list of strings")
    if len(value) > MAX_NAMES:
        raise ReviewStateError(f"'{key}' has more than {MAX_NAMES} entries")
    return list(value)
