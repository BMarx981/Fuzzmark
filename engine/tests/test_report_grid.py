"""The variants grid: its rows, its counts, and the HTML table. No browser."""

from __future__ import annotations

import re
from pathlib import Path

import cv2
import numpy as np
import pytest

from fuzzmark.report import render_report, variant_counts, variant_grid


def _run(vid: str, fill: dict | None = None, **extra) -> dict:
    return {"id": vid, "fill": fill or {}, "status": "ran", "step_index": None, "reason": None, **extra}


def _fill(selector: str, value: str = "x", expect: str | None = "rejected") -> dict:
    return {selector: {"value": value, **({"expect": expect} if expect else {})}}


def _outcome(variant: str | None, verdict: str = "pass", **extra) -> dict:
    out = {"step_index": 1, "selector": "#mail", "value": "x", "expected": "rejected",
           "outcome": "rejected", "verdict": verdict, "rule": "aria-invalid", **extra}
    return {**out, "variant": variant} if variant else out


def _entry(variant: str | None, verdict: str, viewport: str | None = None) -> dict:
    return {"verdict": verdict, "viewport": viewport, "variant": variant}


class TestRows:
    def test_the_control_is_first_then_variants_grouped_by_field(self) -> None:
        rows = variant_grid(
            [_run("m1", _fill("#mail")), _run("n1", _fill("#name")), _run("m2", _fill("#mail")), _run("default")],
            [], [],
        )
        assert [r.id for r in rows] == ["default", "m1", "m2", "n1"]
        assert (rows[0].control, rows[0].field, rows[0].value) == (True, None, None)

    def test_the_field_is_the_one_with_the_expectation(self) -> None:
        fill = {**_fill("#name", "Ada", None), **_fill("#mail", "nope")}
        [row] = variant_grid([_run("v", fill)], [], [])
        assert (row.field, row.value, row.expected) == ("#mail", "nope", "rejected")
        assert set(row.fill) == {"#name", "#mail"}

    def test_without_an_expectation_it_is_the_first_override(self) -> None:
        fill = {**_fill("#name", "Ada", None), **_fill("#mail", "nope", None)}
        [row] = variant_grid([_run("v", fill)], [], [])
        assert (row.field, row.value, row.expected) == ("#name", "Ada", None)

    def test_the_control_expects_accepted_only_where_it_was_judged(self) -> None:
        judged, = variant_grid([_run("default")], [], [_outcome(None, outcome="accepted", selector="#go")])
        assert (judged.expected, judged.worst.outcome) == ("accepted", "accepted")
        never_submitted, = variant_grid([_run("default")], [], [])
        assert never_submitted.expected is None

    def test_results_go_to_their_own_row(self) -> None:
        control, bad = variant_grid(
            [_run("default"), _run("bad", _fill("#mail"), console_errors=2)],
            [_entry(None, "pass"), _entry("bad", "layout-break")],
            [_outcome(None), _outcome("bad", "accepted-invalid", outcome="accepted", rule="url-changed")],
        )
        assert (control.worst.verdict, control.worst.visual) == ("pass", "pass")
        assert (bad.worst.verdict, bad.worst.rule, bad.worst.visual) == ("accepted-invalid", "url-changed", "layout-break")
        assert bad.console_errors == 2

    def test_a_row_takes_its_worst_outcome_and_capture(self) -> None:
        [row] = variant_grid(
            [_run("v", _fill("#mail"))],
            [_entry("v", "no-baseline"), _entry("v", "content-change"), _entry("v", "pass")],
            [_outcome("v"), _outcome("v", "undetermined", reason="no-signal"), _outcome("v", "rejected-valid", selector="#b")],
        )
        assert (row.worst.verdict, row.worst.outcome_field) == ("rejected-valid", "#b")
        assert row.worst.visual == "content-change"

    def test_one_cell_per_viewport(self) -> None:
        [row] = variant_grid(
            [_run("v", _fill("#mail"))],
            [_entry("v", "pass", "desktop")],
            [_outcome("v", viewport="desktop")],
            [{"step_index": 3, "reason": "rate-limited", "viewport": "mobile", "variant": "v"}],
        )
        assert [(c.viewport, c.verdict, c.visual, c.skipped) for c in row.viewports] == [
            ("desktop", "pass", "pass", None), ("mobile", None, None, "rate-limited"),
        ]

    def test_no_viewport_cells_without_named_viewports(self) -> None:
        [row] = variant_grid([_run("v", _fill("#mail"))], [_entry("v", "pass")], [])
        assert row.to_dict()["viewports"] == []

    def test_counts_add_up_to_the_rows(self) -> None:
        rows = variant_grid(
            [_run("default"), _run("a", _fill("#mail")), _run("b", _fill("#mail", "y", None)),
             _run("c", _fill("#mail"), status="skipped", step_index=2, reason="rate-limited"),
             _run("d", _fill("#mail"), status="stopped", step_index=4, reason="Timeout")],
            [], [_outcome(None), _outcome("a", "accepted-invalid")],
        )
        counts = variant_counts(rows)
        assert counts == {"pass": 1, "accepted-invalid": 1, "not-judged": 1, "skipped": 1, "stopped": 1}

    def test_a_stopped_variant_that_was_judged_counts_by_its_verdict(self) -> None:
        rows = variant_grid([_run("v", _fill("#mail"), status="stopped")], [], [_outcome("v")])
        assert variant_counts(rows) == {"pass": 1}


