"""Run a web Test, render its report, and reduce it to a pass/fail gate.

CI entrypoint: composes `driver.run_flow` + `report.render_report` and treats
any non-`pass` verdict (including `no-baseline`) as a failure. The `run_flow`
call goes through a module-level injection seam so tests exercise the
orchestrator without a browser.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

from .compare import DEFAULT_THRESHOLD, MaskRegion, PASS
from .driver import (
    FINDING_VERDICTS,
    VARIANT_STOPPED,
    VERDICT_UNDETERMINED,
    Guard,
    OutcomeConfig,
    RunResult,
    Test,
    run_flow as _real_run_flow,
)
from .report import Report, render_report


_run_flow = _real_run_flow


@dataclass(frozen=True)
class CheckResult:
    """The outcome of `check_test`: the run, the report, and the gate."""

    run: RunResult
    report: Report
    failing: tuple[str, ...]
    failed_assertions: tuple[str, ...] = ()
    findings: tuple[str, ...] = ()
    undetermined: tuple[str, ...] = ()
    skipped: tuple[str, ...] = ()
    stopped: tuple[str, ...] = ()

    @property
    def passed(self) -> bool:
        return (
            not self.failing
            and not self.failed_assertions
            and not self.findings
            and not self.run.control_stopped
        )


def check_test(
    test: Test,
    out_dir: str | Path,
    *,
    report_dir: str | Path,
    baselines_dir: str | Path | None = None,
    threshold: float = DEFAULT_THRESHOLD,
    masks: dict[str, list[MaskRegion]] | None = None,
    viewport: tuple[int, int] = (1280, 800),
    headless: bool = True,
    slow_mo_ms: int = 0,
    session: str | None = None,
    guard: Guard | None = None,
    outcome_config: OutcomeConfig | None = None,
) -> CheckResult:
    """Run `test`, render the HTML report, return the gate result.

    Args:
        test: A validated `Test`.
        out_dir: Where per-capture PNGs land (see `run_flow`).
        report_dir: Where the static HTML report (and copied images) lands.
        baselines_dir: Approved-baselines directory. Captures with no matching
            baseline produce a `no-baseline` verdict and fail the gate.
        threshold: SSIM threshold for `render_report`.
        masks: Per-capture-name mask regions blanked before scoring.
        viewport: Ignored when `test.viewports` is set; otherwise the size to
            render at.
        headless: Passed to `run_flow`.
        slow_mo_ms: Passed to `run_flow`.
        session: Playwright storage_state path; `test.session` still wins.
        guard: Passed to `run_flow`; it raises `GuardRefused` before any
            capture when the run may not submit or fuzz on the target.
        outcome_config: Passed to `run_flow`: the project's success signals.

    Returns:
        A `CheckResult`. `passed` is True iff every report entry is `pass`,
        no `expect` step failed, and no expected outcome is a finding
        (`accepted-invalid`, `rejected-valid`, or `error`). `failing` lists
        the names of non-pass captures in report order; `failed_assertions`
        describes each failed check as `step <index> <check>`; `findings`
        describes each finding as `step <index> <verdict>` and `undetermined`
        each undetermined outcome as `step <index> undetermined (<reason>)`,
        which does not fail the gate. `skipped` describes each context the
        runner did not start as `step <index> skipped (<reason>)`, which does
        not fail it either. `stopped` lists each variant whose flow could
        not go on as `step <index> stopped[<variant>]`, or for a test
        without variants each context as `step <index> stopped`; a variant's
        stop does not fail the gate, but the control's does. A finding in any
        variant fails the gate, the control included, and so does a security
        finding, listed as `step <index> <kind>`. Labels are tagged
        `[<variant>]` and `@<viewport>` when set.
    """
    run = _run_flow(
        test,
        out_dir,
        viewport=viewport,
        headless=headless,
        slow_mo_ms=slow_mo_ms,
        session=session,
        guard=guard,
        outcome_config=outcome_config,
    )
    report = render_report(
        run.to_dict(),
        report_dir,
        baselines_dir=baselines_dir,
        threshold=threshold,
        masks=masks,
    )
    failing = tuple(
        f"{e.name}[{e.variant}]" if e.variant else e.name
        for e in report.entries
        if e.verdict != PASS
    )
    failed_assertions = tuple(_assertion_label(a) for a in report.failed_assertions)
    findings = tuple(
        _tag(f"step {o.get('step_index')} {o.get('verdict')}", o)
        for o in report.outcomes
        if o.get("verdict") in FINDING_VERDICTS
    )
    findings += tuple(
        _tag(f"step {f.get('step_index')} {f.get('kind')}", f)
        for f in report.security_findings
    )
    undetermined = tuple(
        _tag(f"step {o.get('step_index')} undetermined ({o.get('reason')})", o)
        for o in report.outcomes
        if o.get("verdict") == VERDICT_UNDETERMINED
    )
    skipped = tuple(
        _tag(f"step {s.get('step_index')} skipped ({s.get('reason')})", s)
        for s in report.skipped_runs
    )
    stopped = tuple(
        f"step {v.step_index} stopped[{v.id}]"
        for v in run.variants
        if v.status == VARIANT_STOPPED
    )
    if not run.variants:
        stopped += tuple(
            _tag(f"step {s.step_index} stopped", {"viewport": s.viewport}) for s in run.stops
        )
    return CheckResult(
        run=run,
        report=report,
        failing=failing,
        failed_assertions=failed_assertions,
        findings=findings,
        undetermined=undetermined,
        skipped=skipped,
        stopped=stopped,
    )


def _assertion_label(a: dict) -> str:
    return _tag(f"step {a.get('step_index')} {a.get('check')}", a)


def _tag(label: str, item: dict) -> str:
    if item.get("variant"):
        label = f"{label}[{item['variant']}]"
    return f"{label}@{item['viewport']}" if item.get("viewport") else label
