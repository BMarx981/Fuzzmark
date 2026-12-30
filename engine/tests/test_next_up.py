"""What to do next, read from a project's files (item 17, step 9)."""

from __future__ import annotations

import json
import os
import shutil
from pathlib import Path

import pytest
from PIL import Image

import fuzzmark.verdicts as verdicts_mod
from fuzzmark.driver.flow import parse_test
from fuzzmark.next_up import is_journey, next_up
from fuzzmark.project import load_project
from fuzzmark.server import RouteError, dispatch
from fuzzmark.verdicts import VerdictCache, cache_path, remember_report

BASE = "http://site.test/"


def _png(path: Path, color: tuple[int, int, int] = (255, 255, 255), block: bool = False) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGB", (64, 48), color)
    if block:
        for x in range(10, 40):
            for y in range(10, 30):
                img.putpixel((x, y), (0, 0, 0))
    img.save(path)
    return path


class _Compare:
    """Counts comparisons and answers with a fixed verdict."""

    def __init__(self, verdict: str = "content-change") -> None:
        self.verdict = verdict
        self.calls = 0

    def __call__(self, baseline, candidate, **_):
        self.calls += 1
        return type("R", (), {"verdict": self.verdict})()


def _never(*_a, **_k):
    raise AssertionError("compared when it should not have")


def _page(url: str, *, parent: str | None = None, ctas=(), field_count: int = 0, **extra) -> dict:
    return {"url": url, "depth": 0 if parent is None else 1, "parent_url": parent, "title": url,
            "links": [], "ctas": list(ctas), "field_count": field_count, **extra}


def _submit(form: str, selector: str, label: str) -> dict:
    return {"kind": "button", "selector": selector, "label": label, "form": form}


class _Project:
    """A project folder in `tmp_path` with tests, runs, baselines, and a scan."""

    def __init__(self, root: Path, **extra) -> None:
        self.root = root
        self.tests: list[str] = []
        self.extra = {"baselines": "baselines", **extra}
        (root / "baselines").mkdir(exist_ok=True)
        self.write()

    @property
    def file(self) -> str:
        return str(self.root / "project.json")

    def write(self) -> None:
        body = {"name": "site", "base_url": BASE, "tests": self.tests, **self.extra}
        (self.root / "project.json").write_text(json.dumps(body), encoding="utf-8")

    def scan(self, pages: list[dict], **extra) -> None:
        (self.root / "scan.json").write_text(
            json.dumps({"base_url": BASE, "pages": pages, **extra}), encoding="utf-8")
        self.extra["scan"] = "scan.json"
        self.write()

    def test(self, name: str, flow: list[dict] | None = None) -> str:
        rel = f"tests/{name}.json"
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        flow = flow or [{"kind": "visit", "url": BASE}, {"kind": "capture", "name": f"{name}-home"}]
        path.write_text(json.dumps({"name": name, "flow": flow}), encoding="utf-8")
        self.tests.append(rel)
        self.write()
        return rel

    def run(self, name: str, captures: list[dict] = (), **extra) -> dict:
        run_dir = self.root / "runs" / name
        run_dir.mkdir(parents=True, exist_ok=True)
        result = {"test_name": name, "captures": list(captures), **extra}
        (run_dir / "result.json").write_text(json.dumps(result), encoding="utf-8")
        return result

    def capture(self, test: str, name: str, *, variant: str | None = None, **png) -> dict:
        shot = _png(self.root / "runs" / test / f"{name}{'-' + variant if variant else ''}.png", **png)
        out = {"name": name, "step_index": 1, "screenshot_path": str(shot)}
        if variant:
            out["variant"] = variant
        return out

    def baseline(self, name: str, **png) -> Path:
        return _png(self.root / "baselines" / f"{name}.png", **png)

    def next(self, **kw) -> dict:
        kw.setdefault("cache", VerdictCache(self.file, compare=kw.pop("compare", _never)))
        return next_up(load_project(self.file), self.file, **kw)


@pytest.fixture
def proj(tmp_path: Path) -> _Project:
    return _Project(tmp_path)


def _kinds(out: dict) -> list[str]:
    return [i["kind"] for i in out["items"]]


