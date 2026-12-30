"""The baselines an approval replaced, so the approval can be taken back.

Each baseline file keeps the one it had before its latest approval, or the
fact that it had none. Taking an approval back puts that one back, or removes
a baseline the approval made, once. A baseline changed since by anything
else, such as a `git checkout`, is left alone: what is on disk is then not
what the approval wrote.

They live in a folder of their own, outside the baselines directory, which is
often under version control. Pure file I/O, no browser.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import threading
from pathlib import Path
from typing import Iterable

from .models import ApprovalItem

RESTORED = "restored"
REMOVED = "removed"

NOTHING_KEPT = "nothing-kept"
CHANGED_SINCE = "changed-since"

_MANIFEST = "replaced.json"
_lock = threading.Lock()


def _digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class ReplacedBaselines:
    """What the latest approval of each baseline replaced, kept in `folder`."""

    def __init__(self, folder: str | Path) -> None:
        self.folder = Path(folder)

    def _load(self) -> dict[str, dict]:
        try:
            raw = json.loads((self.folder / _MANIFEST).read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return {}
        return raw if isinstance(raw, dict) else {}

    def _store(self, kept: dict[str, dict]) -> None:
        path = self.folder / _MANIFEST
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(kept, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        os.replace(tmp, path)

    def _copy_of(self, key: str) -> Path:
        return self.folder / f"{hashlib.sha256(key.encode('utf-8')).hexdigest()[:24]}.png"

    def keep(self, items: Iterable[ApprovalItem]) -> None:
        """Keep what `items` are about to replace. Call it before they are written."""
        with _lock:
            self.folder.mkdir(parents=True, exist_ok=True)
            kept = self._load()
            for item in items:
                target = Path(item.target_path)
                key = str(target.resolve())
                copy = self._copy_of(key)
                had = target.is_file()
                if had:
                    shutil.copyfile(target, copy)
                else:
                    copy.unlink(missing_ok=True)
                kept[key] = {"had": had, "approved": _digest(Path(item.source_path))}
            self._store(kept)

    def undo(self, targets: Iterable[str | Path]) -> tuple[list[dict], list[dict]]:
        """Take back the latest approval of each of `targets`.

        Answers what was done, as `{target_path, action}`, and what was left
        alone, as `{target_path, reason}`. Only a baseline an approval here
        wrote is ever touched.
        """
        done: list[dict] = []
        skipped: list[dict] = []
        with _lock:
            kept = self._load()
            for raw in dict.fromkeys(str(t) for t in targets):
                target = Path(raw)
                key = str(target.resolve())
                entry = kept.get(key)
                copy = self._copy_of(key)
                if entry is None or (entry.get("had") and not copy.is_file()):
                    skipped.append({"target_path": raw, "reason": NOTHING_KEPT})
                    continue
                if not target.is_file() or _digest(target) != entry.get("approved"):
                    skipped.append({"target_path": raw, "reason": CHANGED_SINCE})
                    continue
                if entry.get("had"):
                    shutil.copyfile(copy, target)
                    copy.unlink()
                    done.append({"target_path": raw, "action": RESTORED})
                else:
                    target.unlink()
                    done.append({"target_path": raw, "action": REMOVED})
                del kept[key]
            if done:
                self._store(kept)
        return done, skipped
