"""Environment guard: preflight refusals, messages, and the CLI, server, and MCP surfaces.

Browser-free. The runtime checks against a live page are in
`test_guard_browser.py`.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark import cli
from fuzzmark.agent import EngineLocator, Toolset, ToolError
from fuzzmark.agent.summaries import report_summary
from fuzzmark.agent.tools import GUARD_REFUSED_PREFIX
from fuzzmark.driver import Guard, GuardRefused, RunResult, parse_test
from fuzzmark.project import PRODUCTION, STAGING, parse_project
from fuzzmark.report import render_report
from fuzzmark.server import RouteError, dispatch
from fuzzmark.server import routes as server_routes

from tests.test_agent_runs import engine, project, toolset  # noqa: F401


SCRIPT = "<script>alert(1)</script>"


def _flow(url: str, *steps: dict) -> dict:
    return {
        "name": "Guarded",
        "flow": [{"kind": "visit", "url": url}, *steps, {"kind": "capture", "name": "end"}],
    }


SUBMIT = {"kind": "submit", "selector": "button[type=submit]"}
CLICK = {"kind": "interact", "selector": "button.send", "action": "click"}


def _fill(value: str) -> dict:
    return {"kind": "fill", "selector": "#name", "value": value}


def _refusal(guard: Guard, raw: dict) -> GuardRefused:
    with pytest.raises(GuardRefused) as excinfo:
        guard.preflight(parse_test(raw))
    return excinfo.value


class TestPreflight:
    def test_submit_on_unknown_host_is_refused(self) -> None:
        exc = _refusal(Guard(), _flow("https://client-site.com/contact", SUBMIT))
        assert exc.action == "submit"
        assert exc.host == "client-site.com"
        assert exc.environment == PRODUCTION
        assert exc.step_index == 1
        message = str(exc)
        assert message.startswith(GUARD_REFUSED_PREFIX)
        assert "client-site.com" in message
        assert "production" in message
        assert "--allow-submit" in message
        assert "--project" in message

    def test_security_fill_on_unknown_host_is_refused(self) -> None:
        exc = _refusal(Guard(), _flow("https://client-site.com/", _fill(SCRIPT)))
        assert exc.action == "security"
        assert SCRIPT in str(exc)
        assert "--allow-security" in str(exc)

    @pytest.mark.parametrize(
        "url",
        [
            "file:///tmp/form.html",
            "http://localhost:8000/",
            "https://site.ddev.site/",
            "https://staging.client-site.com/",
            "https://dev-acme.pantheonsite.io/",
        ],
    )
    def test_local_and_staging_hosts_pass(self, url: str) -> None:
        Guard().preflight(parse_test(_flow(url, _fill(SCRIPT), SUBMIT)))

    def test_ordinary_fill_and_capture_pass_on_production(self) -> None:
        Guard().preflight(parse_test(_flow("https://client-site.com/", _fill("Ada Lovelace"))))

    def test_click_after_an_expect_fill_is_refused_as_a_submit(self) -> None:
        exc = _refusal(
            Guard(),
            _flow("https://client-site.com/contact", {**_fill("x@example.com"), "expect": "accepted"}, CLICK),
        )
        assert exc.action == "submit"
        assert exc.step_index == 2
        assert "clicks a submit button" in str(exc)

    def test_click_after_an_expect_fill_passes_with_allow_submit(self) -> None:
        Guard(allow_submit=True).preflight(
            parse_test(
                _flow("https://client-site.com/", {**_fill("x@example.com"), "expect": "accepted"}, CLICK)
            )
        )

    def test_plain_click_is_left_to_the_live_check(self) -> None:
        Guard().preflight(parse_test(_flow("https://client-site.com/", _fill("Ada Lovelace"), CLICK)))

    def test_a_visit_ends_the_wait_for_a_submit(self) -> None:
        raw = _flow(
            "https://staging.client-site.com/",
            {**_fill("x@example.com"), "expect": "accepted"},
            SUBMIT,
            {"kind": "visit", "url": "https://client-site.com/"},
            CLICK,
        )
        Guard().preflight(parse_test(raw))

    def test_allow_submit_does_not_allow_security(self) -> None:
        guard = Guard(allow_submit=True)
        guard.preflight(parse_test(_flow("https://client-site.com/", SUBMIT)))
        exc = _refusal(guard, _flow("https://client-site.com/", _fill(SCRIPT), SUBMIT))
        assert exc.action == "security"

    def test_allow_security_does_not_allow_submit(self) -> None:
        guard = Guard(allow_security=True)
        guard.preflight(parse_test(_flow("https://client-site.com/", _fill(SCRIPT))))
        exc = _refusal(guard, _flow("https://client-site.com/", _fill(SCRIPT), SUBMIT))
        assert exc.action == "submit"

    def test_both_flags_allow_both(self) -> None:
        Guard(allow_submit=True, allow_security=True).preflight(
            parse_test(_flow("https://client-site.com/", _fill(SCRIPT), SUBMIT))
        )

    def test_judges_each_step_by_the_last_visit(self) -> None:
        raw = _flow(
            "http://localhost:8000/",
            SUBMIT,
            {"kind": "visit", "url": "https://client-site.com/"},
            SUBMIT,
        )
        exc = _refusal(Guard(), raw)
        assert exc.step_index == 3
        assert exc.host == "client-site.com"

    def test_every_built_in_security_row_is_caught(self) -> None:
        from fuzzmark.suggestions import security_values

        for value in security_values():
            exc = _refusal(Guard(), _flow("https://client-site.com/", _fill(value)))
            assert exc.action == "security"


class TestProjectGuard:
    def _project(self, tmp_path: Path, **extra) -> object:
        return parse_project({"name": "p", "base_url": "https://client-site.com/", **extra}, tmp_path)

    def test_project_environment_unblocks_its_host(self, tmp_path: Path) -> None:
        guard = Guard.for_project(self._project(tmp_path, environment=STAGING))
        guard.preflight(parse_test(_flow("https://client-site.com/form", _fill(SCRIPT), SUBMIT)))

    def test_project_environment_does_not_cover_other_hosts(self, tmp_path: Path) -> None:
        guard = Guard.for_project(
            self._project(tmp_path, environment=STAGING), project_file="/p/project.json"
        )
        exc = _refusal(guard, _flow("https://www.client-site.com/", SUBMIT))
        assert "not the host of the project's base_url" in str(exc)
        assert "--allow-submit" in str(exc)

    def test_message_names_the_project_file(self, tmp_path: Path) -> None:
        guard = Guard.for_project(self._project(tmp_path), project_file="/p/project.json")
        message = str(_refusal(guard, _flow("https://client-site.com/", SUBMIT)))
        assert '"environment"' in message and "/p/project.json" in message
        assert "defaults to production" in message

    def test_project_marked_production_says_so(self, tmp_path: Path) -> None:
        guard = Guard.for_project(
            parse_project(
                {"name": "p", "base_url": "http://localhost/", "environment": PRODUCTION}, tmp_path
            )
        )
        message = str(_refusal(guard, _flow("http://localhost/", SUBMIT)))
        assert "the project file sets it" in message

    def test_custom_table_security_rows_count(self, tmp_path: Path) -> None:
        (tmp_path / "tables.json").write_text(
            json.dumps(
                {"tables": {"text": {"extend": [
                    {"category": "security", "value": "{{7*7}}", "label": "template"},
                    {"category": "format-valid", "value": "plain", "label": "plain"},
                ]}}}
            )
        )
        guard = Guard.for_project(self._project(tmp_path, tables="tables.json"))
        assert guard.is_security_value("{{7*7}}")
        assert guard.is_security_value(SCRIPT)
        assert not guard.is_security_value("plain")

    def test_broken_custom_tables_keep_built_ins(self, tmp_path: Path) -> None:
        (tmp_path / "tables.json").write_text("{not json")
        guard = Guard.for_project(self._project(tmp_path, tables="tables.json"))
        assert guard.is_security_value(SCRIPT)


def test_describe_reports_first_page_and_allowances() -> None:
    test = parse_test(_flow("https://staging.client-site.com/"))
    assert Guard(allow_submit=True).describe(test) == {
        "environment": STAGING,
        "host": "staging.client-site.com",
        "source": "rule:staging-subdomain",
        "allow_submit": True,
        "allow_security": False,
        "allow_vendor_submit": False,
    }


class TestVendorBlock:
    POST = "POST"

    def test_a_vendor_submit_is_blocked_on_every_environment(self) -> None:
        guard = Guard(base_url="http://site.ddev.site/", environment="local")
        rule = guard.vendor_block(self.POST, "https://forms.hsforms.com/submissions/v3/public/submit")
        assert rule is not None and rule.vendor == "HubSpot"

    def test_reads_are_let_through(self) -> None:
        assert Guard().vendor_block("GET", "https://js.hsforms.net/forms/embed/v2.js") is None
        assert Guard().vendor_block("GET", "https://forms.hsforms.com/embed/v3/form/1/abc") is None

    def test_the_allow_flag_lets_it_through(self) -> None:
        guard = Guard(allow_vendor_submit=True)
        assert guard.vendor_block(self.POST, "https://forms.hsforms.com/submit") is None

    def test_the_projects_own_host_is_never_a_vendor(self) -> None:
        guard = Guard(base_url="https://acme.typeform.com/")
        assert guard.vendor_block(self.POST, "https://acme.typeform.com/forms/x") is None
        assert guard.vendor_block(self.POST, "https://api.typeform.com/forms/x") is not None


class TestVendorSandboxes:
    SANDBOX = "*.hsforms.com/submissions/*/12345678/*"
    SANDBOX_URL = "https://api.hsforms.com/submissions/v3/integration/submit/12345678/abc"
    LIVE_URL = "https://api.hsforms.com/submissions/v3/integration/submit/99999999/abc"

    def _guard(self, tmp_path: Path, **kw) -> Guard:
        project = parse_project(
            {"name": "p", "base_url": "http://site.ddev.site/", "vendor_sandboxes": [self.SANDBOX]},
            tmp_path,
        )
        return Guard.for_project(project, **kw)

    def test_a_sandbox_portal_goes_through_and_names_its_pattern(self, tmp_path: Path) -> None:
        guard = self._guard(tmp_path)
        match = guard.vendor_check("POST", self.SANDBOX_URL)
        assert match is not None and match.rule.vendor == "HubSpot"
        assert match.sandbox is not None and match.sandbox.text == self.SANDBOX
        assert guard.vendor_block("POST", self.SANDBOX_URL) is None

    def test_other_portals_of_the_same_vendor_stay_blocked(self, tmp_path: Path) -> None:
        guard = self._guard(tmp_path)
        match = guard.vendor_check("POST", self.LIVE_URL)
        assert match is not None and match.sandbox is None
        assert guard.vendor_block("POST", self.LIVE_URL) is not None

    def test_reads_and_the_allow_flag_bypass_the_check(self, tmp_path: Path) -> None:
        assert self._guard(tmp_path).vendor_check("GET", self.LIVE_URL) is None
        assert self._guard(tmp_path, allow_vendor_submit=True).vendor_check("POST", self.LIVE_URL) is None

    def test_describe_lists_the_sandboxes(self, tmp_path: Path) -> None:
        env = self._guard(tmp_path).describe(parse_test(_flow("http://site.ddev.site/")))
        assert env["vendor_sandboxes"] == [self.SANDBOX]
        assert "vendor_sandboxes" not in Guard().describe(parse_test(_flow("http://site.ddev.site/")))


class TestCli:
    def _write(self, tmp_path: Path, raw: dict) -> Path:
        path = tmp_path / "test.json"
        path.write_text(json.dumps(raw))
        return path

    @pytest.mark.parametrize("command", ["run", "check"])
    def test_refusal_exits_2_with_message(
        self, tmp_path: Path, capsys: pytest.CaptureFixture, command: str
    ) -> None:
        test = self._write(tmp_path, _flow("https://client-site.com/", SUBMIT))
        with pytest.raises(SystemExit) as excinfo:
            cli.main([command, str(test), "--out", str(tmp_path / "out")])
        assert excinfo.value.code == cli.GUARD_REFUSED_EXIT
        err = capsys.readouterr().err
        assert err.startswith(GUARD_REFUSED_PREFIX)
        assert "client-site.com" in err

    def test_flags_reach_the_guard(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture
    ) -> None:
        seen: dict = {}

        def fake_run_flow(test, out, *, guard, **_kw):
            guard.preflight(test)
            seen["guard"] = guard
            return RunResult(test_name=test.name, environment=guard.describe(test))

        monkeypatch.setattr(cli, "run_flow", fake_run_flow)
        test = self._write(tmp_path, _flow("https://client-site.com/", _fill(SCRIPT), SUBMIT))
        cli.main(
            ["run", str(test), "--out", str(tmp_path / "out"), "--allow-submit", "--allow-security"]
        )
        assert seen["guard"].allow_submit and seen["guard"].allow_security
        assert not seen["guard"].allow_vendor_submit
        out = json.loads(capsys.readouterr().out)
        assert out["environment"]["environment"] == PRODUCTION
        assert out["environment"]["allow_submit"] is True

        cli.main(["run", str(test), "--out", str(tmp_path / "out"), "--allow-submit",
                  "--allow-security", "--allow-vendor-submit"])
        assert seen["guard"].allow_vendor_submit
        assert json.loads(capsys.readouterr().out)["environment"]["allow_vendor_submit"] is True

    def test_project_environment_applies(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seen: dict = {}

        def fake_run_flow(test, out, *, guard, **_kw):
            guard.preflight(test)
            seen["env"] = guard.describe(test)["environment"]
            return RunResult(test_name=test.name)

        monkeypatch.setattr(cli, "run_flow", fake_run_flow)
        project = tmp_path / "project.json"
        project.write_text(
            json.dumps({"name": "p", "base_url": "https://client-site.com/", "environment": STAGING})
        )
        test = self._write(tmp_path, _flow("https://client-site.com/", SUBMIT))
        cli.main(["run", str(test), "--out", str(tmp_path / "out"), "--project", str(project)])
        assert seen["env"] == STAGING

    def test_project_init_environment_flag(self, tmp_path: Path) -> None:
        path = tmp_path / "project.json"
        cli.main(
            ["project", "init", str(path), "--name", "p", "--base-url", "https://a.com/",
             "--environment", STAGING]
        )
        assert json.loads(path.read_text())["environment"] == STAGING


class TestServerRoute:
    def _project(self, tmp_path: Path, test: dict, **extra) -> str:
        (tmp_path / "tests").mkdir()
        (tmp_path / "tests" / "t.json").write_text(json.dumps(test))
        path = tmp_path / "project.json"
        path.write_text(
            json.dumps({"name": "p", "base_url": "https://client-site.com/", "tests": ["tests/t.json"], **extra})
        )
        return str(path)

    def test_production_submit_is_403_and_starts_no_job(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def fail(*_a, **_kw):
            raise AssertionError("run should not start when the guard refuses")

        monkeypatch.setattr(server_routes, "_run_flow", fail)
        path = self._project(tmp_path, _flow("https://client-site.com/", SUBMIT))
        before = dispatch("GET", "/api/jobs", {})["jobs"]
        with pytest.raises(RouteError) as excinfo:
            dispatch("POST", "/api/jobs/run", {"path": path, "test": "tests/t.json"})
        assert excinfo.value.status == 403
        assert "client-site.com" in excinfo.value.message
        assert str(Path(path).resolve()) in excinfo.value.message
        assert dispatch("GET", "/api/jobs", {})["jobs"] == before

    def test_route_ignores_allow_flags_in_payload(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(server_routes, "_run_flow", lambda *a, **k: None)
        path = self._project(tmp_path, _flow("https://client-site.com/", SUBMIT))
        with pytest.raises(RouteError) as excinfo:
            dispatch(
                "POST",
                "/api/jobs/run",
                {"path": path, "test": "tests/t.json", "allow_submit": True, "allow_security": True},
            )
        assert excinfo.value.status == 403

    def test_project_payload_carries_environment(self, tmp_path: Path) -> None:
        path = self._project(tmp_path, _flow("https://client-site.com/"), environment=STAGING)
        body = dispatch("POST", "/api/projects/load", {"path": path})
        assert body["environment"] == STAGING
        assert body["resolved"]["environment"] == {
            "environment": STAGING,
            "host": "client-site.com",
            "source": "project",
        }


class TestAgent:
    def test_open_project_shows_environment(self, toolset: Toolset) -> None:
        out = toolset.call("open_project", {"path": toolset.project})
        assert out["environment"]["environment"] == STAGING

    def test_refused_run_tells_the_agent_not_to_override(
        self, toolset: Toolset, project: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def fail(*_a, **_kw):
            raise AssertionError("run should not start when the guard refuses")

        monkeypatch.setattr(server_routes, "_run_flow", fail)
        raw = json.loads(project.read_text())
        raw.pop("environment")
        project.write_text(json.dumps(raw))
        toolset.call("save_test", {"test": _flow("http://x/", SUBMIT)})
        with pytest.raises(ToolError) as excinfo:
            toolset.call("run_test", {"test": "Guarded"})
        message = str(excinfo.value)
        assert message.startswith(GUARD_REFUSED_PREFIX)
        assert "Do not change the project's environment" in message

    def test_run_mid_flow_refusal_carries_note(
        self, toolset: Toolset, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def refuse(test, output_dir, *, guard, **_kw):
            raise GuardRefused(
                "Refused: step 2 clicks a submit button (#go) on other.com, which is a "
                "production environment.",
                action="submit", host="other.com", environment=PRODUCTION, step_index=2,
            )

        monkeypatch.setattr(server_routes, "_run_flow", refuse)
        out = toolset.call("run_test", {"test": "signup"})
        assert out["state"] == "error"
        assert out["error"].startswith(GUARD_REFUSED_PREFIX)
        assert "user's decisions" in out["note"]


class TestReport:
    def test_report_and_summary_show_environment(self, tmp_path: Path) -> None:
        env = {
            "environment": PRODUCTION,
            "host": "client-site.com",
            "source": "default",
            "allow_submit": True,
            "allow_security": False,
        }
        report = render_report(
            {"test_name": "t", "captures": [], "environment": env}, tmp_path / "report"
        )
        assert report.to_dict()["environment"] == env
        page = Path(report.index_path).read_text()
        assert "environment <b>production</b>" in page
        assert "allowed: submits" in page
        summary = report_summary({"report": report.to_dict()})
        assert summary["environment"] == {
            "environment": PRODUCTION,
            "host": "client-site.com",
            "source": "default",
            "allowed": ["allow_submit"],
        }

    def test_blocked_vendor_requests_render_and_summarize(self, tmp_path: Path) -> None:
        blocked = {
            "step_index": 3,
            "vendor": "HubSpot",
            "rule": "hubspot",
            "method": "POST",
            "url": "https://forms.hsforms.com/submissions/v3/public/submit",
            "viewport": None,
        }
        report = render_report(
            {"test_name": "t", "captures": [], "blocked_requests": [blocked]}, tmp_path / "report"
        )
        assert report.to_dict()["blocked_requests"] == [blocked]
        page = Path(report.index_path).read_text()
        assert "Blocked vendor requests" in page and "forms.hsforms.com" in page
        summary = report_summary({"report": report.to_dict()})
        assert summary["blocked_requests"] == [blocked]
        assert "--allow-vendor-submit" in summary["blocked_note"]

    def test_old_results_without_environment_render(self, tmp_path: Path) -> None:
        report = render_report({"test_name": "t", "captures": []}, tmp_path / "report")
        assert report.environment is None
        assert 'class="environment"' not in Path(report.index_path).read_text()
        assert "environment" not in report_summary({"report": report.to_dict()})

    def test_sandbox_requests_render_and_summarize(self, tmp_path: Path) -> None:
        sent = {
            "step_index": 3,
            "vendor": "HubSpot",
            "rule": "hubspot",
            "pattern": "*.hsforms.com/submissions/*/12345678/*",
            "method": "POST",
            "url": "https://api.hsforms.com/submissions/v3/integration/submit/12345678/abc",
            "viewport": None,
        }
        env = {
            "environment": "local",
            "host": "site.ddev.site",
            "source": "rule:ddev",
            "allow_submit": False,
            "allow_security": False,
            "allow_vendor_submit": False,
            "vendor_sandboxes": [sent["pattern"]],
        }
        report = render_report(
            {"test_name": "t", "captures": [], "sandbox_requests": [sent], "environment": env},
            tmp_path / "report",
        )
        assert report.to_dict()["sandbox_requests"] == [sent]
        page = Path(report.index_path).read_text()
        assert "Sent to vendor sandboxes" in page and "Blocked vendor requests" not in page
        assert "vendor sandboxes: *.hsforms.com/submissions/*/12345678/*" in page
        summary = report_summary({"report": report.to_dict()})
        assert summary["sandbox_requests"] == [sent]
        assert "vendor_sandboxes" in summary["sandbox_note"]
        assert summary["environment"]["vendor_sandboxes"] == [sent["pattern"]]
