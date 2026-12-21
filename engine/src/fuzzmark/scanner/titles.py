"""Page titles without the site name they all end with (item 19).

CMS themes end every title with the site's name: "Contact | Fuzzmark
Drupal", "Hello world! – fuzzmark-wp". Shown in a page tree or a journey
title, the shared part repeats on every line and pushes the page's own name
out of view. The suffix is found from a scan's titles when they are shown, so
a scan saved before this needs no re-scan; the saved scan keeps the full
titles.
"""

from __future__ import annotations

from collections import Counter
from typing import Iterable, Optional

SEPARATORS = (" | ", " – ", " — ", " - ", " · ", " :: ", " » ")
"""What themes put between a page's name and the site's."""


def title_suffix(titles: Iterable[Optional[str]]) -> Optional[str]:
    """The separator and site name most of `titles` end with, or None.

    A suffix counts when at least 2 titles, and more than half of those that
    have one, end with it after one of `SEPARATORS`.
    """
    named = [t.strip() for t in titles if isinstance(t, str) and t.strip()]
    counts: Counter[str] = Counter()
    for title in named:
        found = set()
        for sep in SEPARATORS:
            at = title.rfind(sep)
            if at > 0 and title[at + len(sep):].strip():
                found.add(title[at:])
        counts.update(found)
    if not counts:
        return None
    suffix, n = max(counts.items(), key=lambda item: (item[1], len(item[0])))
    if n >= 2 and n * 2 > len(named):
        return suffix
    return None


def short_title(title: Optional[str], suffix: Optional[str]) -> Optional[str]:
    """`title` without `suffix`; a title that is only the suffix, or isn't
    a string, comes back as it was."""
    if not suffix or not isinstance(title, str):
        return title
    stripped = title.strip()
    if stripped.endswith(suffix):
        rest = stripped[: -len(suffix)].strip()
        if rest:
            return rest
    return title


def page_title_suffix(site_map: dict) -> Optional[str]:
    """The suffix a saved scan's page titles share."""
    pages = site_map.get("pages") if isinstance(site_map, dict) else None
    if not isinstance(pages, list):
        return None
    return title_suffix(p.get("title") for p in pages if isinstance(p, dict))
