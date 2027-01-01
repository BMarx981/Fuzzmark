"""Build and execute approval plans against a `RunResult`.

The flow is two-phased so a caller can review what would change before any
files move:

1. `plan_approval` walks a run-result dict, applies the optional
   `capture_names` and `variants` filters, and returns an `ApprovalPlan`
   listing each capture that would become a new or updated baseline.
2. `apply_approval` copies the source captures to their baseline targets and
   returns the `ApprovalResult`. `dry_run=True` skips all I/O.

Viewport-tagged captures resolve to `<baselines_dir>/<viewport>/<name>.png`;
untagged captures resolve to the flat `<baselines_dir>/<name>.png` layout.

A variant's captures go under `@<test>/<variant>/` below that, so they never
replace the control's baselines; see `store`.
"""

from __future__ import annotations

import shutil
from pathlib import Path
from typing import Iterable, Optional

from ..driver.models import DEFAULT_VARIANT
from .models import (
    NEW,
    NO_CAPTURES,
    NOT_SELECTED,
    SOURCE_NOT_FOUND,
    UNKNOWN,
    UNKNOWN_VARIANT,
    UPDATED,
    ApprovalItem,
    ApprovalPlan,
    ApprovalResult,
    SkippedApproval,
)
from .replaced import ReplacedBaselines
from .store import baseline_path


def plan_approval(
    run_result: dict,
    baselines_dir: str | Path,
    *,
    capture_names: Iterable[str] | None = None,
    variants: Iterable[str] | None = None,
) -> ApprovalPlan:
    """Build an `ApprovalPlan` from a run-result dict.

    Args:
        run_result: A `RunResult.to_dict()` shape — `test_name` and `captures`.
        baselines_dir: Destination directory for approved baselines.
        capture_names: Optional whitelist; when supplied, only those captures
            are approved. Names not present in `captures` show up under
            `skipped` with reason `unknown`.
        variants: Optional whitelist of variant ids, `default` naming the
            control. When supplied, only captures those variants took are
            approved, and one the run does not have shows up under `skipped`
            with reason `unknown-variant`. When omitted, every variant counts.
    """
    base_dir = Path(baselines_dir)
    captures = run_result.get("captures", []) or []

    filter_set = set(capture_names) if capture_names is not None else None
    variant_filter = set(variants) if variants is not None else None
    seen_names: set[str] = set()
    seen_variants: set[str] = set()

    test_name = run_result.get("test_name", "") or ""
    plan = ApprovalPlan(
        test_name=test_name,
        baselines_dir=str(base_dir),
    )

    for capture in captures:
        name = capture.get("name")
        if not name:
            continue
        variant = capture.get("variant") or None
        variant_id = variant or DEFAULT_VARIANT
        seen_names.add(name)
        seen_variants.add(variant_id)

        def skip(reason: str) -> None:
            plan.skipped.append(
                SkippedApproval(capture_name=name, reason=reason, variant=variant)
            )

        if (filter_set is not None and name not in filter_set) or (
            variant_filter is not None and variant_id not in variant_filter
        ):
            skip(NOT_SELECTED)
            continue

        src = capture.get("screenshot_path")
        if not src:
            skip("missing-source")
            continue
        if not Path(src).is_file():
            skip(SOURCE_NOT_FOUND)
            continue

        viewport = capture.get("viewport") or None
        target = baseline_path(
            base_dir, name, viewport=viewport, variant=variant, test_name=test_name
        )
        action = UPDATED if target.is_file() else NEW
        plan.approvals.append(
            ApprovalItem(
                capture_name=name,
                source_path=str(src),
                target_path=str(target),
                action=action,
                variant=variant,
            )
        )

    if filter_set is not None:
        for unknown in sorted(filter_set - seen_names):
            plan.skipped.append(SkippedApproval(capture_name=unknown, reason=UNKNOWN))
    if variant_filter is not None:
        in_run = {v.get("id") for v in run_result.get("variants") or []} | {DEFAULT_VARIANT}
        for vid in sorted(variant_filter - seen_variants):
            reason = NO_CAPTURES if vid in in_run else UNKNOWN_VARIANT
            plan.skipped.append(SkippedApproval(capture_name="", reason=reason, variant=vid))

    return plan


def apply_approval(
    plan: ApprovalPlan, *, dry_run: bool = False, replaced: Optional[ReplacedBaselines] = None
) -> ApprovalResult:
    """Execute `plan`, copying captures to their baseline targets.

    `dry_run=True` returns the same `written` list without touching disk so a
    caller can preview the operation safely. With `replaced`, the baselines
    about to be replaced are kept there first, so the approval can be undone.
    """
    base_dir = Path(plan.baselines_dir)
    if not dry_run:
        base_dir.mkdir(parents=True, exist_ok=True)
        if replaced is not None and plan.approvals:
            replaced.keep(plan.approvals)

    written: list[ApprovalItem] = []
    for item in plan.approvals:
        target = Path(item.target_path)
        if not dry_run:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(item.source_path, target)
        written.append(item)

    return ApprovalResult(
        test_name=plan.test_name,
        baselines_dir=str(base_dir),
        written=written,
        skipped=list(plan.skipped),
        dry_run=dry_run,
    )
