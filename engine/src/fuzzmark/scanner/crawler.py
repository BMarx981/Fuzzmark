"""BFS crawl with bounds, robots, exclude rules, and a pluggable page fetcher.

Two layers:

- `bfs_crawl` is pure: it walks the frontier in breadth-first order using any
  callable that returns a `FetchResult`. Stub it in tests; no browser needed.
- `crawl` wires `bfs_crawl` to a Chromium-backed fetcher and fetches
  robots.txt up-front.
"""

from __future__ import annotations

import threading
import time
from collections import deque
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Collection, Optional, Sequence
from urllib.robotparser import RobotFileParser

from ..extractor.ctas import _EXTRACT_CTAS_JS, _to_cta
from ..extractor.fields import count_fields
from ..extractor.models import CTA
from ..jobs import JobCancelled
from .access import LOGIN_FORM_JS, LOGIN_REQUIRED, classify_access, is_login_url
from .exclude import DEFAULT_EXCLUDE_RULES, ExcludeRule, is_excluded
from .models import SOURCE_ADDED, SOURCE_SITEMAP, CrawlBounds, Page, SiteMap, SkippedUrl
from .normalize import absolutize, is_http_like, normalize_url, same_origin
from .pictures import save_picture
from .robots import fetch_robots, is_allowed
from .sitemap import Fetch, SitemapResult, http_fetch, read_sitemaps, url_pattern

SITEMAP_PER_PATTERN = 3
"""Sitemap pages visited per URL pattern (`/blog/*`), so one section can't spend the page budget."""

SCREENSHOT_TIMEOUT_MS = 5000
"""How long a page's picture may take before the scan goes on without it."""


EventCallback = Callable[[dict], None]


def _emit(on_event: Optional[EventCallback], event: dict) -> None:
    if on_event is not None:
        on_event(event)


def _check_cancel(cancel: Optional[threading.Event]) -> None:
    if cancel is not None and cancel.is_set():
        raise JobCancelled()


class StartPageError(RuntimeError):
    """The page a scan starts from didn't show the site, so there is nothing to scan."""


@dataclass
class FetchResult:
    """What a fetcher returns for one URL.

    `final_url` is where redirects ended, which relative links resolve against.
    `thumbnail` is the path of the picture the fetcher saved, when it took one.
    `status` is the HTTP status when it is an error, 400 or more.
    """

    title: str | None = None
    links: list[str] = field(default_factory=list)
    ctas: list[CTA] = field(default_factory=list)
    error: str | None = None
    final_url: str | None = None
    access: str | None = None
    field_count: int | None = None
    thumbnail: str | None = None
    status: int | None = None


FetchPage = Callable[[str], FetchResult]


