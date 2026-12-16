"""Security findings in the agent's summaries and tool text. No browser."""

from __future__ import annotations

from pathlib import Path

from fuzzmark.agent.summaries import LIST_LIMIT, report_summary, run_progress


SKILL = Path(__file__).resolve().parents[2] / ".claude" / "skills" / "fuzzmark-qa" / "SKILL.md"


def _finding(kind: str = "markup-injected", **extra) -> dict:
    return {
        "kind": kind, "step_index": 3, "url": "http://site.test/contact", "stored": False,
        "evidence": '<b data-fzm="fzm0badc0de">', "token": "fzm0badc0de", "selector": "#msg",
        "fill_step_index": 1, "payload_variant": "default", "label": "script tag",
        "value": "<script data-fzm=\"fzm0badc0de\">__fzm('fzm0badc0de')</script>", **extra,
    }


def _body(**report) -> dict:
    return {"report": {"test_name": "t", "entries": [], "verdict_counts": {}, **report}}


class TestReportSummary:
    def test_findings_come_first_worst_kind_first_and_counted(self) -> None:
        summary = report_summary(_body(security_findings=[
            _finding("sql-error", rule="mariadb-syntax"), _finding("script-executed"), _finding(),
        ]))
        assert list(summary)[:4] == ["test", "security_counts", "security_findings", "security_note"]
        assert summary["security_counts"] == {"script-executed": 1, "markup-injected": 1, "sql-error": 1}
        assert [f["kind"] for f in summary["security_findings"]] == [
            "script-executed", "markup-injected", "sql-error"
        ]
        assert summary["security_findings"][2]["rule"] == "mariadb-syntax"

    def test_an_item_names_the_field_payload_and_page(self) -> None:
        [item] = report_summary(_body(security_findings=[_finding()]))["security_findings"]
        assert item == {
            "kind": "markup-injected", "step": 3, "url": "http://site.test/contact",
            "selector": "#msg", "fill_step": 1, "label": "script tag",
            "value": _finding()["value"], "token": "fzm0badc0de",
            "evidence": '<b data-fzm="fzm0badc0de">',
        }

    def test_stored_and_variant_findings_say_so(self) -> None:
        body = _body(
            security_findings=[_finding(stored=True, variant="msg-xss", payload_variant="msg-xss")],
            variants=[{"id": "default"}, {"id": "msg-xss", "security": "markup-injected"}],
        )
        [item] = report_summary(body)["security_findings"]
        assert (item["stored"], item["variant"], item["payload_variant"]) == (True, "msg-xss", "msg-xss")

    def test_the_list_is_capped_with_a_total(self) -> None:
        summary = report_summary(_body(security_findings=[_finding()] * (LIST_LIMIT + 3)))
        assert len(summary["security_findings"]) == LIST_LIMIT
        assert summary["security_findings_total"] == LIST_LIMIT + 3
        assert summary["security_counts"] == {"markup-injected": LIST_LIMIT + 3}

    def test_long_values_are_previewed(self) -> None:
        [item] = report_summary(_body(security_findings=[_finding(value="a" * 5000)]))["security_findings"]
        assert item["value"].endswith("(5,000 characters)")

    def test_clean_rows_get_a_note_that_they_are_not_proof(self) -> None:
        summary = report_summary(_body(
            variants=[{"id": "default"}, {"id": "msg-xss", "security": "clean"}],
            variant_counts={"not-judged": 1, "clean": 1},
        ))
        assert "not proof" in summary["clean_note"]
        assert "security_findings" not in summary

    def test_dialogs_are_listed_and_capped(self) -> None:
        dialogs = [{"step_index": 2, "type": "confirm", "message": "Sure?", "url": "http://x/"}] * 12
        summary = report_summary(_body(dialogs=dialogs))
        assert len(summary["dialogs"]) == LIST_LIMIT and summary["dialogs_total"] == 12

    def test_without_findings_the_summary_is_unchanged(self) -> None:
        summary = report_summary(_body())
        assert not any(k.startswith(("security", "clean", "dialogs")) for k in summary)


class TestRunProgress:
    def test_findings_and_dialogs_are_counted_live(self) -> None:
        out = run_progress([
            {"event": "started", "total_steps": 4},
            {"event": "security_finding", "kind": "sql-error"},
            {"event": "security_finding", "kind": "script-executed"},
            {"event": "security_finding", "kind": "script-executed"},
            {"event": "dialog", "type": "confirm"},
        ])
        assert out["security_findings"] == 3
        assert out["security_counts"] == {"script-executed": 2, "sql-error": 1}
        assert out["dialogs"] == 1

    def test_a_run_without_them_is_unchanged(self) -> None:
        out = run_progress([{"event": "started", "total_steps": 2}])
        assert out == {"steps_done": 0, "total_steps": 2, "captures": []}


class TestGuidance:
    def test_the_tools_tell_the_model_to_copy_payloads_and_that_clean_is_not_proof(
        self, tmp_path: Path
    ) -> None:
        from fuzzmark.agent.connect import EngineLocator
        from fuzzmark.agent.tools import Toolset

        locator = EngineLocator(discovery_path=tmp_path / "engine.json", allow_spawn=False)
        tools = {t["name"]: t["description"] for t in Toolset(locator).definitions()}
        assert "never write or edit a security payload" in tools["suggest_values"]
        assert "security findings first" in tools["run_test"]
        assert "not proof" in tools["run_test"]

    def test_the_skill_covers_security_findings(self) -> None:
        text = SKILL.read_text(encoding="utf-8")
        assert "## Security findings" in text
        for phrase in ("Never write a payload of your own", "`clean` is not safe",
                       "before running any security\n  payload", "`stored`"):
            assert phrase in text
