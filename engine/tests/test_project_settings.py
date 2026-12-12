"""The project settings route the app uses for the environment guard and the
expected-outcome success signals."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

import fuzzmark.agent.tools as agent_tools
from fuzzmark.server import RouteError, dispatch

_ROUTE = "/api/projects/settings"


def _project(tmp_path: Path, **extra) -> str:
    path = tmp_path / "project.json"
    raw = {"name": "demo", "base_url": "https://client.example.com/", **extra}
    path.write_text(json.dumps(raw), encoding="utf-8")
    return str(path)


def _saved(path: str) -> dict:
    return json.loads(Path(path).read_text(encoding="utf-8"))


def test_marking_the_environment_changes_how_the_host_resolves(tmp_path: Path) -> None:
    path = _project(tmp_path)
    before = dispatch("POST", "/api/projects/load", {"path": path})["resolved"]["environment"]
    assert (before["environment"], before["source"]) == ("production", "default")
    body = dispatch("POST", _ROUTE, {"path": path, "environment": "staging"})
    assert (body["resolved"]["environment"]["environment"], body["resolved"]["environment"]["source"]) == (
        "staging", "project",
    )
    assert _saved(path)["environment"] == "staging"


def test_null_goes_back_to_the_host_table(tmp_path: Path) -> None:
    path = _project(tmp_path, environment="staging")
    body = dispatch("POST", _ROUTE, {"path": path, "environment": None})
    assert body["resolved"]["environment"]["source"] == "default"
    assert "environment" not in _saved(path)


def test_success_signals_set_and_clear_and_other_keys_survive(tmp_path: Path) -> None:
    path = _project(tmp_path, hand_edited={"keep": True}, success_text="Old")
    body = dispatch("POST", _ROUTE, {"path": path, "success_selector": " .thanks ", "success_text": None})
    assert body["success_selector"] == ".thanks"
    saved = _saved(path)
    assert (saved["success_selector"], "success_text" in saved, saved["hand_edited"]) == (".thanks", False, {"keep": True})


@pytest.mark.parametrize(
    "payload, message",
    [
        ({}, "pass at least one of"),
        ({"environment": "prod"}, "'environment' must be one of"),
        ({"success_selector": "  "}, "must be a non-empty string"),
        ({"success_text": 3}, "must be a non-empty string"),
    ],
)
def test_bad_settings_are_refused_and_the_file_is_untouched(
    tmp_path: Path, payload: dict, message: str
) -> None:
    path = _project(tmp_path)
    original = Path(path).read_text(encoding="utf-8")
    with pytest.raises(RouteError, match=message) as excinfo:
        dispatch("POST", _ROUTE, {"path": path, **payload})
    assert excinfo.value.status == 400
    assert Path(path).read_text(encoding="utf-8") == original


def test_the_mcp_tools_never_call_it() -> None:
    assert _ROUTE not in Path(agent_tools.__file__).read_text(encoding="utf-8")


def test_vendor_sandboxes_set_trimmed_and_cleared_with_an_empty_list(tmp_path: Path) -> None:
    path = _project(tmp_path)
    pattern = "*.hsforms.com/submissions/*/12345678/*"
    body = dispatch("POST", _ROUTE, {"path": path, "vendor_sandboxes": [f" {pattern} "]})
    assert body["vendor_sandboxes"] == [pattern]
    assert _saved(path)["vendor_sandboxes"] == [pattern]
    body = dispatch("POST", _ROUTE, {"path": path, "vendor_sandboxes": []})
    assert "vendor_sandboxes" not in body and "vendor_sandboxes" not in _saved(path)


@pytest.mark.parametrize(
    "sandboxes, message",
    [
        ("api.hsforms.com/x/1/*", "must be a list of URL patterns"),
        (["api.hsforms.com"], r"vendor_sandboxes\[0\]: .* would let every HubSpot account through"),
        (["https://api.hsforms.com/x/1/*"], "leave out the scheme"),
        (["example.com/form/1"], "not a known form vendor's host"),
        (["formspree.io/f/abc", "formspree.io/f/abc"], "must not repeat a pattern"),
    ],
)
def test_bad_vendor_sandboxes_are_refused_and_the_file_is_untouched(
    tmp_path: Path, sandboxes: object, message: str
) -> None:
    path = _project(tmp_path)
    original = Path(path).read_text(encoding="utf-8")
    with pytest.raises(RouteError, match=message):
        dispatch("POST", _ROUTE, {"path": path, "vendor_sandboxes": sandboxes})
    assert Path(path).read_text(encoding="utf-8") == original
