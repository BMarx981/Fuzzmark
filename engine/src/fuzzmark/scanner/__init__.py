"""Crawl a target within bounds and produce a selectable site map."""

from .access import ACCESS_DENIED, LOGIN_FORM_JS, LOGIN_REQUIRED, classify_access, is_login_url
from .crawler import FetchResult, StartPageError, bfs_crawl, crawl
from .exclude import DEFAULT_EXCLUDE_RULES, ExcludeRule, is_excluded
from .models import SOURCE_ADDED, SOURCE_SITEMAP, CrawlBounds, Page, SiteMap, SkippedUrl
from .normalize import is_http_like, normalize_url, same_origin
from .pictures import PICTURES_DIR, delete_pictures
from .robots import fetch_robots, is_allowed

__all__ = [
    "crawl",
    "bfs_crawl",
    "CrawlBounds",
    "Page",
    "SiteMap",
    "SkippedUrl",
    "SOURCE_ADDED",
    "SOURCE_SITEMAP",
    "FetchResult",
    "StartPageError",
    "PICTURES_DIR",
    "delete_pictures",
    "ExcludeRule",
    "DEFAULT_EXCLUDE_RULES",
    "is_excluded",
    "ACCESS_DENIED",
    "LOGIN_FORM_JS",
    "LOGIN_REQUIRED",
    "classify_access",
    "is_login_url",
    "normalize_url",
    "same_origin",
    "is_http_like",
    "fetch_robots",
    "is_allowed",
]
