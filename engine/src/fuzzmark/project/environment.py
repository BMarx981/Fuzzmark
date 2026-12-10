"""Classify a target URL as a `local`, `staging`, or `production` environment.

Spec §11, item 10, step 1. A curated host table, maintained like the crawl
exclude list in `scanner/exclude.py`: each rule is named and described, and
the first rule that matches decides. Any host no rule matches is
`production`, so fuzzing is blocked until the user marks the target
otherwise. A project's own `environment` setting overrides the table, but
only for the host of the project's `base_url`; every other host a test
visits is judged by the table alone.

Adding a staging rule unblocks fuzzing on every host it matches, so a rule
must be narrow and backed by the hosting provider's documented naming.

Browser-free: pure functions over URL strings.
"""

from __future__ import annotations

import ipaddress
import re
from dataclasses import dataclass
from typing import Optional, Pattern
from urllib.parse import urlsplit


LOCAL = "local"
STAGING = "staging"
PRODUCTION = "production"

ENVIRONMENTS = (LOCAL, STAGING, PRODUCTION)

SOURCE_PROJECT = "project"
SOURCE_DEFAULT = "default"
SOURCE_NO_HOST = "no-host"


@dataclass(frozen=True)
class HostRule:
    """A named rule that assigns an environment to matching URLs."""

    name: str
    description: str
    environment: str
    host_pattern: Optional[Pattern[str]] = None
    scheme: Optional[str] = None
    loopback_ip: bool = False

    def matches(self, scheme: str, host: str) -> bool:
        if self.scheme is not None:
            return scheme == self.scheme
        if not host:
            return False
        if self.loopback_ip:
            try:
                return ipaddress.ip_address(host).is_loopback
            except ValueError:
                return False
        return self.host_pattern is not None and bool(self.host_pattern.search(host))


DEFAULT_HOST_RULES: tuple[HostRule, ...] = (
    HostRule(
        name="file",
        description="file:// pages on this machine",
        environment=LOCAL,
        scheme="file",
    ),
    HostRule(
        name="localhost",
        description="localhost and *.localhost",
        environment=LOCAL,
        host_pattern=re.compile(r"(^|\.)localhost$"),
    ),
    HostRule(
        name="loopback-ip",
        description="Loopback addresses (127.0.0.0/8, ::1)",
        environment=LOCAL,
        loopback_ip=True,
    ),
    HostRule(
        name="ddev",
        description="DDEV local sites (*.ddev.site)",
        environment=LOCAL,
        host_pattern=re.compile(r"\.ddev\.site$"),
    ),
    HostRule(
        name="dot-test",
        description="The reserved .test top-level domain",
        environment=LOCAL,
        host_pattern=re.compile(r"\.test$"),
    ),
    HostRule(
        name="dot-local",
        description="The .local top-level domain (mDNS and local dev)",
        environment=LOCAL,
        host_pattern=re.compile(r"\.local$"),
    ),
    HostRule(
        name="staging-subdomain",
        description="A leftmost staging., stage., or dev. label under a registered domain",
        environment=STAGING,
        host_pattern=re.compile(r"^(staging|stage|dev)\.[^.]+\.[^.]+"),
    ),
    HostRule(
        name="pantheon-dev-test",
        description="Pantheon dev- and test- environments (live- stays production)",
        environment=STAGING,
        host_pattern=re.compile(r"^(dev|test)-[a-z0-9-]+\.pantheonsite\.io$"),
    ),
    HostRule(
        name="flywheel-staging",
        description="Flywheel staging sites (*.flywheelstaging.com)",
        environment=STAGING,
        host_pattern=re.compile(r"\.flywheelstaging\.com$"),
    ),
)


@dataclass(frozen=True)
class HostEnvironment:
    """The environment a URL belongs to, and why.

    `source` is `project` (the project file sets it), `rule:<name>` (a host
    table rule matched), `default` (no rule matched), or `no-host` (the URL
    has no host to judge, which is treated as production).
    """

    environment: str
    host: str
    source: str

    @property
    def rule(self) -> Optional[str]:
        return self.source[len("rule:"):] if self.source.startswith("rule:") else None

    def to_dict(self) -> dict:
        return {"environment": self.environment, "host": self.host, "source": self.source}


def host_key(url: str) -> tuple[str, str]:
    """Return `(scheme, host)` for `url`, lowercased, port and trailing dot dropped."""
    parts = urlsplit(url.strip())
    scheme = (parts.scheme or "").lower()
    host = (parts.hostname or "").rstrip(".")
    return scheme, host


def display_host(url: str) -> str:
    """A short name for the host in messages: the hostname, or `file://`."""
    scheme, host = host_key(url)
    if scheme == "file":
        return "file://"
    return host or url.strip() or "(no URL)"


def classify_url(
    url: str, rules: tuple[HostRule, ...] = DEFAULT_HOST_RULES
) -> HostEnvironment:
    """Classify `url` by the host table alone."""
    scheme, host = host_key(url)
    shown = display_host(url)
    for rule in rules:
        if rule.matches(scheme, host):
            return HostEnvironment(rule.environment, shown, f"rule:{rule.name}")
    if not host:
        return HostEnvironment(PRODUCTION, shown, SOURCE_NO_HOST)
    return HostEnvironment(PRODUCTION, shown, SOURCE_DEFAULT)


def same_host(a: str, b: str) -> bool:
    """True when `a` and `b` name the same host (file:// URLs all match each other)."""
    sa, ha = host_key(a)
    sb, hb = host_key(b)
    if sa == "file" or sb == "file":
        return sa == sb
    return bool(ha) and ha == hb


def resolve_environment(
    url: str,
    *,
    base_url: Optional[str] = None,
    environment: Optional[str] = None,
    rules: tuple[HostRule, ...] = DEFAULT_HOST_RULES,
) -> HostEnvironment:
    """Classify `url`, letting a project's `environment` decide for its own host.

    `base_url` and `environment` come from the project. The setting applies
    only when `url` is on the same host as `base_url`.
    """
    if environment is not None and base_url is not None and same_host(url, base_url):
        return HostEnvironment(environment, display_host(url), SOURCE_PROJECT)
    return classify_url(url, rules)