class TestVerdictCache:
    def test_missing_baseline_and_approved_copy_need_no_comparison(self, proj: _Project) -> None:
        cache = VerdictCache(proj.file, compare=_never)
        cap = proj.capture("t", "home")
        assert cache.verdict(cap, proj.root / "baselines", "t") == "no-baseline"
        shutil.copyfile(cap["screenshot_path"], proj.root / "baselines" / "home.png")
        assert cache.verdict(cap, proj.root / "baselines", "t") == "pass"

    def test_a_comparison_is_remembered_across_reads(self, proj: _Project) -> None:
        compare = _Compare("layout-break")
        cap = proj.capture("t", "home", block=True)
        proj.baseline("home")
        cache = VerdictCache(proj.file, compare=compare)
        assert cache.verdict(cap, proj.root / "baselines", "t") == "layout-break"
        cache.save()
        again = VerdictCache(proj.file, compare=_never)
        assert again.verdict(cap, proj.root / "baselines", "t") == "layout-break"
        assert compare.calls == 1
        assert (proj.root / ".fuzzmark" / ".gitignore").read_text() == "*\n"

    def test_a_new_capture_or_baseline_makes_the_verdict_stale(self, proj: _Project) -> None:
        compare = _Compare()
        cap = proj.capture("t", "home", block=True)
        proj.baseline("home")
        cache = VerdictCache(proj.file, compare=compare)
        cache.verdict(cap, proj.root / "baselines", "t")
        proj.capture("t", "home", color=(250, 250, 250))
        cache.verdict(cap, proj.root / "baselines", "t")
        assert compare.calls == 2
        proj.baseline("home", color=(10, 10, 10))
        cache.verdict(cap, proj.root / "baselines", "t")
        assert compare.calls == 3

    def test_past_the_deadline_a_capture_is_unchecked(self, proj: _Project) -> None:
        cap = proj.capture("t", "home", block=True)
        proj.baseline("home")
        cache = VerdictCache(proj.file, compare=_never, clock=lambda: 10.0)
        assert cache.verdict(cap, proj.root / "baselines", "t", deadline=5.0) == "unchecked"

    def test_a_gone_capture_has_no_verdict_and_is_dropped_on_save(self, proj: _Project) -> None:
        cap = proj.capture("t", "home", block=True)
        proj.baseline("home")
        cache = VerdictCache(proj.file, compare=_Compare())
        cache.verdict(cap, proj.root / "baselines", "t")
        Path(cap["screenshot_path"]).unlink()
        assert cache.verdict(cap, proj.root / "baselines", "t") is None
        cache.save()
        saved = json.loads(cache_path(proj.file).read_text())
        assert saved["entries"] == {}

    def test_an_unreadable_cache_starts_empty(self, proj: _Project) -> None:
        cache_path(proj.file).parent.mkdir(parents=True, exist_ok=True)
        cache_path(proj.file).write_text("not json")
        cap = proj.capture("t", "home", block=True)
        proj.baseline("home")
        compare = _Compare()
        assert VerdictCache(proj.file, compare=compare).verdict(cap, proj.root / "baselines", "t")
        assert compare.calls == 1

    def test_remember_report_keeps_compared_verdicts_only(self, proj: _Project) -> None:
        a = proj.capture("t", "a", block=True)
        b = proj.capture("t", "b")
        proj.baseline("a")
        run = {"test_name": "t", "captures": [a, b]}
        entries = [{"name": "a", "verdict": "size-shift"}, {"name": "b", "verdict": "no-baseline"}]
        remember_report(proj.file, run, entries, proj.root / "baselines")
        cache = VerdictCache(proj.file, compare=_never)
        assert cache.verdict(a, proj.root / "baselines", "t") == "size-shift"
        assert list(json.loads(cache_path(proj.file).read_text())["entries"]) == [a["screenshot_path"]]

    def test_remember_report_ignores_entries_that_do_not_line_up(self, proj: _Project) -> None:
        a = proj.capture("t", "a", block=True)
        proj.baseline("a")
        remember_report(proj.file, {"test_name": "t", "captures": [a]}, [], proj.root / "baselines")
        remember_report(proj.file, {"test_name": "t", "captures": [a]},
                        [{"name": "other", "verdict": "pass"}], proj.root / "baselines")
        remember_report(proj.file, {"test_name": "t", "captures": [a]},
                        [{"name": "a", "verdict": "pass"}], None)
        assert not cache_path(proj.file).exists()


