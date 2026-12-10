"""Browser tests for the environment guard's checks against the live page.

The fixtures are `file://` pages, which the host table calls `local`, so these
tests mark them `production` through a guard whose base_url is a fixture page.
Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import (
    CAPTURE,
    CLICK,
    FILL,
    INTERACT,
    SUBMIT,
    VISIT,
    FlowStep,
    Guard,
    GuardRefused,
    Test,
    run_flow,
)
from fuzzmark.project import PRODUCTION

pytestmark = pytest.mark.browser

SCRIPT = "<script>alert(1)</script>"


class _NoPreflight(Guard):
    """A guard that skips the static check, so only the live-page checks run."""

    def preflight(self, test: Test) -> None:
        return None


def _production(url: str, cls: type[Guard] = Guard, **flags: bool) -> Guard:
    return cls(base_url=url, environment=PRODUCTION, **flags)


def _test(url: str, *steps: FlowStep) -> Test:
    return Test(
        name="guarded",
        flow=[FlowStep(kind=VISIT, url=url), *steps, FlowStep(kind=CAPTURE, name="end")],
    )


def _ctas_url() -> str:
    return (Path(__file__).resolve().parents[1] / "fixtures" / "ctas.html").as_uri()


def test_click_on_a_form_submit_button_is_refused(tmp_path: Path, fixture_form_url: str) -> None:
    test = _test(
        fixture_form_url,
        FlowStep(kind=INTERACT, selector="button[type='submit']", action=CLICK),
    )
    with pytest.raises(GuardRefused) as excinfo:
        run_flow(test, tmp_path, guard=_production(fixture_form_url))
    assert excinfo.value.action == "submit"
    assert excinfo.value.step_index == 1
    assert "clicks a submit button" in str(excinfo.value)
    assert not (tmp_path / "end.png").exists()


def test_click_on_a_button_outside_a_form_runs(tmp_path: Path) -> None:
    url = _ctas_url()
    test = _test(url, FlowStep(kind=INTERACT, selector="#btn-submit", action=CLICK))
    result = run_flow(test, tmp_path, guard=_production(url))
    assert [c.name for c in result.captures] == ["end"]
    assert result.environment["environment"] == PRODUCTION


def test_submit_is_checked_against_the_live_page(tmp_path: Path, fixture_form_url: str) -> None:
    test = _test(fixture_form_url, FlowStep(kind=SUBMIT, selector="button[type='submit']"))
    with pytest.raises(GuardRefused) as excinfo:
        run_flow(test, tmp_path, guard=_production(fixture_form_url, _NoPreflight))
    assert excinfo.value.action == "submit"
    assert excinfo.value.host == "file://"


def test_security_fill_is_checked_against_the_live_page(
    tmp_path: Path, fixture_form_url: str
) -> None:
    test = _test(fixture_form_url, FlowStep(kind=FILL, selector="#email", value=SCRIPT))
    with pytest.raises(GuardRefused) as excinfo:
        run_flow(test, tmp_path, guard=_production(fixture_form_url, _NoPreflight))
    assert excinfo.value.action == "security"


def test_allow_flags_let_the_run_through(tmp_path: Path, fixture_form_url: str) -> None:
    test = _test(
        fixture_form_url,
        FlowStep(kind=FILL, selector="#msg", value=SCRIPT),
        FlowStep(kind=INTERACT, selector="button[type='submit']", action=CLICK),
    )
    guard = _production(fixture_form_url, allow_submit=True, allow_security=True)
    result = run_flow(test, tmp_path, guard=guard)
    assert [c.name for c in result.captures] == ["end"]
    assert result.environment["allow_submit"] is True
    assert result.environment["allow_security"] is True


def test_default_guard_treats_file_pages_as_local(tmp_path: Path, fixture_form_url: str) -> None:
    test = _test(
        fixture_form_url,
        FlowStep(kind=FILL, selector="#msg", value=SCRIPT),
        FlowStep(kind=SUBMIT, selector="button[type='submit']"),
    )
    result = run_flow(test, tmp_path)
    assert result.environment["environment"] == "local"
    assert result.environment["source"] == "rule:file"
