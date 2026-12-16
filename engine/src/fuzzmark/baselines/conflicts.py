"""Find tests in a project that would use the same baseline file (spec §11, item 13).

The flow as written keys its baseline by capture name and viewport only, and
every test in a project shares the project's baselines folder, so two tests
with a capture of the same name at the same viewport would read and write one
file. These helpers find that before it happens, so saving, running against
the project's baselines, and approving can refuse.

A key is a baseline path relative to the baselines folder, compared without
case because some disks ignore it. Browser-free: tests are parsed, never run.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Iterable, Optional

from ..driver.flow import load_test
from ..driver.models import CAPTURE, DEFAULT_VARIANT, Test
from ..project.models import Project
from .models import ApprovalPlan
from .store import baseline_path


MESSAGE_LIMIT = 3


@dataclass(frozen=True)
class BaselineKey:
    """One baseline file a test reads and writes."""

    path: str
    capture_name: str
    viewport: Optional[str] = None
    variant: Optional[str] = None

    @property
    def folded(self) -> str:
        return self.path.casefold()


@dataclass(frozen=True)
class BaselineConflict:
    """A baseline file this test shares with another test in the project."""

    key: BaselineKey
    other_name: str
    other_path: str

    def to_dict(self) -> dict:
        out: dict = {
            "baseline": self.key.path,
            "capture_name": self.key.capture_name,
            "other_test": self.other_name,
            "other_path": self.other_path,
        }
        if self.key.viewport:
            out["viewport"] = self.key.viewport
        if self.key.variant:
            out["variant"] = self.key.variant
        return out


def _key(name: str, viewport: Optional[str], variant: Optional[str], test_name: str) -> BaselineKey:
    variant = None if variant in (None, "", DEFAULT_VARIANT) else variant
    path = baseline_path("", name, viewport, variant=variant, test_name=test_name)
    return BaselineKey(
        path=path.as_posix(), capture_name=name, viewport=viewport or None, variant=variant
    )


def baseline_keys(test: Test) -> list[BaselineKey]:
    """Every baseline key `test` uses: each capture at each viewport, for each variant.

    A test without viewports runs once untagged, so its captures stay flat.
    """
    names = [s.name for s in test.flow if s.kind == CAPTURE and s.name]
    viewports: list[Optional[str]] = [v.name for v in test.viewports] or [None]
    variants: list[Optional[str]] = [None, *(v.id for v in test.variants)]
    return [
        _key(name, vp, variant, test.name)
        for variant in variants
        for vp in viewports
        for name in names
    ]


def run_result_keys(run_result: dict) -> list[BaselineKey]:
    """The baseline keys of the captures in a run-result dict."""
    test_name = run_result.get("test_name", "") or ""
    out = []
    for capture in run_result.get("captures") or []:
        name = capture.get("name")
        if name:
            out.append(_key(name, capture.get("viewport"), capture.get("variant"), test_name))
    return out


def other_project_tests(
    project: Project,
    *,
    exclude_path: str | Path | None = None,
    exclude_name: Optional[str] = None,
) -> list[tuple[str, Test]]:
    """The project's tests as `(relative path, test)`, less the one in question.

    A test is left out when its file is `exclude_path`, or, failing a path,
    when its name is `exclude_name`. A file that does not load is passed over.
    """
    excluded = Path(exclude_path).resolve() if exclude_path is not None else None
    out = []
    for rel, resolved in zip(project.tests, project.tests_resolved):
        if excluded is not None and resolved.resolve() == excluded:
            continue
        try:
            test = load_test(resolved)
        except (ValueError, OSError):
            continue
        if excluded is None and exclude_name is not None and test.name == exclude_name:
            continue
        out.append((rel, test))
    return out


def find_conflicts(
    keys: Iterable[BaselineKey], others: Iterable[tuple[str, Test]]
) -> list[BaselineConflict]:
    """Each of `keys` that another test also uses, once per other test."""
    wanted: dict[str, BaselineKey] = {}
    for key in keys:
        wanted.setdefault(key.folded, key)
    out = []
    for rel, other in others:
        seen: set[str] = set()
        for theirs in baseline_keys(other):
            mine = wanted.get(theirs.folded)
            if mine is not None and theirs.folded not in seen:
                seen.add(theirs.folded)
                out.append(BaselineConflict(key=mine, other_name=other.name, other_path=rel))
    return out


def conflict_message(test_name: str, conflicts: list[BaselineConflict]) -> str:
    """One message naming each shared capture, its viewport, and the other test."""
    lines = []
    for c in conflicts[:MESSAGE_LIMIT]:
        where = f"capture {c.key.capture_name!r}"
        if c.key.viewport:
            where += f" at viewport {c.key.viewport!r}"
        if c.key.variant:
            where += f" in variant {c.key.variant!r}"
        lines.append(f"{where} is also in test {c.other_name!r} ({c.other_path})")
    more = len(conflicts) - MESSAGE_LIMIT
    if more > 0:
        lines.append(f"and {more} more")
    return (
        f"test {test_name!r} would share baselines with another test in this project: "
        + "; ".join(lines)
        + ". Rename the capture in one of the tests so each has its own baseline."
    )


def approval_keys(run_result: dict, plan: ApprovalPlan) -> list[BaselineKey]:
    """The keys of the captures `plan` would write, out of `run_result`'s."""
    base = Path(plan.baselines_dir)
    targets = {a.target_path for a in plan.approvals}
    return [k for k in run_result_keys(run_result) if str(base / k.path) in targets]
