"""Read a site's sitemaps for pages no link reaches (item 18, step 2).

Sitemap files are read with plain GETs, as robots.txt is: no browser and no
session cookies. Only files on the scan's origin are fetched, at most
`MAX_FILES` of `MAX_FILE_BYTES` each, sitemap indexes included; `<loc>`
entries are pulled out with a pattern rather than an XML parser, so no
entity in a file is ever expanded. Which of the URLs a scan visits is the
crawler's call.
"""

from __future__ import annotations

import html
import re
import zlib
from dataclasses import dataclass, field
from typing import Callable, Iterable, Optional
from urllib.parse import urlsplit, urlunsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener

from .normalize import normalize_url, same_origin

MAX_FILES = 10
MAX_FILE_BYTES = 5 * 1024 * 1024
MAX_URLS = 50_000
FALLBACK_PATHS = ("/sitemap.xml", "/wp-sitemap.xml")

_LOC = re.compile(r"<(?:[\w-]+:)?loc\b[^>]*>\s*(?:<!\[CDATA\[)?\s*([^<\]]*?)\s*(?:\]\]>)?\s*</(?:[\w-]+:)?loc>", re.I)
_INDEX = re.compile(r"<(?:[\w-]+:)?sitemapindex\b", re.I)
_URLSET = re.compile(r"<(?:[\w-]+:)?urlset\b", re.I)


@dataclass
class Fetched:
    """One GET: the status, where redirects ended, and up to the byte limit of the body."""

    status: int
    final_url: str
    body: bytes


Fetch = Callable[[str], Optional[Fetched]]


@dataclass
class SitemapResult:
    """The page URLs the sitemaps list, in file order, and the files read."""

    urls: list[str] = field(default_factory=list)
    files: list[str] = field(default_factory=list)


def read_sitemaps(base_url: str, named: Iterable[str], fetch: Fetch) -> SitemapResult:
    """Read the sitemaps robots.txt `named`, or else the usual addresses.

    Each named sitemap off `base_url`'s origin is ignored. With none left,
    `/sitemap.xml` is tried, then `/wp-sitemap.xml` if that was no sitemap.
    Indexes are followed breadth first until `MAX_FILES` files are read.
    Page URLs come back normalized, on the origin, each once.
    """
    result = SitemapResult()
    parts = urlsplit(base_url)
    if parts.scheme.lower() not in {"http", "https"}:
        return result
    queue = [u for u in (_on_origin(n, base_url) for n in named) if u]
    fallbacks = [] if queue else [
        urlunsplit((parts.scheme, parts.netloc, path, "", "")) for path in FALLBACK_PATHS
    ]
    tried: set[str] = set()
    seen_urls: set[str] = set()
    while (queue or fallbacks) and len(result.files) < MAX_FILES:
        from_fallback = not queue
        url = queue.pop(0) if queue else fallbacks.pop(0)
        if url in tried:
            continue
        tried.add(url)
        got = fetch(url)
        if got is None or got.status != 200 or not same_origin(got.final_url, base_url):
            continue
        text = _text(got.body)
        is_index = bool(_INDEX.search(text))
        if not is_index and not _URLSET.search(text):
            continue
        final = _on_origin(got.final_url, base_url) or url
        if final in result.files:
            continue
        tried.add(final)
        result.files.append(final)
        if from_fallback:
            fallbacks.clear()
        for raw in _LOC.findall(text):
            loc = _on_origin(html.unescape(raw), base_url)
            if loc is None:
                continue
            if is_index:
                if loc not in tried:
                    queue.append(loc)
            elif loc not in seen_urls and len(result.urls) < MAX_URLS:
                seen_urls.add(loc)
                result.urls.append(loc)
    return result


def http_fetch(user_agent: str, timeout: float = 10.0) -> Fetch:
    """A plain GET with no cookies, reading at most `MAX_FILE_BYTES`.

    A redirect to another origin is not followed.
    """
    opener = build_opener(_SameOriginRedirects())

    def fetch(url: str) -> Optional[Fetched]:
        try:
            req = Request(url, headers={"User-Agent": user_agent})
            with opener.open(req, timeout=timeout) as resp:
                return Fetched(resp.status, resp.geturl(), resp.read(MAX_FILE_BYTES))
        except Exception:
            return None

    return fetch


class _SameOriginRedirects(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not same_origin(newurl, req.full_url):
            return None
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def _text(body: bytes) -> str:
    if body[:2] == b"\x1f\x8b":
        try:
            body = zlib.decompressobj(16 + zlib.MAX_WBITS).decompress(body, MAX_FILE_BYTES)
        except zlib.error:
            return ""
    return body.decode("utf-8", errors="replace")


def _on_origin(url: str, base_url: str) -> Optional[str]:
    if not re.match(r"(?i)^https?://", url.strip()):
        return None
    try:
        normalized = normalize_url(url.strip())
    except ValueError:
        return None
    return normalized if same_origin(normalized, base_url) else None


def url_pattern(url: str) -> Optional[str]:
    """The group a sitemap page counts against: `http://site/blog/*` for
    `http://site/blog/post-a`, the page itself without its query for a URL
    with one, and None for a page at the root, which no cap holds back."""
    parts = urlsplit(url)
    path = parts.path.rstrip("/")
    if parts.query:
        return f"{parts.scheme}://{parts.netloc}{path or '/'}?*"
    parent = path.rsplit("/", 1)[0]
    if not parent:
        return None
    return f"{parts.scheme}://{parts.netloc}{parent}/*"
