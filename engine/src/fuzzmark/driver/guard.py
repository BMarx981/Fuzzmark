"""Environment guard: refuse submits and security payloads on production.

Spec §11, item 10, step 1. On a `production` host the driver refuses to
submit a form unless the run allows submits, and refuses to fill a
security-category value unless the run allows security payloads. The two
allowances are separate decisions and are only ever set by flags.

The guard judges the host of the page where the action happens. `preflight`
walks the flow before a browser starts and judges each step by the last
`visit` URL; the runner checks again against the live page URL, which also
catches a click that navigated to another host and a click on a form's
submit button made through an `interact` step.

Known third-party form endpoints are guarded separately, on every
environment: `vendor_block` names the vendor a request would send data to,
and the driver aborts that request unless the run allows vendor submits or
the project names the vendor portal as a sandbox in `vendor_sandboxes`.

Browser-free: the runner hands this module URLs and values, never a page.
"""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import Optional

from ..project import Project
from ..project.environment import (
    PRODUCTION,
    SOURCE_DEFAULT,
    SOURCE_NO_HOST,
    SOURCE_PROJECT,
    HostEnvironment,
    resolve_environment,
    same_host,
)
from ..project.vendors import (
    DEFAULT_VENDOR_RULES,
    SandboxPattern,
    VendorRule,
    match_vendor,
    parse_sandbox,
)
from ..suggestions import (
    CustomTablesError,
    load_custom_tables,
    merge_tables,
    security_labels,
    security_values,
)
from .payloads import has_placeholder
from .flow import resolve_variant
from .models import CLICK, FILL, INTERACT, SUBMIT, VISIT, FlowStep, Test


ALLOW_SUBMIT_FLAG = "--allow-submit"
ALLOW_SECURITY_FLAG = "--allow-security"
ALLOW_VENDOR_SUBMIT_FLAG = "--allow-vendor-submit"

ACTION_SUBMIT = "submit"
ACTION_SECURITY = "security"

_VALUE_PREVIEW = 60
_REFUSED = "Refused: "


@dataclass(frozen=True)
class VendorMatch:
    """A request a vendor rule covers; `sandbox` is the entry that lets it through."""

    rule: VendorRule
    sandbox: Optional[SandboxPattern] = None


class GuardRefused(Exception):
    """The guard refused a step. `str(exc)` is the full message for the user.

    `variant` is the variant whose step it was, or None for the flow as written.
    """

    def __init__(
        self,
        message: str,
        *,
        action: str,
        host: str,
        environment: str,
        step_index: int,
        variant: Optional[str] = None,
    ) -> None:
        super().__init__(message)
        self.action = action
        self.host = host
        self.environment = environment
        self.step_index = step_index
        self.variant = variant

    def in_variant(self, variant: str) -> "GuardRefused":
        """The same refusal, naming the variant whose step it was."""
        return GuardRefused(
            str(self).replace(_REFUSED, f"{_REFUSED}variant {variant!r} ", 1),
            action=self.action,
            host=self.host,
            environment=self.environment,
            step_index=self.step_index,
            variant=variant,
        )


def _builtin_security_values() -> frozenset[str]:
    return security_values()


def _builtin_security_labels() -> dict[str, str]:
    return security_labels()