def bfs_crawl(
    start_url: str,
    bounds: CrawlBounds,
    fetch_page: FetchPage,
    *,
    robots: RobotFileParser | None = None,
    exclude_rules: tuple[ExcludeRule, ...] = DEFAULT_EXCLUDE_RULES,
    sleep: Callable[[float], None] = time.sleep,
    on_event: Optional[EventCallback] = None,
    cancel: Optional[threading.Event] = None,
    landing_url: str | None = None,
    skip_urls: Collection[str] = (),
    on_progress: Optional[Callable[[SiteMap], None]] = None,
    start_pages: Collection[str] = (),
    only: Optional[Collection[str]] = None,
    sitemap_urls: Sequence[str] = (),
) -> SiteMap:
    """Walk `start_url` in BFS order subject to `bounds`.

    Returns a SiteMap with one Page per visited URL plus a SkippedUrl entry
    per URL the crawl reached but did not enter (with the reason).

    `on_event` (optional) receives `started`, `page_found`, and `page_skipped`
    events as the crawl progresses. `cancel` (optional) is polled before each
    frontier dequeue; setting it raises `JobCancelled`.

    `landing_url` (optional) is the page a login led to. It is a second start
    at depth 0, since a public home page often has no link to the account
    area, and the probe for an expired login. It is ignored on another origin
    when the crawl is bound to one.

    `skip_urls` are pages the user removed: each is skipped with reason
    `removed` and its links are not followed. A start page is still
    visited, since every other page is found from it. `on_progress` (optional)
    receives the site map after each page is added, so a caller can save
    what the crawl has found so far.

    `start_pages` are pages the user added to the project: each is visited
    at depth 0 after the start and the landing, with `source: "added"`,
    unless it is removed or on another origin. `only` (optional) visits
    just those pages, at depth 0, recording their links without following
    them: a one-page scan of a page the user just added.

    `sitemap_urls` are the pages the site's sitemaps list. When the link
    crawl runs out, those it did not reach are visited at depth 0 with
    `source: "sitemap"`, their links followed as usual, keeping only pages
    robots and the exclude rules allow and at most `SITEMAP_PER_PATTERN`
    per URL pattern; the rest are skipped with reason `sitemap-limit`.

    A start page that doesn't open raises `StartPageError` with the reason,
    before anything is reported or saved. So does one that leaves the scan
    with nowhere to go: it answers with an error, leads to another site, or
    is one robots.txt or an exclude rule keeps scans from, and no link,
    login landing, added page, or sitemap gives another page to visit.
    """
    start_norm = normalize_url(start_url)
    removed = {_normalized_or_none(u) for u in skip_urls} - {None}
    site = SiteMap(base_url=start_norm, bounds=bounds)
    added: list[str] = []
    for raw in start_pages:
        url = _prepare_child(raw, start_norm, start_norm, bounds)
        if url is not None and url not in added:
            added.append(url)

    frontier: deque[tuple[str, int, str | None, str | None]] = deque()
    seen: set[str] = set()
    landing = None
    follow = only is None
    if only is None:
        frontier.append((start_norm, 0, None, None))
        seen.add(start_norm)
        landing = _prepare_child(landing_url or "", start_norm, start_norm, bounds)
        if landing is not None and landing not in seen:
            seen.add(landing)
            frontier.append((landing, 0, None, None))
        for url in added:
            if url not in seen and url not in removed:
                seen.add(url)
                frontier.append((url, 0, None, SOURCE_ADDED))
    else:
        for raw in only:
            url = _prepare_child(raw, start_norm, start_norm, bounds)
            if url is not None and url not in seen:
                seen.add(url)
                frontier.append((url, 0, None, SOURCE_ADDED if url in added else None))
    visit_idx = 0

    _emit(
        on_event,
        {
            "event": "started",
            "base_url": start_norm,
            "max_depth": bounds.max_depth,
            "max_pages": bounds.max_pages,
        },
    )

    def only_the_start(url: str) -> bool:
        return follow and url == start_norm and not frontier and not sitemap_urls

    sitemap_queued = only is not None or not sitemap_urls
    while frontier or not sitemap_queued:
        _check_cancel(cancel)
        if not frontier:
            sitemap_queued = True
            _queue_sitemap(
                site, frontier, seen, sitemap_urls, start_norm, bounds,
                robots=robots, exclude_rules=exclude_rules, removed=removed, on_event=on_event,
            )
            continue
        url, depth, parent, source = frontier.popleft()

        if len(site.pages) >= bounds.max_pages:
            site.skipped.append(SkippedUrl(url=url, reason="max-pages", parent_url=parent))
            _emit(on_event, {"event": "page_skipped", "url": url, "reason": "max-pages"})
            continue

        if bounds.respect_robots and not is_allowed(robots, url, bounds.user_agent):
            if only_the_start(url):
                raise StartPageError(
                    f"the site's robots.txt asks scanners not to visit the start page {url}"
                )
            site.skipped.append(SkippedUrl(url=url, reason="robots", parent_url=parent))
            _emit(on_event, {"event": "page_skipped", "url": url, "reason": "robots"})
            continue

        if url in removed and depth > 0:
            site.skipped.append(SkippedUrl(url=url, reason="removed", parent_url=parent))
            _emit(on_event, {"event": "page_skipped", "url": url, "reason": "removed"})
            continue

        excluded_by = is_excluded(url, exclude_rules)
        if excluded_by is not None:
            if only_the_start(url):
                raise StartPageError(f"scans never visit a page like the start page {url} ({excluded_by})")
            site.skipped.append(
                SkippedUrl(url=url, reason=f"exclude:{excluded_by}", parent_url=parent)
            )
            _emit(
                on_event,
                {"event": "page_skipped", "url": url, "reason": f"exclude:{excluded_by}"},
            )
            continue

        if visit_idx > 0 and bounds.rate_limit_seconds > 0:
            sleep(bounds.rate_limit_seconds)
        visit_idx += 1

        result = fetch_page(url)
        if follow and url == start_norm and result.error is not None:
            reason = (result.error.strip().splitlines() or ["no reason given"])[0]
            raise StartPageError(f"the start page {url} did not open: {reason}")
        page = Page(
            url=url,
            depth=depth,
            parent_url=parent,
            title=result.title,
            ctas=list(result.ctas),
            error=result.error,
            access=result.access,
            field_count=result.field_count if result.access is None else None,
            source=source,
            thumbnail=result.thumbnail,
            status=result.status,
        )
        if url == landing and result.access == LOGIN_REQUIRED:
            site.login_expired = True

        if depth < bounds.max_depth and result.error is None:
            child_links: list[str] = []
            for raw in result.links:
                child = _prepare_child(
                    raw, result.final_url or url, start_norm, bounds
                )
                if child is None:
                    continue
                child_links.append(child)
                if child in seen or not follow:
                    continue
                seen.add(child)
                frontier.append((child, depth + 1, url, None))
            page.links = child_links

        if only_the_start(url) and result.access != LOGIN_REQUIRED:
            _check_start(url, result, bounds)

        site.pages.append(page)
        _emit(
            on_event,
            {
                "event": "page_found",
                "url": url,
                "depth": depth,
                "title": result.title,
                "error": result.error,
                "cta_count": len(result.ctas),
                "access": result.access,
                "parent_url": parent,
                "field_count": page.field_count,
                "link_count": len(page.links),
                **({"source": source} if source is not None else {}),
            },
        )
        if on_progress is not None:
            on_progress(site)

    return site


