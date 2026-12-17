"""Security oracles without a browser: the SQL error table, dialog arguments,
token sources, the watch's stored and dedupe rules, the result and report
shape, and the check gate. The browser cases are in `test_oracles_browser.py`."""

from __future__ import annotations

import re
import sqlite3
from pathlib import Path

import pytest

from fuzzmark import check as check_module
from fuzzmark.check import check_test
from fuzzmark.driver import RunResult, SecurityFinding, parse_test, payload_token
from fuzzmark.driver.oracles import (
    MARKUP_INJECTED,
    SCRIPT_EXECUTED,
    SQL_ERROR_RULES,
    dialog_arguments,
    is_token,
    new_sql_errors,
    page_url,
    token_sources,
)
from fuzzmark.driver.runner import _SecurityWatch
from fuzzmark.report import render_report

from .security_pages import (
    MARIADB_ERROR,
    MYSQL_ERROR,
    MYSQLI_ERROR,
    PARAMETERIZED_PGSQL_ERRORS,
    PG_QUERY_ERROR,
    PGSQL_ERROR,
    SQLITE_ERROR,
    WPDB_ERROR,
)

IMG = "<img src=x data-fzm=\"{fzm}\" onerror=\"__fzm('{fzm}')\">"


def _matching(text: str) -> list[str]:
    return [r.name for r in SQL_ERROR_RULES if re.search(r.pattern, text)]


class TestSqlErrorRules:
    @pytest.mark.parametrize(
        ("message", "rules"),
        [
            (MARIADB_ERROR, ["mariadb-syntax", "pdo-syntax"]),
            (SQLITE_ERROR, ["sqlite-unrecognized-token"]),
            (WPDB_ERROR, ["mariadb-syntax", "wpdb-error"]),
            (MYSQL_ERROR, ["mariadb-syntax", "pdo-syntax"]),
            (MYSQLI_ERROR, ["mariadb-syntax"]),
            (PGSQL_ERROR, ["postgres-unterminated-identifier", "pdo-pgsql-syntax"]),
            (PG_QUERY_ERROR, ["postgres-unterminated-identifier"]),
        ],
    )
    def test_each_verified_message_matches_its_rows(self, message: str, rules: list[str]) -> None:
        assert _matching(message) == rules

    @pytest.mark.parametrize("message", PARAMETERIZED_PGSQL_ERRORS)
    def test_errors_a_parameterized_query_raises_match_nothing(self, message: str) -> None:
        assert _matching(message) == []

    def test_sqlite_itself_says_unrecognized_token(self) -> None:
        with pytest.raises(sqlite3.OperationalError) as exc:
            sqlite3.connect(":memory:").execute("SELECT 'fzm1234abcd'\"'")
        assert _matching(str(exc.value)) == ["sqlite-unrecognized-token"]

    @pytest.mark.parametrize(
        "text",
        ["Thanks for your message.", "Check the syntax of your email address.",
         "The website encountered an unexpected error.", "SQLSTATE",
         "Syntax error in your search: unterminated quote.", "ERROR: invalid input"],
    )
    def test_ordinary_text_matches_nothing(self, text: str) -> None:
        assert _matching(text) == []

    def test_every_row_is_named_and_described(self) -> None:
        names = [r.name for r in SQL_ERROR_RULES]
        assert len(set(names)) == len(names)
        assert all(r.description and "verified" in r.description for r in SQL_ERROR_RULES)

    def test_only_new_errors_count(self) -> None:
        before = [{"rule": "mariadb-syntax"}]
        after = [{"rule": "mariadb-syntax"}, {"rule": "wpdb-error"}]
        assert new_sql_errors(before, after) == [{"rule": "wpdb-error"}]
        assert new_sql_errors(None, None) == []


class TestHelpers:
    @pytest.mark.parametrize(
        ("value", "args"),
        [
            ("<script>alert(1)</script>", ("1",)),
            ("javascript:alert('x')", ("x",)),
            ("data:text/html,<script>alert(1)</script>", ("1",)),
            ("<img onerror=confirm(\"hi\")>", ("hi",)),
            (IMG, ()),
            (None, ()),
        ],
    )
    def test_dialog_arguments(self, value, args) -> None:
        assert dialog_arguments(value) == args

    def test_is_token_and_page_url(self) -> None:
        assert is_token("fzm0123abcd") and not is_token("fzm0123ABCD") and not is_token(None)
        assert page_url("http://x/a?b=1#top") == "http://x/a?b=1"

    def test_token_sources_cover_the_control_and_each_variant(self) -> None:
        test = parse_test({
            "name": "t",
            "flow": [
                {"kind": "visit", "url": "http://x.test/"},
                {"kind": "fill", "selector": "#a", "value": "Ada"},
                {"kind": "fill", "selector": "#b", "value": "b{fzm}"},
                {"kind": "capture", "name": "c"},
            ],
            "variants": [
                {"id": "a-img", "fill": {"#a": {"value": IMG}}},
                {"id": "plain", "fill": {"#a": {"value": "Grace"}}},
            ],
        })
        sources = token_sources(test, {IMG: "image onerror"})
        by_variant = {(s.variant, s.selector): s for s in sources.values()}
        assert set(by_variant) == {("default", "#b"), ("a-img", "#a"), ("a-img", "#b"), ("plain", "#b")}
        img = by_variant[("a-img", "#a")]
        assert (img.token, img.step_index, img.label) == (payload_token("t", "a-img", "#a"), 1, "image onerror")


def _watch(sources=None):
    findings: list = []
    dialogs: list = []
    events: list = []
    watch = _SecurityWatch(
        sources or {}, findings, dialogs, labels={IMG: "image onerror"},
        viewport_tag=None, on_event=events.append, variant="v",
    )
    return watch, findings, dialogs, events


