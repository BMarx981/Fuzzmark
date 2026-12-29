"""Journeys' definition of done (spec §11, item 17, step 11), on the fixture
server's `/journey/` pages.

A journey built the way the app builds one, with a walk: open the posts
list, scroll so the list loads all its posts, capture it, click a post
through its list item, scroll the post so its late parts load, and capture
it. Its baselines come from one run, then `RUNS` identical runs (20 unless
`FUZZMARK_JOURNEY_RUNS` says otherwise) must give no false visual verdict.
The same journey on a list without its post stops at the click with a
screenshot of the list, and a position step follows the list when it is
reversed. A journey recorded in a browser window (item 21), with
Playwright's mouse and keyboard standing in for the user, is built into a
test as the journey builder builds it, a capture on each new page, and
must pass the same identical runs.

Marked `gate`: runs only with `--run-gate` (and `--run-browser`).
"""

from __future__ import annotations

import functools
import json
import os
from pathlib import Path

import pytest

from fuzzmark import check as check_module
from fuzzmark.baselines import apply_approval, plan_approval
from fuzzmark.check import check_test
from fuzzmark.compare import PASS
from fuzzmark.driver import parse_test, run_flow
from fuzzmark.driver.record import record
from fuzzmark.driver.walk import close_all_walks
from fuzzmark.project import init_project, load_project
from fuzzmark.server.routes import _walk_config, dispatch

pytestmark = [pytest.mark.browser, pytest.mark.gate]

RUNS = int(os.environ.get("FUZZMARK_JOURNEY_RUNS") or 20)
TIMEOUT_MS = 5000


@pytest.fixture(autouse=True)
def _close_walks():
    yield
    close_all_walks()


def _walked_journey(base: str, tmp_path: Path) -> tuple[dict, dict]:
    """Walks the journey and returns it as the app saves it, with the
    clicked post's list entry."""
    project = tmp_path / "project.json"
    init_project(project, "journey-dod", f"{base}/journey/")
    opened = dispatch("POST", "/api/walks", {"path": str(project), "url": f"{base}/journey/posts"})
    wid = opened["walk_id"]
    flow = list(opened["steps"])

    def step(s: dict) -> dict:
        answer = dispatch("POST", f"/api/walks/{wid}/steps", {"step": s})
        flow.append(answer["step"])
        return answer["page"]

    listed = step({"kind": "scroll", "to": "bottom"})
    posts = [c for c in listed["ctas"] if (c.get("href") or "").startswith("/journey/posts/")]
    assert len(posts) == 18, "the scroll loads the whole list"
    flow.append({"kind": "capture", "name": "journey-dod-1-posts"})
    alpha = next(c for c in posts if c["href"] == "/journey/posts/alpha")
    post = step({"kind": "interact", "selector": alpha["selector"], "action": "click"})
    assert post["url"] == f"{base}/journey/posts/alpha"
    step({"kind": "scroll", "to": "bottom"})
    flow.append({"kind": "capture", "name": "journey-dod-2-alpha"})
    dispatch("POST", f"/api/walks/{wid}/close", {})
    return {"name": "journey-dod", "flow": flow}, alpha


