"""Data models for a flow: ordered steps that drive a single page session.

The Test JSON in spec §5.4 is the source of truth. These dataclasses are the
in-memory mirror of that JSON; the loader in `flow.py` is the only validator.
"""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Optional

from ..capture import ConsoleMessage, FailedRequest
from ..compare import MaskRegion


VISIT = "visit"
FILL = "fill"
INTERACT = "interact"
SUBMIT = "submit"
CAPTURE = "capture"
WAIT = "wait"
EXPECT = "expect"
SCROLL = "scroll"

STEP_KINDS = (VISIT, FILL, INTERACT, SUBMIT, CAPTURE, WAIT, EXPECT, SCROLL)

SCROLL_BOTTOM = "bottom"
SCROLL_TARGETS = (SCROLL_BOTTOM,)

CHECK_URL = "url"
CHECK_TEXT_VISIBLE = "text_visible"
CHECK_ELEMENT_VISIBLE = "element_visible"
CHECK_ELEMENT_HIDDEN = "element_hidden"
CHECK_FIELD_INVALID = "field_invalid"
CHECK_RESPONSE_STATUS = "response_status"
CHECK_NO_CONSOLE_ERRORS = "no_console_errors"

EXPECT_CHECKS = (
    CHECK_URL,
    CHECK_TEXT_VISIBLE,
    CHECK_ELEMENT_VISIBLE,
    CHECK_ELEMENT_HIDDEN,
    CHECK_FIELD_INVALID,
    CHECK_RESPONSE_STATUS,
    CHECK_NO_CONSOLE_ERRORS,
)

WAITING_CHECKS = (
    CHECK_URL,
    CHECK_TEXT_VISIBLE,
    CHECK_ELEMENT_VISIBLE,
    CHECK_ELEMENT_HIDDEN,
    CHECK_FIELD_INVALID,
)

DEFAULT_EXPECT_TIMEOUT_S = 5.0

ASSERTION_PASS = "pass"
ASSERTION_FAILED = "assertion-failed"

ACCEPTED = "accepted"
REJECTED = "rejected"

EXPECTATIONS = (ACCEPTED, REJECTED)

OUTCOME_UNDETERMINED = "undetermined"
OUTCOME_ERROR = "error"

OUTCOMES = (ACCEPTED, REJECTED, OUTCOME_UNDETERMINED, OUTCOME_ERROR)

VERDICT_PASS = "pass"
VERDICT_ACCEPTED_INVALID = "accepted-invalid"
VERDICT_REJECTED_VALID = "rejected-valid"
VERDICT_UNDETERMINED = "undetermined"
VERDICT_ERROR = "error"

OUTCOME_VERDICTS = (
    VERDICT_PASS,
    VERDICT_ACCEPTED_INVALID,
    VERDICT_REJECTED_VALID,
    VERDICT_UNDETERMINED,
    VERDICT_ERROR,
)

FINDING_VERDICTS = (VERDICT_ACCEPTED_INVALID, VERDICT_REJECTED_VALID, VERDICT_ERROR)

CLICK = "click"
CHECK = "check"
UNCHECK = "uncheck"
SELECT_OPTION = "select_option"

INTERACT_ACTIONS = (CLICK, CHECK, UNCHECK, SELECT_OPTION)

SKIP = "skip"

OPTION_NOT_OFFERED = "option-not-offered"
RADIO_NOT_IN_GROUP = "radio-not-in-group"

HONEYPOT = "honeypot"

SPAM_PASSED_ON_RETRY = "passed_on_retry"
SPAM_REJECTED_AGAIN = "rejected_again"
SPAM_OVER_CAP = "over_cap"
SPAM_WAITED_AHEAD = "waited_ahead"
SPAM_RATE_LIMITED = "rate_limited"
SPAM_OUTCOMES = (
    SPAM_PASSED_ON_RETRY,
    SPAM_REJECTED_AGAIN,
    SPAM_OVER_CAP,
    SPAM_WAITED_AHEAD,
    SPAM_RATE_LIMITED,
)

DEFAULT_VARIANT = "default"
MAX_VARIANTS = 100

VARIANT_RAN = "ran"
VARIANT_STOPPED = "stopped"
VARIANT_SKIPPED = "skipped"
VARIANT_STATUSES = (VARIANT_RAN, VARIANT_STOPPED, VARIANT_SKIPPED)

SKIP_CONTROL_STOPPED = "control-stopped"


def page_url(url: str) -> str:
    """`url` without the part after `#`, which names a place on the same page."""
    return url.split("#", 1)[0]


