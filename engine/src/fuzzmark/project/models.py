"""Data models for a Fuzzmark project (spec §9).

A project bundles the bits that the CLI otherwise threads through as loose
flags: base URL, viewports, paths to the session/custom tables/scan map,
the baselines directory, the list of tests that belong to it, the success
selector and text that tell an accepted submit apart, where the user logs
in and lands, and the vendor sandbox portals test submits may reach. All path
fields are stored as the user wrote them (potentially relative); the
`*_resolved` properties resolve them against the directory containing the
project file so the bundle is portable across machines.

Browser-free by construction — the loader and these models do not import
extractor, driver, or capture.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Optional

from .environment import HostEnvironment, resolve_environment


@dataclass(frozen=True)
class ProjectViewport:
    """A named viewport entry in a project file."""

    name: str
    width: int
    height: int

    def to_dict(self) -> dict:
        return {"name": self.name, "width": self.width, "height": self.height}


@dataclass(frozen=True)
class ScanSettings:
    """The limits a project's scans start with (item 20), and whether they
    take a picture of each page (`page_pictures`, item 24).

    The keys are the scan request's: `rate_limit` is seconds between pages,
    and `ignore_robots` and `allow_cross_origin` are off by default. The
    defaults match `scanner.CrawlBounds`, so a project without saved
    settings scans as it always has.
    """

    max_depth: int = 3
    max_pages: int = 50
    rate_limit: float = 0.0
    ignore_robots: bool = False
    allow_cross_origin: bool = False
    use_sitemap: bool = True
    page_pictures: bool = True

    def to_dict(self) -> dict:
        return {
            "max_depth": self.max_depth,
            "max_pages": self.max_pages,
            "rate_limit": self.rate_limit,
            "ignore_robots": self.ignore_robots,
            "allow_cross_origin": self.allow_cross_origin,
            "use_sitemap": self.use_sitemap,
            "page_pictures": self.page_pictures,
        }


@dataclass(frozen=True)
class Project:
    """A Fuzzmark project loaded from disk."""

    name: str
    base_url: str
    source_dir: Path
    viewports: tuple[ProjectViewport, ...] = ()
    session: Optional[str] = None
    tables: Optional[str] = None
    scan: Optional[str] = None
    baselines: Optional[str] = None
    tests: tuple[str, ...] = ()
    environment: Optional[str] = None
    success_selector: Optional[str] = None
    success_text: Optional[str] = None
    login_url: Optional[str] = None
    login_landing: Optional[str] = None
    vendor_sandboxes: tuple[str, ...] = ()
    removed_pages: tuple[str, ...] = ()
    start_pages: tuple[str, ...] = ()
    scan_settings: Optional[ScanSettings] = None

    @property
    def environment_resolved(self) -> HostEnvironment:
        """The environment of `base_url`: the project's setting, else the host table."""
        return self.environment_for(self.base_url)

    def environment_for(self, url: str) -> HostEnvironment:
        """The environment of `url`; the project's setting applies only to its own host."""
        return resolve_environment(
            url, base_url=self.base_url, environment=self.environment
        )

    @property
    def session_resolved(self) -> Optional[Path]:
        return self._resolve(self.session)

    @property
    def tables_resolved(self) -> Optional[Path]:
        return self._resolve(self.tables)

    @property
    def scan_resolved(self) -> Optional[Path]:
        return self._resolve(self.scan)

    @property
    def baselines_resolved(self) -> Optional[Path]:
        return self._resolve(self.baselines)

    @property
    def tests_resolved(self) -> tuple[Path, ...]:
        return tuple(self._resolve_str(t) for t in self.tests)

    def _resolve(self, p: Optional[str]) -> Optional[Path]:
        return None if p is None else self._resolve_str(p)

    def _resolve_str(self, p: str) -> Path:
        path = Path(p)
        return path if path.is_absolute() else (self.source_dir / path).resolve()

    def to_dict(self) -> dict:
        out: dict = {"name": self.name, "base_url": self.base_url}
        if self.environment is not None:
            out["environment"] = self.environment
        if self.viewports:
            out["viewports"] = [v.to_dict() for v in self.viewports]
        if self.session is not None:
            out["session"] = self.session
        if self.tables is not None:
            out["tables"] = self.tables
        if self.scan is not None:
            out["scan"] = self.scan
        if self.baselines is not None:
            out["baselines"] = self.baselines
        if self.tests:
            out["tests"] = list(self.tests)
        if self.success_selector is not None:
            out["success_selector"] = self.success_selector
        if self.success_text is not None:
            out["success_text"] = self.success_text
        if self.login_url is not None:
            out["login_url"] = self.login_url
        if self.login_landing is not None:
            out["login_landing"] = self.login_landing
        if self.vendor_sandboxes:
            out["vendor_sandboxes"] = list(self.vendor_sandboxes)
        if self.removed_pages:
            out["removed_pages"] = list(self.removed_pages)
        if self.start_pages:
            out["start_pages"] = list(self.start_pages)
        if self.scan_settings is not None:
            out["scan_settings"] = self.scan_settings.to_dict()
        return out