class TestFindingsAndReview:
    def test_findings_count_outcome_and_security_findings(self, proj: _Project) -> None:
        proj.test("contact")
        proj.run("contact", outcomes=[
            {"verdict": "accepted-invalid"}, {"verdict": "pass"}, {"verdict": "error"},
            {"verdict": "undetermined"}],
            security_findings=[{"kind": "script-executed"}])
        out = proj.next()
        assert out["items"][0] == {"kind": "findings", "title": "3 findings in contact",
                                   "test": "tests/contact.json", "count": 3,
                                   "action": "open-report"}

    def test_one_finding_reads_singular(self, proj: _Project) -> None:
        proj.test("contact")
        proj.run("contact", outcomes=[{"verdict": "rejected-valid"}])
        assert proj.next()["items"][0]["title"] == "1 finding in contact"

    def test_captures_without_a_baseline_or_that_changed_need_review(self, proj: _Project) -> None:
        proj.test("blog")
        caps = [proj.capture("blog", "a"), proj.capture("blog", "b", block=True),
                proj.capture("blog", "c", block=True)]
        shutil.copyfile(caps[0]["screenshot_path"], proj.root / "baselines" / "a.png")
        proj.baseline("b")
        proj.run("blog", caps)
        out = proj.next(compare=_Compare("layout-break"))
        assert out["items"] == [{"kind": "review", "title": "2 captures to review in blog",
                                 "test": "tests/blog.json", "count": 2, "unchecked": 0,
                                 "action": "open-report"}]

    def test_a_passing_run_lists_nothing_to_review(self, proj: _Project) -> None:
        proj.test("blog")
        cap = proj.capture("blog", "a", block=True)
        proj.baseline("a")
        proj.run("blog", [cap])
        assert proj.next(compare=_Compare("pass"))["items"] == []

    def test_variant_captures_count_against_their_own_baselines(self, proj: _Project) -> None:
        proj.test("form")
        caps = [proj.capture("form", "after"), proj.capture("form", "after", variant="email-no-at")]
        shutil.copyfile(caps[0]["screenshot_path"], proj.root / "baselines" / "after.png")
        proj.run("form", caps)
        assert proj.next()["items"][0]["title"] == "1 capture to review in form"

    def test_captures_past_the_budget_are_not_compared_yet(self, proj: _Project) -> None:
        proj.test("blog")
        caps = [proj.capture("blog", n, block=True) for n in ("a", "b")]
        proj.baseline("a")
        proj.baseline("b")
        proj.capture("blog", "c")
        proj.run("blog", caps + [proj.capture("blog", "c")])
        out = proj.next(compare_budget_s=0.0)
        assert out["items"][0]["title"] == "1 capture to review in blog, 2 not compared yet"
        assert out["items"][0]["unchecked"] == 2
        proj.run("blog", caps)
        assert proj.next(compare_budget_s=0.0)["items"][0]["title"] == (
            "2 captures in blog not compared yet")

    def test_without_a_baselines_path_the_folder_approving_makes_is_read(self, tmp_path: Path) -> None:
        proj = _Project(tmp_path)
        proj.extra.pop("baselines")
        proj.write()
        proj.test("blog")
        caps = [proj.capture("blog", "a"), proj.capture("blog", "b")]
        shutil.copyfile(caps[0]["screenshot_path"], tmp_path / "baselines" / "a.png")
        proj.run("blog", caps)
        assert proj.next()["items"][0]["title"] == "1 capture to review in blog"

    def test_a_run_whose_captures_are_gone_lists_nothing(self, proj: _Project) -> None:
        proj.test("blog")
        proj.run("blog", [{"name": "a", "step_index": 1, "screenshot_path": str(proj.root / "gone.png")}])
        assert proj.next()["items"] == []

    def test_findings_and_review_mark_the_pages_the_test_touched(self, proj: _Project) -> None:
        proj.scan([_page(BASE), _page(f"{BASE}blog", parent=BASE), _page(f"{BASE}blog/a", parent=f"{BASE}blog")])
        proj.test("journey")
        cap = proj.capture("journey", "post")
        cap["url"] = f"{BASE}blog/a/"
        proj.run("journey", [cap], outcomes=[{"verdict": "error"}],
                 stops=[{"step_index": 3, "url": f"{BASE}blog"}])
        marks = proj.next()["marks"]
        assert marks == {BASE: ["finding", "review"], f"{BASE}blog": ["finding", "review"],
                         f"{BASE}blog/a": ["finding", "review"]}


