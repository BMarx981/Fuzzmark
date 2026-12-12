"""On-disk layout helpers for the baseline store.

Spec section 5.8: baselines live in a version-controllable directory keyed by
capture name. Single-viewport tests stay flat as `<baselines_dir>/<name>.png`;
multi-viewport tests nest under the viewport name as
`<baselines_dir>/<viewport>/<name>.png` so a project can keep one shared
baseline tree across all its viewports.

A variant's captures share the control's names, so they nest one level further,
under `@<test>/<variant>/`. A viewport name cannot start with `@`, so these
folders never collide with a viewport's.
"""

from __future__ import annotations

from pathlib import Path
from typing import Optional

from ..driver.models import DEFAULT_VARIANT
from ..naming import safe_name


BASELINE_SUFFIX = ".png"


def _baseline_dir(
    baselines_dir: str | Path,
    viewport: Optional[str],
    variant: Optional[str],
    test_name: str,
) -> Path:
    base = Path(baselines_dir)
    if viewport:
        base = base / viewport
    if variant and variant != DEFAULT_VARIANT:
        base = base / f"@{safe_name(test_name)}" / variant
    return base


def baseline_path(
    baselines_dir: str | Path,
    capture_name: str,
    viewport: Optional[str] = None,
    *,
    variant: Optional[str] = None,
    test_name: str = "",
) -> Path:
    """Return the on-disk path that holds the baseline for `capture_name`.

    Nested under `<viewport>/` when supplied, flat otherwise. With `variant`,
    nested again under `@<test>/<variant>/`; the control (no variant, or
    `default`) keeps the key it has in a test without variants.
    """
    base = _baseline_dir(baselines_dir, viewport, variant, test_name)
    return base / f"{capture_name}{BASELINE_SUFFIX}"


def existing_baselines(
    baselines_dir: str | Path,
    viewport: Optional[str] = None,
    *,
    variant: Optional[str] = None,
    test_name: str = "",
) -> set[str]:
    """Return the set of capture names that already have a baseline on disk.

    Scoped to the `<viewport>/` subdir when supplied, the flat directory
    otherwise, and to one variant's folder when `variant` is given.
    """
    base = _baseline_dir(baselines_dir, viewport, variant, test_name)
    if not base.is_dir():
        return set()
    return {p.stem for p in base.iterdir() if p.is_file() and p.suffix == BASELINE_SUFFIX}
