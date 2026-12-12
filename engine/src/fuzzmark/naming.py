"""Turn a test's name into a folder or file name. Pure."""

from __future__ import annotations


def safe_name(name: str) -> str:
    """`name` with every character a path can't hold replaced by `-`.

    Runs, reports, and variant baselines all use this, so one test has the
    same folder name everywhere.
    """
    cleaned = "".join(c if c.isalnum() or c in "-_." else "-" for c in name).strip("-")
    return cleaned or "test"
