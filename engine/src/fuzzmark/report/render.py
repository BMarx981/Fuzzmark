"""Render a run's captures, baselines, diffs, and errors as a static HTML report.

Pure: takes a RunResult-shaped dict in, writes files to disk, returns a Report.
The HTML is self-contained — all assets (capture/baseline/diff PNGs) are copied
into the output directory, so the report folder is portable and trivially
served from any static host.

Captures tagged with a `viewport` are grouped under per-viewport sections with
their own verdict summaries; untagged captures render in a single flat list as
before. A test with variants puts their grid first and groups captures by
variant instead. Security findings come first, one card each, linked to the
capture nearest where they fired. A flow that crossed pages or stopped gets
a strip of the control's captures in step order, ending with the page it
stopped on, if it did; that screenshot is shown, never compared.
"""

from __future__ import annotations

import html
import shutil
from pathlib import Path
from typing import Callable, Iterable, Optional

from ..baselines import baseline_path as baseline_target_path
from ..compare import DEFAULT_THRESHOLD, MaskRegion, compare_images
from ..driver.models import DEFAULT_VARIANT, VARIANT_RAN, VARIANT_SKIPPED, VARIANT_STOPPED
from ..driver.oracles import MARKUP_INJECTED, SCRIPT_EXECUTED, SECURITY_KINDS, SQL_ERROR
from .grid import CLEAN, NOT_JUDGED, VERDICT_ORDER, VariantCell, VariantRow, choice_text, variant_grid
from .strip import STRIP_STOP, page_strips
from .models import (
    ACCEPTED_INVALID,
    ASSERTION_FAILED,
    FINDING_VERDICTS,
    OUTCOME_ERROR,
    OUTCOME_PASS,
    OUTCOME_UNDETERMINED,
    REJECTED_VALID,
    Report,
    ReportEntry,
)


_IMAGES_SUBDIR = "images"


def render_report(
    run_result: dict,
    output_dir: str | Path,
    *,
    baselines_dir: str | Path | None = None,
    threshold: float = DEFAULT_THRESHOLD,
    masks: dict[str, list[MaskRegion]] | None = None,
) -> Report:
    """Build the report directory and return the populated `Report` model.

    Args:
        run_result: A `RunResult.to_dict()` shape — `test_name`, `captures`,
            `console_errors`, `page_errors`, `failed_requests`, and
            optionally `spam_checks`.
        output_dir: Destination directory; created if missing. Existing files
            are overwritten so re-running is idempotent.
        baselines_dir: Optional directory of approved baselines. Untagged
            captures resolve to `<baselines>/<name>.png`; viewport-tagged
            captures resolve to `<baselines>/<viewport>/<name>.png`, and a
            variant's nest again under `@<test>/<variant>/`. Captures without
            a matching baseline are recorded with the `no-baseline` verdict.
        threshold: SSIM threshold passed to the comparison engine.
        masks: Optional map of capture name → list of `MaskRegion` blanked on
            both baseline and capture before scoring. Applies to every viewport
            of that capture name.
    """
    out_dir = Path(output_dir)
    images_dir = out_dir / _IMAGES_SUBDIR
    images_dir.mkdir(parents=True, exist_ok=True)

    baselines = Path(baselines_dir) if baselines_dir is not None else None
    masks_by_name = masks
    entries = [
        _build_entry(
            capture,
            images_dir,
            baselines,
            threshold,
            test_name=run_result.get("test_name") or "",
            masks=_masks_for(capture, masks_by_name),
        )
        for capture in run_result.get("captures", [])
    ]
    copied: dict[str, str] = {}
    stops = [_copy_stop(s, images_dir, copied) for s in run_result.get("stops") or []]
    runs = [
        {**r, "screenshot": _copy_image(r["screenshot"], images_dir, copied)}
        if r.get("screenshot")
        else r
        for r in run_result.get("variants") or []
    ]

    report = Report(
        test_name=run_result.get("test_name", ""),
        entries=entries,
        console_errors=list(run_result.get("console_errors", [])),
        page_errors=list(run_result.get("page_errors", [])),
        failed_requests=list(run_result.get("failed_requests", [])),
        spam_checks=list(run_result.get("spam_checks", [])),
        blocked_requests=list(run_result.get("blocked_requests", [])),
        sandbox_requests=list(run_result.get("sandbox_requests", [])),
        skipped_runs=list(run_result.get("skipped_runs", [])),
        environment=run_result.get("environment"),
        assertions=list(run_result.get("assertions", [])),
        outcomes=[_copy_outcome(o, images_dir) for o in run_result.get("outcomes", [])],
        novalidate=bool(run_result.get("novalidate")),
        security_findings=list(run_result.get("security_findings") or []),
        dialogs=list(run_result.get("dialogs") or []),
        variants=variant_grid(
            runs,
            [e.to_dict() for e in entries],
            run_result.get("outcomes") or [],
            run_result.get("skipped_runs") or [],
            run_result.get("security_findings") or [],
        ),
        stops=stops,
        strips=page_strips(
            run_result.get("captures", []), [e.to_dict() for e in entries], stops
        ),
        output_dir=str(out_dir),
    )

    index_path = out_dir / "index.html"
    index_path.write_text(_render_html(report), encoding="utf-8")
    report.index_path = str(index_path)
    return report


def _copy_outcome(outcome: dict, images_dir: Path) -> dict:
    """Copy an outcome's screenshot into the report and point the entry at the copy."""
    src = outcome.get("screenshot_path")
    if not src or not Path(src).exists():
        return dict(outcome)
    key = _image_key(
        f"outcome-step-{outcome.get('step_index')}",
        outcome.get("viewport"),
        outcome.get("variant"),
    )
    dst = images_dir / f"{key}.png"
    shutil.copyfile(src, dst)
    return {**outcome, "screenshot_path": str(dst)}


def _copy_stop(stop: dict, images_dir: Path, copied: dict[str, str]) -> dict:
    """Copy the page a stop stopped on into the report and point the record at the copy."""
    src = stop.get("screenshot_path")
    if not src:
        return dict(stop)
    return {**stop, "screenshot_path": _copy_image(src, images_dir, copied, stop)}


