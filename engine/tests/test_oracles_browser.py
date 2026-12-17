"""Browser tests for the security oracles against the `/security/` fixture pages:
each payload is caught where the page puts it in raw and never where it
escapes or refuses it. Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import parse_test, payload_token, run_flow
from fuzzmark.driver.oracles import MARKUP_INJECTED, SCRIPT_EXECUTED, SQL_ERROR
from fuzzmark.suggestions.models import SECURITY
from fuzzmark.suggestions.tables import TYPE_TABLES

pytestmark = pytest.mark.browser

PAYLOADS = {s.label: s.value for s in TYPE_TABLES["text"] if s.category == SECURITY}
CAPTURE = {"kind": "capture", "name": "after"}


def _run(tmp_path: Path, steps: list, *, name: str = "sec", variants: list | None = None):
    raw = {"name": name, "flow": [*steps, CAPTURE]}
    if variants:
        raw["variants"] = variants
    test = parse_test(raw)
    return run_flow(test, tmp_path, viewport=(800, 600))


def _send(base: str, query: str, value: str) -> list:
    return [
        {"kind": "visit", "url": f"{base}/security/form?{query}"},
        {"kind": "fill", "selector": "#q", "value": value},
        {"kind": "submit", "selector": "#go"},
    ]


def _kinds(result) -> set[str]:
    return {f.kind for f in result.security_findings}


@pytest.mark.parametrize(
    ("label", "sink", "kinds"),
    [
        ("script tag", "html", {SCRIPT_EXECUTED, MARKUP_INJECTED}),
        ("image onerror", "html", {SCRIPT_EXECUTED, MARKUP_INJECTED}),
        ("attribute breakout", "attr", {MARKUP_INJECTED}),
        ("javascript: URL", "link", {MARKUP_INJECTED}),
    ],
)
def test_a_raw_sink_is_caught_and_an_escaped_one_never(
    tmp_path: Path, fixture_http_url: str, label: str, sink: str, kinds: set[str]
) -> None:
    raw = _run(tmp_path / "raw", _send(fixture_http_url, f"sink={sink}&mode=raw", PAYLOADS[label]))
    assert kinds <= _kinds(raw)
    token = payload_token("sec", None, "#q")
    for f in raw.security_findings:
        assert (f.token, f.selector, f.fill_step_index, f.label, f.stored) == (token, "#q", 1, label, False)
        assert f.payload_variant == "default" and f.variant is None
    escaped = _run(tmp_path / "escaped", _send(fixture_http_url, f"sink={sink}&mode=escape", PAYLOADS[label]))
    assert escaped.security_findings == []
    assert escaped.dialogs == []


@pytest.mark.parametrize(
    ("sink", "rule"),
    [("sql", "mariadb-syntax, pdo-syntax"), ("sqlite", "sqlite-unrecognized-token"),
     ("wpdb", "mariadb-syntax, wpdb-error"), ("mysql", "mariadb-syntax, pdo-syntax"),
     ("pgsql", "postgres-unterminated-identifier, pdo-pgsql-syntax")],
)
def test_a_database_error_after_the_quote_break_is_caught(
    tmp_path: Path, fixture_http_url: str, sink: str, rule: str
) -> None:
    raw = _run(tmp_path / "raw", _send(fixture_http_url, f"sink={sink}&mode=raw", PAYLOADS["SQL quote break"]))
    assert [(f.kind, f.rule, f.selector) for f in raw.security_findings] == [(SQL_ERROR, rule, "#q")]
    escaped = _run(tmp_path / "escaped", _send(fixture_http_url, f"sink={sink}&mode=escape", PAYLOADS["SQL quote break"]))
    assert escaped.security_findings == []


def test_an_error_already_on_the_page_is_not_a_finding(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(tmp_path, _send(fixture_http_url, "sink=sql&mode=raw&preerror=1", PAYLOADS["SQL quote break"]))
    assert result.security_findings == []


def test_a_database_error_without_a_security_payload_is_not_a_finding(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = _run(tmp_path, _send(fixture_http_url, "sink=sql&mode=raw", "O'Brien"))
    assert result.security_findings == []


def test_a_payload_shown_on_a_later_page_is_stored(tmp_path: Path, fixture_http_url: str) -> None:
    key = f"k{tmp_path.name}"
    steps = _send(fixture_http_url, f"sink=store&key={key}", PAYLOADS["image onerror"])
    steps.append({"kind": "visit", "url": f"{fixture_http_url}/security/list?key={key}&mode=raw"})
    result = _run(tmp_path / "store", steps)
    assert _kinds(result) == {SCRIPT_EXECUTED, MARKUP_INJECTED}
    assert all(f.stored and f.selector == "#q" and f.url.endswith(f"key={key}&mode=raw")
               for f in result.security_findings)

    later = _run(tmp_path / "later", [{"kind": "visit", "url": f"{fixture_http_url}/security/list?key={key}&mode=raw"}],
                 name="other")
    assert later.security_findings and all(f.stored and f.selector is None for f in later.security_findings)

    escaped = _run(tmp_path / "escaped", [{"kind": "visit", "url": f"{fixture_http_url}/security/list?key={key}&mode=escape"}],
                   name="other")
    assert escaped.security_findings == []


def test_a_preview_written_with_inner_html_is_caught_without_a_submit(
    tmp_path: Path, fixture_http_url: str
) -> None:
    def steps(mode: str) -> list:
        return [
            {"kind": "visit", "url": f"{fixture_http_url}/security/dom?mode={mode}"},
            {"kind": "fill", "selector": "#q", "value": PAYLOADS["image onerror"]},
            {"kind": "interact", "selector": "#show", "action": "click"},
        ]

    assert _kinds(_run(tmp_path / "raw", steps("raw"))) == {SCRIPT_EXECUTED, MARKUP_INJECTED}
    assert _run(tmp_path / "escaped", steps("escape")).security_findings == []


def test_a_literal_payloads_alert_is_caught(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(tmp_path, _send(fixture_http_url, "sink=html&mode=raw", "<script>alert(1)</script>"))
    assert [(f.kind, f.selector, f.token) for f in result.security_findings] == [(SCRIPT_EXECUTED, "#q", None)]
    assert result.dialogs == []


def test_the_sites_own_confirm_is_listed_not_judged(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(tmp_path, _send(fixture_http_url, "sink=html&mode=escape&confirm=1", PAYLOADS["script tag"]))
    assert result.security_findings == []
    assert [(d.type, d.message) for d in result.dialogs] == [("confirm", "Send this message?")]


def test_variants_name_their_own_payloads(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(
        tmp_path,
        _send(fixture_http_url, "sink=html&mode=raw", "Ada"),
        variants=[
            {"id": "q-img", "fill": {"#q": {"value": PAYLOADS["image onerror"]}}},
            {"id": "q-plain", "fill": {"#q": {"value": "Grace"}}},
        ],
    )
    assert {(f.variant, f.payload_variant) for f in result.security_findings} == {("q-img", "q-img")}
    assert {f.token for f in result.security_findings} == {payload_token("sec", "q-img", "#q")}
    assert result.to_dict()["security_findings"][0]["variant"] == "q-img"


def test_the_report_grid_gives_payload_rows_a_security_verdict(
    tmp_path: Path, fixture_http_url: str
) -> None:
    from fuzzmark.report import render_report

    result = _run(
        tmp_path / "run",
        _send(fixture_http_url, "sink=html&mode=raw", "Ada"),
        variants=[
            {"id": "q-script", "fill": {"#q": {"value": PAYLOADS["script tag"]}}},
            {"id": "q-sql", "fill": {"#q": {"value": PAYLOADS["SQL quote break"]}}},
            {"id": "q-plain", "fill": {"#q": {"value": "Grace"}}},
        ],
    )
    runs = {r["id"]: r for r in result.to_dict()["variants"]}
    assert runs["q-script"]["security"] == ["#q"] and "security" not in runs["q-plain"]
    report = render_report(result.to_dict(), tmp_path / "report")
    rows = {r["id"]: r for r in report.to_dict()["variants"]}
    assert rows["q-script"]["security"] == SCRIPT_EXECUTED
    assert rows["q-sql"]["security"] == "clean"
    assert "security" not in rows["default"] and "security" not in rows["q-plain"]
    assert report.to_dict()["variant_counts"] == {
        "pass": 1, SCRIPT_EXECUTED: 1, "clean": 1, "not-judged": 1
    }
    page = Path(report.index_path).read_text(encoding="utf-8")
    assert page.index('class="errors security"') < page.index('id="variants"')
