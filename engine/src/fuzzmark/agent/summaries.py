"""Condense engine job events and reports into short, model-readable summaries."""

from __future__ import annotations

from typing import Any, Iterable, Optional

from ..report.grid import choice_text
from ..scanner.titles import page_title_suffix, short_title
from .values import is_long, preview

LIST_LIMIT = 10

PASS = "pass"
NO_BASELINE = "no-baseline"
ASSERTION_FAILED = "assertion-failed"
UNDETERMINED = "undetermined"
CONTROL = "default"
CONTROL_REJECTED = "control-rejected"
CHOICE_STOPS = ("option-not-offered", "radio-not-in-group")
FINDING_VERDICTS = ("accepted-invalid", "rejected-valid", "error")
SECURITY_KINDS = ("script-executed", "markup-injected", "sql-error")
CLEAN = "clean"


def run_progress(events: Iterable[dict]) -> dict:
    """Summarize a run job's events: steps done, captures taken, errors seen so far.

    A test with variants also says how many are done, the control included,
    and lists only its latest captures.
    """
    total = None
    viewports: list[str] = []
    done = 0
    current = None
    captures: list[str] = []
    counts = {"console_errors": 0, "page_errors": 0, "failed_requests": 0, "blocked_requests": 0,
              "sandbox_requests": 0}
    spam: list[dict] = []
    skipped: list[dict] = []
    assertions_failed = 0
    findings = 0
    security: dict[str, int] = {}
    dialogs = 0
    variants: list[str] = []
    variants_done = 0
    variant = None
    for e in events:
        kind = e.get("event")
        if kind == "started":
            total = e.get("total_steps")
            viewports = e.get("viewports") or []
            variants = e.get("variants") or []
        elif kind == "variant_started":
            variant = e.get("variant")
        elif kind in ("variant_finished", "variant_skipped"):
            variants_done += 1
            variant = None
        elif kind == "step_started":
            current = _step_label(e)
        elif kind == "step_finished":
            done += 1
            current = None
        elif kind == "capture":
            captures.append(_tagged(e.get("name"), e.get("viewport"), e.get("variant")))
        elif kind == "console_error":
            counts["console_errors"] += 1
        elif kind == "page_error":
            counts["page_errors"] += 1
        elif kind == "failed_request":
            counts["failed_requests"] += 1
        elif kind == "assertion" and e.get("verdict") == ASSERTION_FAILED:
            assertions_failed += 1
        elif kind == "outcome" and e.get("verdict") in FINDING_VERDICTS:
            findings += 1
        elif kind == "security_finding":
            key = str(e.get("kind"))
            security[key] = security.get(key, 0) + 1
        elif kind == "dialog":
            dialogs += 1
        elif kind == "spam_check" and e.get("outcome") not in ("retrying", "waiting_ahead"):
            item = {k: e.get(k) for k in ("selector", "wait_seconds", "outcome")}
            spam.append({**item, "variant": e["variant"]} if e.get("variant") else item)
        elif kind == "run_skipped":
            skipped.append(_prune({k: e.get(k) for k in ("variant", "viewport", "reason")}))
        elif kind == "blocked_request":
            counts["blocked_requests"] += 1
        elif kind == "sandbox_request":
            counts["sandbox_requests"] += 1
    out: dict[str, Any] = {"steps_done": done, "total_steps": total}
    if security:
        out["security_findings"] = sum(security.values())
        out["security_counts"] = _by_kind(security)
    if viewports:
        out["viewports"] = viewports
    if current:
        out["current_step"] = current
    if variants:
        out["variants_done"] = variants_done
        out["variants_total"] = len(variants)
        if variant:
            out["current_variant"] = variant
    out["captures"] = captures[-LIST_LIMIT:] if variants else captures
    if variants and len(captures) > LIST_LIMIT:
        out["captures_total"] = len(captures)
    out.update({k: v for k, v in counts.items() if v})
    if assertions_failed:
        out["assertions_failed"] = assertions_failed
    if findings:
        out["findings"] = findings
    if dialogs:
        out["dialogs"] = dialogs
    if spam:
        out["spam_checks"] = spam[-LIST_LIMIT:]
        if len(spam) > LIST_LIMIT:
            out["spam_checks_total"] = len(spam)
    if skipped:
        _capped(out, "skipped_runs", skipped)
    return out