def _copy_image(
    src: str, images_dir: Path, copied: dict[str, str], stop: Optional[dict] = None
) -> Optional[str]:
    """Copy a stop's screenshot once; None when the file is gone."""
    if src in copied:
        return copied[src]
    if not Path(src).exists():
        return None
    stop = stop or {}
    key = _image_key(
        f"stopped-step-{stop.get('step_index', len(copied))}",
        stop.get("viewport"),
        stop.get("variant"),
    )
    dst = images_dir / f"{key}.png"
    shutil.copyfile(src, dst)
    copied[src] = str(dst)
    return str(dst)


def _masks_for(
    capture: dict, override: dict[str, list[MaskRegion]] | None
) -> list[MaskRegion] | None:
    """Return masks for one capture: CLI override per-capture name wins, else the per-capture list from the run result."""
    if override is not None and capture["name"] in override:
        return override[capture["name"]]
    raw = capture.get("masks")
    if not raw:
        return None
    return [MaskRegion(**m) for m in raw]


def _image_key(name: str, viewport: Optional[str], variant: Optional[str] = None) -> str:
    key = f"{viewport}__{name}" if viewport else name
    return f"@{variant}__{key}" if variant else key


def _build_entry(
    capture: dict,
    images_dir: Path,
    baselines_dir: Path | None,
    threshold: float,
    *,
    test_name: str,
    masks: list[MaskRegion] | None = None,
) -> ReportEntry:
    name = capture["name"]
    step_index = capture["step_index"]
    viewport = capture.get("viewport") or None
    variant = capture.get("variant") or None
    src = Path(capture["screenshot_path"])
    image_key = _image_key(name, viewport, variant)
    capture_dst = images_dir / f"{image_key}.png"
    shutil.copyfile(src, capture_dst)

    baseline_src: Path | None = None
    if baselines_dir is not None:
        candidate = baseline_target_path(
            baselines_dir, name, viewport=viewport, variant=variant, test_name=test_name
        )
        if candidate.exists():
            baseline_src = candidate

    if baseline_src is None:
        return ReportEntry.no_baseline(
            name=name,
            step_index=step_index,
            capture_path=str(capture_dst),
            viewport=viewport,
            variant=variant,
        )

    baseline_dst = images_dir / f"{image_key}__baseline.png"
    diff_dst = images_dir / f"{image_key}__diff.png"
    shutil.copyfile(baseline_src, baseline_dst)
    result = compare_images(
        baseline_dst,
        capture_dst,
        threshold=threshold,
        diff_path=diff_dst,
        masks=masks,
    )
    return ReportEntry.from_compare(
        name=name,
        step_index=step_index,
        capture_path=str(capture_dst),
        result=result,
        viewport=viewport,
        variant=variant,
    )


def _ordered(entries: Iterable[ReportEntry]) -> list[ReportEntry]:
    return sorted(
        entries, key=lambda e: (VERDICT_ORDER.get(e.verdict, 99), e.step_index)
    )


def _rel(path: str, base: Path) -> str:
    try:
        return str(Path(path).resolve().relative_to(base.resolve()))
    except ValueError:
        return path


def _group_entries(
    entries: list[ReportEntry],
) -> list[tuple[Optional[str], list[ReportEntry]]]:
    """Return entries grouped by viewport, preserving first-seen order.

    A single None group means no entry was viewport-tagged — render flat.
    """
    order: list[Optional[str]] = []
    buckets: dict[Optional[str], list[ReportEntry]] = {}
    for e in entries:
        key = e.viewport
        if key not in buckets:
            buckets[key] = []
            order.append(key)
        buckets[key].append(e)
    return [(k, buckets[k]) for k in order]


