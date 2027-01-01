"""Where the run job keeps a test's pictures and its saved result.

Every run of a test writes its pictures to a folder of its own,
`runs/<test-stem>/run-<engine pid>-<job id>/`, and only a run that finishes
replaces `runs/<test-stem>/result.json`, which names the pictures it took.
So a run that is cancelled, fails, or is still going never changes the last
results, and a picture never changes under the path a result gave for it.

The pictures of the result that was replaced go when the new one is saved.
A cancelled or failed run's stay until the test's next run, since the app
still shows them, and what an engine that was killed left goes then too. A
folder another engine may still be writing to is left alone.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import threading
from pathlib import Path
from typing import Iterator

from ..next_up import RUN_RESULT_FILENAME
from .discovery import pid_alive

_RUN_FOLDER_RE = re.compile(r"run-(\d+)-[0-9a-f]+")

_lock = threading.Lock()
_active: set[str] = set()


def begin_run(run_dir: Path, job_id: str) -> Path:
    """Make the folder a run of the test writes to; `end_run` must follow."""
    with _lock:
        folder = run_dir / f"run-{os.getpid()}-{job_id}"
        folder.mkdir(parents=True)
        _active.add(folder.name)
        _remove_unused(run_dir)
        return folder


def end_run(folder: Path) -> None:
    """Say that nothing more is written to `folder`, however the run ended."""
    with _lock:
        _active.discard(folder.name)


def save_result(run_dir: Path, folder: Path, result: dict) -> Path:
    """Make `result`, whose pictures are in `folder`, the test's last one."""
    target = run_dir / RUN_RESULT_FILENAME
    text = json.dumps(result, indent=2, ensure_ascii=False) + "\n"
    with _lock:
        replaced = list(_named_pictures(target) or ())
        tmp = run_dir / f".{RUN_RESULT_FILENAME}.{folder.name}.tmp"
        try:
            tmp.write_text(text, encoding="utf-8")
            os.replace(tmp, target)
        except BaseException:
            tmp.unlink(missing_ok=True)
            raise
        _remove_loose(run_dir, replaced)
        _remove_unused(run_dir)
    return target


def _named_pictures(result_path: Path) -> list[Path] | None:
    """The pictures a saved result names; None when there is one that can't be read."""
    try:
        raw = json.loads(result_path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return []
    except (OSError, ValueError):
        return None
    return [Path(p).resolve() for p in _picture_paths(raw)]


def _picture_paths(value: object) -> Iterator[str]:
    if isinstance(value, dict):
        for key, item in value.items():
            if key in ("screenshot_path", "screenshot") and isinstance(item, str) and item:
                yield item
            else:
                yield from _picture_paths(item)
    elif isinstance(value, list):
        for item in value:
            yield from _picture_paths(item)


def _remove_unused(run_dir: Path) -> None:
    """Remove the run folders that nothing writes to and the last result doesn't name.

    With a last result that can't be read, which they are is unknown, so all stay.
    """
    named = _named_pictures(run_dir / RUN_RESULT_FILENAME)
    if named is None:
        return
    for folder in run_dir.iterdir():
        match = _RUN_FOLDER_RE.fullmatch(folder.name)
        if match is None or folder.name in _active or folder.is_symlink() or not folder.is_dir():
            continue
        pid = int(match.group(1))
        if pid != os.getpid() and pid_alive(pid):
            continue
        if any(p.is_relative_to(folder.resolve()) for p in named):
            continue
        shutil.rmtree(folder, ignore_errors=True)


def _remove_loose(run_dir: Path, pictures: list[Path]) -> None:
    """Remove a replaced result's pictures from before each run had a folder."""
    root = run_dir.resolve()
    for picture in pictures:
        if picture.suffix != ".png" or not picture.is_relative_to(root):
            continue
        if _RUN_FOLDER_RE.fullmatch(picture.relative_to(root).parts[0]):
            continue
        try:
            picture.unlink(missing_ok=True)
            if picture.parent != root:
                picture.parent.rmdir()
        except OSError:
            continue