def report_summary(body: dict) -> dict:
    """Summarize a `/api/projects/tests/report` response for the model.

    A test with variants can have hundreds of captures, so its `entries` hold
    only those that don't pass, and every list is capped with a total.
    """
    report = body.get("report") or {}
    rows = report.get("variants") or []
    by_id = {r.get("id"): r for r in rows}
    entries = []
    needs_review = []
    for e in report.get("entries") or []:
        if e.get("verdict") not in (PASS, NO_BASELINE):
            needs_review.append(_tagged(e.get("name"), e.get("viewport"), e.get("variant")))
        entries.append(_entry_item(e, named=bool(rows)))
    if rows:
        entries = sorted(
            (e for e in entries if e.get("verdict") != PASS),
            key=lambda e: e.get("verdict") == NO_BASELINE,
        )
    counts = report.get("verdict_counts") or {}
    out: dict[str, Any] = {
        "test": report.get("test_name"),
        "environment": _environment(report.get("environment")),
        **_security_summary(report, rows),
        "verdict_counts": counts,
        "needs_review": needs_review,
    }
    if rows:
        out.update(_variant_summary(report, rows))
        _capped(out, "needs_review", needs_review)
    if report.get("novalidate"):
        out["novalidate"] = True
    if counts.get(NO_BASELINE):
        out["note"] = (
            "no-baseline captures have nothing to compare against yet; once the user "
            "has looked at them they can be approved as baselines"
        )
    if rows:
        _capped(out, "entries", entries)
    else:
        out["entries"] = entries
    assertions = report.get("assertions") or []
    if assertions:
        out["assertion_counts"] = report.get("assertion_counts") or {}
        failed = [
            _prune(
                {
                    "step": a.get("step_index"),
                    "check": a.get("check"),
                    "viewport": a.get("viewport"),
                    "message": a.get("message"),
                }
            )
            for a in assertions
            if a.get("verdict") == ASSERTION_FAILED
        ]
        if failed:
            _capped(out, "failed_assertions", failed)
    outcomes = report.get("outcomes") or []
    if outcomes:
        out["outcome_counts"] = report.get("outcome_counts") or {}
        for key, verdicts in (("findings", FINDING_VERDICTS), ("undetermined", (UNDETERMINED,))):
            items = [
                _outcome_item(o, named=bool(rows), row=by_id.get(o.get("variant")))
                for o in outcomes
                if o.get("verdict") in verdicts
            ]
            if items:
                _capped(out, key, items)
        if any(o.get("reason") == CONTROL_REJECTED for o in outcomes):
            out["control_note"] = (
                "the form refused the flow's own values, the known-good control, so a "
                "refused variant with reason control-rejected says nothing about its "
                "value; fix the values in the flow and run again"
            )
        if any(o.get("reason") == "no-signal" for o in outcomes):
            out["outcome_note"] = (
                "undetermined outcomes with reason no-signal need a success selector or "
                "success text on the project; the user sets it"
            )
    for key in ("dialogs", "console_errors", "page_errors", "failed_requests", "spam_checks",
                "blocked_requests", "sandbox_requests", "skipped_runs"):
        items = report.get(key) or []
        if items:
            _capped(out, key, items)
    stops = [
        _prune({k: s.get(k) for k in ("step_index", "reason", "url", "variant", "viewport")})
        for s in report.get("stops") or []
    ]
    if stops:
        _capped(out, "stops", stops)
        if any(not s.get("variant") for s in stops):
            out["stop_note"] = (
                "the flow as written could not finish: a step could not run, so the run "
                "fails; the report shows the page it stopped on. Tell the user the step "
                "and reason; the page may have changed since the test was made"
            )
    skips = {s.get("reason") for s in report.get("skipped_runs") or []}
    if skips - {"control-stopped"}:
        out["skipped_note"] = (
            "some runs were not started because the site's spam protection or flood "
            "control would refuse every further submit there (spam-limit, rate-limited); "
            "tell the user, who can run again once the limit has passed"
        )
    if "control-stopped" in skips:
        out["control_stopped_note"] = (
            "the variants were not run (control-stopped) because the control could not "
            "finish its flow; fix that step first"
        )
    if report.get("blocked_requests"):
        out["blocked_note"] = (
            "requests to a known form vendor were not sent, on any environment, since "
            "the vendor's portal is production; letting them through is the user's "
            "decision, made with --allow-vendor-submit on the CLI or by naming a "
            "sandbox portal in the project's vendor_sandboxes"
        )
    if report.get("sandbox_requests"):
        out["sandbox_note"] = (
            "requests to a vendor portal the project names in vendor_sandboxes were "
            "sent; the user chose those portals as sandboxes"
        )
    out["report_html"] = body.get("index_path") or report.get("index_path")
    if body.get("baselines_dir"):
        out["baselines_dir"] = body["baselines_dir"]
    return _prune(out, keep=("needs_review", "verdict_counts"))


