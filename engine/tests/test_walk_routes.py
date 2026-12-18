"""Walk routes that answer before a browser starts: missing or off-site
start URLs, unknown walks, and closing one that is not open."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import walk as walk_module
from fuzzmark.project import init_project
from fuzzmark.server.routes import RouteError, dispatch


def _project(tmp_path: Path) -> str:
    path = tmp_path / "project.json"
    init_project(path, "walks", "http://127.0.0.1:8765/")
    return str(path)


def _status(method: str, path: str, payload: dict) -> tuple[int, str]:
    with pytest.raises(RouteError) as exc:
        dispatch(method, path, payload)
    return exc.value.status, exc.value.message


def test_open_needs_a_url_on_the_project_site(tmp_path: Path) -> None:
    project = _project(tmp_path)
    assert _status("POST", "/api/walks", {"path": project})[0] == 400
    status, message = _status("POST", "/api/walks", {"path": project, "url": "https://example.com/"})
    assert status == 400
    assert "a walk stays on the project's site (http://127.0.0.1:8765/)" in message
    assert walk_module.open_walk_ids() == []
    assert not (tmp_path / ".fuzzmark").exists()


def test_unknown_walks_answer_404() -> None:
    status, message = _status("POST", "/api/walks/abc123/steps", {"step": {"kind": "wait", "seconds": 1}})
    assert status == 404
    assert "rebuild it from its steps" in message
    assert _status("POST", "/api/walks/abc123/rebuild", {"steps": []})[0] == 404
    assert _status("POST", "/api/walks/abc123/steps", {})[0] == 400


def test_closing_a_walk_that_is_not_open() -> None:
    assert dispatch("POST", "/api/walks/abc123/close", {}) == {"ok": True, "closed": False}