def _result(tmp_path: Path, viewports: tuple[str | None, ...] = (None,)) -> dict:
    shots = tmp_path / "shots"
    shots.mkdir(exist_ok=True)
    captures, outcomes = [], []
    for variant in (None, "bad"):
        for viewport in viewports:
            path = shots / f"{variant}-{viewport}.png"
            cv2.imwrite(str(path), np.full((30, 30, 3), 90, np.uint8))
            tags = {k: v for k, v in (("viewport", viewport), ("variant", variant)) if v}
            captures.append({"name": "end", "step_index": 4, "screenshot_path": str(path), **tags})
            outcomes.append(_outcome(variant, **({"viewport": viewport} if viewport else {})))
    return {
        "test_name": "t", "captures": captures, "outcomes": outcomes,
        "console_errors": [{"level": "error", "text": "boom", "variant": "bad"}],
        "page_errors": [], "failed_requests": [],
        "variants": [_run("default"), _run("bad", _fill("#mail", "<b>nope</b>"), console_errors=1)],
    }


def _page(result: dict, tmp_path: Path) -> str:
    return Path(render_report(result, tmp_path / "report").index_path).read_text(encoding="utf-8")


def _table(page: str) -> str:
    return re.search(r'<section class="errors variants".*?</section>', page, re.S).group()


class TestHtml:
    def test_the_grid_comes_first_and_its_links_resolve(self, tmp_path: Path) -> None:
        page = _page(_result(tmp_path), tmp_path)
        assert page.index('id="variants"') < page.index('class="entry"')
        targets = set(re.findall(r'href="#([^"]+)"', page))
        assert targets == {"variant-default", "variant-bad", "outcome-default", "outcome-bad"}
        for target in targets:
            assert page.count(f'id="{target}"') == 1

    def test_values_are_escaped_and_errors_name_their_variant(self, tmp_path: Path) -> None:
        page = _page(_result(tmp_path), tmp_path)
        assert "<b>nope</b>" not in page
        assert "&lt;b&gt;nope&lt;/b&gt;" in _table(page)
        assert "1 console" in _table(page)
        assert 'boom <span class="note">[bad]</span>' in page

    def test_a_cell_lists_viewports_only_where_they_differ(self, tmp_path: Path) -> None:
        result = _result(tmp_path, ("desktop", "mobile"))
        assert 'class="at"' not in _table(_page(result, tmp_path))
        result["outcomes"][-1].update(verdict="accepted-invalid", outcome="accepted")
        table = _table(_page(result, tmp_path))
        assert table.count('<span class="at">mobile</span>') == 2
        assert "accepted invalid input" in table

    @pytest.mark.parametrize(
        ("status", "reason", "text"),
        [("skipped", "rate-limited", "skipped at step 3: the site&#x27;s flood control refused more messages"),
         ("stopped", "Timeout 30000ms", "stopped at step 3: Timeout 30000ms")],
    )
    def test_a_row_without_captures_says_why_and_links_nowhere(
        self, tmp_path: Path, status: str, reason: str, text: str
    ) -> None:
        result = _result(tmp_path)
        result["variants"].append(_run("late", _fill("#mail"), status=status, step_index=3, reason=reason))
        page = _page(result, tmp_path)
        assert text in _table(page)
        assert "#variant-late" not in page and "#outcome-late" not in page

    def test_dict_carries_the_rows_and_counts(self, tmp_path: Path) -> None:
        out = render_report(_result(tmp_path), tmp_path / "report").to_dict()
        assert [v["id"] for v in out["variants"]] == ["default", "bad"]
        assert out["variants"][1]["visual"] == "no-baseline"
        assert out["variant_counts"] == {"pass": 2}

    def test_a_test_without_variants_has_no_grid(self, tmp_path: Path) -> None:
        result = _result(tmp_path)
        del result["variants"]
        result["captures"], result["outcomes"] = result["captures"][:1], result["outcomes"][:1]
        report = render_report(result, tmp_path / "report")
        assert "variants" not in report.to_dict() and "variant_counts" not in report.to_dict()
        page = Path(report.index_path).read_text(encoding="utf-8")
        body = page[page.index("<body>"):]
        assert 'id="' not in body and "Variants" not in body


