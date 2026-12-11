"""Long fuzz values, shortened for the agent.

Layout and boundary values run to hundreds or thousands of characters. The
MCP tools show such a value as a preview and a `value_ref`, and save_test puts
the full value back, so the agent never copies one by hand.
"""

from __future__ import annotations

import hashlib
from typing import Any

LONG_VALUE = 80
_PREVIEW = 40


def is_long(value: Any) -> bool:
    return isinstance(value, str) and len(value) > LONG_VALUE


def ref_for(value: str) -> str:
    """A stable reference: the same value always gets the same one."""
    return "v" + hashlib.sha256(value.encode("utf-8")).hexdigest()[:12]


def preview(value: str) -> str:
    return f"{value[:_PREVIEW]}… ({len(value):,} characters)"
