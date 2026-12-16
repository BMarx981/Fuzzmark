"""Security findings in the report: the grid's security verdict, the cards, and dialogs. No browser."""

from __future__ import annotations

import re
from pathlib import Path

import cv2
import numpy as np

from fuzzmark.driver.guard import Guard
from fuzzmark.driver.models import FillOverride, VariantRun
from fuzzmark.driver.runner import _security_selectors
from fuzzmark.driver.flow import parse_test
from fuzzmark.report import render_report, variant_counts, variant_grid
from fuzzmark.report.grid import CLEAN, NOT_JUDGED


SCRIPT = "<script data-fzm=\"{fzm}\">__fzm('{fzm}')</script>"


def _run(vid: str, fill: dict | None = None, security: tuple[str, ...] = (), **extra) -> dict:
    out = {"id": vid, "fill": fill or {}, "status": "ran", "step_index": None, "reason": None, **extra}
    return {**out, "security": list(security)} if security else out


def _finding(variant: str | None, kind: str = "markup-injected", **extra) -> dict:
    out = {
        "kind": kind, "step_index": 3, "url": "http://site.test/contact", "stored": False,
        "evidence": '<b data-fzm="fzm0badc0de">', "token": "fzm0badc0de", "selector": "#msg",
        "fill_step_index": 1, "payload_variant": variant or "default", "label": "script tag",
        "value": SCRIPT, **extra,
    }
    return {**out, "variant": variant} if variant else out


def _outcome(variant: str | None, verdict: str) -> dict:
    out = {"step_index": 2, "selector": "#msg", "value": "x", "expected": "rejected",
           "outcome": "accepted", "verdict": verdict, "rule": "url-changed"}
    return {**out, "variant": variant} if variant else out


def _payload(sel: str = "#msg") -> dict:
    return {sel: {"value": SCRIPT}}


class TestGridVerdict:
    def test_a_payload_row_without_a_finding_is_clean(self) -> None:
        control, row = variant_grid([_run("default"), _run("xss", _payload(), ("#msg",))], [], [])
        assert (row.security, row.count_key) == (CLEAN, CLEAN)
        assert (control.security, control.count_key) == (None, NOT_JUDGED)
        assert row.to_dict()["security"] == CLEAN and "security" not in control.to_dict()

    def test_a_finding_gives_its_kind(self) -> None:
        [row] = variant_grid([_run("xss", _payload(), ("#msg",))], [], [], [], [_finding("xss")])
        assert (row.security, row.count_key) == ("markup-injected", "markup-injected")

    def test_the_worst_kind_wins(self) -> None:
        findings = [_finding("xss", "sql-error"), _finding("xss", "script-executed"), _finding("xss")]
        [row] = variant_grid([_run("xss", _payload(), ("#msg",))], [], [], [], findings)
        assert row.security == "script-executed"

    def test_a_finding_outranks_an_outcome_and_an_outcome_outranks_clean(self) -> None:
        found, judged = variant_grid(
            [_run("a", _payload(), ("#msg",)), _run("b", _payload(), ("#msg",))],
            [],
            [_outcome("a", "accepted-invalid"), _outcome("b", "accepted-invalid")],
            [],
            [_finding("a")],
        )
        assert found.count_key == "markup-injected"
        assert (judged.security, judged.count_key) == (CLEAN, "accepted-invalid")

    def test_a_stopped_or_skipped_payload_row_is_not_clean(self) -> None:
        stopped, skipped = variant_grid(
            [
                _run("a", _payload(), ("#msg",), status="stopped", step_index=2, reason="x"),
                _run("b", _payload(), ("#msg",), status="skipped", step_index=0, reason="spam-limit"),
            ],
            [], [],
        )
        assert (stopped.security, stopped.count_key) == (None, "stopped")
        assert (skipped.security, skipped.count_key) == (None, "skipped")

    def test_a_stored_finding_on_a_row_without_a_payload_still_counts(self) -> None:
        [control] = variant_grid([_run("default")], [], [], [], [_finding(None, stored=True)])
        assert (control.security, control.count_key) == ("markup-injected", "markup-injected")

    def test_cells_carry_their_viewport_finding(self) -> None:
        [row] = variant_grid(
            [_run("xss", _payload(), ("#msg",))],
            [{"verdict": "pass", "viewport": "desktop", "variant": "xss"},
             {"verdict": "pass", "viewport": "mobile", "variant": "xss"}],
            [], [], [_finding("xss", viewport="mobile")],
        )
        desktop, mobile = row.viewports
        assert (desktop.security, mobile.security) == (None, "markup-injected")
        cells = row.to_dict()["viewports"]
        assert "security" not in cells[0] and cells[1]["security"] == "markup-injected"

    def test_counts_add_up_to_the_rows(self) -> None:
        rows = variant_grid(
            [_run("default"), _run("a", _payload(), ("#msg",)), _run("b", _payload(), ("#msg",)),
             _run("c", {"#msg": {"value": "hello"}})],
            [], [], [], [_finding("b", "sql-error")],
        )
        assert variant_counts(rows) == {NOT_JUDGED: 2, CLEAN: 1, "sql-error": 1}

    def test_rows_without_payloads_keep_their_shape(self) -> None:
        [row] = variant_grid([_run("v", {"#msg": {"value": "hi", "expect": "rejected"}})], [], [])
        assert "security" not in row.to_dict()
        assert all("security" not in c for c in row.to_dict()["viewports"])


