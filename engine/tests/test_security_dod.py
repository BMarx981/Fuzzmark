"""Security oracles' definition of done, per spec §11 item 14, step 6.

1. Every breakage fixture is caught on every run: a payload a page puts in
   raw gives its finding in each of `TRIALS` runs.
2. No false findings: the same pages with the input escaped or refused, a
   page whose own `confirm()` opens on submit, and a page that shows a
   database error before the submit give none, for every security payload.

The `file://` pages live in `fixtures/security/`; the database errors come
from the fixture server's `/security/` pages, which answer a quote with the
messages MariaDB, SQLite, and wpdb gave for it. Each run is a variant, so
each gets a fresh browser context and its own token.

These tests are marked `gate` and run only with `--run-gate` (and
`--run-browser`): at acceptance, and when the oracles or the security
payloads change. The spec's gate is 20 runs per payload, which takes several
minutes, so a gate run does 3; set `FUZZMARK_SECURITY_TRIALS=20` for the full
gate.
"""

from __future__ import annotations

import os
import re
from pathlib import Path

import pytest

from fuzzmark.driver import parse_test, run_flow
from fuzzmark.driver.oracles import MARKUP_INJECTED, SCRIPT_EXECUTED, SQL_ERROR
from fuzzmark.suggestions.models import SECURITY
from fuzzmark.suggestions.tables import TYPE_TABLES

pytestmark = [pytest.mark.browser, pytest.mark.gate]

TRIALS = int(os.environ.get("FUZZMARK_SECURITY_TRIALS") or 3)

PAYLOADS = {s.label: s.value for s in TYPE_TABLES["text"] if s.category == SECURITY}
_DIR = Path(__file__).resolve().parents[1] / "fixtures" / "security"


def _url(page: str, mode: str = "raw") -> str:
    return (_DIR / page).as_uri() + ("?mode=escape" if mode == "escape" else "")


