"""Whether a typed page address may be used in a project.

Adding a page to the project and going to an address in a journey share this
check: the address must be http or https on the base URL's origin, and
neither a login page nor one the scanner never visits.
"""

from __future__ import annotations

import re
from typing import Optional
from urllib.parse import urlsplit

from .access import is_login_url
from .exclude import DEFAULT_EXCLUDE_RULES, is_excluded
from .normalize import normalize_url, same_origin


class AddressRefused(ValueError):
    """A typed address that can't be used, with the reason in plain words."""


def check_page_address(
    raw: str, *, base_url: str, login_url: Optional[str] = None, journey: bool = False
) -> str:
    """`raw` normalized, or `AddressRefused` saying why it can't be used.

    `login_url` is the project's own login page. `journey` words the refusal
    for a journey's step rather than for adding a page to the project.
    """
    raw = raw.strip()
    if not re.match(r"(?i)^https?://[^/\s]", raw):
        raise AddressRefused("Give the page's full address, starting with http:// or https://.")
    try:
        url = normalize_url(raw)
    except ValueError as exc:
        raise AddressRefused(f"That isn't a page address: {raw}") from exc
    if not same_origin(url, base_url):
        stay = "A journey stays on" if journey else "Add pages on"
        raise AddressRefused(f"That page is on another site. {stay} {_origin(base_url)}.")
    if is_login_url(url) or (login_url and _site_path(url) == _site_path(login_url)):
        sees = "journeys see" if journey else "the scan sees"
        raise AddressRefused(
            "That's a login page. Log in from the project screen instead, "
            f"and {sees} the pages behind it."
        )
    rule = is_excluded(url, DEFAULT_EXCLUDE_RULES)
    if rule is not None:
        raise AddressRefused(f"{never_visited(rule, journey=journey)}.")
    return url


def never_visited(rule: str, *, journey: bool = False) -> str:
    """Why the exclude rule named `rule` keeps a page out, without a full stop."""
    never = "Journeys never go to" if journey else "Scans never visit"
    about = next((r.description for r in DEFAULT_EXCLUDE_RULES if r.name == rule), None)
    if about is None:
        return f"{never} pages like this one: it matches an exclude rule"
    return f"{never} pages like this one: {about[:1].lower()}{about[1:]}"


def _site_path(url: str) -> str:
    try:
        url = normalize_url(url)
    except ValueError:
        pass
    parts = urlsplit(url)
    return f"{parts.netloc.lower()}{parts.path.rstrip('/')}"


def _origin(url: str) -> str:
    parts = urlsplit(url)
    return f"{parts.scheme}://{parts.netloc}"
