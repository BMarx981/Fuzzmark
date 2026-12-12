"""Known third-party form endpoints, blocked during runs unless allowed.

An embedded vendor form (HubSpot, Marketo, Pardot, and similar) posts to the
vendor, and usually to the same production portal from every copy of the
site, so the environment guard's host rules cannot protect it: a test on a
staging or local site would still create real leads. The driver blocks
requests that would send data to these vendors on every environment, unless
the run passes `--allow-vendor-submit`.

A rule matches a vendor's domains (the domain itself and its subdomains).
Requests that only read, GET, HEAD, and OPTIONS, are let through, since
embedded forms load their scripts and definitions that way; anything else is
a submission. A rule with `path` matches only those paths, and then counts
every method, for vendors that also take submissions by GET.

A project can name sandbox portals in `vendor_sandboxes`: URL patterns, written
`host/path?query` without the scheme, that let matching requests through.
A leading `*.` in the host matches its subdomains; `*` elsewhere matches any
run of characters, `/` included. A pattern without `?` matches any query.
Most vendors take every account's submissions on the same hosts, so a
pattern must pin an account in its path or query; only a host that belongs
to one account (a Marketo Munchkin host, a Mailchimp account host) may stand
alone.

Browser-free: the driver hands this module methods and URLs.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Optional, Pattern
from urllib.parse import urlsplit


READ_METHODS = frozenset({"GET", "HEAD", "OPTIONS"})


@dataclass(frozen=True)
class VendorRule:
    name: str
    vendor: str
    domains: tuple[str, ...]
    path: Optional[Pattern[str]] = None
    account_host: Optional[Pattern[str]] = None

    def covers(self, host: str) -> bool:
        return any(host == d or host.endswith("." + d) for d in self.domains)

    def blocks(self, method: str, host: str, path: str) -> bool:
        if not self.covers(host):
            return False
        if self.path is not None:
            return bool(self.path.search(path))
        return method.upper() not in READ_METHODS


DEFAULT_VENDOR_RULES: tuple[VendorRule, ...] = (
    VendorRule("hubspot", "HubSpot", ("hsforms.com", "hubspot.com", "hubapi.com")),
    VendorRule(
        "marketo",
        "Marketo",
        ("marketo.com", "mktoweb.com", "mktoresp.com"),
        account_host=re.compile(r"^\d{3}-[a-z]{3}-\d{3}\.(mktoweb|mktoresp)\.com$"),
    ),
    VendorRule("pardot", "Pardot", ("pardot.com",)),
    VendorRule(
        "salesforce-web-to-lead",
        "Salesforce Web-to-Lead",
        ("salesforce.com",),
        path=re.compile(r"/servlet/servlet\.WebTo(Lead|Case)", re.IGNORECASE),
    ),
    VendorRule(
        "mailchimp",
        "Mailchimp",
        ("list-manage.com",),
        path=re.compile(r"^/subscribe/post"),
        account_host=re.compile(r"^[a-z0-9-]+\.us\d+\.list-manage\.com$"),
    ),
    VendorRule(
        "google-forms",
        "Google Forms",
        ("docs.google.com",),
        path=re.compile(r"^/forms/.*/formResponse"),
    ),
    VendorRule("typeform", "Typeform", ("typeform.com",)),
    VendorRule("jotform", "Jotform", ("jotform.com",)),
    VendorRule("formspree", "Formspree", ("formspree.io",)),
    VendorRule("klaviyo", "Klaviyo", ("klaviyo.com", "kmail-lists.com")),
    VendorRule(
        "zoho",
        "Zoho",
        (
            "zoho.com",
            "zoho.eu",
            "zoho.in",
            "zoho.com.au",
            "zohopublic.com",
            "zohopublic.eu",
            "zohopublic.in",
        ),
    ),
    VendorRule("formstack", "Formstack", ("formstack.com",)),
)


def match_vendor(
    method: str, url: str, rules: tuple[VendorRule, ...] = DEFAULT_VENDOR_RULES
) -> Optional[VendorRule]:
    """The rule that blocks a `method` request to `url`, if any."""
    parts = urlsplit(url)
    if parts.scheme not in ("http", "https"):
        return None
    host = (parts.hostname or "").lower()
    for rule in rules:
        if rule.blocks(method, host, parts.path or "/"):
            return rule
    return None


def vendor_url_pattern(rules: tuple[VendorRule, ...] = DEFAULT_VENDOR_RULES) -> Pattern[str]:
    """A URL regex covering every vendor domain, so other requests skip the check."""
    domains = sorted({d for r in rules for d in r.domains}, key=len, reverse=True)
    alternatives = "|".join(re.escape(d) for d in domains)
    return re.compile(rf"^https?://([^/?#@]*\.)?({alternatives})(:\d+)?([/?#]|$)", re.IGNORECASE)


class SandboxError(ValueError):
    """A `vendor_sandboxes` entry that cannot be used. `str(exc)` says why."""


@dataclass(frozen=True)
class SandboxPattern:
    """A parsed `vendor_sandboxes` entry; `text` is the entry as written."""

    text: str
    host: str
    rest: Optional[Pattern[str]]
    with_query: bool
    vendor: str

    def matches(self, url: str) -> bool:
        parts = urlsplit(url)
        if parts.scheme not in ("http", "https"):
            return False
        host = (parts.hostname or "").lower()
        if self.host.startswith("*."):
            if not host.endswith(self.host[1:]):
                return False
        elif host != self.host:
            return False
        if self.rest is None:
            return True
        target = (parts.path or "/") + ("?" + parts.query if self.with_query else "")
        return bool(self.rest.fullmatch(target))


_HOST_RE = re.compile(r"^(\*\.)?([a-z0-9-]+\.)+[a-z0-9-]+$")
_PIN_STRIP = str.maketrans("", "", "/*?&=")


def _glob(text: str) -> Pattern[str]:
    return re.compile(".*".join(re.escape(piece) for piece in text.split("*")), re.DOTALL)


def parse_sandbox(
    text: object, rules: tuple[VendorRule, ...] = DEFAULT_VENDOR_RULES
) -> SandboxPattern:
    """Validate one `vendor_sandboxes` entry against the vendor table."""
    if not isinstance(text, str) or not text.strip():
        raise SandboxError("must be a non-empty string")
    raw = text.strip()
    if "://" in raw:
        raise SandboxError(f"{raw!r}: leave out the scheme, as in forms.hsforms.com/submissions/*/12345678/*")
    cut = min((i for i in (raw.find("/"), raw.find("?")) if i >= 0), default=len(raw))
    host, rest = raw[:cut].lower(), raw[cut:]
    if rest.startswith("?"):
        rest = "/*" + rest
    if not _HOST_RE.match(host):
        raise SandboxError(
            f"{raw!r}: the host must be a domain name, optionally starting with '*.', with no port"
        )
    base = host[2:] if host.startswith("*.") else host
    rule = next((r for r in rules if r.covers(base)), None)
    if rule is None:
        raise SandboxError(
            f"{raw!r}: {base} is not a known form vendor's host, so requests to it are never blocked"
        )
    pinned = bool(rest.translate(_PIN_STRIP))
    own_host = (
        not host.startswith("*.")
        and rule.account_host is not None
        and bool(rule.account_host.match(host))
    )
    if not pinned and not own_host:
        raise SandboxError(
            f"{raw!r} would let every {rule.vendor} account through; add the part of the "
            "path or query that names your sandbox, such as its portal or form id"
        )
    with_query = "?" in rest
    return SandboxPattern(
        text=raw,
        host=host,
        rest=_glob(rest) if rest else None,
        with_query=with_query,
        vendor=rule.vendor,
    )