def drop_untagged(item: dict) -> dict:
    """Remove the keys only a test with variants sets, so other results keep their shape."""
    if item.get("variant") is None:
        item.pop("variant", None)
    if not item.get("control"):
        item.pop("control", None)
    return item


@dataclass(frozen=True)
class Viewport:
    """A named viewport size to run a flow at."""

    name: str
    width: int
    height: int

    def to_dict(self) -> dict:
        return {"name": self.name, "width": self.width, "height": self.height}


@dataclass(frozen=True)
class FlowStep:
    """One step of a flow. Fields are union-typed by `kind`; the loader validates."""

    kind: str
    url: Optional[str] = None
    selector: Optional[str] = None
    value: Optional[str] = None
    action: Optional[str] = None
    name: Optional[str] = None
    seconds: Optional[float] = None
    full_page: bool = True
    mask_selectors: tuple[str, ...] = ()
    mask_regions: tuple[MaskRegion, ...] = ()
    check: Optional[str] = None
    text: Optional[str] = None
    status: Optional[str] = None
    timeout_s: Optional[float] = None
    expect: Optional[str] = None
    replaces: Optional[str] = None
    to: Optional[str] = None
    unique: bool = False

    def to_dict(self) -> dict:
        out: dict = {"kind": self.kind}
        if self.check is not None:
            out["check"] = self.check
        for attr in ("url", "selector", "value", "action", "name", "seconds", "text", "expect", "to"):
            v = getattr(self, attr)
            if v is not None:
                out[attr] = v
        if self.status is not None:
            out["status"] = int(self.status) if self.status.isdigit() else self.status
        if self.timeout_s is not None:
            out["timeout_s"] = self.timeout_s
        if self.kind == CAPTURE and not self.full_page:
            out["full_page"] = False
        if self.mask_selectors:
            out["mask_selectors"] = list(self.mask_selectors)
        if self.mask_regions:
            out["mask_regions"] = [r.to_dict() for r in self.mask_regions]
        if self.unique:
            out["unique"] = True
        return out


@dataclass(frozen=True)
class FillOverride:
    """The value a variant puts in one `fill` step, and what a correct form does with it.

    It replaces the step's value and expectation together: an override with
    no `expect` leaves the step with none.
    """

    value: str
    expect: Optional[str] = None

    def to_dict(self) -> dict:
        out: dict = {"value": self.value}
        if self.expect is not None:
            out["expect"] = self.expect
        return out


@dataclass(frozen=True)
class InteractOverride:
    """What a variant does at one `interact` step instead, and what a correct form does then.

    Exactly one of these is set: `value`, another option for a `select_option`
    step; `action`, the other of `check` and `uncheck`, or `skip` to leave the
    control as the page set it; `select`, the selector of another radio for a
    `check` step to choose instead, or `skip` for none chosen. Like a fill
    override, it replaces the step's expectation too.
    """

    value: Optional[str] = None
    action: Optional[str] = None
    select: Optional[str] = None
    expect: Optional[str] = None

    def to_dict(self) -> dict:
        out: dict = {}
        for attr in ("value", "action", "select", "expect"):
            v = getattr(self, attr)
            if v is not None:
                out[attr] = v
        return out


@dataclass(frozen=True)
class Variant:
    """One more run of a test's flow, with some steps changed.

    `fill` maps a selector to the value its `fill` step types instead, and
    `interact` maps a selector to what its `interact` step does instead, each
    in the order the JSON gave them. Each selector names exactly one step of
    its kind in the flow, and at least one of the two maps is non-empty.
    """

    id: str
    fill: dict[str, FillOverride]
    interact: dict[str, InteractOverride] = field(default_factory=dict)

    def overrides_expect(self) -> bool:
        """Whether any override carries an expectation."""
        return any(o.expect is not None for o in (*self.fill.values(), *self.interact.values()))

    def to_dict(self) -> dict:
        out: dict = {"id": self.id}
        if self.fill:
            out["fill"] = {sel: o.to_dict() for sel, o in self.fill.items()}
        if self.interact:
            out["interact"] = {sel: o.to_dict() for sel, o in self.interact.items()}
        return out