class TestForms:
    def test_a_form_no_test_submits_is_listed_with_its_label(self, proj: _Project) -> None:
        proj.scan([_page(BASE), _page(f"{BASE}contact", parent=BASE, field_count=3,
                                      ctas=[_submit("#contact", "#send", "Send message")])])
        out = proj.next()
        assert out["items"] == [{"kind": "untested-form",
                                 "title": 'The "Send message" form on /contact has no test',
                                 "page": f"{BASE}contact", "form": "#contact", "pages": 1,
                                 "action": "test-form"}]
        assert out["marks"] == {f"{BASE}contact": ["untested-form"]}

    def test_a_form_on_every_page_is_one_item_after_page_forms(self, proj: _Project) -> None:
        search = _submit("#search", "#search-go", "Search")
        proj.scan([_page(BASE, ctas=[search], field_count=1),
                   _page(f"{BASE}about", parent=BASE, ctas=[search], field_count=1),
                   _page(f"{BASE}contact", parent=BASE, field_count=4,
                         ctas=[search, _submit("#contact", "#send", "Send")])])
        out = proj.next()
        assert [i["title"] for i in out["items"]] == [
            'The "Send" form on /contact has no test',
            'The "Search" form on / and 2 more pages has no test',
        ]
        assert out["items"][1]["pages"] == 3
        assert out["marks"] == {BASE: ["untested-form"], f"{BASE}contact": ["untested-form"]}

    def test_a_form_with_two_buttons_is_one_item_covered_by_either(self, proj: _Project) -> None:
        buttons = [_submit("#contact", "#send", "Send message"), _submit("#contact", "#preview", "Preview")]
        proj.scan([_page(BASE), _page(f"{BASE}contact", parent=BASE, field_count=4, ctas=buttons),
                   _page(f"{BASE}contact?x=1", parent=BASE, field_count=4, ctas=buttons)])
        items = proj.next()["items"]
        assert [i["title"] for i in items] == ['The "Send message" form on /contact and 1 more page has no test']
        proj.test("preview", [{"kind": "visit", "url": f"{BASE}contact"},
                              {"kind": "interact", "selector": "#preview", "action": "click"},
                              {"kind": "capture", "name": "preview"}])
        proj.run("preview")
        assert proj.next()["items"] == []

    def test_forms_sharing_a_selector_but_not_a_label_stay_apart(self, proj: _Project) -> None:
        proj.scan([_page(f"{BASE}a", ctas=[_submit("form", "form button", "Send")], field_count=2),
                   _page(f"{BASE}b", ctas=[_submit("form", "form button", "Subscribe")], field_count=1)])
        assert len(proj.next()["items"]) == 2

    def test_a_test_that_clicks_the_submit_covers_the_form_everywhere(self, proj: _Project) -> None:
        search = _submit("#search", "#search-go", "Search")
        proj.scan([_page(BASE, ctas=[search], field_count=1),
                   _page(f"{BASE}about", parent=BASE, ctas=[search], field_count=1)])
        proj.test("search", [{"kind": "visit", "url": f"{BASE}about"},
                             {"kind": "fill", "selector": "#q", "value": "x"},
                             {"kind": "submit", "selector": "#search-go"},
                             {"kind": "capture", "name": "search"}])
        proj.run("search")
        assert proj.next()["items"] == []

    def test_a_journey_click_on_the_submit_covers_it_too(self, proj: _Project) -> None:
        proj.scan([_page(BASE, ctas=[_submit("#f", "#go", "Go")], field_count=1)])
        proj.test("j", [{"kind": "visit", "url": BASE},
                        {"kind": "interact", "selector": "#go", "action": "click"},
                        {"kind": "capture", "name": "j"}])
        proj.run("j")
        assert proj.next()["items"] == []

    def test_visiting_a_named_form_page_does_not_cover_it(self, proj: _Project) -> None:
        proj.scan([_page(f"{BASE}contact", ctas=[_submit("#c", "#send", "Send")], field_count=2)])
        proj.test("look", [{"kind": "visit", "url": f"{BASE}contact"},
                           {"kind": "capture", "name": "look"}])
        proj.run("look")
        assert _kinds(proj.next()) == ["untested-form"]

    def test_fields_without_a_named_form_count_until_a_test_visits(self, proj: _Project) -> None:
        proj.scan([_page(BASE), _page(f"{BASE}old-form", parent=BASE, field_count=2)])
        out = proj.next()
        assert out["items"][0]["title"] == "The form on /old-form has no test"
        assert out["items"][0]["form"] is None
        proj.test("old", [{"kind": "visit", "url": f"{BASE}old-form/"},
                          {"kind": "capture", "name": "old"}])
        assert _kinds(proj.next()) == ["never-run"]

    def test_a_new_scans_fields_with_no_submit_are_not_a_form(self, proj: _Project) -> None:
        toggle = {"kind": "button", "selector": "[data-drupal-selector='sticky-header-toggle']",
                  "label": "Sticky header", "form": None}
        home = {"kind": "link", "selector": "a.home", "label": "Home", "href": "/", "form": None}
        proj.scan([_page(BASE, ctas=[toggle, home], field_count=1)])
        assert proj.next()["items"] == []

    def test_login_pages_locked_pages_and_failed_pages_have_no_form_items(self, proj: _Project) -> None:
        proj.scan([_page(f"{BASE}user/login", ctas=[_submit("#login", "#in", "Log in")], field_count=2),
                   _page(f"{BASE}admin", access="login-required", field_count=None),
                   _page(f"{BASE}broken", error="timeout", field_count=None),
                   _page(f"{BASE}empty", field_count=0)])
        assert _kinds(proj.next()) == ["login"]

    def test_removed_pages_are_left_out(self, tmp_path: Path) -> None:
        proj = _Project(tmp_path, removed_pages=[f"{BASE}contact"])
        proj.scan([_page(BASE), _page(f"{BASE}contact", parent=BASE, field_count=2,
                                      ctas=[_submit("#c", "#send", "Send")])])
        out = proj.next()
        assert (out["items"], out["more"], out["marks"]) == ([], 0, {})


