"""Browser tests for recordings: the fixture's `/journey/` pages browsed with
Playwright's mouse and keyboard standing in for the user, and the steps the
recorder writes from it. Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

import json
import threading
import time
from dataclasses import replace
from pathlib import Path

import pytest

from fuzzmark.driver.record import record
from fuzzmark.driver.walk import close_all_walks
from fuzzmark.jobs import get_job
from fuzzmark.project import init_project, load_project
from fuzzmark.server import routes as server_routes
from fuzzmark.server.routes import _walk_config, dispatch

pytestmark = pytest.mark.browser


@pytest.fixture(autouse=True)
def _close_walks():
    yield
    close_all_walks()


def _config(tmp_path: Path, base: str, environment: str | None = None):
    path = tmp_path / "project.json"
    init_project(path, "recordings", f"{base}/journey/", environment=environment)
    return str(path), _walk_config(str(path), load_project(path))


def _record(tmp_path: Path, base: str, start: str, actor, *, steps=None, environment=None):
    project, config = _config(tmp_path, base, environment)
    events: list[dict] = []
    result = record(config, start, steps=steps, on_event=events.append, actor=actor)
    return project, result, events


def _replay(project: str, steps: list[dict]) -> dict:
    opened = dispatch("POST", "/api/walks", {"path": project, "url": steps[0]["url"]})
    return dispatch("POST", f"/api/walks/{opened['walk_id']}/rebuild", {"steps": steps})


def _cta(page: dict, **match) -> dict:
    return next(c for c in page["ctas"] if all(c.get(k) == v for k, v in match.items()))


def _reasons(events: list[dict]) -> list[str]:
    return [e["reason"] for e in events if e["event"] == "recording_note"]


def test_browsing_records_the_steps_a_walk_writes(fixture_http_url: str, tmp_path: Path) -> None:
    home = f"{fixture_http_url}/journey/"

    def browse(page) -> None:
        page.get_by_role("link", name="Read the posts").click()
        page.wait_for_url("**/journey/posts")
        for _ in range(6):
            page.mouse.wheel(0, 2000)
            page.wait_for_timeout(200)
        page.get_by_role("link", name="Kilo").wait_for()
        page.wait_for_timeout(1700)
        page.get_by_role("link", name="Kilo").click()
        page.wait_for_url("**/journey/posts/kilo")
        page.click("#comment-name")
        page.keyboard.type("Ada Lovelace")
        page.click("#comment-text")
        page.keyboard.type("Recorded, not walked.")
        page.click("#comment-submit")
        page.get_by_text("Your comment was received.").wait_for()

    project, result, events = _record(tmp_path, fixture_http_url, home, browse)

    walk = dispatch("POST", "/api/walks", {"path": project, "url": home})
    read = _cta(walk["page"], label="Read the posts")
    assert result.stopped == "done"
    assert result.failed_at is None
    kinds = [(s["kind"], s.get("action") or s.get("to")) for s in result.steps]
    assert kinds == [
        ("interact", "click"),
        ("scroll", "bottom"),
        ("interact", "click"),
        ("fill", None),
        ("fill", None),
        ("interact", "click"),
    ]
    assert result.steps[0]["selector"] == read["selector"], "the selector extraction gives"
    kilo = result.entries[2]
    assert kilo["target"] == "Kilo"
    assert kilo["list"]["index"] == 11, "a list item records this item, with its list"
    assert result.steps[2]["selector"] == kilo["item_selector"]
    assert result.steps[3] == {"kind": "fill", "selector": "#comment-name", "value": "Ada Lovelace"}
    assert result.steps[4] == {
        "kind": "fill", "selector": "#comment-text", "value": "Recorded, not walked.", "unique": True,
    }, "a textarea's value is new each run, as a starter test writes it"
    assert result.steps[5]["selector"] == "#comment-submit"
    assert [e["target"] for e in result.entries] == [
        "Read the posts", None, "Kilo", "Name", "Comment", "Post comment",
    ]
    assert _reasons(events) == []

    pages = [e["url"] for e in events if e["event"] == "page_changed"]
    assert pages == [
        f"{fixture_http_url}/journey/posts",
        f"{fixture_http_url}/journey/posts/kilo",
        f"{fixture_http_url}/journey/posts/kilo/comment",
    ]
    recorded = [e for e in events if e["event"] == "step_recorded"]
    assert [e["index"] for e in recorded] == [0, 1, 2, 3, 4, 5]

    replay = _replay(project, [{"kind": "visit", "url": home}, *result.steps])
    assert replay["failed_at"] is None
    assert replay["page"]["url"] == f"{fixture_http_url}/journey/posts/kilo/comment"


def test_fields_choices_and_enter(fixture_http_url: str, tmp_path: Path) -> None:
    contact = f"{fixture_http_url}/journey/contact"

    def browse(page) -> None:
        page.click("#c-name")
        page.keyboard.type("Ad")
        page.click("#c-email")
        page.click("#c-name")
        page.keyboard.type("a")
        page.click("#c-email")
        page.keyboard.type("ada@example.com")
        page.click("#c-topic")
        page.keyboard.press("Escape")
        page.select_option("#c-topic", "bug")
        page.get_by_text("Phone").click()
        page.get_by_text("I agree").click()
        page.click("#c-message")
        page.keyboard.type("Hello there")
        page.click("#c-name")
        page.keyboard.press("End")
        page.keyboard.type(" L")
        page.keyboard.press("Enter")
        page.get_by_text("Your message was sent.").wait_for()

    project, result, events = _record(tmp_path, fixture_http_url, contact, browse)
    assert result.steps == [
        {"kind": "fill", "selector": "#c-name", "value": "Ada"},
        {"kind": "fill", "selector": "#c-email", "value": "ada@example.com"},
        {"kind": "interact", "selector": "#c-topic", "action": "select_option", "value": "bug"},
        {"kind": "interact", "selector": "#reply-phone", "action": "check"},
        {"kind": "interact", "selector": "#c-agree", "action": "check"},
        {"kind": "fill", "selector": "#c-message", "value": "Hello there", "unique": True},
        {"kind": "fill", "selector": "#c-name", "value": "Ada L"},
        {"kind": "interact", "selector": "#c-send", "action": "click"},
    ]
    replaced = [e for e in events if e["event"] == "step_recorded" and "replaces" in e]
    assert [e["replaces"] for e in replaced] == [0], "a field changed again at once replaces its fill"
    assert result.entries[-1]["target"] == "Send message", "Enter is a click on the button it sends with"
    assert _reasons(events) == []

    replay = _replay(project, [{"kind": "visit", "url": contact}, *result.steps])
    assert replay["failed_at"] is None
    assert "/journey/contact" in replay["page"]["url"]


def test_what_a_journey_cant_do_records_nothing_and_says_why(
    fixture_http_url: str, tmp_path: Path
) -> None:
    login = f"{fixture_http_url}/journey/login"
    secret = "correct horse battery staple"

    def browse(page) -> None:
        page.click("#login-user")
        page.keyboard.type("ada")
        page.click("#login-pass")
        page.keyboard.type(secret)
        page.click("#login-user")
        page.click("#elsewhere")
        page.wait_for_timeout(300)
        page.evaluate(
            """() => {
              const main = document.querySelector('main');
              main.insertAdjacentHTML('beforeend',
                '<a id="tab" href="/journey/posts" target="_blank">In a new tab</a>'
                + '<a id="nowhere">Nowhere</a>');
            }"""
        )
        page.click("#tab")
        page.wait_for_timeout(500)
        page.click("#nowhere")
        page.click("h1") if page.locator("h1").count() else None
        page.wait_for_timeout(300)
        page.goto(f"{fixture_http_url}/journey/posts")
        page.wait_for_timeout(300)
        page.go_back()
        page.wait_for_timeout(300)
        page.reload()
        page.wait_for_timeout(500)

    _project, result, events = _record(tmp_path, fixture_http_url, login, browse)
    assert result.steps == [{"kind": "fill", "selector": "#login-user", "value": "ada"}]
    assert _reasons(events) == [
        "password", "off-site", "new-tab", "not-clickable", "typed-address", "back-forward", "reload",
    ]
    assert secret not in json.dumps(events), "a password is never read"
    assert secret not in json.dumps(result.to_dict())
    note = next(e for e in events if e.get("reason") == "new-tab")
    assert "In a new tab" in note["message"]


def test_production_stops_submits_in_the_page(fixture_http_url: str, tmp_path: Path) -> None:
    post = f"{fixture_http_url}/journey/posts/alpha"
    project, config = _config(tmp_path, fixture_http_url, environment="production")
    payload = next(v for v in sorted(config.guard.security_values) if "{fzm}" not in v)

    def browse(page) -> None:
        page.click("#comment-name")
        page.keyboard.type("Ada")
        page.click("#comment-text")
        page.keyboard.type(payload)
        page.click("#comment-name")
        page.click("#comment-text")
        page.fill("#comment-text", "Hello")
        page.click("#comment-submit")
        page.wait_for_timeout(500)
        page.click("#comment-name")
        page.keyboard.press("Enter")
        page.wait_for_timeout(500)
        assert page.url == post, "the comment was never sent"

    events: list[dict] = []
    result = record(config, post, on_event=events.append, actor=browse)
    assert result.steps == [
        {"kind": "fill", "selector": "#comment-name", "value": "Ada"},
        {"kind": "fill", "selector": "#comment-text", "value": "Hello", "unique": True},
    ]
    assert _reasons(events) == ["security-refused", "submit-stopped"]
    stopped = next(e for e in events if e.get("reason") == "submit-stopped")
    assert "production" in stopped["message"]


def test_the_journey_so_far_replays_first(fixture_http_url: str, tmp_path: Path) -> None:
    home = f"{fixture_http_url}/journey/"
    project, config = _config(tmp_path, fixture_http_url)
    walk = dispatch("POST", "/api/walks", {"path": project, "url": home})
    read = _cta(walk["page"], label="Read the posts")
    so_far = [
        {"kind": "visit", "url": home},
        {"kind": "capture", "name": "home"},
        {"kind": "interact", "selector": read["selector"], "action": "click"},
    ]

    def browse(page) -> None:
        assert page.url == f"{fixture_http_url}/journey/posts"
        page.get_by_role("link", name="Alpha").click()
        page.wait_for_url("**/journey/posts/alpha")

    events: list[dict] = []
    result = record(config, home, steps=so_far, on_event=events.append, actor=browse)
    started = events[0]
    assert started["event"] == "recording_started"
    assert started["url"] == f"{fixture_http_url}/journey/posts"
    assert started["failed_at"] is None
    assert [r["status"] for r in started["replayed"]] == ["ok", "skipped", "ok"]
    assert [e["target"] for e in result.entries] == ["Alpha"], "the replay itself records nothing"

    broken = [*so_far[:2], {"kind": "interact", "selector": "#gone", "action": "click"}]
    events.clear()
    result = record(config, home, steps=broken, on_event=events.append, actor=lambda page: None)
    assert events[0]["failed_at"] == 2
    assert events[0]["url"] == home, "recording starts where the replay stopped"
    assert result.steps == []


def test_done_and_timeout_end_a_recording(fixture_http_url: str, tmp_path: Path) -> None:
    _project, config = _config(tmp_path, fixture_http_url)
    home = f"{fixture_http_url}/journey/"
    done = threading.Event()
    timer = threading.Timer(1.5, done.set)
    timer.start()
    try:
        result = record(config, home, done=done)
    finally:
        timer.cancel()
    assert result.stopped == "done"

    result = record(config, home, done=threading.Event(), timeout_s=0.5)
    assert result.stopped == "timeout"


def test_closing_the_window_keeps_what_was_recorded(fixture_http_url: str, tmp_path: Path) -> None:
    def browse(page) -> None:
        page.get_by_role("link", name="Read the posts").click()
        page.wait_for_url("**/journey/posts")
        page.close()

    _project, result, _events = _record(
        tmp_path, fixture_http_url, f"{fixture_http_url}/journey/", browse
    )
    assert result.stopped == "closed"
    assert [e["target"] for e in result.entries] == ["Read the posts"]


def _headless_job(monkeypatch: pytest.MonkeyPatch, browse) -> None:
    """Run record jobs in a headless window, with `browse` standing in for the user."""

    def headless(config, url, **kw):
        assert config.headless is False, "the job opens a window a person can see"
        return record(replace(config, headless=True), url, actor=browse, **kw)

    monkeypatch.setattr(server_routes, "_record", headless)


def _until(job, event: str, timeout_s: float = 20.0) -> dict:
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        found = [e for e in job.events if e.get("event") == event]
        if found:
            return found[0]
        time.sleep(0.05)
    raise AssertionError(f"no {event} event in {[e.get('event') for e in job.events]}")


def _finish(job) -> dict:
    for _ in job.stream():
        pass
    return job.snapshot()


def _read_the_posts(page) -> None:
    page.get_by_role("link", name="Read the posts").click()
    page.wait_for_url("**/journey/posts")


def test_a_record_job_streams_each_step_and_finishes_with_them(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    project, _ = _config(tmp_path, fixture_http_url)
    home = f"{fixture_http_url}/journey/"
    _headless_job(monkeypatch, _read_the_posts)
    job = get_job(dispatch("POST", "/api/jobs/record", {"path": project, "url": home})["job_id"])

    recorded = _until(job, "step_recorded")
    changed = _until(job, "page_changed")
    assert job.state == "running", "the step arrived while the window was open"
    assert recorded["target"] == "Read the posts"
    assert changed["url"] == f"{fixture_http_url}/journey/posts"

    dispatch("POST", f"/api/jobs/{job.id}/done", {})
    snap = _finish(job)
    assert snap["state"] == "finished", snap
    result = snap["result"]
    assert result["stopped"] == "done"
    assert result["start_url"] == home
    assert result["steps"] == [recorded["step"]]
    rebuilt = _replay(project, [{"kind": "visit", "url": home}, *result["steps"]])
    assert rebuilt["failed_at"] is None


def test_a_record_job_closed_by_hand_or_cancelled(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    project, _ = _config(tmp_path, fixture_http_url)
    home = f"{fixture_http_url}/journey/"

    def browse_and_close(page) -> None:
        _read_the_posts(page)
        page.wait_for_timeout(300)
        page.close()

    _headless_job(monkeypatch, browse_and_close)
    job = get_job(dispatch("POST", "/api/jobs/record", {"path": project, "url": home})["job_id"])
    snap = _finish(job)
    assert snap["state"] == "finished", snap
    assert snap["result"]["stopped"] == "closed"
    assert [s["action"] for s in snap["result"]["steps"]] == ["click"]

    _headless_job(monkeypatch, _read_the_posts)
    job = get_job(dispatch("POST", "/api/jobs/record", {"path": project, "url": home})["job_id"])
    _until(job, "step_recorded")
    dispatch("POST", f"/api/jobs/{job.id}/cancel", {})
    snap = _finish(job)
    assert snap["state"] == "cancelled"
    assert "result" not in snap, "a cancelled recording keeps nothing"


def test_a_recording_replays_a_visit_partway_through(fixture_http_url: str, tmp_path: Path) -> None:
    home = f"{fixture_http_url}/journey/"
    contact = f"{fixture_http_url}/journey/contact"
    steps = [
        {"kind": "visit", "url": home},
        {"kind": "capture", "name": "tour-1-home"},
        {"kind": "visit", "url": contact},
        {"kind": "capture", "name": "tour-2-contact"},
    ]

    def browse(page) -> None:
        assert page.url == contact
        page.get_by_role("link", name="Posts").click()
        page.wait_for_url("**/journey/posts")

    project, result, _events = _record(tmp_path, fixture_http_url, home, browse, steps=steps)
    assert result.failed_at is None
    assert [s["status"] for s in result.replayed] == ["ok", "skipped", "ok", "skipped"]
    assert [s["kind"] for s in result.steps] == ["interact"]
    replay = _replay(project, [*steps, *result.steps])
    assert replay["failed_at"] is None
    assert replay["page"]["url"] == f"{fixture_http_url}/journey/posts"