@dataclass(frozen=True)
class Test:
    """A named flow. Serializes back to the same shape `load_test` accepts.

    `novalidate` bypasses the browser's own form validation, so fuzzed values
    reach the server: every form gets `noValidate` before each submit or
    interaction, and each filled field loses its `maxlength` before the fill.

    `variants` run the flow again with other fill values. The flow as written
    is the default variant, the known-good control. `control_only` is set on
    a test narrowed to that control: it is still judged as one. It belongs to
    a run, not to the saved test, so `to_dict` leaves it out.
    """

    __test__ = False

    name: str
    flow: list[FlowStep]
    viewports: tuple[Viewport, ...] = ()
    session: Optional[str] = None
    novalidate: bool = False
    variants: tuple[Variant, ...] = ()
    control_only: bool = False

    @property
    def has_control(self) -> bool:
        """Whether the flow as written is a control, judged and given a row."""
        return bool(self.variants) or self.control_only

    def to_dict(self) -> dict:
        out: dict = {"name": self.name, "flow": [s.to_dict() for s in self.flow]}
        if self.viewports:
            out["viewports"] = [v.to_dict() for v in self.viewports]
        if self.session is not None:
            out["session"] = self.session
        if self.novalidate:
            out["novalidate"] = True
        if self.variants:
            out["variants"] = [v.to_dict() for v in self.variants]
        return out


@dataclass(frozen=True)
class SpamCheck:
    """A spam-protection or rate limit met at a click, and what the runner did.

    `wait_seconds` is the delay the site asked for. `outcome` is one of
    `SPAM_OUTCOMES`: the single retry after that delay passed, the retry was
    rejected again, or the delay exceeded the runner's cap so no retry ran;
    `waited_ahead` when an earlier context's stated limit was waited out
    before the click, so it was not refused; `rate_limited` when the site
    refused because too many messages were sent (`source` names the rule,
    and `wait_seconds` is 0 since no delay was stated).
    """

    step_index: int
    selector: str
    source: str
    wait_seconds: int
    outcome: str
    viewport: Optional[str] = None
    variant: Optional[str] = None


@dataclass(frozen=True)
class SkippedRun:
    """A run of the flow in one context that the runner did not start.

    An earlier context met a limit at `step_index` that every further submit
    there would fail or raise: `reason` is `spam-limit` (Honeypot asked for
    more than the retry cap) or `rate-limited` (the site's flood control).
    `control-stopped` means the control could not finish its flow at
    `step_index`, so no variant runs.
    """

    step_index: int
    reason: str
    viewport: Optional[str] = None
    variant: Optional[str] = None


@dataclass(frozen=True)
class PayloadToken:
    """The token a tokened security payload carried in one fill.

    The fill at `step_index` filled `selector` with a value whose `{fzm}`
    placeholder became `token`. One row per variant and step, whatever the
    number of viewports, since the token is the same at each.
    """

    token: str
    step_index: int
    selector: str
    variant: Optional[str] = None


@dataclass(frozen=True)
class SecurityFinding:
    """A security payload that landed, seen by one of the oracles in `oracles.py`.

    `kind` is `script-executed`, `markup-injected`, or `sql-error`. It was
    seen at `step_index` on `url`, with `evidence` (the element, the dialog
    message, or the error text). The payload is named by `token` and, when
    the run knows it, by the fill that sent it: `selector`, `fill_step_index`,
    `payload_variant` (`default` for the control), its suggestion `label`,
    and its clipped `value`. `stored` is True when the finding came after a
    later `visit` than the payload's fill, or before its fill in this
    context, as a payload a site kept from an earlier run does. `rule` names
    the SQL error row. `variant` is the variant that was running.
    """

    kind: str
    step_index: int
    url: str
    evidence: str
    stored: bool = False
    token: Optional[str] = None
    selector: Optional[str] = None
    fill_step_index: Optional[int] = None
    payload_variant: Optional[str] = None
    label: Optional[str] = None
    value: Optional[str] = None
    rule: Optional[str] = None
    viewport: Optional[str] = None
    variant: Optional[str] = None


@dataclass(frozen=True)
class DialogRecord:
    """A dialog the page opened that no oracle counted; the runner dismissed it."""

    step_index: int
    type: str
    message: str
    url: str
    viewport: Optional[str] = None
    variant: Optional[str] = None


@dataclass(frozen=True)
class VariantConsoleMessage(ConsoleMessage):
    """A console message met while running `variant`."""

    variant: Optional[str] = None


@dataclass(frozen=True)
class VariantFailedRequest(FailedRequest):
    """A failed request met while running `variant`."""

    variant: Optional[str] = None