class TestLoginAndNeverRun:
    def test_one_locked_page_is_named(self, proj: _Project) -> None:
        proj.scan([_page(BASE), _page(f"{BASE}admin", parent=BASE, access="login-required")])
        out = proj.next()
        assert out["items"] == [{"kind": "login", "title": "/admin needs a login",
                                 "pages": [f"{BASE}admin"], "count": 1, "expired": False,
                                 "action": "log-in"}]
        assert out["marks"] == {f"{BASE}admin": ["login"]}

    def test_several_locked_pages_are_counted(self, proj: _Project) -> None:
        proj.scan([_page(f"{BASE}a", access="login-required"), _page(f"{BASE}b", access="login-required")])
        assert proj.next()["items"][0]["title"] == "2 pages need a login"

    def test_an_expired_login_says_so(self, proj: _Project) -> None:
        proj.scan([_page(BASE)], login_expired=True)
        item = proj.next()["items"][0]
        assert (item["title"], item["expired"], item["count"]) == (
            "The saved login no longer works", True, 0)

    def test_tests_never_run_come_last_and_broken_tests_are_skipped(self, proj: _Project) -> None:
        proj.test("a")
        proj.test("b")
        proj.run("b")
        (proj.root / "tests" / "broken.json").write_text("{")
        proj.tests.append("tests/broken.json")
        proj.tests.append("tests/missing.json")
        proj.write()
        assert proj.next()["items"] == [{"kind": "never-run", "title": "a has never run",
                                         "test": "tests/a.json", "action": "run"}]

    def test_a_project_with_nothing_to_do(self, proj: _Project) -> None:
        out = proj.next()
        assert (out["items"], out["more"], out["marks"]) == ([], 0, {})


class TestOrderAndLimit:
    def test_items_come_in_kind_order_and_stop_at_five(self, proj: _Project) -> None:
        proj.scan([_page(f"{BASE}admin", access="login-required"),
                   _page(f"{BASE}contact", ctas=[_submit("#c", "#send", "Send")], field_count=2)])
        for name in ("n1", "n2"):
            proj.test(name)
        proj.test("found")
        proj.run("found", [proj.capture("found", "found-home")], outcomes=[{"verdict": "error"}])
        out = proj.next()
        assert _kinds(out) == ["findings", "review", "untested-form", "login", "never-run"]
        assert out["more"] == 1
        assert out["items"][-1]["test"] == "tests/n1.json"
        assert len(proj.next(limit=10)["items"]) == 6


class TestDefaultBaselines:
    """Projects made in the app get `baselines`, and approving sets it when missing."""

    def _bare(self, tmp_path: Path) -> tuple[str, dict]:
        path = tmp_path / "project.json"
        path.write_text(json.dumps({"name": "site", "base_url": BASE}), encoding="utf-8")
        shot = _png(tmp_path / "runs" / "t" / "home.png")
        return str(path), {"test_name": "t", "captures": [
            {"name": "home", "step_index": 1, "screenshot_path": str(shot)}]}

    def test_a_project_from_the_dialog_gets_baselines(self, tmp_path: Path) -> None:
        path = str(tmp_path / "project.json")
        body = dispatch("POST", "/api/projects/init", {"path": path, "name": "demo", "base_url": BASE})
        assert body["baselines"] == "baselines"
        assert body["resolved"]["baselines"] == str((tmp_path / "baselines").resolve())
        assert json.loads(Path(path).read_text())["baselines"] == "baselines"

    def test_approving_without_a_path_sets_one_then_writes(self, tmp_path: Path) -> None:
        path, run = self._bare(tmp_path)
        body = dispatch("POST", "/api/projects/baselines/approve", {"path": path, "result": run})
        assert body["baselines_dir_set"] == "baselines"
        assert body["written_count"] == 1
        assert (tmp_path / "baselines" / "home.png").is_file()
        assert json.loads(Path(path).read_text()) == {
            "name": "site", "base_url": BASE, "baselines": "baselines"}

    def test_a_dry_run_without_a_path_changes_nothing(self, tmp_path: Path) -> None:
        path, run = self._bare(tmp_path)
        before = Path(path).read_text()
        body = dispatch("POST", "/api/projects/baselines/approve",
                        {"path": path, "result": run, "dry_run": True})
        assert body["written_count"] == 1
        assert "baselines_dir_set" not in body
        assert Path(path).read_text() == before
        assert not (tmp_path / "baselines").exists()

    def test_a_project_with_a_path_keeps_it(self, tmp_path: Path) -> None:
        path, run = self._bare(tmp_path)
        Path(path).write_text(json.dumps({"name": "site", "base_url": BASE, "baselines": "shots"}))
        body = dispatch("POST", "/api/projects/baselines/approve", {"path": path, "result": run})
        assert "baselines_dir_set" not in body
        assert (tmp_path / "shots" / "home.png").is_file()
        assert json.loads(Path(path).read_text())["baselines"] == "shots"

    def test_a_refused_approval_sets_no_path(self, tmp_path: Path) -> None:
        path, run = self._bare(tmp_path)
        for name in ("first", "second"):
            (tmp_path / "tests").mkdir(exist_ok=True)
            (tmp_path / "tests" / f"{name}.json").write_text(json.dumps({"name": name, "flow": [
                {"kind": "visit", "url": BASE}, {"kind": "capture", "name": "home"}]}))
        Path(path).write_text(json.dumps({"name": "site", "base_url": BASE,
                                          "tests": ["tests/first.json", "tests/second.json"]}))
        run["test_name"] = "second"
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/projects/baselines/approve",
                     {"path": path, "result": run, "test": "tests/second.json"})
        assert exc.value.status == 409
        assert "baselines" not in json.loads(Path(path).read_text())