def _check_start(url: str, result: FetchResult, bounds: CrawlBounds) -> None:
    """Raise when the start page, all a scan can visit, isn't a page of the site."""
    if result.status is not None:
        raise StartPageError(
            f"the start page {url} answered {result.status} and has no link to go on with"
        )
    final = _normalized_or_none(result.final_url or url)
    if bounds.same_origin and final is not None and not same_origin(final, url):
        raise StartPageError(
            f"the start page {url} leads to {final.split('?', 1)[0]}, which is another site"
        )


def _queue_sitemap(
    site: SiteMap,
    frontier: deque,
    seen: set[str],
    sitemap_urls: Sequence[str],
    start_norm: str,
    bounds: CrawlBounds,
    *,
    robots: RobotFileParser | None,
    exclude_rules: tuple[ExcludeRule, ...],
    removed: set,
    on_event: Optional[EventCallback],
) -> None:
    per_pattern: dict[str, int] = {}
    for raw in sitemap_urls:
        url = _prepare_child(raw, start_norm, start_norm, bounds)
        if url is None or url in seen:
            continue
        seen.add(url)
        if url in removed or is_excluded(url, exclude_rules) is not None:
            continue
        if bounds.respect_robots and not is_allowed(robots, url, bounds.user_agent):
            continue
        pattern = url_pattern(url)
        if pattern is not None:
            if per_pattern.get(pattern, 0) >= SITEMAP_PER_PATTERN:
                site.skipped.append(SkippedUrl(url=url, reason="sitemap-limit"))
                _emit(on_event, {"event": "page_skipped", "url": url, "reason": "sitemap-limit"})
                continue
            per_pattern[pattern] = per_pattern.get(pattern, 0) + 1
        frontier.append((url, 0, None, SOURCE_SITEMAP))


def _normalized_or_none(url: str) -> str | None:
    try:
        return normalize_url(url)
    except ValueError:
        return None


def _prepare_child(
    href: str, parent_url: str, origin: str, bounds: CrawlBounds
) -> str | None:
    """Resolve, validate, and normalize a child href.

    Returns None when the href is unusable (non-HTTP scheme, foreign origin
    when `same_origin` is on, malformed URL).
    """
    if not href:
        return None
    try:
        absolute = absolutize(href, parent_url)
    except ValueError:
        return None
    if not is_http_like(absolute):
        return None
    try:
        normalized = normalize_url(absolute)
    except ValueError:
        return None
    if bounds.same_origin and not same_origin(normalized, origin):
        return None
    return normalized


_LINK_JS = r"""
() => {
  const out = [];
  document.querySelectorAll('a[href]').forEach((a) => {
    const href = a.getAttribute('href');
    if (!href) return;
    out.push(href);
  });
  return { title: document.title || null, links: out };
}
"""


