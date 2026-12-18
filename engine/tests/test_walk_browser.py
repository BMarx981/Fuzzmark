"""Browser tests for walks, driven through the engine's routes against the
fixture server's `/journey/` pages: opening a walk, running steps, the page
each answers with, rebuilding, the guard and the walk's own refusals, and
how many walks stay open. Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import walk as walk_module
from fuzzmark.driver.walk import close_all_walks
from fuzzmark.project import init_project
from fuzzmark.server.routes import RouteError, dispatch

pytestmark = pytest.mark.browser


@pytest.fixture(autouse=True)
def _close_walks():
    yield
    close_all_walks()


def _project(tmp_path: Path, base: str, environment: str | None = None) -> str:
    path = tmp_path / "project.json"
    init_project(path, "walks", f"{base}/journey/", environment=environment)
    return str(path)


def _open(project: str, url: str) -> dict:
    return dispatch("POST", "/api/walks", {"path": project, "url": url})


def _step(walk_id: str, step: dict) -> dict:
    return dispatch("POST", f"/api/walks/{walk_id}/steps", {"step": step})


def _refused(status: int, fn, *args) -> str:
    with pytest.raises(RouteError) as exc:
        fn(*args)
    assert exc.value.status == status, exc.value.message
    return exc.value.message


def _cta(page: dict, **match) -> dict:
    return next(c for c in page["ctas"] if all(c.get(k) == v for k, v in match.items()))


def test_open_answers_with_the_page(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    opened = _open(project, f"{fixture_http_url}/journey/")
    assert opened["steps"] == [{"kind": "visit", "url": f"{fixture_http_url}/journey/"}]
    page = opened["page"]
    assert page["url"] == f"{fixture_http_url}/journey/"
    assert page["title"] == "Journey home"
    shot = Path(page["screenshot"])
    assert shot.exists()
    assert shot.parent == tmp_path / ".fuzzmark" / "walks" / opened["walk_id"]
    assert (tmp_path / ".fuzzmark" / ".gitignore").read_text() == "*\n"
    read = _cta(page, label="Read the posts")
    box = read["box"]
    assert box["width"] > 0 and box["height"] > 0
    assert 0 <= box["x"] < page["size"]["width"]
    assert 0 <= box["y"] < page["size"]["height"]
    assert page["fields"] == []


def test_a_journey_step_by_step(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    opened = _open(project, f"{fixture_http_url}/journey/")
    wid = opened["walk_id"]
    read = _cta(opened["page"], label="Read the posts")

    click = {"kind": "interact", "selector": read["selector"], "action": "click"}
    listed = _step(wid, click)
    assert listed["index"] == 1
    assert listed["step"] == click
    assert listed["page"]["url"] == f"{fixture_http_url}/journey/posts"
    first = _cta(listed["page"], href="/journey/posts/alpha")
    assert (first["list"]["index"], first["list"]["count"]) == (1, 6)

    scrolled = _step(wid, {"kind": "scroll", "to": "bottom"})
    posts = [c for c in scrolled["page"]["ctas"] if (c.get("href") or "").startswith("/journey/posts/")]
    assert len(posts) == 18
    assert all(c["box"] is not None for c in posts)

    fourth = _cta(scrolled["page"], href="/journey/posts/delta")
    post = _step(wid, {"kind": "interact", "selector": fourth["list"]["selector"], "action": "click"})
    assert post["page"]["url"] == f"{fixture_http_url}/journey/posts/delta"
    fields = {f["selector"]: f for f in post["page"]["fields"]}
    assert {"#comment-name", "#comment-text"} <= set(fields)
    assert fields["#comment-name"]["box"] is not None

    _step(wid, {"kind": "fill", "selector": "#comment-name", "value": "Ada"})
    _step(wid, {"kind": "fill", "selector": "#comment-text", "value": "Nice post."})
    sent = _step(wid, {"kind": "submit", "selector": "#comment-submit"})
    assert sent["index"] == 6
    assert sent["page"]["url"] == f"{fixture_http_url}/journey/posts/delta/comment"
    shots = sorted(Path(sent["page"]["screenshot"]).parent.glob("*.png"))
    assert len(shots) == 7

    assert dispatch("POST", f"/api/walks/{wid}/close", {}) == {"ok": True, "closed": True}
    assert not Path(sent["page"]["screenshot"]).parent.exists()
    _refused(404, _step, wid, {"kind": "wait", "seconds": 0.1})


def test_rebuild_replays_and_marks_the_step_that_fails(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(walk_module, "STEP_TIMEOUT_MS", 2000)
    project = _project(tmp_path, fixture_http_url)
    wid = _open(project, f"{fixture_http_url}/journey/")["walk_id"]
    alpha = 'ul.post-list > li.post-teaser > h2 > a >> nth=0'
    steps = [
        {"kind": "visit", "url": f"{fixture_http_url}/journey/posts"},
        {"kind": "interact", "selector": alpha, "action": "click"},
        {"kind": "capture", "name": "walk-post"},
        {"kind": "expect", "check": "text_visible", "text": "Alpha"},
    ]
    rebuilt = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": steps})
    assert [s["status"] for s in rebuilt["steps"]] == ["ok", "ok", "skipped", "skipped"]
    assert rebuilt["failed_at"] is None
    assert rebuilt["page"]["url"] == f"{fixture_http_url}/journey/posts/alpha"

    broken = [
        {"kind": "visit", "url": f"{fixture_http_url}/journey/posts?order=reversed"},
        {"kind": "interact", "selector": 'a[href="/journey/posts/alpha"]', "action": "click"},
        {"kind": "capture", "name": "walk-post"},
    ]
    failed = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": broken})
    assert [s["status"] for s in failed["steps"]] == ["ok", "failed", "not-run"]
    assert failed["failed_at"] == 1
    assert failed["steps"][1]["error"] == (
        'step 1 could not run: nothing on the page matches a[href="/journey/posts/alpha"]'
    )
    assert failed["page"]["url"] == f"{fixture_http_url}/journey/posts?order=reversed"
    after = _step(wid, {"kind": "scroll", "to": "bottom"})
    assert after["index"] == 1


def test_a_walk_stays_on_the_site(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    message = _refused(400, _open, project, "http://elsewhere.invalid/")
    assert "stays on the project's site" in message
    wid = _open(project, f"{fixture_http_url}/journey/")["walk_id"]
    message = _refused(422, _step, wid, {"kind": "interact", "selector": "#elsewhere", "action": "click"})
    assert "leads off the project's site, to http://elsewhere.invalid/" in message
    still = _step(wid, {"kind": "wait", "seconds": 0.1})
    assert still["page"]["url"] == f"{fixture_http_url}/journey/"


def test_password_placeholder_and_non_walk_steps_are_refused(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(walk_module, "STEP_TIMEOUT_MS", 2000)
    project = _project(tmp_path, fixture_http_url)
    wid = _open(project, f"{fixture_http_url}/journey/login")["walk_id"]
    message = _refused(400, _step, wid, {"kind": "fill", "selector": "#login-pass", "value": "secret"})
    assert "password field" in message
    message = _refused(400, _step, wid, {"kind": "fill", "selector": "#login-user", "value": "a{fzm}"})
    assert "{fzm}" in message
    message = _refused(400, _step, wid, {"kind": "capture", "name": "walk-login"})
    assert "add capture steps to the journey without the walk" in message
    _refused(400, _step, wid, {"kind": "visit", "url": f"{fixture_http_url}/journey/"})
    _refused(400, _step, wid, {"kind": "scroll"})
    missing = _refused(422, _step, wid, {"kind": "interact", "selector": "#nope", "action": "click"})
    assert missing == "step 1 could not run: nothing on the page matches #nope"
    filled = _step(wid, {"kind": "fill", "selector": "#login-user", "value": "ada"})
    assert filled["index"] == 1


def test_production_follows_links_but_refuses_submits(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url, environment="production")
    opened = _open(project, f"{fixture_http_url}/journey/posts")
    wid = opened["walk_id"]
    alpha = _cta(opened["page"], href="/journey/posts/alpha")
    post = _step(wid, {"kind": "interact", "selector": alpha["selector"], "action": "click"})
    assert post["page"]["url"] == f"{fixture_http_url}/journey/posts/alpha"
    _step(wid, {"kind": "fill", "selector": "#comment-name", "value": "Ada"})
    _refused(403, _step, wid, {"kind": "interact", "selector": "#comment-submit", "action": "click"})
    _refused(403, _step, wid, {"kind": "submit", "selector": "#comment-submit"})


def test_opening_a_third_walk_closes_the_least_recently_used(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    project = _project(tmp_path, fixture_http_url)
    url = f"{fixture_http_url}/journey/"
    first = _open(project, url)["walk_id"]
    second = _open(project, url)["walk_id"]
    _step(first, {"kind": "wait", "seconds": 0.1})
    third = _open(project, url)["walk_id"]
    assert set(walk_module.open_walk_ids()) == {first, third}
    _refused(404, _step, second, {"kind": "wait", "seconds": 0.1})
    monkeypatch.setattr(walk_module, "IDLE_S", 0)
    _refused(404, _step, third, {"kind": "wait", "seconds": 0.1})
    assert walk_module.open_walk_ids() == []