def _flow_is_journey(*steps: tuple, name: str = "t") -> bool:
    keys = {"visit": "url", "capture": "name", "fill": "selector", "submit": "selector",
            "click": "selector", "check": "selector", "scroll": "to"}
    flow = []
    for kind, value in steps:
        step = {"kind": kind if kind in ("visit", "capture", "fill", "submit", "scroll") else "interact"}
        if step["kind"] == "interact":
            step["action"] = kind
        if kind == "fill":
            step["value"] = "x"
        step[keys[kind]] = value
        flow.append(step)
    return is_journey(parse_test({"name": name, "flow": flow}))


class TestIsJourney:
    def test_a_test_of_one_form_is_not(self) -> None:
        assert not _flow_is_journey(("visit", BASE), ("capture", "home"))
        assert not _flow_is_journey(("visit", BASE), ("fill", "#a"), ("click", "#go"), ("capture", "after"))
        assert not _flow_is_journey(("visit", BASE), ("capture", "before"), ("fill", "#a"),
                                    ("submit", "#go"), ("capture", "after"))

    def test_a_click_that_submits_the_form_is_not_moving_on(self) -> None:
        assert not _flow_is_journey(("visit", BASE), ("capture", "before"), ("fill", "#a"),
                                    ("check", "#b"), ("click", "#go"), ("capture", "after"))

    def test_moving_between_pages_is(self) -> None:
        assert _flow_is_journey(("visit", BASE), ("capture", "a"), ("click", "#posts"), ("capture", "b"))
        assert _flow_is_journey(("visit", BASE), ("visit", BASE + "b"), ("capture", "b"))
        assert _flow_is_journey(("visit", BASE), ("scroll", "bottom"), ("capture", "a"))

    def test_the_journey_builders_captures_name_a_journey_of_one_page(self) -> None:
        assert _flow_is_journey(("visit", BASE), ("capture", "blog-tour-1-home"), name="blog tour")
        assert not _flow_is_journey(("visit", BASE), ("capture", "blog-tour-home"), name="blog tour")


