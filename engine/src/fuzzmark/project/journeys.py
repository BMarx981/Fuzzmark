"""Journey ideas: journeys a saved scan suggests, found without a browser.

Two kinds, at most `MAX_IDEAS` in all:

- A list page links to at least `MIN_LIST_ITEMS` pages that share a URL
  pattern below the site's root, such as `/blog/*`. Its idea walks there from
  where the scan started, then clicks the list's first item. When several
  pages list the same pattern, the one with the most such links is used.
- A form page has fields. Its idea walks there and ends with "Test this
  form" (`then: "test-form"`). Pages that share a URL pattern share one
  idea, so a comment form on every post gives one, and so do pages that
  differ only in their query, such as a post and its `?replytocom=1`. Login
  pages are left out, since logins come from the project's saved login.

Each idea's `name` is unique among the ideas: a name already taken gets
`-2`, `-3`, and so on.

The way there follows the scan's parent links from the page back to where
the scan started, and each click uses the selector the scan recorded for a
link on the page before. When a link on the way is not among the page's
calls to action, the journey starts below it instead. Pages the scan could
not see (an error, a login, a refusal) get no idea.

Every click names the link itself, a list item included, so its captures
stay comparable from run to run; the builder offers the item's position
(`list`) instead.

Page titles lose the site name they all end with (`scanner.titles`), so
`Home › Blog › Post A` carries no " | Site" on each part.

Each step comes with what the builder shows: `target`, the link's text;
`list` and `item_selector`, the link's list position and its own selector
when it has a position; and `url`, the page the step leads to. Every step
leads to a new page, so the builder captures each.
"""

from __future__ import annotations

import re
from typing import Iterable, Optional
from urllib.parse import urlsplit

from ..scanner.access import is_login_url
from ..scanner.normalize import absolutize, normalize_url, same_origin
from ..scanner.titles import page_title_suffix, short_title

MAX_IDEAS = 5
MAX_LIST_IDEAS = 3
MIN_LIST_ITEMS = 3

IDEA_LIST = "list"
IDEA_FORM = "form"
THEN_TEST_FORM = "test-form"

_LABEL_MAX = 40


def journey_ideas(site_map: dict, *, limit: int = MAX_IDEAS) -> list[dict]:
    """Up to `limit` ideas from a saved scan: list pages first, then forms."""
    suffix = page_title_suffix(site_map)
    pages = [
        {**p, "title": short_title(p.get("title"), suffix)}
        for p in site_map.get("pages") or ()
        if isinstance(p, dict) and p.get("url")
    ]
    by_key = {_key(p["url"]): p for p in pages}
    home = _key(site_map.get("base_url")) or None
    lists = _list_ideas(pages, by_key, home)
    forms = _form_ideas(pages, by_key, home)
    picked = lists[:MAX_LIST_IDEAS] + forms + lists[MAX_LIST_IDEAS:]
    return _unique_names(picked[:limit])


def _unique_names(ideas: list[dict]) -> list[dict]:
    taken: set[str] = set()
    for idea in ideas:
        base = idea["name"]
        name, n = base, 2
        while name in taken:
            name, n = f"{base}-{n}", n + 1
        idea["name"] = name
        taken.add(name)
    return ideas


def _list_ideas(pages: list[dict], by_key: dict[str, dict], home: Optional[str]) -> list[dict]:
    best: dict[str, tuple[tuple, dict, list[dict]]] = {}
    for page in pages:
        if not _seen(page):
            continue
        groups: dict[str, dict[str, dict]] = {}
        own = _key(page["url"])
        for cta in _links(page):
            url = _resolve(cta["href"], page["url"])
            if url is None or _key(url) == own:
                continue
            pattern = _pattern(url)
            if pattern is not None:
                groups.setdefault(pattern, {}).setdefault(_key(url), cta)
        for pattern, items in groups.items():
            if len(items) < MIN_LIST_ITEMS:
                continue
            ctas = list(items.values())
            rank = (len(ctas), sum(1 for c in ctas if c.get("list")), -(page.get("depth") or 0))
            if pattern not in best or rank > best[pattern][0]:
                best[pattern] = (rank, page, ctas)

    ideas = []
    for _rank, page, ctas in sorted(best.values(), key=lambda b: ((b[1].get("depth") or 0), -b[0][0])):
        route = _route(page, by_key)
        first = next((c for c in ctas if (c.get("list") or {}).get("index") == 1), ctas[0])
        click = _click(first, _resolve(first["href"], page["url"]) or page["url"])
        steps = [*route, click]
        ideas.append(
            {
                "kind": IDEA_LIST,
                "title": _title(steps, by_key, home),
                "name": f"{_slug(page['url'])}-journey",
                "page": page["url"],
                "steps": steps,
            }
        )
    return ideas