class TestRunRecord:
    def test_variant_runs_list_payload_selectors_only_when_there_are_some(self) -> None:
        plain = VariantRun(id="v", fill={"#a": FillOverride("x")})
        assert "security" not in plain.to_dict()
        marked = VariantRun(id="v", fill={"#a": FillOverride(SCRIPT)}, security=("#a",))
        assert marked.to_dict()["security"] == ["#a"]

    def test_security_selectors_come_from_overrides_or_the_controls_fills(self) -> None:
        test = parse_test({
            "name": "t",
            "flow": [
                {"kind": "visit", "url": "file:///x.html"},
                {"kind": "fill", "selector": "#a", "value": "Ada"},
                {"kind": "fill", "selector": "#b", "value": SCRIPT},
                {"kind": "submit", "selector": "#go"},
                {"kind": "capture", "name": "t-after"},
            ],
            "variants": [
                {"id": "a-xss", "fill": {"#a": {"value": "<img src=x data-fzm=\"{fzm}\" onerror=\"__fzm('{fzm}')\">"}}},
                {"id": "a-old", "fill": {"#a": {"value": "<script>alert(1)</script>"}}},
                {"id": "a-plain", "fill": {"#a": {"value": "Grace"}}},
            ],
        })
        guard = Guard()
        assert _security_selectors(test, None, guard) == ("#b",)
        assert [_security_selectors(test, v, guard) for v in test.variants] == [("#a",), ("#a",), ()]


def _shot(tmp_path: Path, name: str) -> str:
    path = tmp_path / "shots" / f"{name}.png"
    path.parent.mkdir(exist_ok=True)
    cv2.imwrite(str(path), np.full((30, 30, 3), 90, np.uint8))
    return str(path)


def _result(tmp_path: Path, *, variants: bool = True, findings: list[dict] | None = None) -> dict:
    captures = [
        {"name": "form", "step_index": 0, "screenshot_path": _shot(tmp_path, "form")},
        {"name": "after", "step_index": 4, "screenshot_path": _shot(tmp_path, "after")},
    ]
    out = {
        "test_name": "t", "captures": captures, "outcomes": [],
        "console_errors": [], "page_errors": [], "failed_requests": [],
        "security_findings": findings if findings is not None else [_finding(None)],
    }
    if variants:
        for c in list(captures):
            captures.append({**c, "variant": "xss", "screenshot_path": _shot(tmp_path, f"x-{c['name']}")})
        out["variants"] = [_run("default"), _run("xss", _payload(), ("#msg",))]
        out["security_findings"] = [
            {**f, "variant": f.get("variant") or "xss"} for f in out["security_findings"]
        ]
    return out


def _page(result: dict, tmp_path: Path) -> str:
    return Path(render_report(result, tmp_path / "report").index_path).read_text(encoding="utf-8")


def _section(page: str, cls: str) -> str:
    return re.search(rf'<section class="errors {cls}".*?</section>', page, re.S).group()