@dataclass(frozen=True)
class VariantRun:
    """How one variant's run went; the control's `id` is `default`, with no `fill`.

    `status` is `ran`; `stopped` when a step could not run in some context (a
    rejected value never reaches the next page, say), with that step and why;
    or `skipped` when a spent rate limit kept every context from starting.
    Long values in `fill` are clipped. The counts cover every viewport.
    `security` lists the selectors this run filled with a security payload:
    the variant's overrides, or the control's own fill steps. It is left out
    of `to_dict` when empty, and so is `interact`, the variant's interact
    overrides.
    """

    id: str
    fill: dict[str, FillOverride]
    status: str = VARIANT_RAN
    step_index: Optional[int] = None
    reason: Optional[str] = None
    console_errors: int = 0
    page_errors: int = 0
    failed_requests: int = 0
    security: tuple[str, ...] = ()
    interact: dict[str, InteractOverride] = field(default_factory=dict)
    screenshot: Optional[str] = None

    def to_dict(self) -> dict:
        out = asdict(self)
        if self.screenshot is None:
            del out["screenshot"]
        out["fill"] = {sel: o.to_dict() for sel, o in self.fill.items()}
        if self.security:
            out["security"] = list(self.security)
        else:
            del out["security"]
        if self.interact:
            out["interact"] = {sel: o.to_dict() for sel, o in self.interact.items()}
        else:
            del out["interact"]
        return out


@dataclass
class BlockedRequest:
    """A request to a known form vendor that the driver aborted.

    `step_index` is the step running when the page sent it; `vendor` and
    `rule` name the entry in the vendor table that matched.
    """

    step_index: int
    vendor: str
    rule: str
    method: str
    url: str
    viewport: Optional[str] = None
    variant: Optional[str] = None


@dataclass
class SandboxRequest:
    """A request to a known form vendor sent on because the project names it a sandbox.

    `pattern` is the `vendor_sandboxes` entry that matched the URL.
    """

    step_index: int
    vendor: str
    rule: str
    pattern: str
    method: str
    url: str
    viewport: Optional[str] = None
    variant: Optional[str] = None


@dataclass(frozen=True)
class AssertionResult:
    """The outcome of one `expect` step in one viewport.

    `verdict` is `pass` or `assertion-failed`. `expected` and `actual` are
    short human-readable descriptions; `message` puts them in one sentence.
    """

    step_index: int
    check: str
    verdict: str
    message: str
    expected: Optional[str] = None
    actual: Optional[str] = None
    viewport: Optional[str] = None

    @property
    def passed(self) -> bool:
        return self.verdict == ASSERTION_PASS

    def to_dict(self) -> dict:
        return asdict(self)


@dataclass(frozen=True)
class OutcomeResult:
    """What a form did with one fuzzed value, judged after the submit that sent it.

    `step_index` is the `fill` step that set the expectation and
    `submit_index` the step that submitted it (None when no submit ran).
    `outcome` is what happened: `accepted`, `rejected`, `undetermined`, or
    `error`. `rule` names the signal that decided it and `evidence` quotes
    it. `attributed` is True when the rejection showed on the fuzzed field
    itself. `verdict` compares the outcome with `expected`: `pass`,
    `accepted-invalid`, `rejected-valid`, `undetermined`, or `error`.
    `reason` says why a verdict is `undetermined`. `browser_value` is set when
    the browser held a different value than the step filled.

    `control` marks a submit of the control in a test with variants, judged
    as if it expected `accepted`: both indexes and `selector` are then the
    submit step's, and `value` is empty.
    """

    step_index: int
    selector: str
    value: str
    expected: str
    outcome: str
    verdict: str
    submit_index: Optional[int] = None
    rule: Optional[str] = None
    evidence: Optional[str] = None
    attributed: bool = False
    reason: Optional[str] = None
    browser_value: Optional[str] = None
    screenshot_path: Optional[str] = None
    viewport: Optional[str] = None
    variant: Optional[str] = None
    control: bool = False

    @property
    def is_finding(self) -> bool:
        return self.verdict in FINDING_VERDICTS

    def to_dict(self) -> dict:
        return drop_untagged(asdict(self))


@dataclass(frozen=True)
class StopRecord:
    """Where a run of the flow in one context stopped: a step that could not run.

    `screenshot_path` is the page it stopped on, taken for the report and
    never compared or approved; it is None when the page could not be
    photographed.
    """

    step_index: int
    reason: str
    url: str
    screenshot_path: Optional[str] = None
    viewport: Optional[str] = None
    variant: Optional[str] = None


