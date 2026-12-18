"""Data models for a rendered run report."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Optional

from ..compare import CompareResult
from .grid import VariantRow, variant_counts


NO_BASELINE = "no-baseline"
ASSERTION_FAILED = "assertion-failed"

OUTCOME_PASS = "pass"
ACCEPTED_INVALID = "accepted-invalid"
REJECTED_VALID = "rejected-valid"
OUTCOME_UNDETERMINED = "undetermined"
OUTCOME_ERROR = "error"

FINDING_VERDICTS = (ACCEPTED_INVALID, REJECTED_VALID, OUTCOME_ERROR)


@dataclass(frozen=True)
class ReportEntry:
    """One row in the report: a capture, its baseline status, and the comparison."""

    name: str
    step_index: int
    capture_path: str
    verdict: str
    baseline_path: Optional[str] = None
    diff_path: Optional[str] = None
    score: Optional[float] = None
    threshold: Optional[float] = None
    viewport: Optional[str] = None
    variant: Optional[str] = None

    @classmethod
    def from_compare(
        cls,
        *,
        name: str,
        step_index: int,
        capture_path: str,
        result: CompareResult,
        viewport: Optional[str] = None,
        variant: Optional[str] = None,
    ) -> "ReportEntry":
        return cls(
            name=name,
            step_index=step_index,
            capture_path=capture_path,
            verdict=result.verdict,
            baseline_path=result.baseline_path,
            diff_path=result.diff_path,
            score=result.score,
            threshold=result.threshold,
            viewport=viewport,
            variant=variant,
        )

    @classmethod
    def no_baseline(
        cls,
        *,
        name: str,
        step_index: int,
        capture_path: str,
        viewport: Optional[str] = None,
        variant: Optional[str] = None,
    ) -> "ReportEntry":
        return cls(
            name=name,
            step_index=step_index,
            capture_path=capture_path,
            verdict=NO_BASELINE,
            viewport=viewport,
            variant=variant,
        )

    def to_dict(self) -> dict:
        out = asdict(self)
        if self.variant is None:
            del out["variant"]
        return out


@dataclass
class Report:
    """The aggregate of a single run: per-capture entries + run-wide errors.

    `assertions` are the run's `expect` results, kept apart from the capture
    entries: their verdicts (`pass`, `assertion-failed`) are counted in
    `assertion_counts`, never in `verdict_counts`. `outcomes` are the run's
    expected-outcome results, counted by verdict in `outcome_counts`.
    `skipped_runs` are contexts the runner did not start because a rate
    limit was spent. `variants` is the grid of a test with variants, empty
    for any other; `variant_counts` counts its rows by security finding kind,
    then outcome verdict, then `clean` for a security payload row with no
    finding, else by why a row has none (`stopped`, `skipped`, `not-judged`).
    `security_findings` and `dialogs` are the run's, and are left out of
    `to_dict` when empty. So are `stops`, where a run of the flow stopped,
    each with the page it stopped on, and `strips`, the control's captures
    in step order for a flow that crossed pages or stopped (see `strip.py`).
    """

    test_name: str
    entries: list[ReportEntry] = field(default_factory=list)
    console_errors: list[dict] = field(default_factory=list)
    page_errors: list[str] = field(default_factory=list)
    failed_requests: list[dict] = field(default_factory=list)
    spam_checks: list[dict] = field(default_factory=list)
    blocked_requests: list[dict] = field(default_factory=list)
    sandbox_requests: list[dict] = field(default_factory=list)
    skipped_runs: list[dict] = field(default_factory=list)
    environment: Optional[dict] = None
    assertions: list[dict] = field(default_factory=list)
    outcomes: list[dict] = field(default_factory=list)
    novalidate: bool = False
    security_findings: list[dict] = field(default_factory=list)
    dialogs: list[dict] = field(default_factory=list)
    variants: list[VariantRow] = field(default_factory=list)
    stops: list[dict] = field(default_factory=list)
    strips: list[dict] = field(default_factory=list)
    output_dir: str = ""
    index_path: str = ""

    @property
    def verdict_counts(self) -> dict[str, int]:
        counts: dict[str, int] = {}
        for e in self.entries:
            counts[e.verdict] = counts.get(e.verdict, 0) + 1
        return counts

    @property
    def assertion_counts(self) -> dict[str, int]:
        counts: dict[str, int] = {}
        for a in self.assertions:
            verdict = str(a.get("verdict"))
            counts[verdict] = counts.get(verdict, 0) + 1
        return counts

    @property
    def failed_assertions(self) -> list[dict]:
        return [a for a in self.assertions if a.get("verdict") == ASSERTION_FAILED]

    @property
    def outcome_counts(self) -> dict[str, int]:
        counts: dict[str, int] = {}
        for o in self.outcomes:
            verdict = str(o.get("verdict"))
            counts[verdict] = counts.get(verdict, 0) + 1
        return counts

    @property
    def variant_counts(self) -> dict[str, int]:
        return variant_counts(self.variants)

    @property
    def findings(self) -> list[dict]:
        return [o for o in self.outcomes if o.get("verdict") in FINDING_VERDICTS]

    @property
    def has_errors(self) -> bool:
        return bool(self.console_errors or self.page_errors or self.failed_requests)

    def to_dict(self) -> dict:
        out = {
            "test_name": self.test_name,
            "entries": [e.to_dict() for e in self.entries],
            "console_errors": list(self.console_errors),
            "page_errors": list(self.page_errors),
            "failed_requests": list(self.failed_requests),
            "spam_checks": list(self.spam_checks),
            "blocked_requests": list(self.blocked_requests),
            "sandbox_requests": list(self.sandbox_requests),
            "skipped_runs": list(self.skipped_runs),
            "environment": self.environment,
            "assertions": list(self.assertions),
            "assertion_counts": self.assertion_counts,
            "outcomes": list(self.outcomes),
            "outcome_counts": self.outcome_counts,
            "novalidate": self.novalidate,
            "verdict_counts": self.verdict_counts,
            "output_dir": self.output_dir,
            "index_path": self.index_path,
        }
        if self.security_findings:
            out["security_findings"] = list(self.security_findings)
        if self.dialogs:
            out["dialogs"] = list(self.dialogs)
        if self.stops:
            out["stops"] = list(self.stops)
        if self.strips:
            out["strips"] = list(self.strips)
        if self.variants:
            out["variants"] = [v.to_dict() for v in self.variants]
            out["variant_counts"] = self.variant_counts
        return out
