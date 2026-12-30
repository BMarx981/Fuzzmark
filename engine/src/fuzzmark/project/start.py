"""Start a project from a typed URL, and summarize projects for a list.

Spec §11, item 17, step 7. "Start" on the projects screen turns what the
user typed into a base URL, opens the project that already tests that site
when there is one, and otherwise makes a project named after the host in
`<root>/<host>`, with `-2`, `-3`, and so on when the folder is taken. The
environment is left to the host table, as for any project without the
setting.

Browser-free: files and URL strings only.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Optional
from urllib.parse import urlsplit, urlunsplit

from ..scanner.normalize import normalize_url
from ..scanner.pictures import page_picture
from .environment import LOCAL, classify_url
from .init import init_project
from .load import ProjectError, load_project
from .models import Project
from .update import DEFAULT_BASELINES_DIR, set_baselines_path

PROJECT_FILE = "project.json"

_DEFAULT_PORTS = {"http": 80, "https": 443}


def default_root() -> Path:
    """Where projects started from a URL live: `~/Fuzzmark`."""
    return Path.home() / "Fuzzmark"


def normalize_start_url(text: str) -> str:
    """The base URL for what the user typed.

    An address without a scheme gets `http://` when the host table calls its
    host local, since local sites often have no certificate, and `https://`
    otherwise. The host is lowercased, an empty path becomes `/`, and a
    fragment is dropped. Raises `ProjectError` for anything but an http or
    https address with a host.
    """
    raw = (text or "").strip()
    if not raw:
        raise ProjectError("type the address of the site to test")
    if "://" not in raw:
        host_part = re.split(r"[/?#]", raw, maxsplit=1)[0]
        local = classify_url(f"http://{host_part}/").environment == LOCAL
        raw = ("http://" if local else "https://") + raw
    try:
        parts = urlsplit(raw)
        port = parts.port
    except ValueError as exc:
        raise ProjectError(f"not a web address: {text.strip()}") from exc
    scheme = parts.scheme.lower()
    if scheme not in _DEFAULT_PORTS:
        raise ProjectError(
            "Start takes an http:// or https:// address; "
            "use More options for any other"
        )
    host = (parts.hostname or "").lower()
    if not host or " " in host:
        raise ProjectError(f"not a web address: {text.strip()}")
    netloc = f"[{host}]" if ":" in host else host
    if port is not None and port != _DEFAULT_PORTS[scheme]:
        netloc = f"{netloc}:{port}"
    if parts.username or parts.password:
        raise ProjectError("leave the user name and password out of the address")
    return urlunsplit((scheme, netloc, parts.path or "/", parts.query, ""))


def project_name(url: str) -> str:
    """The host, with its port when it has one: `localhost:8000`."""
    parts = urlsplit(url)
    host = (parts.hostname or "").lower()
    port = parts.port
    if port is not None and port != _DEFAULT_PORTS.get(parts.scheme.lower()):
        return f"{host}:{port}"
    return host or "site"


def folder_name(url: str) -> str:
    """A folder name for the host: `localhost-8000`, `fuzzmark-drupal.ddev.site`."""
    name = project_name(url).replace(":", "-")
    name = re.sub(r"[^a-z0-9.-]+", "-", name).strip("-.")
    return name or "site"


def same_site(a: str, b: str) -> bool:
    """Whether two base URLs name the same site.

    The host, port, and path decide; the scheme, a default port, letter case
    in the host, and a trailing slash do not.
    """
    key = _site_key(a)
    return key is not None and key == _site_key(b)


def _site_key(url: str) -> Optional[tuple[str, Optional[int], str]]:
    try:
        parts = urlsplit(url.strip())
        port = parts.port
    except ValueError:
        return None
    host = (parts.hostname or "").lower()
    if not host:
        return None
    if port == _DEFAULT_PORTS.get(parts.scheme.lower()):
        port = None
    return host, port, parts.path.rstrip("/")


def free_project_dir(root: Path, name: str) -> Path:
    """`root/name`, or the first of `root/name-2`, `root/name-3`, ... not taken."""
    candidate = root / name
    n = 2
    while candidate.exists():
        candidate = root / f"{name}-{n}"
        n += 1
    return candidate


def _own_folders(root: Path, name: str) -> list[Path]:
    """Project files in `root/name` and `root/name-<n>`, in folder order."""
    if not root.is_dir():
        return []
    pattern = re.compile(rf"^{re.escape(name)}(-\d+)?$")
    folders = sorted(
        (p for p in root.iterdir() if p.is_dir() and pattern.match(p.name)),
        key=lambda p: (len(p.name), p.name),
    )
    return [p / PROJECT_FILE for p in folders]


def find_project_for(url: str, candidates: Iterable[str | Path]) -> Optional[tuple[Path, Project]]:
    """The first candidate project file whose base URL is the same site as `url`.

    A candidate that is missing or does not load is passed over.
    """
    seen: set[Path] = set()
    for candidate in candidates:
        path = Path(candidate).expanduser()
        try:
            key = path.resolve()
        except OSError:
            continue
        if key in seen or not path.is_file():
            continue
        seen.add(key)
        try:
            project = load_project(path)
        except (ProjectError, OSError):
            continue
        if same_site(project.base_url, url):
            return path, project
    return None


@dataclass(frozen=True)
class StartResult:
    path: Path
    project: Project
    created: bool


def start_project(
    text: str,
    *,
    root: Optional[Path] = None,
    recent: Iterable[str | Path] = (),
) -> StartResult:
    """Open or make the project for the site at `text`.

    `recent` lists the project files the user opened lately; they are
    searched first, then the folders under `root` named after the host. A
    match opens as it is. Otherwise a project named after the host is
    written to the first free folder, with its baselines in `baselines/`
    beside it, so its captures can be approved.
    """
    url = normalize_start_url(text)
    root = Path(root) if root is not None else default_root()
    name = folder_name(url)
    found = find_project_for(url, [*recent, *_own_folders(root, name)])
    if found is not None:
        path, project = found
        return StartResult(path.resolve(), project, created=False)
    folder = free_project_dir(root, name)
    path = folder / PROJECT_FILE
    init_project(path, name=project_name(url), base_url=url)
    project = set_baselines_path(path, DEFAULT_BASELINES_DIR)
    return StartResult(path.resolve(), project, created=True)


def summarize_project(path: str | Path) -> dict:
    """A recent-projects row: name, base URL, environment, test count, when
    its saved scan was written (`scanned_at`, left out without one), and the
    `picture` a scan took of its home page, when there is one.

    A file that is gone gives `missing: true`; one that does not load gives
    its `error`.
    """
    p = Path(path).expanduser()
    out: dict = {"path": str(path)}
    if not p.is_file():
        out["missing"] = True
        return out
    try:
        project = load_project(p)
    except (ProjectError, OSError) as exc:
        out["error"] = str(exc)
        return out
    out.update(
        name=project.name,
        base_url=project.base_url,
        environment=project.environment_resolved.environment,
        tests=len(project.tests),
    )
    scanned_at = saved_scan_at(project)
    if scanned_at is not None:
        out["scanned_at"] = scanned_at
    picture = _home_picture(p.parent, project.base_url)
    if picture is not None:
        out["picture"] = picture
    return out


def saved_scan_at(project: Project) -> Optional[float]:
    """When the saved scan was written, in seconds since the epoch.

    None without one, and for the empty file a first scan leaves when it
    fails or is stopped before it finds a page.
    """
    path = project.scan_resolved
    if path is None:
        return None
    try:
        site_map = json.loads(path.read_text(encoding="utf-8"))
        written = path.stat().st_mtime
    except (OSError, ValueError):
        return None
    if isinstance(site_map, dict) and site_map.get("incomplete") and not site_map.get("pages"):
        return None
    return written


def _home_picture(folder: Path, base_url: str) -> Optional[dict]:
    try:
        return page_picture(folder, normalize_url(base_url))
    except ValueError:
        return None