class TestSidebar:
    def test_each_test_says_when_it_ran_and_what_needs_a_look(self, proj: _Project) -> None:
        for name in ("found", "changed", "clean", "new"):
            proj.test(name)
        proj.run("found", outcomes=[{"verdict": "accepted-invalid"}])
        proj.run("changed", [proj.capture("changed", "a")])
        proj.run("clean", outcomes=[{"verdict": "pass"}])
        tests = {t["name"]: t for t in proj.next()["tests"]}
        assert [n for n, t in tests.items() if t["attention"]] == ["found", "changed"]
        assert tests["new"] == {"path": "tests/new.json", "name": "new", "kind": "page", "journey": False,
                                "variants": 0, "captures": 1, "ran_at": None, "edited": False, "attention": False,
                                "result": None, "pages": [BASE]}
        ran = (proj.root / "runs" / "clean" / "result.json").stat().st_mtime
        assert tests["clean"]["ran_at"] == ran

    def test_a_test_changed_after_its_run_says_so(self, proj: _Project) -> None:
        for name in ("same", "changed", "new"):
            proj.test(name)
        for name in ("same", "changed"):
            proj.run(name)
            ran = (proj.root / "runs" / name / "result.json").stat().st_mtime
            saved = ran + (5 if name == "changed" else -5)
            os.utime(proj.root / "tests" / f"{name}.json", (saved, saved))
        assert [t["name"] for t in proj.next()["tests"] if t["edited"]] == ["changed"]

    def test_a_result_counts_what_went_wrong_and_what_waits(self, proj: _Project) -> None:
        proj.test("t")
        proj.run(
            "t",
            [proj.capture("t", "a"), proj.capture("t", "b")],
            outcomes=[{"verdict": "accepted-invalid"}, {"verdict": "pass"}],
            security_findings=[
                {"kind": "script-executed", "token": "fzm1", "url": f"{BASE}thanks?id=1"},
                {"kind": "markup-injected", "token": "fzm1", "url": f"{BASE}thanks?id=1"},
                {"kind": "markup-injected", "token": "fzm1", "stored": True, "url": f"{BASE}list"},
            ],
            assertions=[{"verdict": "pass"}, {"verdict": "assertion-failed"}],
            stops=[{"step_index": 1}],
            skipped_runs=[{"reason": "rate-limit"}],
        )
        assert proj.next()["tests"][0]["result"] == {
            "security": 2, "findings": 1, "failed_checks": 1, "stopped": 1,
            "review": 2, "unchecked": 0, "skipped": 1,
        }

    @pytest.mark.parametrize("extra, attention", [
        ({"assertions": [{"verdict": "assertion-failed"}]}, True),
        ({"stops": [{"step_index": 1}]}, True),
        ({"assertions": [{"verdict": "pass"}]}, False),
        ({"skipped_runs": [{"reason": "rate-limit"}]}, False),
    ])
    def test_a_failed_check_or_a_stopped_flow_needs_a_look(self, proj: _Project, extra, attention) -> None:
        proj.test("t")
        proj.run("t", **extra)
        assert proj.next()["tests"][0]["attention"] is attention

    def test_kinds_and_sizes(self, proj: _Project) -> None:
        proj.test("page")
        proj.test("form", [{"kind": "visit", "url": BASE}, {"kind": "fill", "selector": "#a", "value": "x"},
                           {"kind": "submit", "selector": "#go"}, {"kind": "capture", "name": "form-after"}])
        proj.test("tour", [{"kind": "visit", "url": BASE}, {"kind": "capture", "name": "tour-1-home"},
                           {"kind": "visit", "url": BASE + "b"}, {"kind": "capture", "name": "tour-2-b"}])
        assert [(t["kind"], t["journey"], t["captures"]) for t in proj.next()["tests"]] == [
            ("page", False, 1), ("form", False, 1), ("journey", True, 2)]

    def test_the_latest_run_comes_first(self, proj: _Project) -> None:
        for name, at in (("old", 1000), ("new", 3000), ("mid", 2000)):
            proj.test(name)
            proj.run(name, [proj.capture(name, f"{name}-home")], outcomes=[{"verdict": "accepted-invalid"}])
            os.utime(proj.root / "runs" / name / "result.json", (at, at))
        items = proj.next(limit=10)["items"]
        assert [(i["kind"], i["test"]) for i in items] == [
            (kind, f"tests/{name}.json") for kind in ("findings", "review") for name in ("new", "mid", "old")]

    def test_every_test_is_listed_past_the_items_limit(self, proj: _Project) -> None:
        for i in range(7):
            proj.test(f"t{i}")
            proj.run(f"t{i}", outcomes=[{"verdict": "accepted-invalid"}])
        body = proj.next()
        assert len(body["items"]) == 5
        assert sum(t["attention"] for t in body["tests"]) == 7

    def test_a_capture_not_compared_yet_is_not_something_to_look_at(self, proj: _Project) -> None:
        proj.test("slow")
        proj.baseline("a")
        proj.run("slow", [proj.capture("slow", "a", block=True)])
        body = proj.next(compare_budget_s=0)
        assert body["items"][0]["unchecked"] == 1
        assert body["tests"][0]["attention"] is False

    def test_scanned_at_is_when_the_scan_was_saved(self, proj: _Project) -> None:
        assert proj.next()["scanned_at"] is None
        proj.scan([_page(BASE)])
        assert proj.next()["scanned_at"] == (proj.root / "scan.json").stat().st_mtime


class TestRoutes:
    def test_get_next_reads_the_project(self, proj: _Project) -> None:
        proj.test("a")
        body = dispatch("GET", "/api/projects/next", {"path": proj.file})
        assert body["items"][0]["kind"] == "never-run"

    def test_get_next_needs_a_project(self, tmp_path: Path) -> None:
        with pytest.raises(RouteError) as exc:
            dispatch("GET", "/api/projects/next", {})
        assert exc.value.status == 400
        with pytest.raises(RouteError):
            dispatch("GET", "/api/projects/next", {"path": str(tmp_path / "none.json")})

    def test_last_run_returns_the_saved_result(self, proj: _Project) -> None:
        proj.test("a")
        saved = proj.run("a", outcomes=[{"verdict": "pass"}])
        body = dispatch("POST", "/api/projects/tests/last-run", {"path": proj.file, "test": "tests/a.json"})
        run_dir = (proj.root / "runs" / "a").resolve()
        assert body == {"result": saved, "run_dir": str(run_dir),
                        "result_path": str(run_dir / "result.json")}

    def test_last_run_of_a_test_never_run_is_refused(self, proj: _Project) -> None:
        proj.test("a")
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/projects/tests/last-run", {"path": proj.file, "test": "tests/a.json"})
        assert exc.value.status == 400
        assert "run the test first" in str(exc.value)

    def test_rendering_a_report_fills_the_cache(self, proj: _Project, monkeypatch) -> None:
        proj.test("blog")
        cap = proj.capture("blog", "a", block=True)
        proj.baseline("a")
        run = proj.run("blog", [cap])
        dispatch("POST", "/api/projects/tests/report", {"path": proj.file, "result": run})
        monkeypatch.setattr(verdicts_mod, "compare_images", _never)
        body = dispatch("GET", "/api/projects/next", {"path": proj.file})
        assert body["items"][0]["kind"] == "review"
        assert body["items"][0]["unchecked"] == 0

    def test_a_report_with_a_custom_threshold_is_not_remembered(self, proj: _Project) -> None:
        proj.test("blog")
        cap = proj.capture("blog", "a", block=True)
        proj.baseline("a")
        run = proj.run("blog", [cap])
        dispatch("POST", "/api/projects/tests/report",
                 {"path": proj.file, "result": run, "threshold": 0.5})
        assert not cache_path(proj.file).exists()


