"""Remembered visual verdicts, so a project's captures are compared once.

A verdict is kept per capture file, with the size and modification time of
the capture and of the baseline it was compared with; a new run rewrites
the capture and an approval rewrites the baseline, and either change makes
the verdict stale. The cache lives in the project's `.fuzzmark/` folder,
which git ignores, one file per project file. Rendering a report fills it,
and `VerdictCache.verdict` fills the rest within a time budget.

Only verdicts made at the default threshold with the run's own masks are
kept: a report rendered with a different threshold or mask overrides says
nothing about the default.
"""

from __future__ import annotations

import json
import os
import time
from pathlib import Path
from typing import Callable, Optional

from .baselines import baseline_path
from .compare import DEFAULT_THRESHOLD, MaskRegion, compare_images
from .report import NO_BASELINE

PRIVATE_DIR = ".fuzzmark"
PASS = "pass"
UNCHECKED = "unchecked"

_VERSION = 1


def private_dir(project_file: str | Path) -> Path:
    """The project's `.fuzzmark/` folder, made with a `.gitignore` that ignores it all."""
    root = Path(project_file).parent / PRIVATE_DIR
    root.mkdir(parents=True, exist_ok=True)
    ignore = root / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n", encoding="utf-8")
    return root


def cache_path(project_file: str | Path) -> Path:
    """Where the verdicts of `project_file` are kept; nothing is created."""
    p = Path(project_file)
    return p.parent / PRIVATE_DIR / f"verdicts-{p.stem}.json"


def _stamp(path: Path) -> Optional[list[int]]:
    try:
        st = path.stat()
    except OSError:
        return None
    return [st.st_mtime_ns, st.st_size]


def _same_bytes(a: Path, b: Path) -> bool:
    """True when two files hold the same bytes, as an approved copy does."""
    try:
        if a.stat().st_size != b.stat().st_size:
            return False
        return a.read_bytes() == b.read_bytes()
    except OSError:
        return False


def capture_baseline(capture: dict, baselines_dir: Path, test_name: str) -> Path:
    """The baseline file a capture of a run is compared with."""
    return baseline_path(
        baselines_dir,
        capture["name"],
        viewport=capture.get("viewport") or None,
        variant=capture.get("variant") or None,
        test_name=test_name,
    )


def _masks(capture: dict) -> Optional[list[MaskRegion]]:
    raw = capture.get("masks")
    return [MaskRegion(**m) for m in raw] if raw else None


class VerdictCache:
    """The verdicts of one project's captures, read once and saved on `save`."""

    def __init__(
        self,
        project_file: str | Path,
        *,
        compare: Optional[Callable[..., object]] = None,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.project_file = Path(project_file)
        self._compare = compare
        self._clock = clock
        self._entries: dict[str, dict] = {}
        self._changed = False
        try:
            raw = json.loads(cache_path(project_file).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            raw = None
        if isinstance(raw, dict) and raw.get("version") == _VERSION:
            entries = raw.get("entries")
            if isinstance(entries, dict):
                self._entries = {k: v for k, v in entries.items() if isinstance(v, dict)}

    def _key(self, capture_file: Path, baseline_file: Path) -> Optional[dict]:
        cap, base = _stamp(capture_file), _stamp(baseline_file)
        if cap is None or base is None:
            return None
        return {"capture": cap, "baseline": [str(baseline_file), *base]}

    def known(self, capture_file: Path, baseline_file: Path) -> Optional[str]:
        """The remembered verdict, or None when there is none or it is stale."""
        key = self._key(capture_file, baseline_file)
        entry = self._entries.get(str(capture_file))
        if key is None or entry is None:
            return None
        if entry.get("capture") != key["capture"] or entry.get("baseline") != key["baseline"]:
            return None
        verdict = entry.get("verdict")
        return verdict if isinstance(verdict, str) else None

    def record(self, capture_file: Path, baseline_file: Path, verdict: str) -> None:
        """Remember `verdict` for a capture compared with an existing baseline."""
        key = self._key(capture_file, baseline_file)
        if key is None:
            return
        self._entries[str(capture_file)] = {**key, "verdict": verdict}
        self._changed = True

    def verdict(
        self,
        capture: dict,
        baselines_dir: Path,
        test_name: str,
        *,
        deadline: Optional[float] = None,
    ) -> Optional[str]:
        """The verdict of one run capture against its baseline.

        `no-baseline` when the baseline is missing; `pass` when the baseline
        is a byte-for-byte copy of the capture, as approving makes it; the
        remembered verdict when it is still current; else a comparison, if
        `deadline` (a `clock` reading) has not passed, or `unchecked`. None
        when the capture file is gone.
        """
        capture_file = Path(capture["screenshot_path"])
        if not capture_file.is_file():
            return None
        baseline_file = capture_baseline(capture, baselines_dir, test_name)
        if not baseline_file.is_file():
            return NO_BASELINE
        known = self.known(capture_file, baseline_file)
        if known is not None:
            return known
        if _same_bytes(capture_file, baseline_file):
            return PASS
        if deadline is not None and self._clock() >= deadline:
            return UNCHECKED
        result = (self._compare or compare_images)(
            baseline_file, capture_file, threshold=DEFAULT_THRESHOLD, masks=_masks(capture)
        )
        verdict = getattr(result, "verdict")
        self.record(capture_file, baseline_file, verdict)
        return verdict

    def save(self) -> None:
        """Write the cache when it changed, dropping captures that are gone."""
        if not self._changed:
            return
        entries = {k: v for k, v in self._entries.items() if Path(k).is_file()}
        out = private_dir(self.project_file) / cache_path(self.project_file).name
        tmp = out.with_name(f".{out.name}.{os.getpid()}.tmp")
        tmp.write_text(
            json.dumps({"version": _VERSION, "entries": entries}, indent=1) + "\n",
            encoding="utf-8",
        )
        os.replace(tmp, out)
        self._changed = False


def remember_report(
    project_file: str | Path,
    run_result: dict,
    entries: list[dict],
    baselines_dir: Optional[Path],
) -> None:
    """Keep the verdicts a rendered report found for a run's captures.

    `entries` are the report's entries in capture order. Entries without a
    baseline are skipped: whether one exists is checked afresh each time.
    """
    if baselines_dir is None:
        return
    captures = run_result.get("captures") or []
    if len(captures) != len(entries):
        return
    cache = VerdictCache(project_file)
    test_name = run_result.get("test_name") or ""
    for capture, entry in zip(captures, entries):
        verdict = entry.get("verdict")
        if not isinstance(verdict, str) or verdict == NO_BASELINE:
            continue
        if entry.get("name") != capture.get("name") or not capture.get("screenshot_path"):
            continue
        baseline_file = capture_baseline(capture, baselines_dir, test_name)
        cache.record(Path(capture["screenshot_path"]), baseline_file, verdict)
    cache.save()
