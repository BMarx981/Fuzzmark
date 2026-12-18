"""One row per variant: what it filled or chose, what the form did, and how it looked.

Pure: built from a run result's `variants` rows plus the report's entries,
outcomes, skipped runs, and security findings. A test without variants has
no grid.
"""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Iterable, Optional

from ..compare import CONTENT_CHANGE, LAYOUT_BREAK, PASS, SIZE_SHIFT
from ..driver.models import (
    ACCEPTED,
    CHECK,
    DEFAULT_VARIANT,
    SKIP,
    UNCHECK,
    VARIANT_RAN,
    VERDICT_ACCEPTED_INVALID,
    VERDICT_ERROR,
    VERDICT_PASS,
    VERDICT_REJECTED_VALID,
    VERDICT_UNDETERMINED,
)
from ..driver.oracles import SECURITY_KINDS


NOT_JUDGED = "not-judged"
CLEAN = "clean"


def choice_text(override: dict) -> Optional[str]:
    """How an interact override reads in a row: what it did to a checkbox or
    radio, or `(empty option)` for a select's empty value. None for any other
    select value, which reads as a value."""
    action, select = override.get("action"), override.get("select")
    if action == CHECK:
        return "checked"
    if action == UNCHECK:
        return "unchecked"
    if action == SKIP:
        return "left as the page set it"
    if select == SKIP:
        return "no radio chosen"
    if select:
        return f"{select} chosen"
    if override.get("value") == "":
        return "(empty option)"
    return None


def lead_override(fill: dict, interact: dict) -> tuple[Optional[str], dict, Optional[str]]:
    """The override a row is shown by: the first that carries an expectation,
    else the first, fill overrides before interact ones. Returns its selector,
    the override, and `choice_text` when it is an interact override."""
    overrides = [*fill.items(), *interact.items()]
    selector, override = next(
        ((s, o) for s, o in overrides if o.get("expect")), overrides[0] if overrides else (None, {})
    )
    chose = any(override is o for o in interact.values())
    return selector, override, choice_text(override) if chose else None


VERDICT_ORDER = {
    LAYOUT_BREAK: 0,
    CONTENT_CHANGE: 1,
    SIZE_SHIFT: 2,
    "no-baseline": 3,
    "error": 4,
    PASS: 5,
}
_OUTCOME_ORDER = {
    VERDICT_ERROR: 0,
    VERDICT_ACCEPTED_INVALID: 1,
    VERDICT_REJECTED_VALID: 2,
    VERDICT_UNDETERMINED: 3,
    VERDICT_PASS: 4,
}
_SECURITY_ORDER = {kind: i for i, kind in enumerate(SECURITY_KINDS)}


@dataclass(frozen=True)
class VariantCell:
    """What one variant did at one viewport, or at its worst over all of them.

    `verdict`, `outcome`, `rule`, and `reason` come from the worst expected
    outcome and `outcome_field` is the field it was judged on; all are None
    when nothing was judged. `visual` is the worst capture verdict, None
    without captures. `skipped` says why the viewport was not run.
    `security` is the kind of the worst security finding, None without one.
    """

    viewport: Optional[str] = None
    verdict: Optional[str] = None
    outcome: Optional[str] = None
    outcome_field: Optional[str] = None
    rule: Optional[str] = None
    reason: Optional[str] = None
    visual: Optional[str] = None
    skipped: Optional[str] = None
    security: Optional[str] = None

    def to_dict(self) -> dict:
        out = asdict(self)
        if self.security is None:
            del out["security"]
        return out


@dataclass(frozen=True)
class VariantRow:
    """One row of the grid.

    `field`, `value`, and `expected` come from the first override that
    carries an expectation, else the first override; `fill` and `interact`
    hold them all, fill overrides first. When that override is an interact
    one, `change` says what it did (see `choice_text`) and `value` is a
    select's option, if any. `interact` and `change` are left out of
    `to_dict` for a row without interact overrides.
    The control has no field and expects `accepted` where it was judged.
    `worst` sums up every viewport and `viewports` has one cell each, empty
    when the test names no viewports. `status`, `status_step`, and
    `status_reason` say whether the variant ran, stopped, or was skipped.
    `security_fields` are the selectors the row filled with a security
    payload. `stop_screenshot` is the page a stopped row stopped on, left out
    of `to_dict` when there is none.
    """

    id: str
    control: bool
    field: Optional[str]
    value: Optional[str]
    expected: Optional[str]
    fill: dict
    status: str
    status_step: Optional[int]
    status_reason: Optional[str]
    worst: VariantCell
    viewports: tuple[VariantCell, ...] = ()
    console_errors: int = 0
    page_errors: int = 0
    failed_requests: int = 0
    security_fields: tuple[str, ...] = ()
    interact: dict = field(default_factory=dict)
    change: Optional[str] = None
    stop_screenshot: Optional[str] = None

    @property
    def security(self) -> Optional[str]:
        """The worst security finding's kind; `clean` for a payload row that ran without one.

        `clean` means no oracle fired, not that the field is safe.
        """
        if self.worst.security is not None:
            return self.worst.security
        if self.security_fields and self.status == VARIANT_RAN:
            return CLEAN
        return None

    @property
    def count_key(self) -> str:
        """What the row counts as.

        A security finding's kind first, then the outcome verdict, then
        `clean` for a payload row, else why the row has no verdict.
        """
        if self.worst.security is not None:
            return self.worst.security
        if self.worst.verdict is not None:
            return self.worst.verdict
        if self.security is not None:
            return self.security
        return self.status if self.status != VARIANT_RAN else NOT_JUDGED

    def to_dict(self) -> dict:
        worst = self.worst.to_dict()
        for key in ("viewport", "skipped", "security"):
            worst.pop(key, None)
        extra = {"security": self.security} if self.security is not None else {}
        if self.interact:
            extra = {**extra, "interact": dict(self.interact), "change": self.change}
        stop = {"stop_screenshot": self.stop_screenshot} if self.stop_screenshot else {}
        return {
            "id": self.id,
            "control": self.control,
            "field": self.field,
            "value": self.value,
            "expected": self.expected,
            "fill": dict(self.fill),
            **worst,
            **extra,
            "viewports": [c.to_dict() for c in self.viewports],
            "status": self.status,
            "status_step": self.status_step,
            "status_reason": self.status_reason,
            **stop,
            "console_errors": self.console_errors,
            "page_errors": self.page_errors,
            "failed_requests": self.failed_requests,
        }