def _browser_fetcher(
    timeout_ms: int,
    headless: bool,
    session: str | None = None,
    pictures: Path | None = None,
) -> FetchPage:
    """Build a Chromium-backed fetcher in its own Playwright context.

    Account areas are often client-rendered, so a fetch with a session also
    waits briefly for the network to go idle: links drawn late are found, and
    a script that sends an expired session to the login page is noticed.

    With `pictures`, a folder, each page but a login or a refusal has a
    picture of its first viewport saved there, taken after everything else
    is read. One that can't be taken or saved leaves the page without.
    """
    from playwright.sync_api import (
        Error as PlaywrightError,
        TimeoutError as PlaywrightTimeoutError,
        sync_playwright,
    )

    pw = sync_playwright().start()
    browser = pw.chromium.launch(headless=headless)
    context = browser.new_context(storage_state=session)

    def field_count(page) -> int | None:
        try:
            return count_fields(page)
        except PlaywrightError:
            return None

    def picture(page, url: str, access: str | None, login_form: bool) -> str | None:
        if pictures is None or access is not None or is_login_url(page.url):
            return None
        if login_form and is_login_url(url):
            return None
        try:
            shot = page.screenshot(animations="disabled", timeout=SCREENSHOT_TIMEOUT_MS)
            return save_picture(pictures, url, shot)
        except Exception:
            return None

    def fetch(url: str) -> FetchResult:
        page = context.new_page()
        try:
            response = page.goto(
                url, wait_until="domcontentloaded", timeout=timeout_ms
            )
            try:
                page.wait_for_load_state("load", timeout=3000)
                if session is not None:
                    page.wait_for_load_state("networkidle", timeout=2000)
            except PlaywrightTimeoutError:
                pass
            data = page.evaluate(_LINK_JS)
            raw_ctas = page.evaluate(_EXTRACT_CTAS_JS)
            login_form = bool(page.evaluate(LOGIN_FORM_JS))
            status = response.status if response is not None else None
            access = classify_access(
                url,
                page.url,
                status=status,
                login_form=login_form,
            )
            return FetchResult(
                title=data.get("title"),
                links=list(data.get("links") or []),
                ctas=[_to_cta(item) for item in (raw_ctas or [])],
                final_url=page.url,
                access=access,
                field_count=field_count(page),
                thumbnail=picture(page, url, access, login_form),
                status=status if status is not None and status >= 400 else None,
            )
        except Exception as exc:
            return FetchResult(error=str(exc))
        finally:
            page.close()

    def close() -> None:
        context.close()
        browser.close()
        pw.stop()

    fetch.close = close
    return fetch


def crawl(
    base_url: str,
    bounds: CrawlBounds | None = None,
    *,
    timeout_ms: int = 15000,
    headless: bool = True,
    robots: RobotFileParser | None = None,
    session: str | None = None,
    landing_url: str | None = None,
    on_event: Optional[EventCallback] = None,
    cancel: Optional[threading.Event] = None,
    skip_urls: Collection[str] = (),
    on_progress: Optional[Callable[[SiteMap], None]] = None,
    start_pages: Collection[str] = (),
    only: Optional[Collection[str]] = None,
    sitemap_fetch: Optional[Fetch] = None,
    pictures: Path | None = None,
) -> SiteMap:
    """Crawl `base_url` under `bounds` with a real Chromium browser.

    When `bounds.respect_robots` is on and no `robots` parser is supplied,
    robots.txt is fetched and parsed before the crawl begins. When `session`
    is a path to a Playwright storage_state file, the crawl runs authenticated
    and also starts from `landing_url`, the page that login led to.
    `on_event`, `cancel`, `skip_urls`, `on_progress`, `start_pages`, and
    `only` are forwarded to `bfs_crawl`. `on_progress` sees `logged_in`
    already set.

    With `bounds.use_sitemap`, a full scan first reads the sitemaps
    robots.txt names, or the usual addresses, with plain GETs
    (`sitemap_fetch` stands in for them in tests).

    With `pictures`, a folder beside the project file, the scan saves a
    small picture of each page there and names it in the page's `thumbnail`.
    Without it, none is taken.
    """
    bounds = bounds or CrawlBounds()
    if robots is None and bounds.respect_robots:
        robots = fetch_robots(base_url, bounds.user_agent)
    sitemap = SitemapResult()
    if bounds.use_sitemap and only is None:
        named_by = robots
        if robots is None and not bounds.respect_robots:
            named_by = fetch_robots(base_url, bounds.user_agent)
        named = _named_sitemaps(named_by)
        sitemap = read_sitemaps(base_url, named, sitemap_fetch or http_fetch(bounds.user_agent))

    fetcher = _browser_fetcher(
        timeout_ms=timeout_ms, headless=headless, session=session, pictures=pictures
    )
    logged_in = session is not None

    def progress(site: SiteMap) -> None:
        site.logged_in = logged_in
        site.sitemaps = list(sitemap.files)
        if on_progress is not None:
            on_progress(site)

    try:
        site = bfs_crawl(
            base_url,
            bounds,
            fetcher,
            robots=robots,
            on_event=on_event,
            cancel=cancel,
            landing_url=landing_url if session is not None else None,
            skip_urls=skip_urls,
            on_progress=progress,
            start_pages=start_pages,
            only=only,
            sitemap_urls=sitemap.urls,
        )
        site.logged_in = logged_in
        site.sitemaps = list(sitemap.files)
        return site
    finally:
        fetcher.close()


def _named_sitemaps(robots: RobotFileParser | None) -> list[str]:
    if robots is None:
        return []
    try:
        return list(robots.site_maps() or [])
    except Exception:
        return []