@dataclass(frozen=True)
class CaptureArtifact:
    """A screenshot produced by a `capture` step.

    `url` is the page it shows. `RunResult.to_dict` writes it only for a run
    that crossed pages or stopped, so a one-page run keeps its shape.
    """

    name: str
    step_index: int
    screenshot_path: str
    masks: tuple[MaskRegion, ...] = ()
    viewport: Optional[str] = None
    variant: Optional[str] = None
    url: Optional[str] = None

    def to_dict(self) -> dict:
        out: dict = {
            "name": self.name,
            "step_index": self.step_index,
            "screenshot_path": self.screenshot_path,
            "masks": [m.to_dict() for m in self.masks],
        }
        if self.viewport is not None:
            out["viewport"] = self.viewport
        if self.variant is not None:
            out["variant"] = self.variant
        return out


@dataclass
class RunResult:
    """The output of running one test: per-capture artifacts plus run-wide errors.

    `environment` is the guard's view of the run: the first page's
    environment, host, and how it was decided, plus the allowances in force.
    `assertions` holds one result per `expect` step and viewport, and
    `outcomes` one result per `fill` step with an expectation and viewport.
    `novalidate` is True when the browser's form validation was bypassed.
    `blocked_requests` are the requests to known form vendors the driver
    aborted; they are not counted as failed requests. `sandbox_requests` are
    the vendor requests the project's `vendor_sandboxes` let through.
    `skipped_runs` are the contexts not run because a rate limit was spent.

    For a test with variants, `variants` holds one row per variant, the
    control first, and every item a variant produced names it in `variant`.
    `page_errors` are plain strings, so only the rows say whose they are.

    `payload_tokens` lists the tokens tokened security payloads were filled
    with; a run that filled none leaves the key out. `security_findings`
    are the payloads the oracles saw land, and `dialogs` the other dialogs
    pages opened; each key is left out when its list is empty.

    `stops` has one record per context whose flow stopped at a step that
    could not run, the control's included, with the page it stopped on; it
    is left out when empty. When a run of the flow captured more than one
    page, or any stopped, each capture carries its page's `url`.
    """

    test_name: str
    captures: list[CaptureArtifact] = field(default_factory=list)
    console_errors: list[ConsoleMessage] = field(default_factory=list)
    page_errors: list[str] = field(default_factory=list)
    failed_requests: list[FailedRequest] = field(default_factory=list)
    spam_checks: list[SpamCheck] = field(default_factory=list)
    blocked_requests: list[BlockedRequest] = field(default_factory=list)
    sandbox_requests: list[SandboxRequest] = field(default_factory=list)
    skipped_runs: list[SkippedRun] = field(default_factory=list)
    environment: Optional[dict] = None
    assertions: list[AssertionResult] = field(default_factory=list)
    outcomes: list[OutcomeResult] = field(default_factory=list)
    novalidate: bool = False
    variants: list[VariantRun] = field(default_factory=list)
    payload_tokens: list[PayloadToken] = field(default_factory=list)
    security_findings: list[SecurityFinding] = field(default_factory=list)
    dialogs: list[DialogRecord] = field(default_factory=list)
    stops: list[StopRecord] = field(default_factory=list)

    @property
    def crosses_pages(self) -> bool:
        """Whether a run of the flow in one context captured more than one page."""
        pages: dict[tuple, set[str]] = {}
        for c in self.captures:
            if c.url is not None:
                pages.setdefault((c.viewport, c.variant), set()).add(page_url(c.url))
        return any(len(urls) > 1 for urls in pages.values())

    @property
    def control_stopped(self) -> bool:
        return any(s.variant is None for s in self.stops)

    @property
    def failed_assertions(self) -> list[AssertionResult]:
        return [a for a in self.assertions if not a.passed]

    @property
    def findings(self) -> list[OutcomeResult]:
        return [o for o in self.outcomes if o.is_finding]

    @property
    def has_errors(self) -> bool:
        return bool(self.console_errors or self.page_errors or self.failed_requests)

    def to_dict(self) -> dict:
        out = asdict(self)
        del out["variants"]
        for key in ("payload_tokens", "security_findings", "dialogs", "stops"):
            if not out[key]:
                del out[key]
        with_urls = self.crosses_pages or bool(self.stops)
        for capture in out["captures"]:
            if not with_urls or capture["url"] is None:
                del capture["url"]
        for items in out.values():
            if isinstance(items, list):
                for item in items:
                    if isinstance(item, dict):
                        drop_untagged(item)
        if self.variants:
            out["variants"] = [v.to_dict() for v in self.variants]
        return out