def _security_summary(report: dict, rows: list[dict]) -> dict:
    """Security findings, worst kind first and counted by kind, and what a `clean` row means."""
    findings = report.get("security_findings") or []
    out: dict[str, Any] = {}
    if findings:
        counts: dict[str, int] = {}
        for f in findings:
            counts[str(f.get("kind"))] = counts.get(str(f.get("kind")), 0) + 1
        out["security_counts"] = _by_kind(counts)
        order = {k: i for i, k in enumerate(SECURITY_KINDS)}
        ranked = sorted(
            enumerate(findings), key=lambda p: (order.get(p[1].get("kind"), 99), p[0])
        )
        _capped(out, "security_findings", [_security_item(f, named=bool(rows)) for _, f in ranked])
        out["security_note"] = (
            "each security finding is a payload Fuzzmark filled that did something in its "
            "own browser: script-executed ran its script, markup-injected reached the page "
            "as markup, sql-error brought a database error after its submit. A stored one "
            "fired on a later page than the one it was filled on, or came from an earlier "
            "run; one without a selector carries a token this run did not fill"
        )
    if any(r.get("security") == CLEAN for r in rows):
        out["clean_note"] = (
            "variant rows marked clean filled a security payload and no oracle fired; "
            "that is not proof the field is safe"
        )
    return out


def _security_item(f: dict, *, named: bool) -> dict:
    """One security finding: what fired, where, and the payload that did it."""
    value = f.get("value")
    return _prune(
        {
            "kind": f.get("kind"),
            "stored": True if f.get("stored") else None,
            "variant": (f.get("variant") or CONTROL) if named else None,
            "step": f.get("step_index"),
            "viewport": f.get("viewport"),
            "url": f.get("url"),
            "selector": f.get("selector"),
            "fill_step": f.get("fill_step_index"),
            "payload_variant": f.get("payload_variant") if named else None,
            "label": f.get("label"),
            "value": preview(value) if is_long(value) else value,
            "token": f.get("token"),
            "rule": f.get("rule"),
            "evidence": f.get("evidence"),
        }
    )


def _by_kind(counts: dict[str, int]) -> dict[str, int]:
    order = {k: i for i, k in enumerate(SECURITY_KINDS)}
    return {k: counts[k] for k in sorted(counts, key=lambda k: order.get(k, 99))}


def _variant_summary(report: dict, rows: list[dict]) -> dict:
    """What the grid says in counts: verdicts, why some have none, and who stopped."""
    out: dict[str, Any] = {"variant_counts": report.get("variant_counts") or {}}
    undetermined = [r.get("reason") for r in rows if r.get("verdict") == UNDETERMINED]
    skipped = [r.get("status_reason") for r in rows if r.get("status") == "skipped"]
    for key, reasons in (("undetermined_by_reason", undetermined), ("skipped_by_reason", skipped)):
        if reasons:
            out[key] = {str(r): reasons.count(r) for r in dict.fromkeys(reasons)}
    stopped = [_stopped_item(r) for r in rows if r.get("status") == "stopped"]
    if stopped:
        _capped(out, "stopped_variants", stopped)
    if any(r.get("status_reason") in CHOICE_STOPS for r in rows):
        out["choice_note"] = (
            "option-not-offered: the variant chose an option the select does not "
            "offer, which runs only on a test with novalidate, where the option is "
            "added so the server's own check is tested; ask the user before turning "
            "novalidate on, and never add an option yourself. radio-not-in-group: the "
            "chosen radio is not in the flow's radio group; take radios from "
            "suggest_values chips"
        )
    return out


def _stopped_item(r: dict) -> dict:
    """A stopped variant; one with interact overrides also says what it chose."""
    item: dict[str, Any] = {"variant": r.get("id"), "step": r.get("status_step"), "reason": r.get("status_reason")}
    if r.get("interact"):
        value = r.get("value")
        item.update(
            field=r.get("field"),
            value=preview(value) if is_long(value) else value,
            change=r.get("change"),
        )
    return _prune(item)


def _capped(out: dict, key: str, items: list) -> None:
    """Put the first `LIST_LIMIT` items under `key`, with a total when some are cut."""
    out[key] = items[:LIST_LIMIT]
    if len(items) > LIST_LIMIT:
        out[f"{key}_total"] = len(items)


def _entry_item(e: dict, *, named: bool) -> dict:
    """One capture; `named` says which variant took it, the control included."""
    return _prune(
        {
            "capture": e.get("name"),
            "variant": (e.get("variant") or CONTROL) if named else None,
            "viewport": e.get("viewport"),
            "verdict": e.get("verdict"),
            "score": _round(e.get("score")),
            "threshold": e.get("threshold"),
            "capture_path": e.get("capture_path"),
            "baseline_path": e.get("baseline_path"),
            "diff_path": e.get("diff_path"),
        }
    )


