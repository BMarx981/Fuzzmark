"""Tokened security payloads: the `{fzm}` placeholder and the token it becomes.

Spec §11, item 14, step 1. A security value may carry `PLACEHOLDER`; just
before the runner fills it, the placeholder becomes a token made from the
test name, the variant id (`default` for the control), and the field's
selector. The token is the same on every run, so a payload the site shows
back as text does not change the captures, and a token seen anywhere names
the test, variant, and field it came from.

Saved tests and `value_ref`s keep the placeholder; only the browser sees the
token. Browser-free: these are pure functions over strings.
"""

from __future__ import annotations

import hashlib
from typing import Optional

from .models import DEFAULT_VARIANT


PLACEHOLDER = "{fzm}"
TOKEN_PREFIX = "fzm"
TOKEN_HEX = 8


def has_placeholder(value: Optional[str]) -> bool:
    """True when `value` carries the payload placeholder."""
    return value is not None and PLACEHOLDER in value


def payload_token(test_name: str, variant: Optional[str], selector: str) -> str:
    """The token for one field of one variant: `fzm` and 8 hex characters.

    `variant` None means the control, and gives the same token as `default`.
    """
    key = "\0".join((test_name, variant or DEFAULT_VARIANT, selector))
    digest = hashlib.sha256(key.encode("utf-8")).hexdigest()
    return TOKEN_PREFIX + digest[:TOKEN_HEX]


def fill_value(value: Optional[str], token: str) -> str:
    """`value` as the browser fills it: every placeholder replaced by `token`."""
    return (value or "").replace(PLACEHOLDER, token)