def variant_grid(
    runs: Iterable[dict],
    entries: Iterable[dict],
    outcomes: Iterable[dict],
    skipped_runs: Iterable[dict] = (),
    security_findings: Iterable[dict] = (),
) -> list[VariantRow]:
    """Build the grid: the control first, then variants grouped by field.

    Groups come in the order their field first appears, and variants keep the
    test's order inside one. Every argument holds dicts in the shape a run
    result or a report entry has. A security finding belongs to the variant
    that was running when it fired.
    """
    entries, outcomes, skipped = list(entries), list(outcomes), list(skipped_runs)
    findings = list(security_findings)
    names = list(
        dict.fromkeys(
            i["viewport"]
            for i in (*entries, *outcomes, *skipped, *findings)
            if i.get("viewport")
        )
    )

    rows = []
    for run in runs:
        vid = run.get("id") or DEFAULT_VARIANT
        mine = [
            [i for i in items if (i.get("variant") or DEFAULT_VARIANT) == vid]
            for items in (entries, outcomes, skipped, findings)
        ]
        cells = tuple(
            _cell(*([i for i in items if i.get("viewport") == name] for items in mine), viewport=name)
            for name in names
        )
        rows.append(_row(run, vid, _cell(*mine), cells))

    fields = list(dict.fromkeys(r.field for r in rows if not r.control))
    return sorted(rows, key=lambda r: (not r.control, 0 if r.control else fields.index(r.field)))


def variant_counts(rows: Iterable[VariantRow]) -> dict[str, int]:
    """Rows by `count_key`; the counts add up to the number of rows."""
    counts: dict[str, int] = {}
    for row in rows:
        counts[row.count_key] = counts.get(row.count_key, 0) + 1
    return counts


def _row(run: dict, vid: str, worst: VariantCell, cells: tuple[VariantCell, ...]) -> VariantRow:
    fill = run.get("fill") or {}
    interact = run.get("interact") or {}
    control = vid == DEFAULT_VARIANT
    selector, override, change = lead_override(fill, interact)
    expected = override.get("expect")
    if control:
        expected = ACCEPTED if worst.verdict is not None else None
    return VariantRow(
        id=vid,
        control=control,
        field=selector,
        value=override.get("value"),
        expected=expected,
        fill=fill,
        status=run.get("status") or VARIANT_RAN,
        status_step=run.get("step_index"),
        status_reason=run.get("reason"),
        worst=worst,
        viewports=cells,
        console_errors=run.get("console_errors") or 0,
        page_errors=run.get("page_errors") or 0,
        failed_requests=run.get("failed_requests") or 0,
        security_fields=tuple(run.get("security") or ()),
        interact=interact,
        change=change,
        stop_screenshot=run.get("screenshot"),
    )


def _cell(
    entries: list[dict],
    outcomes: list[dict],
    skipped: list[dict],
    findings: list[dict],
    viewport: Optional[str] = None,
) -> VariantCell:
    judged = min(outcomes, key=lambda o: _OUTCOME_ORDER.get(o.get("verdict"), 99), default={})
    verdicts = [e.get("verdict") for e in entries]
    return VariantCell(
        viewport=viewport,
        verdict=judged.get("verdict"),
        outcome=judged.get("outcome"),
        outcome_field=judged.get("selector"),
        rule=judged.get("rule"),
        reason=judged.get("reason"),
        visual=min(verdicts, key=lambda v: VERDICT_ORDER.get(v, 99), default=None),
        skipped=skipped[0].get("reason") if skipped else None,
        security=min(
            (f.get("kind") for f in findings),
            key=lambda k: _SECURITY_ORDER.get(k, 99),
            default=None,
        ),
    )