def _outcome_item(o: dict, *, named: bool, row: Optional[dict] = None) -> dict:
    return _prune(
        {
            "variant": (o.get("variant") or CONTROL) if named else None,
            "step": o.get("step_index"),
            "viewport": o.get("viewport"),
            "selector": o.get("selector"),
            "value": preview(o["value"]) if is_long(o.get("value")) else o.get("value"),
            "change": _choice_for(o.get("selector"), row),
            "expected": o.get("expected"),
            "outcome": o.get("outcome"),
            "verdict": o.get("verdict"),
            "rule": o.get("rule"),
            "evidence": o.get("evidence"),
            "reason": o.get("reason"),
            "screenshot_path": o.get("screenshot_path"),
        }
    )


def _choice_for(selector: Any, row: Optional[dict]) -> Optional[str]:
    """What a variant's interact override on `selector` did to a checkbox or
    radio, or `(empty option)`; a radio's override is found by the radio chosen."""
    interact = (row or {}).get("interact") or {}
    override = interact.get(selector) or next(
        (o for o in interact.values() if o.get("select") == selector), None
    )
    return choice_text(override) if override else None


def _environment(env: Any) -> Any:
    """The run's environment, host, and any allowances that were in force."""
    if not isinstance(env, dict) or not env.get("environment"):
        return None
    out = {k: env.get(k) for k in ("environment", "host", "source")}
    allowed = [
        k for k in ("allow_submit", "allow_security", "allow_vendor_submit") if env.get(k)
    ]
    if allowed:
        out["allowed"] = allowed
    if env.get("vendor_sandboxes"):
        out["vendor_sandboxes"] = list(env["vendor_sandboxes"])
    return out


def _step_label(e: dict) -> str:
    label = f"#{e.get('index')} {e.get('kind')}"
    if e.get("variant"):
        label = f"{label}[{e['variant']}]"
    return f"{label} @{e['viewport']}" if e.get("viewport") else label


def _tagged(name: Any, viewport: Any, variant: Any = None) -> str:
    if variant:
        name = f"{name}[{variant}]"
    return f"{name}@{viewport}" if viewport else str(name)


def _round(value: Any) -> Any:
    return round(value, 5) if isinstance(value, float) else value


def _prune(value: dict, keep: tuple[str, ...] = ()) -> dict:
    return {k: v for k, v in value.items() if k in keep or v not in (None, [], {})}


def scan_progress(events: Iterable[dict]) -> dict:
    """Summarize a scan job's events: pages visited and skipped so far."""
    out: dict[str, Any] = {"pages_found": 0, "pages_skipped": 0}
    for e in events:
        kind = e.get("event")
        if kind == "started":
            out["max_pages"] = e.get("max_pages")
            out["max_depth"] = e.get("max_depth")
        elif kind == "page_found":
            out["pages_found"] += 1
            out["last_page"] = e.get("url")
        elif kind == "page_skipped":
            out["pages_skipped"] += 1
    return out


def _login_note(site_map: dict, pages: list[dict]) -> Optional[str]:
    """Say what a login kept the scan from reaching, or None when nothing did."""
    if site_map.get("login_expired"):
        return (
            "the project's saved login has expired, so this scan saw only public pages; "
            "ask the user to log in again on the app's project screen"
        )
    hidden = sum(1 for p in pages if p.get("access") == "login-required")
    if not hidden:
        return None
    if site_map.get("logged_in"):
        return f"{hidden} page(s) asked for a login although the scan was logged in"
    return (
        f"{hidden} page(s) need a login; the user can log in on the app's project screen "
        "and scan again"
    )


def scan_summary(site_map: dict) -> dict:
    """Summarize a finished scan's site map: every page, its title without
    the site name the titles share, and skips grouped by reason."""
    suffix = page_title_suffix(site_map)
    pages = [
        _prune(
            {
                "url": p.get("url"),
                "title": short_title(p.get("title"), suffix),
                "depth": p.get("depth"),
                "ctas": len(p.get("ctas") or []),
                "error": p.get("error"),
                "status": p.get("status"),
                "access": p.get("access"),
                "source": p.get("source"),
            }
        )
        for p in site_map.get("pages") or []
    ]
    skipped: dict[str, int] = {}
    for s in site_map.get("skipped") or []:
        reason = str(s.get("reason"))
        skipped[reason] = skipped.get(reason, 0) + 1
    return _prune(
        {
            "base_url": site_map.get("base_url"),
            "page_count": len(pages),
            "pages": pages,
            "skipped_by_reason": skipped,
            "logged_in": bool(site_map.get("logged_in")),
            "login_note": _login_note(site_map, pages),
            "sitemaps": site_map.get("sitemaps"),
            "refused_pages": site_map.get("refused_pages"),
        },
        keep=("pages",),
    )
