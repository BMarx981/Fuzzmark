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
    VendorRule("marketo", "Marketo", ("marketo.com", "mktoweb.com", "mktoresp.com")),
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