class TestPagesVisited:
    def _link(self, selector: str, href: str, **extra) -> dict:
        return {"kind": "link", "selector": selector, "label": href, "href": href, **extra}

    def _tour(self, proj: _Project, *middle: dict) -> None:
        proj.test("tour", [
            {"kind": "visit", "url": BASE}, {"kind": "capture", "name": "tour-1-home"},
            {"kind": "interact", "selector": "#blog", "action": "click"}, *middle,
            {"kind": "interact", "selector": ".posts >> nth=0", "action": "click"},
            {"kind": "capture", "name": "tour-2-post"}])

    def _scan(self, proj: _Project) -> None:
        proj.scan([
            _page(BASE, ctas=[self._link("#blog", "/blog/")]),
            _page(f"{BASE}blog", ctas=[
                self._link("#a", "/blog/a", list={"index": 1, "selector": ".posts >> nth=0"})]),
            _page(f"{BASE}blog/a")])

    def _pages(self, proj: _Project) -> list[str]:
        return [u.removeprefix(BASE) for u in proj.next(compare=_Compare())["tests"][0]["pages"]]

    def test_a_journey_never_run_follows_the_scan_s_links(self, proj: _Project) -> None:
        self._scan(proj)
        self._tour(proj)
        assert self._pages(proj) == ["", "blog", "blog/a"]

    def test_without_a_scan_only_the_visits_are_known(self, proj: _Project) -> None:
        self._tour(proj)
        assert self._pages(proj) == [""]

    def test_the_latest_run_says_where_it_really_went(self, proj: _Project) -> None:
        self._scan(proj)
        self._tour(proj)
        home = {**proj.capture("tour", "tour-1-home"), "url": BASE}
        post = {**proj.capture("tour", "tour-2-post"), "url": f"{BASE}blog/b"}
        proj.run("tour", [home, post])
        assert self._pages(proj) == ["", "blog", "blog/b"]

    def test_a_form_test_ends_on_its_thanks_page_and_variants_add_none(self, proj: _Project) -> None:
        proj.scan([_page(f"{BASE}contact")])
        proj.test("contact", [
            {"kind": "visit", "url": f"{BASE}contact/"}, {"kind": "fill", "selector": "#a", "value": "x"},
            {"kind": "capture", "name": "filled"}, {"kind": "submit", "selector": "#go"},
            {"kind": "capture", "name": "after"}])
        proj.run("contact", [
            {**proj.capture("contact", "filled"), "url": f"{BASE}contact"},
            {**proj.capture("contact", "after", variant="v1"), "url": f"{BASE}contact?error=1"},
            {**proj.capture("contact", "after"), "url": f"{BASE}contact/thanks"}])
        assert self._pages(proj) == ["contact", "contact/thanks"]

    def test_a_redirected_visit_counts_as_where_it_landed(self, proj: _Project) -> None:
        proj.test("old", [
            {"kind": "visit", "url": f"{BASE}old"}, {"kind": "capture", "name": "o"},
            {"kind": "interact", "selector": "#on", "action": "click"}, {"kind": "capture", "name": "p"}])
        proj.run("old", [
            {**proj.capture("old", "o"), "url": f"{BASE}new"},
            {**proj.capture("old", "p"), "url": f"{BASE}next"}])
        assert self._pages(proj) == ["new", "next"]

    def test_a_run_that_captured_one_page_leaves_the_visit(self, proj: _Project) -> None:
        proj.test("contact", [
            {"kind": "visit", "url": f"{BASE}contact"}, {"kind": "submit", "selector": "#go"},
            {"kind": "capture", "name": "after"}])
        proj.run("contact", [proj.capture("contact", "after")])
        assert self._pages(proj) == ["contact"]
