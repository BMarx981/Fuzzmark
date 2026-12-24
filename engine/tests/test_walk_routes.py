"""Walk routes that answer before a browser starts: missing or off-site
start URLs, unknown walks, and closing one that is not open."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.driver import walk as walk_module
from fuzzmark.project import init_project, load_project
from fuzzmark.server.routes import RouteError, _open_recording as open_recording, _walk_config, dispatch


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


BASE = "http://127.0.0.1:8765"


@pytest.mark.parametrize(("url", "reason"), [
    ("https://example.com/contact", f"That page is on another site. A journey stays on {BASE}."),
    ("http://127.0.0.1:8766/contact", "another site"),
    (f"{BASE}/user/login", "That's a login page."),
    (f"{BASE}/members/", "and journeys see the pages behind it."),
    (f"{BASE}/user/logout", "Journeys never go to pages like this one: session-destroying links."),
    ("/contact", "Give the page's full address, starting with http:// or https://."),
])
def test_a_replay_refuses_an_address_a_page_can_t_be_added_by(
    tmp_path: Path, url: str, reason: str
) -> None:
    project = Path(_project(tmp_path))
    raw = json.loads(project.read_text())
    project.write_text(json.dumps({**raw, "login_url": f"{BASE}/members"}))
    steps = [{"kind": "visit", "url": f"{BASE}/"}, {"kind": "visit", "url": url}]
    status, message = _status("POST", "/api/jobs/record", {"path": str(project), "steps": steps})
    assert status == 400
    assert message.startswith("step 1: ") and reason in message
    assert open_recording(str(project)) is None


def test_a_replay_s_start_is_only_checked_for_the_host(tmp_path: Path) -> None:
    config = _walk_config(_project(tmp_path), load_project(tmp_path / "project.json"))
    login = [{"kind": "visit", "url": "http://127.0.0.1:9999/user/login"}]
    assert walk_module.parse_replay(login, config)[0].url == login[0]["url"]
