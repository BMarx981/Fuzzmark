"""Write a captured login to disk.

A storage-state file holds live cookies, so it is a credential: the file is
readable by its owner only, and a project's login goes in a folder that git
ignores, since projects are meant to be committed.
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path

LOGIN_DIR = ".fuzzmark"


def write_session(path: str | Path, state: dict) -> Path:
    """Write `state` to `path` atomically with owner-only permissions."""
    out = Path(path)
    out.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=out.parent, prefix=f".{out.name}.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(state, f, indent=2, ensure_ascii=False)
            f.write("\n")
        os.replace(tmp, out)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise
    return out


def project_session_path(project_file: str | Path) -> str:
    """The project-relative path of the login saved for `project_file`."""
    return f"{LOGIN_DIR}/{Path(project_file).stem}-session.json"


def write_project_session(project_file: str | Path, state: dict) -> str:
    """Save `state` as the project's login; return its project-relative path."""
    rel = project_session_path(project_file)
    out = Path(project_file).parent / rel
    out.parent.mkdir(parents=True, exist_ok=True)
    ignore = out.parent / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")
    write_session(out, state)
    return rel


def delete_project_session(project_file: str | Path) -> None:
    """Delete the login `write_project_session` saved, if there is one."""
    (Path(project_file).parent / project_session_path(project_file)).unlink(missing_ok=True)