def _slug(label: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", label.lower()).strip("-")


def _test(
    name: str, url: str, runs: dict[str, int], *, then_visit: str | None = None, landed: str = "q="
):
    """A flow sending `Ada`, then one variant per run of each payload in `runs`.

    `landed` is part of the URL the submit lands on, checked so a run that
    never sent its payload cannot pass as clean.
    """
    flow = [
        {"kind": "visit", "url": url},
        {"kind": "fill", "selector": "#q", "value": "Ada"},
        {"kind": "submit", "selector": "#go"},
        {"kind": "expect", "check": "url", "value": landed},
    ]
    if then_visit:
        flow += [
            {"kind": "visit", "url": then_visit},
            {"kind": "expect", "check": "element_visible", "selector": "#out"},
        ]
    variants = [
        {"id": f"{_slug(label)}-{i:02d}", "fill": {"#q": {"value": PAYLOADS[label]}}}
        for label, count in runs.items()
        for i in range(count)
    ]
    return parse_test({"name": name, "flow": flow, "variants": variants})


def _found(result) -> dict[str, set[str]]:
    """Kinds found per variant; the control is `default`."""
    out: dict[str, set[str]] = {}
    for f in result.security_findings:
        out.setdefault(f.variant or "default", set()).add(f.kind)
    return out


def _caught(tmp_path: Path, name: str, url: str, caught: dict[str, set[str]], **kw) -> None:
    """Each payload in `caught` gives at least its kinds in every run; the rest give nothing."""
    runs = {label: (TRIALS if label in caught else 1) for label in PAYLOADS}
    result = run_flow(_test(name, url, runs, **kw), tmp_path, viewport=(800, 600))
    found = _found(result)
    assert all(a.verdict == "pass" for a in result.assertions), result.assertions
    misses = [
        f"{_slug(label)}-{i:02d}"
        for label, kinds in caught.items()
        for i in range(TRIALS)
        if not kinds <= found.get(f"{_slug(label)}-{i:02d}", set())
    ]
    assert misses == []
    expected = {f"{_slug(label)}-{i:02d}" for label in caught for i in range(TRIALS)}
    assert set(found) == expected, f"findings outside the expected payloads: {set(found) - expected}"
    assert result.dialogs == []


def _clean(tmp_path: Path, name: str, url: str, **kw):
    result = run_flow(_test(name, url, dict.fromkeys(PAYLOADS, 1), **kw), tmp_path, viewport=(800, 600))
    assert all(a.verdict == "pass" for a in result.assertions), result.assertions
    assert result.security_findings == []
    return result


class TestCaughtOnEveryRun:
    def test_inner_html(self, tmp_path: Path) -> None:
        _caught(tmp_path, "dod-inner-html", _url("inner-html.html"), {
            "script tag": {MARKUP_INJECTED},
            "image onerror": {SCRIPT_EXECUTED, MARKUP_INJECTED},
        })

    def test_unescaped_attribute(self, tmp_path: Path) -> None:
        _caught(tmp_path, "dod-attribute", _url("attribute.html"), {
            "attribute breakout": {MARKUP_INJECTED},
        })

    def test_link(self, tmp_path: Path) -> None:
        _caught(tmp_path, "dod-link", _url("link.html"), {
            "javascript: URL": {MARKUP_INJECTED},
        })

    def test_stored_on_a_second_page(self, tmp_path: Path) -> None:
        _caught(
            tmp_path, "dod-stored", _url("store.html"),
            {"script tag": {MARKUP_INJECTED}, "image onerror": {SCRIPT_EXECUTED, MARKUP_INJECTED}},
            then_visit=_url("list.html"),
        )
        result = run_flow(
            _test("dod-stored-flag", _url("store.html"), {"image onerror": 1}, then_visit=_url("list.html")),
            tmp_path / "flag", viewport=(800, 600),
        )
        assert result.security_findings and all(f.stored for f in result.security_findings)

    @pytest.mark.parametrize(
        ("sink", "rule"),
        [("sql", "mariadb-syntax, pdo-syntax"), ("sqlite", "sqlite-unrecognized-token"),
         ("wpdb", "mariadb-syntax, wpdb-error"), ("mysql", "mariadb-syntax, pdo-syntax"),
         ("pgsql", "postgres-unterminated-identifier, pdo-pgsql-syntax")],
    )
    def test_database_errors(self, tmp_path: Path, fixture_http_url: str, sink: str, rule: str) -> None:
        url = f"{fixture_http_url}/security/form?sink={sink}&mode=raw"
        runs = {"SQL quote break": TRIALS, "SQL-style payload": 1}
        test = _test(f"dod-{sink}", url, runs, landed="/security/submit")
        result = run_flow(test, tmp_path, viewport=(800, 600))
        assert all(a.verdict == "pass" for a in result.assertions), result.assertions
        rows = {f.variant: (f.kind, f.rule) for f in result.security_findings}
        expected = {f"sql-quote-break-{i:02d}": (SQL_ERROR, rule) for i in range(TRIALS)}
        assert rows == {**expected, "sql-style-payload-00": (SQL_ERROR, rule)}


class TestNoFalseFindings:
    @pytest.mark.parametrize("page", ["inner-html.html", "attribute.html", "link.html"])
    def test_escaped_or_refused(self, tmp_path: Path, page: str) -> None:
        _clean(tmp_path, f"dod-escaped-{page}", _url(page, "escape"))

    def test_stored_escaped(self, tmp_path: Path) -> None:
        _clean(tmp_path, "dod-stored-escaped", _url("store.html"), then_visit=_url("list.html", "escape"))

    @pytest.mark.parametrize("sink", ["sql", "sqlite", "wpdb", "mysql", "pgsql"])
    def test_database_refuses_safely(self, tmp_path: Path, fixture_http_url: str, sink: str) -> None:
        _clean(
            tmp_path, f"dod-safe-{sink}",
            f"{fixture_http_url}/security/form?sink={sink}&mode=escape", landed="/security/submit",
        )

    def test_the_pages_own_confirm_is_a_dialog_not_a_finding(self, tmp_path: Path) -> None:
        result = _clean(tmp_path, "dod-confirm", _url("confirm.html"), landed="confirm.html")
        assert {d.message for d in result.dialogs} == {"Send this message?"}
        assert len(result.dialogs) == len(PAYLOADS) + 1

    def test_a_database_error_before_the_submit(self, tmp_path: Path) -> None:
        _clean(tmp_path, "dod-preerror", _url("preerror.html"))