class TestHtml:
    def test_the_security_section_comes_first_and_names_the_payload(self, tmp_path: Path) -> None:
        page = _page(_result(tmp_path, variants=False), tmp_path)
        section = _section(page, "security")
        assert page.index('class="errors security"') < page.index('class="entry"')
        for text in ("markup-injected", "#msg", "script tag", "fzm0badc0de",
                     "http://site.test/contact", "step 3", "filled at step 1"):
            assert text in section
        assert "chip-stored" not in section
        assert 'chip-security-markup-injected">markup-injected <b>1</b>' in page

    def test_the_evidence_and_payload_are_escaped(self, tmp_path: Path) -> None:
        page = _page(_result(tmp_path, variants=False), tmp_path)
        body = page[page.index("<body>"):]
        assert "<script" not in body and "<b data-fzm" not in body
        assert "&lt;b data-fzm=&quot;fzm0badc0de&quot;&gt;" in _section(page, "security")

    def test_the_card_links_to_the_nearest_capture(self, tmp_path: Path) -> None:
        page = _page(_result(tmp_path, variants=False), tmp_path)
        assert 'href="#capture-after"' in _section(page, "security")
        assert page.count('id="capture-after"') == 1

    def test_a_finding_after_the_last_capture_links_to_the_last_one(self, tmp_path: Path) -> None:
        result = _result(tmp_path, variants=False, findings=[_finding(None, step_index=9)])
        assert 'href="#capture-after"' in _section(_page(result, tmp_path), "security")

    def test_stored_findings_and_unknown_tokens_say_so(self, tmp_path: Path) -> None:
        unknown = {k: v for k, v in _finding(None, stored=True).items()
                   if k not in ("selector", "fill_step_index", "payload_variant", "label", "value")}
        section = _section(_page(_result(tmp_path, variants=False, findings=[unknown]), tmp_path), "security")
        assert "chip-stored" in section and "a token this run did not fill" in section

    def test_sql_findings_show_their_rule(self, tmp_path: Path) -> None:
        finding = _finding(None, "sql-error", rule="mariadb-syntax", evidence="You have an error in your SQL syntax")
        section = _section(_page(_result(tmp_path, variants=False, findings=[finding]), tmp_path), "security")
        assert "[mariadb-syntax]" in section and "database error" in section

    def test_cards_are_ordered_worst_kind_first(self, tmp_path: Path) -> None:
        findings = [_finding(None, "sql-error", rule="r"), _finding(None, "script-executed")]
        section = _section(_page(_result(tmp_path, variants=False, findings=findings), tmp_path), "security")
        assert section.index("script-executed") < section.index("sql-error")

    def test_the_grid_shows_the_verdict_and_links_to_the_card(self, tmp_path: Path) -> None:
        page = _page(_result(tmp_path), tmp_path)
        grid = _section(page, "variants")
        assert 'href="#security-xss"' in grid and page.count('id="security-xss"') == 1
        assert 'tr class="ran finding"' in grid
        assert 'href="#capture-@xss__after"' in _section(page, "security")
        assert page.count('id="capture-@xss__after"') == 1

    def test_a_clean_row_says_no_oracle_fired(self, tmp_path: Path) -> None:
        page = _page(_result(tmp_path, findings=[]), tmp_path)
        grid = _section(page, "variants")
        assert "clean: no oracle fired" in grid
        assert 'class="errors security"' not in page

    def test_without_findings_nothing_changes(self, tmp_path: Path) -> None:
        result = _result(tmp_path, variants=False, findings=[])
        del result["security_findings"]
        report = render_report(result, tmp_path / "report")
        body = Path(report.index_path).read_text(encoding="utf-8")
        body = body[body.index("<body>"):]
        assert 'id="' not in body and "Security" not in body and "Dialogs" not in body
        assert "security_findings" not in report.to_dict()

    def test_dialogs_are_listed_apart(self, tmp_path: Path) -> None:
        result = _result(tmp_path, variants=False, findings=[])
        result["dialogs"] = [{"step_index": 2, "type": "confirm", "message": "Send <it>?", "url": "http://site.test/"}]
        section = _section(_page(result, tmp_path), "dialogs")
        assert "confirm" in section and "Send &lt;it&gt;?" in section