def test_a_walked_journey_has_no_false_verdict_in_identical_runs(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    raw, _ = _walked_journey(fixture_http_url, tmp_path)
    assert [s["kind"] for s in raw["flow"]] == [
        "visit", "scroll", "capture", "interact", "scroll", "capture",
    ]
    test = parse_test(raw)
    monkeypatch.setattr(check_module, "_run_flow", functools.partial(run_flow, timeout_ms=TIMEOUT_MS))

    baselines = tmp_path / "baselines"
    first = run_flow(test, tmp_path / "run-0", timeout_ms=TIMEOUT_MS)
    assert not first.control_stopped
    apply_approval(plan_approval(first.to_dict(), baselines))
    assert len(list(baselines.rglob("*.png"))) == 2

    false = []
    for i in range(1, RUNS + 1):
        checked = check_test(
            test, tmp_path / f"run-{i}", report_dir=tmp_path / f"report-{i}", baselines_dir=baselines
        )
        verdicts = [(e.name, e.verdict) for e in checked.report.entries]
        assert len(verdicts) == 2
        assert not checked.stopped
        false += [(i, name, verdict) for name, verdict in verdicts if verdict != PASS]
    assert false == [], f"false verdicts in {RUNS} identical runs: {false}"


def _recorded_journey(base: str, tmp_path: Path) -> dict:
    """Records home, the posts, the whole list, a post, and its comment form
    filled and posted, and returns it as the journey builder saves it: the
    start page captured, and a capture on each page a recorded click opens."""
    project = tmp_path / "project.json"
    init_project(project, "recorded-dod", f"{base}/journey/")
    config = _walk_config(str(project), load_project(project))

    def browse(page) -> None:
        page.get_by_role("link", name="Read the posts").click()
        page.wait_for_url("**/journey/posts")
        for _ in range(6):
            page.mouse.wheel(0, 2000)
            page.wait_for_timeout(200)
        page.get_by_role("link", name="Romeo").wait_for()
        page.wait_for_timeout(1700)
        page.get_by_role("link", name="Alpha").click()
        page.wait_for_url("**/journey/posts/alpha")
        page.click("#comment-name")
        page.keyboard.type("Ada Lovelace")
        page.click("#comment-text")
        page.keyboard.type("Recorded in a browser window.")
        page.click("#comment-submit")
        page.get_by_text("Your comment was received.").wait_for()

    events: list[dict] = []
    home = f"{base}/journey/"
    result = record(config, home, on_event=events.append, actor=browse)
    assert result.stopped == "done"
    assert result.notes == []

    flow: list[dict] = [{"kind": "visit", "url": home}, {"kind": "capture", "name": "recorded-dod-1-journey"}]
    capture_due = False
    for event in events:
        if event["event"] == "step_recorded":
            flow.append(event["step"])
            capture_due = event["step"].get("action") == "click"
        elif event["event"] == "page_changed" and capture_due:
            slug = event["url"].rstrip("/").rsplit("/", 1)[-1]
            n = sum(1 for s in flow if s["kind"] == "capture") + 1
            flow.append({"kind": "capture", "name": f"recorded-dod-{n}-{slug}"})
            capture_due = False
    return {"name": "recorded-dod", "flow": flow}


def test_a_recorded_journey_has_no_false_verdict_in_identical_runs(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    raw = _recorded_journey(fixture_http_url, tmp_path)
    assert [s["kind"] for s in raw["flow"]] == [
        "visit", "capture",
        "interact", "capture",
        "scroll",
        "interact", "capture",
        "fill", "fill",
        "interact", "capture",
    ]
    assert [s["name"] for s in raw["flow"] if s["kind"] == "capture"] == [
        "recorded-dod-1-journey",
        "recorded-dod-2-posts",
        "recorded-dod-3-alpha",
        "recorded-dod-4-comment",
    ]
    test = parse_test(raw)
    monkeypatch.setattr(check_module, "_run_flow", functools.partial(run_flow, timeout_ms=TIMEOUT_MS))

    baselines = tmp_path / "baselines"
    first = run_flow(test, tmp_path / "run-0", timeout_ms=TIMEOUT_MS)
    assert not first.control_stopped
    assert [c.url for c in first.captures][-1] == f"{fixture_http_url}/journey/posts/alpha/comment"
    apply_approval(plan_approval(first.to_dict(), baselines))
    assert len(list(baselines.rglob("*.png"))) == 4

    false = []
    for i in range(1, RUNS + 1):
        checked = check_test(
            test, tmp_path / f"run-{i}", report_dir=tmp_path / f"report-{i}", baselines_dir=baselines
        )
        verdicts = [(e.name, e.verdict) for e in checked.report.entries]
        assert len(verdicts) == 4
        assert not checked.stopped
        false += [(i, name, verdict) for name, verdict in verdicts if verdict != PASS]
    assert false == [], f"false verdicts in {RUNS} identical runs: {false}"


def test_the_journey_stops_at_a_removed_post_and_follows_a_reordered_list(
    fixture_http_url: str, tmp_path: Path
) -> None:
    raw, alpha = _walked_journey(fixture_http_url, tmp_path)

    removed = {**raw, "flow": [dict(s) for s in raw["flow"]]}
    removed["flow"][0]["url"] = f"{fixture_http_url}/journey/posts?order=without-alpha"
    result = run_flow(parse_test(removed), tmp_path / "removed", timeout_ms=TIMEOUT_MS)
    assert result.control_stopped
    [stop] = result.stops
    assert stop.step_index == 3
    assert stop.reason == f"nothing on the page matches {alpha['selector']}"
    assert stop.url == f"{fixture_http_url}/journey/posts?order=without-alpha"
    assert Path(stop.screenshot_path).is_file()
    assert [c.name for c in result.captures] == ["journey-dod-1-posts"]

    by_position = {**raw, "flow": [dict(s) for s in raw["flow"]]}
    by_position["flow"][0]["url"] = f"{fixture_http_url}/journey/posts?order=reversed"
    by_position["flow"][3]["selector"] = alpha["list"]["selector"]
    out = run_flow(parse_test(by_position), tmp_path / "position", timeout_ms=TIMEOUT_MS).to_dict()
    assert "stops" not in out
    assert [c["url"] for c in out["captures"]] == [
        f"{fixture_http_url}/journey/posts?order=reversed",
        f"{fixture_http_url}/journey/posts/romeo",
    ]


def _three_group_journey(base: str, tmp_path: Path) -> tuple[Path, dict]:
    """Walks a journey of three groups as the journey builder does (item 25):
    the start, home and a click on to the posts; a Go to the contact page,
    where two fields are filled; and a Go to a post, scrolled. Each new page
    gets a capture named as the builder names it."""
    project = tmp_path / "project.json"
    init_project(project, "reorder-dod", f"{base}/journey/")
    opened = dispatch("POST", "/api/walks", {"path": str(project), "url": f"{base}/journey/"})
    wid = opened["walk_id"]
    flow = [*opened["steps"], {"kind": "capture", "name": "reorder-dod-1-journey"}]

    def step(s: dict) -> dict:
        answer = dispatch("POST", f"/api/walks/{wid}/steps", {"step": s})
        flow.append(answer["step"])
        return answer["page"]

    assert step({"kind": "interact", "selector": "#read-posts", "action": "click"})["url"] == (
        f"{base}/journey/posts"
    )
    flow.append({"kind": "capture", "name": "reorder-dod-2-posts"})
    step({"kind": "visit", "url": f"{base}/journey/contact"})
    flow.append({"kind": "capture", "name": "reorder-dod-3-contact"})
    step({"kind": "fill", "selector": "#c-name", "value": "Ada Lovelace"})
    step({"kind": "fill", "selector": "#c-email", "value": "ada@example.com"})
    step({"kind": "visit", "url": f"{base}/journey/posts/alpha"})
    flow.append({"kind": "capture", "name": "reorder-dod-4-alpha"})
    step({"kind": "scroll", "to": "bottom"})
    dispatch("POST", f"/api/walks/{wid}/close", {})
    return project, {"name": "reorder-dod", "flow": flow}


def test_a_journey_reordered_by_group_and_by_step_has_no_false_verdict_in_identical_runs(
    fixture_http_url: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Item 25's definition of done: the post's group moves before the
    contact page's, and on the contact page the fills change order and the
    capture moves after them, each capture keeping its name, as the builder
    moves them. The journey replays in a walk, saves, and the saved test
    passes `RUNS` identical runs against the baselines of its first."""
    project, raw = _three_group_journey(fixture_http_url, tmp_path)
    start, contact, alpha = raw["flow"][:4], raw["flow"][4:8], raw["flow"][8:]
    assert [s["kind"] for s in contact] == ["visit", "capture", "fill", "fill"]
    assert [s["kind"] for s in alpha] == ["visit", "capture", "scroll"]
    visit, capture, name, email = contact
    moved = {"name": raw["name"], "flow": [*start, *alpha, visit, email, name, capture]}

    wid = dispatch("POST", "/api/walks", {"path": str(project), "url": start[0]["url"]})["walk_id"]
    rebuilt = dispatch("POST", f"/api/walks/{wid}/rebuild", {"steps": moved["flow"]})
    assert rebuilt["failed_at"] is None
    assert rebuilt["page"]["url"] == f"{fixture_http_url}/journey/contact"
    dispatch("POST", f"/api/walks/{wid}/close", {})

    saved = dispatch("POST", "/api/projects/tests/save", {"path": str(project), "test": moved})
    test = parse_test(json.loads(Path(saved["test_path"]).read_text(encoding="utf-8")))
    assert [s.name for s in test.flow if s.kind == "capture"] == [
        "reorder-dod-1-journey", "reorder-dod-2-posts", "reorder-dod-4-alpha", "reorder-dod-3-contact",
    ]
    monkeypatch.setattr(check_module, "_run_flow", functools.partial(run_flow, timeout_ms=TIMEOUT_MS))

    baselines = tmp_path / "baselines"
    first = run_flow(test, tmp_path / "run-0", timeout_ms=TIMEOUT_MS)
    assert not first.control_stopped
    assert [c.url for c in first.captures] == [
        f"{fixture_http_url}/journey/",
        f"{fixture_http_url}/journey/posts",
        f"{fixture_http_url}/journey/posts/alpha",
        f"{fixture_http_url}/journey/contact",
    ]
    apply_approval(plan_approval(first.to_dict(), baselines))
    assert len(list(baselines.rglob("*.png"))) == 4

    false = []
    for i in range(1, RUNS + 1):
        checked = check_test(
            test, tmp_path / f"run-{i}", report_dir=tmp_path / f"report-{i}", baselines_dir=baselines
        )
        verdicts = [(e.name, e.verdict) for e in checked.report.entries]
        assert len(verdicts) == 4
        assert not checked.stopped
        false += [(i, name, verdict) for name, verdict in verdicts if verdict != PASS]
    assert false == [], f"false verdicts in {RUNS} identical runs: {false}"