class TestInteractRows:
    @pytest.mark.parametrize(
        ("override", "change", "value"),
        [
            ({"action": "uncheck", "expect": "rejected"}, "unchecked", None),
            ({"action": "check", "expect": "rejected"}, "checked", None),
            ({"action": "skip", "expect": "rejected"}, "left as the page set it", None),
            ({"select": "#phone", "expect": "accepted"}, "#phone chosen", None),
            ({"select": "skip", "expect": "rejected"}, "no radio chosen", None),
            ({"value": "", "expect": "rejected"}, "(empty option)", ""),
            ({"value": "complaint", "expect": "accepted"}, None, "complaint"),
        ],
    )
    def test_the_row_says_what_the_variant_chose(self, override: dict, change: str | None, value: str | None) -> None:
        [row] = variant_grid([_run("v", interact={"#c": override})], [], [])
        assert (row.field, row.change, row.value, row.expected) == ("#c", change, value, override["expect"])
        assert row.to_dict()["interact"] == {"#c": override}
        assert row.to_dict()["change"] == change

    def test_the_field_is_the_override_with_the_expectation_across_both(self) -> None:
        run = _run("v", _fill("#name", "Grace", None), interact={"#consent": {"action": "skip", "expect": "rejected"}})
        [row] = variant_grid([run], [], [])
        assert (row.field, row.change, row.expected) == ("#consent", "left as the page set it", "rejected")

    def test_a_fill_field_has_no_change(self) -> None:
        run = _run("v", _fill("#mail", "nope"), interact={"#consent": {"action": "skip"}})
        [row] = variant_grid([run], [], [])
        assert (row.field, row.change, row.value) == ("#mail", None, "nope")

    def test_rows_without_interact_keep_their_shape(self) -> None:
        [row] = variant_grid([_run("v", _fill("#mail"))], [], [])
        assert "interact" not in row.to_dict() and "change" not in row.to_dict()

    def test_choice_variants_group_by_their_control(self) -> None:
        rows = variant_grid(
            [_run("default"), _run("c1", interact={"#c": {"action": "skip"}}), _run("m1", _fill("#mail")),
             _run("c2", interact={"#c": {"action": "uncheck"}})],
            [], [],
        )
        assert [r.id for r in rows] == ["default", "c1", "c2", "m1"]

    def test_the_html_lists_other_overrides_with_their_choice(self, tmp_path: Path) -> None:
        result = _result(tmp_path)
        result["variants"][1] = _run(
            "bad", _fill("#mail", "nope"), interact={"#consent": {"action": "skip"}, "#topic": {"value": "x"}}
        )
        table = _table(_page(result, tmp_path))
        assert "#consent: left as the page set it" in table
        assert "#topic: &#x27;x&#x27;" in table