def _counts(entries: Iterable[ReportEntry]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for e in entries:
        counts[e.verdict] = counts.get(e.verdict, 0) + 1
    return counts


def _summary_chips(counts: dict[str, int]) -> str:
    return "".join(
        f'<span class="chip chip-{html.escape(v)}">{html.escape(v)} '
        f'<b>{counts[v]}</b></span>'
        for v in sorted(counts, key=lambda k: VERDICT_ORDER.get(k, 99))
    )


def _render_html(report: Report) -> str:
    base = Path(report.output_dir)
    title = html.escape(report.test_name or "Fuzzmark report")
    overall_chips = _summary_chips(report.verdict_counts)
    groups = _group_entries(report.entries)
    grouped = len(groups) > 1 or (groups and groups[0][0] is not None)
    anchored = bool(report.security_findings)

    if report.variants:
        sections = _render_grid(report) + "\n".join(
            _render_variant_group(row, report.entries, base, anchored) for row in report.variants
        )
    elif grouped:
        sections = "\n".join(_render_viewport_group(vp, es, base, anchored) for vp, es in groups)
    else:
        entries = groups[0][1] if groups else []
        sections = "\n".join(_render_entry(e, base, anchored=anchored) for e in _ordered(entries))

    errors_html = (
        _render_dialogs(report)
        + _render_outcomes(report, base)
        + _render_assertions(report)
        + _render_errors(report)
        + _render_spam_checks(report)
        + _render_blocked_requests(report)
        + _render_sandbox_requests(report)
    )

    return _PAGE.format(
        title=title,
        summary=_security_chips(report)
        + overall_chips
        + _assertion_chips(report)
        + _outcome_chips(report),
        environment=_render_environment(report),
        security=_render_security(report, base) + _render_strips(report, base),
        sections=sections or '<p class="empty">No captures in this run.</p>',
        errors=errors_html,
    )


def _render_strips(report: Report, base: Path) -> str:
    """The control's pages in step order, and where it stopped."""
    if not report.strips:
        return ""
    parts = ['<section class="errors strips" id="pages"><h2>Pages</h2>']
    for strip in report.strips:
        if strip.get("viewport"):
            parts.append(f'<h3>{html.escape(strip["viewport"])}</h3>')
        figures = []
        for item in strip["items"]:
            where = f'step {item["step_index"]} &middot; {html.escape(_path_of(item.get("url")))}'
            if item["kind"] == STRIP_STOP:
                shot = item.get("screenshot_path")
                picture = (
                    _img(shot, base, "the page it stopped on")
                    if shot
                    else '<div class="no-shot">no screenshot</div>'
                )
                figures.append(
                    f'<figure class="stop">{picture}<figcaption>{where}<br>'
                    f'<b>Stopped:</b> {html.escape(item.get("reason") or "")}</figcaption></figure>'
                )
            else:
                verdict = item.get("verdict")
                figures.append(
                    f'<figure>{_img(item["capture_path"], base, html.escape(item["name"]))}'
                    f'<figcaption>{where}<br>{html.escape(item["name"])} {_visual_chip(verdict)}'
                    "</figcaption></figure>"
                )
        parts.append('<div class="strip">' + '<span class="arrow">&rarr;</span>'.join(figures) + "</div>")
    parts.append("</section>")
    return "".join(parts)


def _path_of(url: Optional[str]) -> str:
    """A URL's path and query, without its scheme and host."""
    if not url:
        return ""
    rest = url.split("://", 1)[-1]
    slash = rest.find("/")
    return rest[slash:] if slash >= 0 else "/"


def _render_viewport_group(
    viewport: Optional[str], entries: list[ReportEntry], base: Path, anchored: bool = False
) -> str:
    label = html.escape(viewport or "default")
    counts = _counts(entries)
    chips = _summary_chips(counts)
    body = "\n".join(_render_entry(e, base, anchored=anchored) for e in _ordered(entries))
    return (
        '<section class="viewport-group">'
        f'<header class="viewport-head"><h2>{label}</h2>'
        f'<div class="summary">{chips}</div></header>'
        f'{body}'
        '</section>'
    )


def _render_variant_group(
    row: VariantRow, entries: list[ReportEntry], base: Path, anchored: bool = False
) -> str:
    """One variant's captures, where its grid row links to; nothing without any."""
    mine = [e for e in entries if (e.variant or DEFAULT_VARIANT) == row.id]
    if not mine:
        return ""
    body = "\n".join(
        _render_entry(e, base, name_viewport=True, anchored=anchored) for e in _ordered(mine)
    )
    return (
        f'<section class="viewport-group" id="variant-{html.escape(row.id)}">'
        f'<header class="viewport-head"><h2>{_row_name(row)}</h2>'
        f'<div class="summary">{_summary_chips(_counts(mine))}</div></header>'
        f"{body}</section>"
    )


_ROW_COUNT_TEXT = {
    CLEAN: "clean: no oracle fired",
    NOT_JUDGED: "no expectation",
    VARIANT_STOPPED: "stopped",
    VARIANT_SKIPPED: "skipped",
}


def _render_grid(report: Report) -> str:
    """The table of variants: the control, then one group of rows per field."""
    with_captures = {e.variant or DEFAULT_VARIANT for e in report.entries}
    with_outcomes = {o.get("variant") or DEFAULT_VARIANT for o in report.outcomes}
    bodies = []
    group: list[str] = []
    previous: object = object()
    for row in report.variants:
        key = (row.control, row.field)
        if key != previous:
            if group:
                bodies.append(f"<tbody>{''.join(group)}</tbody>")
            group = []
            if not row.control:
                group.append(
                    f'<tr class="field"><th colspan="8">{html.escape(row.field or "")}</th></tr>'
                )
            previous = key
        group.append(
            _render_grid_row(row, row.id in with_captures, row.id in with_outcomes, Path(report.output_dir))
        )
    bodies.append(f"<tbody>{''.join(group)}</tbody>")

    counts = report.variant_counts
    order = [
        *SECURITY_KINDS, *_OUTCOME_VERDICT_TEXT, CLEAN, NOT_JUDGED, VARIANT_STOPPED, VARIANT_SKIPPED
    ]
    chips = "".join(
        f'<span class="chip {_count_chip_class(key)}">'
        f"{html.escape(_count_text(key))} <b>{counts[key]}</b></span>"
        for key in order
        if counts.get(key)
    )
    return (
        '<section class="errors variants" id="variants"><h2>Variants</h2>'
        f'<div class="summary">{chips}</div>'
        "<table><thead><tr><th>variant</th><th>value</th><th>expected</th><th>outcome</th>"
        "<th>verdict</th><th>visual</th><th>errors</th><th>run</th></tr></thead>"
        f"{''.join(bodies)}</table></section>"
    )


def _count_text(key: str) -> str:
    return _OUTCOME_VERDICT_TEXT.get(key) or _ROW_COUNT_TEXT.get(key) or key


def _count_chip_class(key: str) -> str:
    if key in SECURITY_KINDS or key == CLEAN:
        return f"chip-security-{key}"
    return f"chip-outcome-{key}"


def _render_grid_row(row: VariantRow, has_captures: bool, has_outcomes: bool, base: Path) -> str:
    name = _row_name(row)
    if has_captures:
        name = f'<a href="#variant-{html.escape(row.id)}">{name}</a>'
    verdict = _cell_html(row, lambda c: _outcome_chip(c.verdict))
    if has_outcomes:
        verdict = f'<a href="#outcome-{html.escape(row.id)}">{verdict}</a>'
    security = _security_cell(row)
    if security:
        verdict = f"{verdict}{security}" if row.worst.verdict is not None else security
    finding = (
        " finding"
        if row.worst.verdict in FINDING_VERDICTS or row.worst.security is not None
        else ""
    )
    cells = (
        name,
        _value_html(row),
        html.escape(row.expected or ""),
        _cell_html(row, lambda c: _outcome_html(row, c)),
        verdict,
        _cell_html(row, lambda c: _visual_chip(c.visual)),
        html.escape(_errors_text(row)),
        _status_html(row, base),
    )
    return f'<tr class="{html.escape(row.status)}{finding}">' + "".join(
        f"<td>{c}</td>" for c in cells
    ) + "</tr>"


def _security_cell(row: VariantRow) -> str:
    """The row's security verdict: a chip per viewport where they differ, linked to the cards."""
    if row.security is None:
        return ""
    if row.worst.security is None:
        return _security_chip(CLEAN)
    chips = _cell_html(row, lambda c: _security_chip(c.security))
    return f'<a href="#security-{html.escape(row.id)}">{chips}</a>'


def _security_chip(kind: Optional[str]) -> str:
    if kind is None:
        return ""
    text = _ROW_COUNT_TEXT[CLEAN] if kind == CLEAN else kind
    return f'<span class="chip chip-security-{html.escape(kind)}">{html.escape(text)}</span>'


def _cell_html(row: VariantRow, show: Callable[[VariantCell], str]) -> str:
    """What `show` gives for the row, or one line per viewport where they differ."""
    if len({show(c) for c in row.viewports}) < 2:
        return show(row.worst)
    return "".join(
        f'<div><span class="at">{html.escape(c.viewport or "")}</span> {show(c) or "&ndash;"}</div>'
        for c in row.viewports
    )


def _row_name(row: VariantRow) -> str:
    return "control" if row.control else html.escape(row.id)


def _value_html(row: VariantRow) -> str:
    if row.control:
        return '<span class="note">as written</span>'
    lines = [html.escape(row.change if row.change is not None else _value_text(row.value))]
    others = [(sel, _value_text(o.get("value"))) for sel, o in row.fill.items() if sel != row.field]
    others += [
        (sel, choice_text(o) or _value_text(o.get("value")))
        for sel, o in row.interact.items()
        if sel != row.field
    ]
    lines += [f'<div class="note">{html.escape(sel)}: {html.escape(text)}</div>' for sel, text in others]
    return "".join(lines)


def _value_text(value: Optional[str]) -> str:
    return repr(value) if value else "(blank)"


def _outcome_html(row: VariantRow, cell: VariantCell) -> str:
    if cell.outcome is None:
        return ""
    text = html.escape(cell.outcome)
    if row.field and cell.outcome_field and cell.outcome_field != row.field:
        text += f" on {html.escape(cell.outcome_field)}"
    why = cell.reason or cell.rule
    return f'{text} <span class="note">{html.escape(why)}</span>' if why else text


def _outcome_chip(verdict: Optional[str]) -> str:
    if verdict is None:
        return ""
    text = _OUTCOME_VERDICT_TEXT.get(verdict, verdict)
    return f'<span class="chip chip-outcome-{html.escape(verdict)}">{html.escape(text)}</span>'


def _visual_chip(verdict: Optional[str]) -> str:
    if verdict is None:
        return ""
    return f'<span class="chip chip-{html.escape(verdict)}">{html.escape(verdict)}</span>'


def _errors_text(row: VariantRow) -> str:
    counts = (
        (row.console_errors, "console"),
        (row.page_errors, "page"),
        (row.failed_requests, "request"),
    )
    return ", ".join(f"{n} {what}" for n, what in counts if n) or "0"


def _status_html(row: VariantRow, base: Path) -> str:
    """The row's run status, with the page a stopped row stopped on."""
    text = html.escape(_status_text(row))
    if row.stop_screenshot:
        link = html.escape(_rel(row.stop_screenshot, base))
        text += f' <a href="{link}">page it stopped on</a>'
    return text


def _status_text(row: VariantRow) -> str:
    reason = _SKIP_REASON_TEXT.get(row.status_reason or "", row.status_reason)
    if row.status != VARIANT_RAN:
        step = "" if row.status_step is None else f" at step {row.status_step}"
        return f"{row.status}{step}" + (f": {reason}" if reason else "")
    skipped = [
        f"{c.viewport}: {_SKIP_REASON_TEXT.get(c.skipped, c.skipped)}"
        for c in row.viewports
        if c.skipped
    ]
    return f"ran; skipped at {'; '.join(skipped)}" if skipped else "ran"


_SECURITY_KIND_TEXT = {
    SCRIPT_EXECUTED: "the payload's script ran",
    MARKUP_INJECTED: "the payload reached the page as markup",
    SQL_ERROR: "a database error appeared after the payload was sent",
}


def _security_chips(report: Report) -> str:
    counts: dict[str, int] = {}
    for f in report.security_findings:
        kind = str(f.get("kind"))
        counts[kind] = counts.get(kind, 0) + 1
    return "".join(
        f'<span class="chip chip-security-{html.escape(kind)}">'
        f"{html.escape(kind)} <b>{counts[kind]}</b></span>"
        for kind in sorted(counts, key=lambda k: (SECURITY_KINDS + (k,)).index(k))
    )


def _render_security(report: Report, base: Path) -> str:
    """One card per security finding, worst kind first; nothing when none fired."""
    if not report.security_findings:
        return ""
    order = {kind: i for i, kind in enumerate(SECURITY_KINDS)}
    findings = sorted(
        enumerate(report.security_findings),
        key=lambda p: (order.get(p[1].get("kind"), 99), p[0]),
    )
    anchored: set[str] = set()
    cards = []
    for _, f in findings:
        anchor = ""
        vid = f.get("variant") or DEFAULT_VARIANT
        if report.variants and vid not in anchored:
            anchored.add(vid)
            anchor = f' id="security-{html.escape(vid)}"'
        cards.append(_security_card(f, report.entries, base, anchor))
    return (
        '<section class="errors security"><h2>Security findings</h2>'
        f"{''.join(cards)}"
        '<p class="hint">A finding means a payload Fuzzmark filled did something in its own '
        "browser. A field without one is not proven safe.</p></section>"
    )


def _security_card(f: dict, entries: list[ReportEntry], base: Path, anchor: str) -> str:
    kind = str(f.get("kind") or "")
    stored = '<span class="chip chip-stored">stored</span>' if f.get("stored") else ""
    rows = []
    if f.get("selector"):
        field = html.escape(str(f["selector"]))
        if f.get("fill_step_index") is not None:
            field += f' <span class="note">filled at step {html.escape(str(f["fill_step_index"]))}'
            if f.get("payload_variant"):
                field += f' [{html.escape(str(f["payload_variant"]))}]'
            field += "</span>"
        rows.append(("field", field))
    else:
        rows.append(("field", '<span class="note">a token this run did not fill</span>'))
    if f.get("label") or f.get("value"):
        payload = html.escape(str(f.get("label") or ""))
        if f.get("value"):
            payload += f" <code>{html.escape(str(f['value']))}</code>"
        rows.append(("payload", payload))
    if f.get("token"):
        rows.append(("token", f"<code>{html.escape(str(f['token']))}</code>"))
    seen = _step_label(f)
    if f.get("viewport"):
        seen += f" at {f['viewport']}"
    rows.append(("seen", html.escape(f"step {seen}")))
    rows.append(("page", html.escape(str(f.get("url") or ""))))
    evidence = f"<code>{html.escape(str(f.get('evidence') or ''))}</code>"
    if f.get("rule"):
        evidence = f"[{html.escape(str(f['rule']))}] {evidence}"
    rows.append(("evidence", evidence))
    entry = _nearest_entry(f, entries)
    if entry is not None:
        rows.append(
            (
                "capture",
                f'<a href="#{_entry_anchor(entry)}">{html.escape(_entry_name(entry))}</a>',
            )
        )
    table = "".join(f"<tr><th>{k}</th><td>{v}</td></tr>" for k, v in rows)
    return (
        f'<div class="security-card"{anchor}>'
        f'<header><span class="chip chip-security-{html.escape(kind)}">{html.escape(kind)}</span>'
        f"{stored}<span>{html.escape(_SECURITY_KIND_TEXT.get(kind, ''))}</span></header>"
        f"<table>{table}</table></div>"
    )


def _nearest_entry(f: dict, entries: list[ReportEntry]) -> Optional[ReportEntry]:
    """The capture taken in the finding's context at its step or after, else the last before it."""
    mine = [
        e
        for e in entries
        if (e.variant or DEFAULT_VARIANT) == (f.get("variant") or DEFAULT_VARIANT)
        and e.viewport == f.get("viewport")
    ]
    step = f.get("step_index")
    if not mine or not isinstance(step, int):
        return None
    after = [e for e in mine if e.step_index >= step]
    if after:
        return min(after, key=lambda e: e.step_index)
    return max(mine, key=lambda e: e.step_index)


def _entry_anchor(entry: ReportEntry) -> str:
    return html.escape("capture-" + _image_key(entry.name, entry.viewport, entry.variant))


def _entry_name(entry: ReportEntry) -> str:
    name = f"{entry.name} [{entry.variant}]" if entry.variant else entry.name
    return f"{name} at {entry.viewport}" if entry.viewport else name


def _render_dialogs(report: Report) -> str:
    if not report.dialogs:
        return ""
    rows = "".join(
        "<tr><td>{i}</td><td>{v}</td><td>{t}</td><td>{m}</td><td>{u}</td></tr>".format(
            i=html.escape(_step_label(d)),
            v=html.escape(d.get("viewport") or ""),
            t=html.escape(str(d.get("type") or "")),
            m=html.escape(str(d.get("message") or "")),
            u=html.escape(str(d.get("url") or "")),
        )
        for d in report.dialogs
    )
    return (
        '<section class="errors dialogs"><h2>Dialogs</h2>'
        '<p class="hint">The page opened these itself; no payload asked for them. '
        "Fuzzmark dismissed each one.</p>"
        "<table><thead><tr><th>step</th><th>viewport</th><th>type</th><th>message</th>"
        f"<th>page</th></tr></thead><tbody>{rows}</tbody></table></section>"
    )


def _render_entry(
    entry: ReportEntry, base: Path, *, name_viewport: bool = False, anchored: bool = False
) -> str:
    """One capture's card; `anchored` gives it an id a security card links to."""
    verdict = html.escape(entry.verdict)
    name = f"{entry.name} [{entry.variant}]" if entry.variant else entry.name
    if name_viewport and entry.viewport:
        name = f"{name} at {entry.viewport}"
    head = (
        f'<header><h2>{html.escape(name)}</h2>'
        f'<span class="chip chip-{verdict}">{verdict}</span></header>'
    )
    score_line = ""
    if entry.score is not None and entry.threshold is not None:
        score_line = (
            f'<p class="meta">SSIM {entry.score:.4f} &middot; '
            f'threshold {entry.threshold:.4f}</p>'
        )

    capture_img = _img(entry.capture_path, base, "capture")
    if entry.baseline_path and entry.diff_path:
        body = (
            '<div class="frames">'
            f'<figure><figcaption>baseline</figcaption>'
            f'{_img(entry.baseline_path, base, "baseline")}</figure>'
            f'<figure><figcaption>capture</figcaption>{capture_img}</figure>'
            f'<figure><figcaption>diff</figcaption>'
            f'{_img(entry.diff_path, base, "diff")}</figure>'
            '</div>'
        )
    else:
        body = f'<div class="frames"><figure><figcaption>capture</figcaption>{capture_img}</figure></div>'

    anchor = f' id="{_entry_anchor(entry)}"' if anchored else ""
    return f'<section class="entry"{anchor}>{head}{score_line}{body}</section>'


def _img(path: str, base: Path, alt: str) -> str:
    src = html.escape(_rel(path, base))
    return f'<a href="{src}" target="_blank"><img src="{src}" alt="{alt}"></a>'


def _render_errors(report: Report) -> str:
    if not report.has_errors:
        return '<section class="errors"><h2>Errors</h2><p class="empty">No errors collected.</p></section>'

    parts = ['<section class="errors"><h2>Errors</h2>']
    if report.console_errors:
        items = "".join(
            f'<li><b>{html.escape(m.get("level", ""))}</b> '
            f'{html.escape(m.get("text", ""))}{_variant_note(m)}</li>'
            for m in report.console_errors
        )
        parts.append(f"<h3>Console</h3><ul>{items}</ul>")
    if report.page_errors:
        items = "".join(f"<li>{html.escape(e)}</li>" for e in report.page_errors)
        parts.append(f"<h3>Page errors</h3><ul>{items}</ul>")
    if report.failed_requests:
        rows = "".join(
            "<tr><td>{m}</td><td>{u}</td><td>{s}</td></tr>".format(
                m=html.escape(r.get("method", "")),
                u=html.escape(r.get("url", "")) + _variant_note(r),
                s=html.escape(str(r.get("status") or r.get("failure") or "")),
            )
            for r in report.failed_requests
        )
        parts.append(
            "<h3>Failed requests</h3>"
            f"<table><thead><tr><th>method</th><th>url</th><th>status</th></tr></thead>"
            f"<tbody>{rows}</tbody></table>"
        )
    parts.append("</section>")
    return "".join(parts)


_SPAM_OUTCOME_TEXT = {
    "passed_on_retry": "passed on retry",
    "rejected_again": "rejected again after waiting",
    "over_cap": "not retried: delay over the runner's cap",
    "waited_ahead": "waited out ahead of the click",
    "rate_limited": "refused: too many messages sent",
}

_SKIP_REASON_TEXT = {
    "spam-limit": "Honeypot asked for longer than the runner's cap",
    "rate-limited": "the site's flood control refused more messages",
    "control-stopped": "the control could not finish its flow",
}


def _assertion_chips(report: Report) -> str:
    counts = report.assertion_counts
    if not counts:
        return ""
    passed = counts.get("pass", 0)
    failed = counts.get(ASSERTION_FAILED, 0)
    chips = f'<span class="chip chip-check-pass">checks passed <b>{passed}</b></span>'
    if failed:
        chips += f'<span class="chip chip-assertion-failed">assertion-failed <b>{failed}</b></span>'
    return chips


def _render_assertions(report: Report) -> str:
    if not report.assertions:
        return ""
    rows = "".join(
        '<tr class="{cls}"><td>{i}</td><td>{v}</td><td>{c}</td><td>{verdict}</td>'
        "<td>{e}</td><td>{a}</td></tr>".format(
            cls="failed" if a.get("verdict") == ASSERTION_FAILED else "passed",
            i=html.escape(str(a.get("step_index", ""))),
            v=html.escape(a.get("viewport") or ""),
            c=html.escape(str(a.get("check") or "")),
            verdict=html.escape(str(a.get("verdict") or "")),
            e=html.escape(str(a.get("expected") or "")),
            a=html.escape(str(a.get("actual") or "")),
        )
        for a in report.assertions
    )
    return (
        '<section class="errors assertions"><h2>Checks</h2>'
        "<table><thead><tr><th>step</th><th>viewport</th><th>check</th><th>verdict</th>"
        "<th>expected</th><th>got</th></tr></thead>"
        f"<tbody>{rows}</tbody></table></section>"
    )


_OUTCOME_VERDICT_TEXT = {
    OUTCOME_PASS: "as expected",
    ACCEPTED_INVALID: "accepted invalid input",
    REJECTED_VALID: "rejected valid input",
    OUTCOME_UNDETERMINED: "undetermined",
    OUTCOME_ERROR: "error",
}


def _outcome_chips(report: Report) -> str:
    counts = report.outcome_counts
    if not counts:
        return ""
    chips = ""
    for verdict in (OUTCOME_PASS, ACCEPTED_INVALID, REJECTED_VALID, OUTCOME_ERROR, OUTCOME_UNDETERMINED):
        n = counts.get(verdict, 0)
        if n or verdict == OUTCOME_PASS:
            chips += (
                f'<span class="chip chip-outcome-{verdict}">'
                f"{html.escape(_OUTCOME_VERDICT_TEXT[verdict])} <b>{n}</b></span>"
            )
    return chips


def _render_outcomes(report: Report, base: Path) -> str:
    if not report.outcomes:
        return ""
    rows = []
    anchored: set[str] = set()
    for o in report.outcomes:
        vid = o.get("variant") or DEFAULT_VARIANT
        anchor = ""
        if report.variants and vid not in anchored:
            anchored.add(vid)
            anchor = f' id="outcome-{html.escape(vid)}"'
        verdict = str(o.get("verdict") or "")
        detail = o.get("evidence") or ""
        if o.get("reason"):
            detail = f"{o['reason']}: {detail}" if detail else str(o["reason"])
        if o.get("rule"):
            detail = f"[{o['rule']}] {detail}"
        shot = o.get("screenshot_path")
        link = (
            f'<a href="{html.escape(_rel(shot, base))}">screenshot</a>' if shot else ""
        )
        cls = "finding" if verdict in FINDING_VERDICTS else verdict
        rows.append(
            '<tr class="{cls}"{anchor}><td>{i}</td><td>{v}</td><td>{sel}</td><td>{val}</td>'
            "<td>{exp}</td><td>{out}</td><td>{verdict}</td><td>{detail}</td><td>{link}</td></tr>".format(
                cls=html.escape(cls),
                anchor=anchor,
                i=html.escape(_step_label(o)),
                v=html.escape(o.get("viewport") or ""),
                sel=html.escape(str(o.get("selector") or "")),
                val=html.escape(repr(o.get("value") or "")),
                exp=html.escape(str(o.get("expected") or "")),
                out=html.escape(str(o.get("outcome") or "")),
                verdict=html.escape(_OUTCOME_VERDICT_TEXT.get(verdict, verdict)),
                detail=html.escape(detail),
                link=link,
            )
        )
    prompt = ""
    if any(o.get("reason") == "no-signal" for o in report.outcomes):
        prompt = (
            '<p class="hint">Some outcomes are undetermined because the page showed no '
            "signal Fuzzmark recognizes. Set the project&#39;s success selector or success "
            "text so a successful submit can be told apart.</p>"
        )
    return (
        '<section class="errors outcomes"><h2>Expected outcomes</h2>'
        "<table><thead><tr><th>step</th><th>viewport</th><th>field</th><th>value</th>"
        "<th>expected</th><th>outcome</th><th>verdict</th><th>signal</th><th></th></tr></thead>"
        f"<tbody>{''.join(rows)}</tbody></table>{prompt}</section>"
    )


def _render_environment(report: Report) -> str:
    bypass = (
        '<p class="environment">browser validation <b>bypassed</b> (novalidate)</p>'
        if report.novalidate
        else ""
    )
    env = report.environment
    if not env or not env.get("environment"):
        return bypass
    allowed = [
        label
        for key, label in (
            ("allow_submit", "submits"),
            ("allow_security", "security payloads"),
            ("allow_vendor_submit", "vendor submits"),
        )
        if env.get(key)
    ]
    allowed_text = f" &middot; allowed: {html.escape(', '.join(allowed))}" if allowed else ""
    sandboxes = env.get("vendor_sandboxes") or []
    if sandboxes:
        allowed_text += f" &middot; vendor sandboxes: {html.escape(', '.join(sandboxes))}"
    return (
        f'<p class="environment">environment <b>{html.escape(str(env["environment"]))}</b>'
        f' &middot; {html.escape(str(env.get("host") or ""))}'
        f' ({html.escape(str(env.get("source") or ""))}){allowed_text}</p>'
    ) + bypass


def _step_label(item: dict) -> str:
    """The step an item came from, with its variant when it has one."""
    step = str(item.get("step_index", ""))
    return f"{step} [{item['variant']}]" if item.get("variant") else step


def _variant_note(item: dict) -> str:
    """The variant an error came from, for lists without a step column."""
    if not item.get("variant"):
        return ""
    return f' <span class="note">[{html.escape(item["variant"])}]</span>'


def _run_label(item: dict) -> str:
    """The context an item ran in: its variant, viewport, or both."""
    parts = [p for p in (item.get("variant"), item.get("viewport")) if p]
    return " at ".join(parts) or "this run"


def _render_spam_checks(report: Report) -> str:
    if not report.spam_checks and not report.skipped_runs:
        return ""
    rows = "".join(
        "<tr><td>{i}</td><td>{v}</td><td>{sel}</td><td>{src}</td><td>{w}</td><td>{o}</td></tr>".format(
            i=html.escape(_step_label(c)),
            v=html.escape(c.get("viewport") or ""),
            sel=html.escape(c.get("selector") or ""),
            src=html.escape(c.get("source") or ""),
            w=html.escape(f"{c.get('wait_seconds')}s" if c.get("wait_seconds") else ""),
            o=html.escape(_SPAM_OUTCOME_TEXT.get(c.get("outcome", ""), c.get("outcome", ""))),
        )
        for c in report.spam_checks
    )
    table = (
        "<table><thead><tr><th>step</th><th>viewport</th><th>selector</th>"
        "<th>source</th><th>asked to wait</th><th>outcome</th></tr></thead>"
        f"<tbody>{rows}</tbody></table>"
        if report.spam_checks
        else ""
    )
    skipped = ""
    if report.skipped_runs:
        items = "".join(
            "<li>{v} not run: step {i}, {r}</li>".format(
                v=html.escape(_run_label(s)),
                i=html.escape(str(s.get("step_index", ""))),
                r=html.escape(_SKIP_REASON_TEXT.get(s.get("reason", ""), s.get("reason", ""))),
            )
            for s in report.skipped_runs
        )
        skipped = (
            f'<ul class="skipped-runs">{items}</ul>'
            "<p>Every further submit there would be refused or raise the limit; "
            "run again later, once the site's limit has passed.</p>"
        )
    return (
        '<section class="errors spam-checks"><h2>Spam protection</h2>'
        f"{table}{skipped}</section>"
    )


def _render_blocked_requests(report: Report) -> str:
    if not report.blocked_requests:
        return ""
    rows = "".join(
        "<tr><td>{i}</td><td>{v}</td><td>{vendor}</td><td>{m}</td><td>{u}</td></tr>".format(
            i=html.escape(_step_label(b)),
            v=html.escape(b.get("viewport") or ""),
            vendor=html.escape(b.get("vendor") or ""),
            m=html.escape(b.get("method") or ""),
            u=html.escape(b.get("url") or ""),
        )
        for b in report.blocked_requests
    )
    return (
        '<section class="errors blocked-requests"><h2>Blocked vendor requests</h2>'
        "<p>Known form vendors receive submissions on their production portal "
        "from every copy of a site, so these requests were not sent.</p>"
        "<table><thead><tr><th>step</th><th>viewport</th><th>vendor</th>"
        "<th>method</th><th>URL</th></tr></thead>"
        f"<tbody>{rows}</tbody></table></section>"
    )


def _render_sandbox_requests(report: Report) -> str:
    if not report.sandbox_requests:
        return ""
    rows = "".join(
        "<tr><td>{i}</td><td>{v}</td><td>{vendor}</td><td>{p}</td><td>{m}</td><td>{u}</td></tr>".format(
            i=html.escape(_step_label(r)),
            v=html.escape(r.get("viewport") or ""),
            vendor=html.escape(r.get("vendor") or ""),
            p=html.escape(r.get("pattern") or ""),
            m=html.escape(r.get("method") or ""),
            u=html.escape(r.get("url") or ""),
        )
        for r in report.sandbox_requests
    )
    return (
        '<section class="errors sandbox-requests"><h2>Sent to vendor sandboxes</h2>'
        "<p>The project names these vendor portals as sandboxes in vendor_sandboxes, "
        "so these requests were sent.</p>"
        "<table><thead><tr><th>step</th><th>viewport</th><th>vendor</th>"
        "<th>sandbox</th><th>method</th><th>URL</th></tr></thead>"
        f"<tbody>{rows}</tbody></table></section>"
    )


_PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>{title}</title>
<style>
  :root {{
    --bg: #fbfbfb; --fg: #1a1a1a; --muted: #6b7280; --line: #e5e7eb;
    --pass: #16a34a; --layout-break: #991b1b; --content-change: #dc2626;
    --size-shift: #d97706; --no-baseline: #6b7280; --error: #b45309;
    --assertion-failed: #7c3aed; --finding: #be123c; --security: #7f1d1d;
  }}
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; font: 14px/1.5 -apple-system, system-ui, sans-serif;
         color: var(--fg); background: var(--bg); }}
  header.top {{ padding: 24px 32px; border-bottom: 1px solid var(--line); background: white; }}
  header.top h1 {{ margin: 0 0 8px; font-size: 18px; }}
  main {{ padding: 24px 32px; max-width: 1400px; margin: 0 auto; }}
  .chip {{ display: inline-block; padding: 2px 10px; margin-right: 6px;
          border-radius: 999px; font-size: 12px; color: white; }}
  .chip-pass {{ background: var(--pass); }}
  .chip-layout-break {{ background: var(--layout-break); }}
  .chip-content-change {{ background: var(--content-change); }}
  .chip-size-shift {{ background: var(--size-shift); }}
  .chip-no-baseline {{ background: var(--no-baseline); }}
  .chip-error {{ background: var(--error); }}
  .chip-check-pass {{ background: var(--pass); }}
  .chip-assertion-failed {{ background: var(--assertion-failed); }}
  .assertions tr.failed td {{ color: var(--assertion-failed); }}
  .chip-outcome-pass {{ background: var(--pass); }}
  .chip-outcome-accepted-invalid, .chip-outcome-rejected-valid {{ background: var(--finding); }}
  .chip-outcome-error {{ background: var(--error); }}
  .chip-outcome-undetermined {{ background: var(--no-baseline); }}
  .outcomes tr.finding td {{ color: var(--finding); }}
  .outcomes tr.undetermined td {{ color: var(--muted); }}
  .chip-outcome-not-judged, .chip-outcome-stopped, .chip-outcome-skipped {{ background: var(--no-baseline); }}
  .chip-security-script-executed, .chip-security-markup-injected,
  .chip-security-sql-error {{ background: var(--security); }}
  .chip-security-clean {{ background: var(--no-baseline); }}
  .chip-stored {{ background: var(--fg); }}
  .security {{ margin-bottom: 24px; border-color: var(--security); }}
  .security-card {{ border-top: 1px solid var(--line); padding: 12px 0; }}
  .security-card:first-of-type {{ border-top: 0; padding-top: 0; }}
  .security-card header {{ display: flex; gap: 6px; align-items: center; margin-bottom: 6px; }}
  .security-card th {{ width: 90px; color: var(--muted); font-weight: normal; vertical-align: top; }}
  .security-card td {{ overflow-wrap: anywhere; }}
  .dialogs {{ margin-bottom: 16px; }}
  .variants {{ margin-bottom: 24px; overflow-x: auto; }}
  .variants .summary {{ margin-bottom: 8px; }}
  .variants td {{ vertical-align: top; white-space: nowrap; }}
  .variants td:nth-child(2), .variants td:last-child {{ white-space: normal; overflow-wrap: anywhere; }}
  .variants td:nth-child(2) {{ min-width: 180px; }}
  .variants td:last-child {{ min-width: 140px; }}
  .variants tr.field th {{ padding-top: 14px; color: var(--muted); }}
  .variants tr.finding td:first-child {{ box-shadow: inset 3px 0 var(--finding); }}
  .variants tr.skipped td {{ color: var(--muted); }}
  .variants a {{ color: inherit; }}
  .note, .at {{ color: var(--muted); }}
  .hint {{ color: var(--muted); margin: 8px 0 0; }}
  .viewport-group {{ margin-bottom: 24px; }}
  .viewport-head {{ display: flex; justify-content: space-between; align-items: center;
                    padding: 8px 0; border-bottom: 1px solid var(--line); margin-bottom: 12px; }}
  .viewport-head h2 {{ margin: 0; font-size: 16px; font-family: ui-monospace, Menlo, monospace; }}
  .entry {{ background: white; border: 1px solid var(--line); border-radius: 8px;
            padding: 16px; margin-bottom: 16px; }}
  .entry header {{ display: flex; justify-content: space-between; align-items: center; }}
  .entry h2 {{ margin: 0; font-size: 15px; font-family: ui-monospace, Menlo, monospace; }}
  .meta {{ margin: 4px 0 12px; color: var(--muted); font-family: ui-monospace, Menlo, monospace; }}
  .frames {{ display: grid; grid-template-columns: repeat(3, 1fr); gap: 12px; }}
  .frames figure {{ margin: 0; }}
  .frames figcaption {{ font-size: 12px; color: var(--muted); margin-bottom: 4px; }}
  .frames img {{ width: 100%; height: auto; display: block;
                 border: 1px solid var(--line); border-radius: 4px; background: white; }}
  .errors {{ background: white; border: 1px solid var(--line); border-radius: 8px;
             padding: 16px; }}
  .errors h2 {{ margin: 0 0 12px; font-size: 15px; }}
  .errors h3 {{ font-size: 13px; margin: 12px 0 4px; color: var(--muted); }}
  .errors ul {{ margin: 0; padding-left: 18px; font-family: ui-monospace, Menlo, monospace; font-size: 12px; }}
  .errors table {{ width: 100%; border-collapse: collapse; font-family: ui-monospace, Menlo, monospace; font-size: 12px; }}
  .errors th, .errors td {{ text-align: left; padding: 4px 8px; border-bottom: 1px solid var(--line); }}
  .empty {{ color: var(--muted); }}
  .strips {{ margin-bottom: 24px; overflow-x: auto; }}
  .strip {{ display: flex; align-items: flex-start; gap: 8px; margin-bottom: 8px; }}
  .strip figure {{ margin: 0; width: 200px; flex: none; }}
  .strip img {{ width: 100%; height: 140px; object-fit: cover; object-position: top;
                border: 1px solid var(--line); border-radius: 4px; background: white; }}
  .strip figcaption {{ font-size: 12px; color: var(--muted); margin-top: 4px; overflow-wrap: anywhere; }}
  .strip figure.stop img, .strip .no-shot {{ border: 2px dashed var(--finding); }}
  .strip .no-shot {{ height: 140px; display: flex; align-items: center; justify-content: center; color: var(--muted); }}
  .strip figure.stop figcaption b {{ color: var(--finding); }}
  .strip .arrow {{ align-self: center; color: var(--muted); font-size: 18px; }}
  .environment {{ margin: 8px 0 0; color: var(--muted); font-family: ui-monospace, Menlo, monospace; }}
  .environment b {{ color: var(--fg); }}
</style>
</head>
<body>
<header class="top">
  <h1>{title}</h1>
  <div class="summary">{summary}</div>
{environment}
</header>
<main>
{security}
{sections}
{errors}
</main>
</body>
</html>
"""