def _form_ideas(pages: list[dict], by_key: dict[str, dict], home: Optional[str]) -> list[dict]:
    chosen: dict[str, dict] = {}
    for page in pages:
        if not _seen(page) or not page.get("field_count") or is_login_url(page["url"]):
            continue
        group = _pattern(page["url"]) or _without_query(page["url"])
        held = chosen.get(group)
        if held is None or (page.get("depth") or 0) < (held.get("depth") or 0):
            chosen[group] = page

    ideas = []
    for page in sorted(chosen.values(), key=lambda p: p.get("depth") or 0):
        steps = _route(page, by_key)
        ideas.append(
            {
                "kind": IDEA_FORM,
                "title": f"{_title(steps, by_key, home)} › test the form",
                "name": f"{_slug(page['url'])}-form-journey",
                "page": page["url"],
                "steps": steps,
                "then": THEN_TEST_FORM,
            }
        )
    return ideas


def _route(page: dict, by_key: dict[str, dict]) -> list[dict]:
    """The steps from where the scan started to `page`: a visit, then one click per page."""
    chain = [page]
    seen = {_key(page["url"])}
    while True:
        parent_url = chain[-1].get("parent_url")
        parent = by_key.get(_key(parent_url)) if parent_url else None
        if parent is None or _key(parent["url"]) in seen:
            break
        seen.add(_key(parent["url"]))
        chain.append(parent)
    chain.reverse()

    clicks: list[dict] = []
    i = len(chain) - 1
    while i > 0:
        cta = _link_to(chain[i - 1], chain[i]["url"])
        if cta is None:
            break
        clicks.append(_click(cta, chain[i]["url"]))
        i -= 1
    start = chain[i]
    visit = {"step": {"kind": "visit", "url": start["url"]}, "target": None, "url": start["url"]}
    return [visit, *reversed(clicks)]


def _link_to(page: dict, url: str) -> Optional[dict]:
    """The first link on `page` that leads to `url`, as the scan recorded it."""
    want = _key(url)
    for cta in _links(page):
        target = _resolve(cta["href"], page["url"])
        if target is not None and (_key(target) == want or _loose(target) == _loose(url)):
            return cta
    return None


def _click(cta: dict, url: str) -> dict:
    listed = cta.get("list") if isinstance(cta.get("list"), dict) else None
    out = {
        "step": {"kind": "interact", "selector": cta["selector"], "action": "click"},
        "target": _label(cta.get("label")),
        "url": url,
    }
    if listed:
        out["list"] = dict(listed)
        out["item_selector"] = cta["selector"]
    return out


def _title(steps: list[dict], by_key: dict[str, dict], home: Optional[str]) -> str:
    """`Home › Blog › Post A`: where the journey starts, then each link's text.

    Only the scan's base URL is "Home". Other starts with no parent (the
    page a login led to, a page the user added or the sitemap listed) are
    named by their title, since the journey starts there. A scan with no
    base URL calls every start with no parent and no source "Home".
    """
    start = steps[0]["url"]
    page = by_key.get(_key(start)) or {}
    is_home = _key(start) == home if home else not page.get("parent_url") and not page.get("source")
    if is_home:
        first = "Home"
    else:
        first = _label(page.get("title")) or _path(start)
    names = [first]
    for s in steps[1:]:
        target = by_key.get(_key(s["url"])) or {}
        names.append(s.get("target") or _label(target.get("title")) or _path(s["url"]))
    return " › ".join(names)


def _links(page: dict) -> Iterable[dict]:
    for cta in page.get("ctas") or ():
        if (
            isinstance(cta, dict)
            and cta.get("kind") == "link"
            and cta.get("href")
            and cta.get("selector")
            and not cta.get("disabled")
        ):
            yield cta


def _seen(page: dict) -> bool:
    """Whether the scan saw the page itself, not an error, a login, or a refusal."""
    return not page.get("error") and not page.get("access")


def _resolve(href: str, base: str) -> Optional[str]:
    try:
        url = normalize_url(absolutize(href, base))
    except ValueError:
        return None
    if not url.startswith(("http://", "https://", "file://")) or not same_origin(url, base):
        return None
    return url


def _pattern(url: str) -> Optional[str]:
    """`http://site/blog/*` for `http://site/blog/post-a`; None for a page at the root or with a query."""
    parts = urlsplit(url)
    if parts.query:
        return None
    path = parts.path.rstrip("/")
    parent = path.rsplit("/", 1)[0]
    if not parent:
        return None
    return f"{parts.scheme}://{parts.netloc}{parent}/*"


def _key(url: Optional[str]) -> str:
    if not url:
        return ""
    try:
        return normalize_url(url)
    except ValueError:
        return url


def _without_query(url: str) -> str:
    parts = urlsplit(_key(url))
    return f"{parts.scheme}://{parts.netloc}{parts.path or '/'}"


def _loose(url: str) -> str:
    return _key(url).rstrip("/")


def _path(url: str) -> str:
    parts = urlsplit(url)
    return parts.path or "/"


def _slug(url: str) -> str:
    segments = [s for s in urlsplit(url).path.split("/") if s]
    if not segments:
        return "home"
    slug = re.sub(r"[^a-z0-9]+", "-", segments[-1].lower()).strip("-")
    return slug or "page"


def _label(text: Optional[str]) -> Optional[str]:
    if not text:
        return None
    text = " ".join(str(text).split())
    return text if len(text) <= _LABEL_MAX else text[: _LABEL_MAX - 1] + "…"