@dataclass(frozen=True)
class Guard:
    """What a run may do on production, and the project facts it judges hosts by.

    `base_url` and `environment` come from the project; with no project the
    host table alone decides. `security_values` is the set of fill values
    that count as security payloads, retired ones included; a value carrying
    the `{fzm}` placeholder counts too. `security_labels` names each table
    value, so a security finding can say which payload landed.
    `vendor_sandboxes` are the project's sandbox portals, whose vendor
    requests go through.
    """

    base_url: Optional[str] = None
    environment: Optional[str] = None
    project_file: Optional[str] = None
    allow_submit: bool = False
    allow_security: bool = False
    allow_vendor_submit: bool = False
    security_values: frozenset[str] = field(default_factory=_builtin_security_values)
    security_labels: dict[str, str] = field(
        default_factory=_builtin_security_labels, compare=False, hash=False
    )
    vendor_rules: tuple[VendorRule, ...] = DEFAULT_VENDOR_RULES
    vendor_sandboxes: tuple[SandboxPattern, ...] = ()

    @classmethod
    def for_project(
        cls,
        project: Project,
        *,
        project_file: Optional[str] = None,
        allow_submit: bool = False,
        allow_security: bool = False,
        allow_vendor_submit: bool = False,
    ) -> "Guard":
        """A guard for `project`, counting its custom tables' security rows too.

        A custom tables file that fails to load leaves the built-in set in
        place; the suggest step reports that file's error.
        """
        tables = None
        path = project.tables_resolved
        if path is not None and path.exists():
            try:
                tables = merge_tables(load_custom_tables(path))
            except (CustomTablesError, OSError, ValueError):
                tables = None
        return cls(
            base_url=project.base_url,
            environment=project.environment,
            project_file=project_file,
            allow_submit=allow_submit,
            allow_security=allow_security,
            allow_vendor_submit=allow_vendor_submit,
            security_values=security_values(tables),
            security_labels=security_labels(tables),
            vendor_sandboxes=tuple(parse_sandbox(t) for t in project.vendor_sandboxes),
        )

    def classify(self, url: str) -> HostEnvironment:
        return resolve_environment(url, base_url=self.base_url, environment=self.environment)

    def blocks_submit(self, url: str) -> bool:
        """True when a submit on `url` would be refused."""
        return not self.allow_submit and self.classify(url).environment == PRODUCTION

    def vendor_check(self, method: str, url: str) -> Optional[VendorMatch]:
        """The vendor rule a `method` request to `url` falls under, if it is guarded.

        None when the run allows vendor submits or no rule covers the
        request. The project's own host is never a vendor: a site hosted on a
        vendor's domain is the site under test. A match with `sandbox` set
        goes through; one without is blocked.
        """
        if self.allow_vendor_submit:
            return None
        if self.base_url is not None and same_host(url, self.base_url):
            return None
        rule = match_vendor(method, url, self.vendor_rules)
        if rule is None:
            return None
        sandbox = next((p for p in self.vendor_sandboxes if p.matches(url)), None)
        return VendorMatch(rule=rule, sandbox=sandbox)

    def vendor_block(self, method: str, url: str) -> Optional[VendorRule]:
        """The vendor a `method` request to `url` would send data to, when blocked."""
        match = self.vendor_check(method, url)
        return match.rule if match is not None and match.sandbox is None else None

    def is_security_value(self, value: Optional[str]) -> bool:
        """True for a table's security value, a retired one, or any value carrying `{fzm}`."""
        return value is not None and (value in self.security_values or has_placeholder(value))

    def check_submit(
        self, url: str, *, step_index: int, selector: Optional[str], clicked: bool = False
    ) -> None:
        """Raise `GuardRefused` if submitting on `url` is not allowed."""
        if not self.blocks_submit(url):
            return
        what = "clicks a submit button" if clicked else "submits a form"
        self._refuse(
            url,
            ACTION_SUBMIT,
            f"step {step_index} {what} ({selector})",
            ALLOW_SUBMIT_FLAG,
            "submit forms",
            step_index,
        )

    def check_fill(
        self, url: str, value: Optional[str], *, step_index: int, selector: Optional[str]
    ) -> None:
        """Raise `GuardRefused` if `value` is a security payload not allowed on `url`."""
        if self.allow_security or not self.is_security_value(value):
            return
        if self.classify(url).environment != PRODUCTION:
            return
        preview = value if len(value) <= _VALUE_PREVIEW else value[:_VALUE_PREVIEW] + "..."
        self._refuse(
            url,
            ACTION_SECURITY,
            f"step {step_index} fills the security payload {preview!r} into {selector}",
            ALLOW_SECURITY_FLAG,
            "send security payloads",
            step_index,
        )

    def preflight(self, test: Test) -> None:
        """Check every step against the last `visit` URL before any browser starts.

        Checks the flow as written, then each variant's; one refusal refuses
        the whole run and names the variant, so a run never leaves out part
        of a test without saying so.
        """
        self._preflight_flow(test.flow)
        for variant in test.variants:
            try:
                self._preflight_flow(resolve_variant(test, variant.id))
            except GuardRefused as exc:
                raise exc.in_variant(variant.id) from exc

    def _preflight_flow(self, flow: list[FlowStep]) -> None:
        """Check one resolved flow.

        A click is checked as a submit when a fill or interact with `expect` waits on it,
        since that click is what submits the form. Other clicks are checked
        live, once the page shows whether they hit a submit control.
        """
        url: Optional[str] = None
        expecting = False
        for idx, step in enumerate(flow):
            if step.kind == VISIT:
                url = step.url
                expecting = False
            elif url is None:
                continue
            elif step.kind == FILL:
                self.check_fill(url, step.value, step_index=idx, selector=step.selector)
                expecting = expecting or step.expect is not None
            elif step.kind == SUBMIT:
                self.check_submit(url, step_index=idx, selector=step.selector)
                expecting = False
            elif step.kind == INTERACT and step.action == CLICK and expecting:
                self.check_submit(url, step_index=idx, selector=step.selector, clicked=True)
                expecting = False
            elif step.kind == INTERACT:
                expecting = expecting or step.expect is not None

    def describe(self, test: Test) -> dict:
        """The environment of the flow's first page, and the allowances in force."""
        first = next((s.url for s in test.flow if s.kind == VISIT and s.url), None)
        out = self.classify(first).to_dict() if first else {"environment": None}
        out["allow_submit"] = self.allow_submit
        out["allow_security"] = self.allow_security
        out["allow_vendor_submit"] = self.allow_vendor_submit
        if self.vendor_sandboxes:
            out["vendor_sandboxes"] = [p.text for p in self.vendor_sandboxes]
        return out

    def _refuse(
        self,
        url: str,
        action: str,
        did: str,
        flag: str,
        verb: str,
        step_index: int,
    ) -> None:
        env = self.classify(url)
        raise GuardRefused(
            f"{_REFUSED}{did} on {env.host}, which is a production environment "
            f"({_why(env)}). {self._how_to_change(url, env, flag, verb)}",
            action=action,
            host=env.host,
            environment=env.environment,
            step_index=step_index,
        )

    def _how_to_change(self, url: str, env: HostEnvironment, flag: str, verb: str) -> str:
        on_purpose = (
            f"To {verb} on production on purpose, run it from the CLI "
            f"(fuzzmark run or fuzzmark check) with {flag}."
        )
        where = self.project_file or "the project file"
        if env.source == SOURCE_PROJECT or (
            self.base_url is not None and same_host(url, self.base_url)
        ):
            return (
                f"If {env.host} is not production, set \"environment\" to \"staging\" "
                f"or \"local\" in {where}. {on_purpose}"
            )
        if self.base_url is not None:
            return (
                f"{env.host} is not the host of the project's base_url ({self.base_url}), "
                f"so the project's \"environment\" setting does not apply to it. {on_purpose}"
            )
        return (
            f"If {env.host} is not production, run with --project pointing at a project "
            f"file whose base_url is on {env.host} and whose \"environment\" is "
            f"\"staging\" or \"local\". {on_purpose}"
        )


def _why(env: HostEnvironment) -> str:
    if env.source == SOURCE_PROJECT:
        return "the project file sets it"
    if env.source == SOURCE_NO_HOST:
        return "the URL has no host to check"
    if env.source == SOURCE_DEFAULT:
        return "no local or staging host rule matches it, so it defaults to production"
    return f"host rule {env.rule!r}"