def _fill(watch, value: str, token=None, idx: int = 1):
    from fuzzmark.driver import FlowStep
    from fuzzmark.driver.payloads import fill_value

    step = FlowStep(kind="fill", selector="#q", value=value)
    watch.note_fill(step, idx, fill_value(value, token or ""), token)


class TestWatch:
    def test_a_token_on_the_page_it_was_sent_from_is_reflected(self) -> None:
        test = parse_test({"name": "t", "flow": [
            {"kind": "visit", "url": "http://x.test/"},
            {"kind": "fill", "selector": "#q", "value": IMG},
            {"kind": "capture", "name": "c"},
        ]})
        token = payload_token("t", None, "#q")
        watch, findings, _, events = _watch(token_sources(test, {IMG: "image onerror"}))
        watch.note_visit()
        _fill(watch, IMG, token)
        watch.token_found(MARKUP_INJECTED, token, "http://x.test/#a", "an element")
        watch.token_found(MARKUP_INJECTED, token, "http://x.test/", "again")
        assert len(findings) == 1
        f = findings[0]
        assert (f.kind, f.stored, f.selector, f.payload_variant, f.label, f.url) == (
            MARKUP_INJECTED, False, "#q", "default", "image onerror", "http://x.test/",
        )
        assert f.value == IMG.replace("{fzm}", token)
        assert events[0]["event"] == "security_finding" and events[0]["stored"] is False
        assert (events[0]["index"], events[0]["label"], events[0]["evidence"]) == (
            f.step_index, "image onerror", "an element",
        )
        assert events[0]["value"] == f.value and events[0]["fill_step_index"] == f.fill_step_index
        assert "rule" not in events[0] and "step_index" not in events[0]

    def test_after_a_later_visit_it_is_stored(self) -> None:
        watch, findings, _, _ = _watch()
        watch.note_visit()
        _fill(watch, IMG, "fzm00000001")
        watch.note_visit()
        watch.token_found(SCRIPT_EXECUTED, "fzm00000001", "http://x.test/list", "ran")
        assert findings[0].stored is True

    def test_an_unknown_token_is_stored_with_no_field(self) -> None:
        watch, findings, _, _ = _watch()
        watch.token_found(SCRIPT_EXECUTED, "fzm0000000f", "http://x.test/list", "ran")
        assert (findings[0].stored, findings[0].selector, findings[0].payload_variant) == (True, None, None)

    def test_a_literal_payloads_dialog_is_a_finding(self) -> None:
        watch, findings, dialogs, _ = _watch()
        _fill(watch, "<script>alert(1)</script>")
        watch.dialog_opened("alert", "1", "http://x.test/")
        assert [(f.kind, f.selector, f.payload_variant) for f in findings] == [(SCRIPT_EXECUTED, "#q", "v")]
        assert dialogs == []

    def test_other_dialogs_are_listed_not_judged(self) -> None:
        watch, findings, dialogs, events = _watch()
        _fill(watch, "<script>alert(1)</script>")
        watch.dialog_opened("confirm", "Send this message?", "http://x.test/")
        assert findings == []
        assert [(d.type, d.message) for d in dialogs] == [("confirm", "Send this message?")]
        assert events[-1]["event"] == "dialog"

    def test_a_dialog_showing_a_token_is_a_finding(self) -> None:
        watch, findings, dialogs, _ = _watch()
        watch.dialog_opened("alert", "fzm00000001", "http://x.test/")
        assert findings[0].token == "fzm00000001" and dialogs == []

    def test_sql_errors_name_the_last_payload_once_per_submit(self) -> None:
        watch, findings, _, _ = _watch()
        _fill(watch, "{fzm}'\"", "fzm00000002", idx=2)
        watch.sql_errors([{"rule": "mariadb-syntax", "evidence": "You have an error"},
                          {"rule": "pdo-syntax", "evidence": "SQLSTATE"}], "http://x.test/")
        watch.sql_errors([{"rule": "mariadb-syntax", "evidence": "again"}], "http://x.test/")
        assert len(findings) == 1
        f = findings[0]
        assert (f.rule, f.selector, f.fill_step_index, f.token) == (
            "mariadb-syntax, pdo-syntax", "#q", 2, "fzm00000002",
        )


class TestShape:
    def test_empty_lists_are_left_out(self, tmp_path: Path) -> None:
        out = RunResult(test_name="t").to_dict()
        assert "security_findings" not in out and "dialogs" not in out
        assert "security_findings" not in render_report(out, tmp_path).to_dict()

    def test_findings_reach_the_report(self, tmp_path: Path) -> None:
        finding = SecurityFinding(kind=MARKUP_INJECTED, step_index=3, url="http://x.test/", evidence="e")
        out = RunResult(test_name="t", security_findings=[finding]).to_dict()
        assert out["security_findings"][0]["kind"] == MARKUP_INJECTED
        assert "variant" not in out["security_findings"][0]
        assert render_report(out, tmp_path).to_dict()["security_findings"] == out["security_findings"]


def test_a_security_finding_fails_check(tmp_path: Path, monkeypatch) -> None:
    finding = SecurityFinding(kind=SCRIPT_EXECUTED, step_index=3, url="http://x.test/", evidence="e")

    def fake_run(test, output_dir, **kwargs):
        return RunResult(test_name=test.name, security_findings=[finding])

    monkeypatch.setattr(check_module, "_run_flow", fake_run)
    test = parse_test({"name": "t", "flow": [
        {"kind": "visit", "url": "http://x.test/"},
        {"kind": "capture", "name": "c"},
    ]})
    result = check_test(test, tmp_path / "out", report_dir=tmp_path / "report")
    assert result.findings == ("step 3 script-executed",)
    assert not result.passed
