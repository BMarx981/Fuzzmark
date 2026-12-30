"""Data models for the scanner: crawl bounds, discovered pages, site map."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Optional

from ..extractor.models import CTA

SOURCE_ADDED = "added"
"""A page's `source` when the user added it to the project's `start_pages`."""

SOURCE_SITEMAP = "sitemap"
"""A page's `source` when the scan found it only in the site's sitemap."""


@dataclass(frozen=True)
class CrawlBounds:
    """Trap-aware defaults per spec section 5.1."""

    max_depth: int = 3
    max_pages: int = 50
    same_origin: bool = True
    respect_robots: bool = True
    rate_limit_seconds: float = 0.0
    user_agent: str = "fuzzmark/0.1"
    use_sitemap: bool = True

    def to_dict(self) -> dict:
        return asdict(self)


@dataclass
class Page:
    """A page reached during the crawl.

    `access` is `login-required` when the URL led to a login instead of the
    page, `access-denied` when the server refused it, and None otherwise.
    `field_count` is None when the fields were not counted: the fetch failed,
    or what loaded was a login or a refusal rather than this page. `source`
    says how a page that no link led to was found (`added` or `sitemap`);
    it is None, and left out of the JSON, for a page reached by links.
    `thumbnail` is the path of the page's picture relative to the project
    file, left out of the JSON when it has none. `status` is the HTTP status
    of a page the server answered with an error (404, 500), and is left out
    for any other.
    """

    url: str
    depth: int
    parent_url: Optional[str]
    title: Optional[str] = None
    links: list[str] = field(default_factory=list)
    ctas: list[CTA] = field(default_factory=list)
    error: Optional[str] = None
    access: Optional[str] = None
    field_count: Optional[int] = None
    source: Optional[str] = None
    thumbnail: Optional[str] = None
    status: Optional[int] = None

    def to_dict(self) -> dict:
        out = asdict(self)
        for key in ("source", "thumbnail", "status"):
            if out[key] is None:
                del out[key]
        return out


@dataclass
class SkippedUrl:
    """A URL the crawl reached but did not visit, with the reason."""

    url: str
    reason: str
    parent_url: Optional[str] = None

    def to_dict(self) -> dict:
        return asdict(self)


@dataclass
class SiteMap:
    """Result of a single scan: visited pages and skipped URLs.

    `logged_in` records that a saved session was replayed. `login_expired` is
    set when the page the user landed on after logging in asked for a login
    again, so the rest of the scan saw only what an anonymous visitor sees.
    `sitemaps` lists the sitemap files the scan read, left out of the JSON
    when it read none.
    """

    base_url: str
    bounds: CrawlBounds
    pages: list[Page] = field(default_factory=list)
    skipped: list[SkippedUrl] = field(default_factory=list)
    logged_in: bool = False
    login_expired: bool = False
    sitemaps: list[str] = field(default_factory=list)

    def to_dict(self) -> dict:
        extra = {"sitemaps": list(self.sitemaps)} if self.sitemaps else {}
        return {
            "base_url": self.base_url,
            "bounds": self.bounds.to_dict(),
            "page_count": len(self.pages),
            "skipped_count": len(self.skipped),
            "logged_in": self.logged_in,
            "login_expired": self.login_expired,
            "pages": [p.to_dict() for p in self.pages],
            "skipped": [s.to_dict() for s in self.skipped],
            **extra,
        }
