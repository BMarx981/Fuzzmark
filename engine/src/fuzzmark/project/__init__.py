"""Fuzzmark project file: a single JSON that bundles base_url, viewports,
session, custom tables, cached scan, baselines directory, and test paths.

See `docs/project-json-schema.md` for the user-facing schema reference.
"""

from .environment import (
    DEFAULT_HOST_RULES,
    ENVIRONMENTS,
    LOCAL,
    PRODUCTION,
    STAGING,
    HostEnvironment,
    HostRule,
    classify_url,
    resolve_environment,
)
from .init import init_project
from .load import ProjectError, load_project, parse_project
from .models import Project, ProjectViewport, ScanSettings
from .update import (
    add_test_path,
    clear_login,
    set_base_url,
    DEFAULT_BASELINES_DIR,
    set_baselines_path,
    set_login,
    set_scan_path,
    set_removed_pages,
    set_scan_settings,
    set_settings,
    set_start_pages,
)

__all__ = [
    "DEFAULT_HOST_RULES",
    "ENVIRONMENTS",
    "LOCAL",
    "PRODUCTION",
    "STAGING",
    "HostEnvironment",
    "HostRule",
    "classify_url",
    "resolve_environment",
    "Project",
    "ProjectError",
    "ProjectViewport",
    "ScanSettings",
    "set_scan_settings",
    "add_test_path",
    "clear_login",
    "init_project",
    "load_project",
    "parse_project",
    "set_base_url",
    "set_removed_pages",
    "set_settings",
    "set_start_pages",
    "DEFAULT_BASELINES_DIR",
    "set_baselines_path",
    "set_login",
    "set_scan_path",
]
