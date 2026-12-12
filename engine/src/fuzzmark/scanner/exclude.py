"""Starter exclude list and matcher.

Spec section 5.1: skip session-destroying links (logout), destructive admin
actions, faceted-filter query params, and pagination beyond a small N. The
goal is non-destructive defaults — the user can disable any rule.

Rules match on the path, on the presence of query keys, or on the value of a
query key. CMS sites put the action in the query string rather than the path
(WordPress `wp-login.php?action=logout`, `post.php?action=trash`), and protect
state-changing GET links with a per-request token (`_wpnonce`, Drupal's
`token`), so a path-only matcher lets them through.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Pattern
from urllib.parse import parse_qsl, urlsplit


@dataclass(frozen=True)
class ExcludeRule:
    """A named rule that matches against a parsed URL."""

    name: str
    description: str
    path_pattern: Pattern[str] | None = None
    query_keys: frozenset[str] = frozenset()
    query_values: tuple[tuple[str, Pattern[str]], ...] = ()
    pagination_param: str | None = None
    pagination_path_pattern: Pattern[str] | None = None
    pagination_limit: int = 3

    def matches(self, url: str) -> bool:
        parts = urlsplit(url)
        path = parts.path or "/"
        if self.path_pattern is not None and self.path_pattern.search(path):
            return True
        if self.pagination_path_pattern is not None:
            m = self.pagination_path_pattern.search(path)
            if m is not None and int(m.group(1)) > self.pagination_limit:
                return True
        if self.query_keys or self.query_values or self.pagination_param:
            pairs = parse_qsl(parts.query, keep_blank_values=True)
            keys = {k for k, _ in pairs}
            if not self.query_keys.isdisjoint(keys):
                return True
            for key, pattern in self.query_values:
                if any(k == key and pattern.search(v) for k, v in pairs):
                    return True
            if self.pagination_param:
                for k, v in pairs:
                    if k != self.pagination_param:
                        continue
                    try:
                        if int(v) > self.pagination_limit:
                            return True
                    except ValueError:
                        continue
        return False


_LOGOUT_WORDS = r"(?:log|sign)[-_]?(?:out|off)"
_LOGOUT_VALUE = re.compile(rf"(?i)^{_LOGOUT_WORDS}$")

_DESTRUCTIVE_QUERY_ACTION = re.compile(
    r"(?i)^(trash|untrash|delete|delete[-_]\w+|remove|destroy|"
    r"activate|deactivate|activate-selected|deactivate-selected|"
    r"spam|unspam|\w+comment)$"
)

# Conservative starter set. Patterns are case-insensitive on path.
DEFAULT_EXCLUDE_RULES: tuple[ExcludeRule, ...] = (
    ExcludeRule(
        name="logout",
        description="Session-destroying links",
        path_pattern=re.compile(
            r"(?i)[/_.-](?:(?:log|sign)[-_]?out(?![a-z])|(?:log|sign)[-_]?off(?=$|[/.]))"
        ),
        query_keys=frozenset({"logout", "signout"}),
        query_values=tuple(
            (key, _LOGOUT_VALUE)
            for key in ("action", "do", "mode", "op", "task", "page", "view")
        ),
    ),
    ExcludeRule(
        name="admin-destructive",
        description="Destructive admin actions (delete/edit/clone/remove)",
        path_pattern=re.compile(
            r"(?i)(/admin/.*?/(delete|remove|clone|edit)\b"
            r"|/(delete|remove|destroy)(/|$))"
        ),
        query_values=(
            ("action", _DESTRUCTIVE_QUERY_ACTION),
            ("action2", _DESTRUCTIVE_QUERY_ACTION),
        ),
    ),
    ExcludeRule(
        name="token-links",
        description="GET links carrying a CSRF token, which act on visit (WordPress _wpnonce, Drupal token)",
        query_keys=frozenset({"_wpnonce", "token"}),
    ),
    ExcludeRule(
        name="cron",
        description="Links that run scheduled jobs (Drupal /cron/<key>, cron.php, wp-cron.php)",
        path_pattern=re.compile(r"(?i)(/cron/[A-Za-z0-9_-]{20,}/?$|/(wp-)?cron\.php$)"),
    ),
    ExcludeRule(
        name="cms-admin-traps",
        description="WordPress plugin and theme directory browsing, code editors, and theme "
        "previews: endless pages, and previews that write to the database",
        path_pattern=re.compile(
            r"(?i)/wp-admin/(plugin-install|theme-install|plugin-editor|theme-editor)\.php$"
        ),
        query_keys=frozenset({"wp_theme_preview"}),
    ),
    ExcludeRule(
        name="faceted-filters",
        description="Faceted-search and sort permutations",
        query_keys=frozenset(
            {"sort", "order", "facet", "filter", "f", "tags", "category_filter"}
        ),
    ),
    ExcludeRule(
        name="pagination",
        description="Pagination beyond a small N",
        pagination_param="page",
        pagination_path_pattern=re.compile(r"(?i)/page/(\d+)/?$"),
        pagination_limit=3,
    ),
)


def is_excluded(url: str, rules: tuple[ExcludeRule, ...] = DEFAULT_EXCLUDE_RULES) -> str | None:
    """Return the matching rule name, or None if no rule matches."""
    for rule in rules:
        if rule.matches(url):
            return rule.name
    return None
