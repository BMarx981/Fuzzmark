"""Browser tests for walks, driven through the engine's routes against the
fixture server's `/journey/` pages: opening a walk, running steps, the page
each answers with, rebuilding, the guard and the walk's own refusals, and
how many walks stay open. Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

import functools
import json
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


def test_rebuild_answers_with_every_page_it_leaves(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    home = f"{fixture_http_url}/journey/"
    contact = f"{fixture_http_url}/journey/contact"
    wid = _open(project, home)["walk_id"]
    steps = [
        {"kind": "visit", "url": home},
        {"kind": "capture", "name": "tour-1-home"},
        {"kind": "interact", "selector": "#read-posts", "action": "click"},
        {"kind": "scroll", "to": "bottom"},
        {"kind": "visit", "url": contact},
        {"kind": "fill", "selector": "#c-name", "value": "Ada"},
        {"kind": "interact", "selector": "#c-preview", "action": "click"},
        {"kind": "visit", "url": contact},
    ]
    rebuilt = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": steps})
    assert rebuilt["failed_at"] is None
    assert [s.get("url") for s in rebuilt["steps"]] == [
        home, None, f"{fixture_http_url}/journey/posts", f"{fixture_http_url}/journey/posts",
        contact, contact, contact, contact,
    ]
    pages = {i: s["page"] for i, s in enumerate(rebuilt["steps"]) if "page" in s}
    assert {i: p["title"] for i, p in pages.items()} == {1: "Journey home", 3: "Posts", 6: "Contact"}
    posts = [c for c in pages[3]["ctas"] if (c.get("href") or "").startswith("/journey/posts/")]
    assert len(posts) == 18, "the page as it was left, the scrolled list included"
    shots = {p["screenshot"] for p in pages.values()} | {rebuilt["page"]["screenshot"]}
    assert len(shots) == 4 and all(Path(s).exists() for s in shots)

    broken = [*steps[:3], {"kind": "interact", "selector": "#nope", "action": "click"}]
    failed = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": broken})
    assert failed["failed_at"] == 3
    assert [i for i, s in enumerate(failed["steps"]) if "page" in s] == [1]
    assert failed["page"]["title"] == "Posts"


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


def _set_login_url(project: str, login_url: str) -> None:
    path = Path(project)
    raw = json.loads(path.read_text())
    path.write_text(json.dumps({**raw, "login_url": login_url}))


def _refusals(base: str) -> list[tuple[str, str]]:
    """Addresses no journey goes to, each with part of the reason."""
    host, port = base.rsplit(":", 1)
    return [
        ("http://elsewhere.invalid/", f"That page is on another site. A journey stays on {base}."),
        (f"{host}:{int(port) - 1}/journey/", "another site"),
        (f"{base}/journey/login", "That's a login page."),
        (f"{base}/journey/members?next=1", "and journeys see the pages behind it."),
        (f"{base}/journey/logout", "Journeys never go to pages like this one: session-destroying links."),
        ("/journey/contact", "Give the page's full address"),
    ]


def test_a_walk_goes_to_a_page_no_link_reaches_and_on_from_there(
    fixture_http_url: str, tmp_path: Path
) -> None:
    project = _project(tmp_path, fixture_http_url)
    home = f"{fixture_http_url}/journey/"
    wid = _open(project, home)["walk_id"]
    visit = {"kind": "visit", "url": f"{fixture_http_url}/journey/contact"}
    contact = _step(wid, visit)
    assert (contact["index"], contact["step"]) == (1, visit)
    assert contact["page"]["title"] == "Contact"
    assert "#c-name" in {f["selector"] for f in contact["page"]["fields"]}
    posts = _cta(contact["page"], label="Posts")
    click = {"kind": "interact", "selector": posts["selector"], "action": "click"}
    assert _step(wid, click)["page"]["url"] == f"{fixture_http_url}/journey/posts"

    steps = [{"kind": "visit", "url": home}, visit, {"kind": "capture", "name": "c"}, click]
    rebuilt = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": steps})
    assert [s["status"] for s in rebuilt["steps"]] == ["ok", "ok", "skipped", "ok"]
    assert rebuilt["page"]["url"] == f"{fixture_http_url}/journey/posts"

    moved = {"kind": "visit", "url": f"{fixture_http_url}/journey/moved"}
    landed = _step(wid, moved)
    assert landed["step"] == moved, "the typed address is saved"
    assert landed["page"]["url"] == f"{fixture_http_url}/journey/contact"

    assert json.loads(Path(project).read_text()).get("start_pages") is None


def test_an_address_a_journey_can_t_go_to_is_refused(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    _set_login_url(project, f"{fixture_http_url}/journey/members")
    home = f"{fixture_http_url}/journey/"
    wid = _open(project, home)["walk_id"]
    read = {"kind": "interact", "selector": "#read-posts", "action": "click"}
    _step(wid, read)
    for url, reason in _refusals(fixture_http_url):
        visit = {"kind": "visit", "url": url}
        message = _refused(400, _step, wid, visit)
        assert message.startswith("step 2: ") and reason in message
        rebuild = {"steps": [{"kind": "visit", "url": home}, visit]}
        message = _refused(400, dispatch, "POST", f"/api/walks/{wid}/rebuild", rebuild)
        assert message.startswith("step 1: ") and reason in message
    after = _step(wid, {"kind": "interact", "selector": 'a[href="/journey/posts/alpha"]', "action": "click"})
    assert after["index"] == 2
    assert after["page"]["url"] == f"{fixture_http_url}/journey/posts/alpha"


def test_a_walk_still_starts_where_it_can_t_go_to(fixture_http_url: str, tmp_path: Path) -> None:
    project = _project(tmp_path, fixture_http_url)
    login = f"{fixture_http_url}/journey/login"
    wid = _open(project, login)["walk_id"]
    rebuilt = dispatch(
        "POST", f"/api/walks/{wid}/rebuild", {"steps": [{"kind": "visit", "url": login}]}
    )
    assert rebuilt["failed_at"] is None


def test_a_page_that_does_not_open_leaves_the_walk_where_it_was(
    fixture_http_url: str, tmp_path: Path
) -> None:
    project = _project(tmp_path, fixture_http_url)
    contact = f"{fixture_http_url}/journey/contact"
    wid = _open(project, contact)["walk_id"]
    _step(wid, {"kind": "fill", "selector": "#c-name", "value": "Ada"})
    walk = walk_module.get_walk(wid)

    def typed() -> str:
        return walk._call(lambda: walk._driver.page.input_value("#c-name"))

    away = {"kind": "visit", "url": f"{fixture_http_url}/journey/away"}
    message = _refused(422, _step, wid, away)
    assert "leads off the project's site, to http://elsewhere.invalid/" in message
    assert typed() == "Ada"
    drop = {"kind": "visit", "url": f"{fixture_http_url}/journey/drop"}
    message = _refused(422, _step, wid, drop)
    assert f"step 2 could not open {drop['url']}: the site did not answer" in message
    assert typed() == "Ada"
    after = _step(wid, {"kind": "fill", "selector": "#c-email", "value": "ada@example.com"})
    assert (after["index"], after["page"]["url"]) == (2, contact)

    steps = [{"kind": "visit", "url": contact}, away, {"kind": "wait", "seconds": 0.1}]
    failed = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": steps})
    assert [s["status"] for s in failed["steps"]] == ["ok", "failed", "not-run"]
    assert failed["page"]["url"] == contact


def test_a_page_that_opens_and_then_leaves_the_site_adds_no_step(
    fixture_http_url: str, tmp_path: Path
) -> None:
    project = _project(tmp_path, fixture_http_url)
    home = f"{fixture_http_url}/journey/"
    wid = _open(project, home)["walk_id"]
    message = _refused(422, _step, wid, {"kind": "visit", "url": f"{fixture_http_url}/journey/leaves"})
    assert "leads off the project's site, to http://elsewhere.invalid/" in message
    click = {"kind": "interact", "selector": "#read-posts", "action": "click"}
    assert "rebuild it from its steps" in _refused(409, _step, wid, click)
    dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": [{"kind": "visit", "url": home}]})
    assert _step(wid, click)["index"] == 1


def test_production_still_refuses_submits_after_going_to_a_page(
    fixture_http_url: str, tmp_path: Path
) -> None:
    project = _project(tmp_path, fixture_http_url, environment="production")
    wid = _open(project, f"{fixture_http_url}/journey/")["walk_id"]
    _step(wid, {"kind": "visit", "url": f"{fixture_http_url}/journey/contact"})
    _refused(403, _step, wid, {"kind": "interact", "selector": "#c-send", "action": "click"})


def test_a_reordered_journey_replays_and_its_moved_captures_keep_their_baselines(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """As the journey builder moves pages and steps (item 25, step 3): the
    group a Go to starts moves whole, the steps on a page change order, and
    every capture keeps its name, so the baselines approved before the move
    still match it."""
    from fuzzmark import check as check_module
    from fuzzmark.baselines import apply_approval, plan_approval
    from fuzzmark.check import check_test
    from fuzzmark.compare import PASS
    from fuzzmark.driver import parse_test, run_flow

    project = _project(tmp_path, fixture_http_url)
    home = f"{fixture_http_url}/journey/"
    posts = f"{fixture_http_url}/journey/posts"
    contact = f"{fixture_http_url}/journey/contact"
    alpha = f"{fixture_http_url}/journey/posts/alpha"
    start = [
        {"kind": "visit", "url": home},
        {"kind": "capture", "name": "tour-1-journey"},
        {"kind": "interact", "selector": "#read-posts", "action": "click"},
        {"kind": "capture", "name": "tour-2-posts"},
    ]
    name = {"kind": "fill", "selector": "#c-name", "value": "Ada"}
    email = {"kind": "fill", "selector": "#c-email", "value": "ada@example.com"}
    to_contact = [{"kind": "visit", "url": contact}, name, email, {"kind": "capture", "name": "tour-3-contact"}]
    to_alpha = [{"kind": "visit", "url": alpha}, {"kind": "capture", "name": "tour-4-alpha"}]
    built = [*start, *to_contact, *to_alpha]
    moved = [*start, *to_alpha, to_contact[0], email, name, to_contact[3]]

    wid = _open(project, home)["walk_id"]
    assert dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": built})["failed_at"] is None
    rebuilt = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": moved})
    assert rebuilt["failed_at"] is None
    assert [s["status"] for s in rebuilt["steps"]] == [
        "ok", "skipped", "ok", "skipped", "ok", "skipped", "ok", "ok", "ok", "skipped",
    ]
    assert [s.get("url") for s in rebuilt["steps"]] == [
        home, None, posts, None, alpha, None, contact, contact, contact, None,
    ]
    assert rebuilt["page"]["url"] == contact
    dispatch("POST", f"/api/walks/{wid}/close", {})

    monkeypatch.setattr(check_module, "_run_flow", functools.partial(run_flow, timeout_ms=5000))
    baselines = tmp_path / "baselines"
    first = run_flow(parse_test({"name": "tour", "flow": built}), tmp_path / "run-0", timeout_ms=5000)
    assert not first.control_stopped
    apply_approval(plan_approval(first.to_dict(), baselines))
    checked = check_test(
        parse_test({"name": "tour", "flow": moved}),
        tmp_path / "run-1",
        report_dir=tmp_path / "report-1",
        baselines_dir=baselines,
    )
    assert not checked.stopped
    assert [(e.name, e.verdict) for e in checked.report.entries] == [
        ("tour-1-journey", PASS), ("tour-2-posts", PASS), ("tour-4-alpha", PASS), ("tour-3-contact", PASS),
    ]
