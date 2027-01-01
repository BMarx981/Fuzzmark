"""What to do next in a project, read from its files with no browser.

`next_up` lists up to 5 things, in this order: findings in each test's
latest run, captures in it that need review, forms no test submits, pages
that need a login, and tests that have never run. Each item says what to
do about it in `action`. `marks` tags the scan's pages the same items are
about, so the page tree can show them. Findings and captures to review are
listed with the latest run first. `tests` and `scanned_at` are what the app's
sidebar counts and its lists of tests show: each test with what kind it is,
when it last ran, and what that run has to look at, and when the saved scan
was written. Both times are the files' own, so nothing more is saved. A
test's `pages` are the ones its flow goes through, in order: where it
visits, where the links it clicks lead by the scan, and where its latest run
says its captures were, which wins.

A test's latest run is `runs/<test-stem>/result.json`, where the run job
saves it when it finishes. A capture needs review when its verdict against the project's
baselines is anything but `pass`, a missing baseline included; a project
with no `baselines` path is read against `baselines/` beside it, where
approving puts them. Verdicts come from the project's verdict cache, and
the captures it has not seen are compared within a time budget, beyond
which they count as `unchecked`.

A form is the form selector a scanned submit button names, taken with the
label of its first button on the page, so one form on every page (a search
box) is one item, a form with two buttons (Send and Preview) is one item,
and two forms that only share a selector are not. A form counts as tested when
a test clicks one of its submit buttons, by the scan's selector. A page
with fields but no button that names a form (scans saved before buttons
named their form) counts as one form, tested when a test visits the page.
Forms on fewer pages come first: a form only one page has is usually what
that page is for. Login pages' forms are left out, since logins come from
the project's saved login.
"""

from __future__ import annotations

import json
import re
import time
from pathlib import Path
from typing import Callable, Iterable, Optional
from urllib.parse import urlsplit

from .driver import INTERACT, SUBMIT, VISIT, Test, load_test
from .driver.models import ASSERTION_FAILED, CAPTURE, CLICK, DEFAULT_VARIANT, FILL, SCROLL
from .naming import safe_name
from .project import DEFAULT_BASELINES_DIR, Project
from .project.start import saved_scan_at
from .report.models import FINDING_VERDICTS
from .scanner import LOGIN_REQUIRED, is_login_url, normalize_url
from .scanner.normalize import absolutize
from .verdicts import PASS, UNCHECKED, VerdictCache

RUNS_DIR = "runs"
RUN_RESULT_FILENAME = "result.json"
LIMIT = 5
COMPARE_BUDGET_S = 2.0

FINDINGS = "findings"
REVIEW = "review"
UNTESTED_FORM = "untested-form"
LOGIN = "login"
NEVER_RUN = "never-run"
KINDS = (FINDINGS, REVIEW, UNTESTED_FORM, LOGIN, NEVER_RUN)

OPEN_REPORT = "open-report"
TEST_FORM = "test-form"
LOG_IN = "log-in"
RUN = "run"

JOURNEY_KIND = "journey"
FORM_KIND = "form"
PAGE_KIND = "page"

MARK_FINDING = "finding"
MARK_REVIEW = "review"
MARK_UNTESTED_FORM = "untested-form"
MARK_LOGIN = "login"


def last_run_path(project: Project, test_path: Path) -> Path:
    """Where the run job saves the latest run of the test at `test_path`."""
    return project.source_dir / RUNS_DIR / safe_name(test_path.stem) / RUN_RESULT_FILENAME


def _read_json(path: Path) -> Optional[dict]:
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return raw if isinstance(raw, dict) else None


def _modified_at(path: Optional[Path]) -> Optional[float]:
    """When the file was last written, in seconds since the epoch; None without one."""
    try:
        return path.stat().st_mtime if path is not None else None
    except OSError:
        return None


def is_journey(test: Test) -> bool:
    """Whether a test moves through the site, rather than testing one page.

    The journey builder numbers its captures after the journey
    (`<name>-1-<page>`). A test written by hand is a journey when it visits
    more than one page, scrolls for more of a list, or clicks on from a page
    it captured to another it captures. A click after a filled field is taken
    for the form's submit, which stays a test of that form.
    """
    numbered = re.compile(rf"{re.escape(safe_name(test.name))}-\d+-")
    captured = clicked = filled = False
    visits = 0
    for step in test.flow:
        if step.kind == VISIT:
            visits += 1
        elif step.kind == SCROLL:
            return True
        elif step.kind == INTERACT and (step.action or CLICK) == CLICK:
            clicked = clicked or (captured and not filled)
            filled = False
        elif step.kind == FILL or step.kind == INTERACT:
            filled = True
        elif step.kind == CAPTURE:
            if clicked or numbered.match(step.name or ""):
                return True
            captured = True
    return visits > 1


def kind_of(test: Test) -> str:
    """`journey`, `form` for a test that fills or submits one, or `page`."""
    if is_journey(test):
        return JOURNEY_KIND
    if any(step.kind in (FILL, SUBMIT) for step in test.flow):
        return FORM_KIND
    return PAGE_KIND


def _plural(n: int, one: str, many: Optional[str] = None) -> str:
    return f"1 {one}" if n == 1 else f"{n} {many or one + 's'}"


def _path(url: str) -> str:
    parts = urlsplit(url)
    return (parts.path or "/") + (f"?{parts.query}" if parts.query else "")


def _key(url: object) -> Optional[str]:
    if not isinstance(url, str):
        return None
    try:
        return normalize_url(url)
    except ValueError:
        return None


class _Pages:
    """The scan's pages by URL, matched the way the crawl de-duplicates them."""

    def __init__(self, pages: list[dict]) -> None:
        self.pages = pages
        self._exact: dict[str, str] = {}
        self._loose: dict[str, str] = {}
        for page in pages:
            key = _key(page.get("url"))
            if key is not None:
                self._exact.setdefault(key, page["url"])
                self._loose.setdefault(key.rstrip("/"), page["url"])

    def find(self, url: object) -> Optional[str]:
        key = _key(url)
        if key is None:
            return None
        return self._exact.get(key) or self._loose.get(key.rstrip("/"))


def _scan(project: Project) -> Optional[dict]:
    """The saved scan without the removed pages, or None when there is none to read."""
    path = project.scan_resolved
    site_map = _read_json(path) if path is not None else None
    if site_map is None:
        return None
    removed = {_key(u) or u for u in project.removed_pages}
    pages = site_map.get("pages")
    site_map["pages"] = [
        p
        for p in (pages if isinstance(pages, list) else ())
        if isinstance(p, dict) and isinstance(p.get("url"), str) and p["url"] not in removed
    ]
    return site_map


class _TestInfo:
    def __init__(
        self,
        rel: str,
        test: Test,
        run: Optional[dict],
        ran_at: Optional[float],
        saved_at: Optional[float] = None,
    ) -> None:
        self.rel = rel
        self.test = test
        self.run = run
        self.ran_at = ran_at
        self.edited = ran_at is not None and saved_at is not None and saved_at > ran_at
        """Whether the test's file was written after its latest run."""

    @property
    def name(self) -> str:
        return self.test.name

    def submit_selectors(self) -> set[str]:
        return {
            s.selector
            for s in self.test.flow
            if s.selector
            and (s.kind == SUBMIT or (s.kind == INTERACT and (s.action or CLICK) == CLICK))
        }

    def urls(self) -> list[str]:
        """The pages the test's flow visits, and those its latest run captured or stopped on."""
        out = [s.url for s in self.test.flow if s.kind == VISIT and s.url]
        if self.run is not None:
            for item in list(self.run.get("captures") or ()) + list(self.run.get("stops") or ()):
                if isinstance(item, dict) and isinstance(item.get("url"), str):
                    out.append(item["url"])
        return out


def _pages_visited(info: _TestInfo, index: _Pages) -> list[str]:
    """The pages the test goes through in order, by the scan's URL where the
    scan has the page. A page it stays on, or a form's variants, count once.

    The latest run says where it went when its captures carry a `url`, which
    they do only when it captured more than one page or stopped."""
    by_url = {p["url"]: p for p in index.pages}
    shown: dict[object, str] = {}
    for capture in (info.run or {}).get("captures") or ():
        if (
            isinstance(capture, dict)
            and capture.get("variant") in (None, DEFAULT_VARIANT)
            and isinstance(capture.get("url"), str)
        ):
            shown.setdefault(capture.get("name"), capture["url"])

    out: list[str] = []

    def go(url: str) -> bool:
        page = index.find(url) or url
        if out and _same_page(out[-1], page):
            return False
        out.append(page)
        return True

    expected = False
    for step in info.test.flow:
        if step.kind == VISIT and step.url:
            expected = go(step.url)
        elif step.kind == INTERACT and (step.action or CLICK) == CLICK and out:
            target = _link_target(by_url.get(out[-1]), step.selector, index)
            if target is not None:
                expected = go(target)
        elif step.kind == CAPTURE and step.name in shown:
            if expected and not _same_page(out[-1], index.find(shown[step.name]) or shown[step.name]):
                out.pop()
            go(shown[step.name])
            expected = False
    return out


def _same_page(a: str, b: str) -> bool:
    return (_key(a) or a).rstrip("/") == (_key(b) or b).rstrip("/")


def _link_target(page: Optional[dict], selector: Optional[str], index: _Pages) -> Optional[str]:
    """The scanned page the link at `selector` on `page` leads to, when the
    scan recorded that link, by its own selector or its place in a list."""
    for cta in (page or {}).get("ctas") or ():
        if not isinstance(cta, dict) or not isinstance(cta.get("href"), str):
            continue
        listed = cta.get("list")
        place = listed.get("selector") if isinstance(listed, dict) else None
        if selector is None or selector not in (cta.get("selector"), place):
            continue
        try:
            return index.find(absolutize(cta["href"], page["url"]))
        except ValueError:
            return None
    return None


def _load_tests(project: Project) -> list[_TestInfo]:
    out = []
    for rel, resolved in zip(project.tests, project.tests_resolved):
        try:
            test = load_test(resolved)
        except (ValueError, OSError):
            continue
        run_path = last_run_path(project, resolved)
        run = _read_json(run_path)
        ran_at = _modified_at(run_path) if run is not None else None
        out.append(_TestInfo(rel, test, run, ran_at, _modified_at(resolved)))
    return out


def _security_count(run: dict) -> int:
    """How many security findings the results show: what one payload did on one
    page counts once, however many ways it landed there."""
    seen = set()
    for f in run.get("security_findings") or ():
        if not isinstance(f, dict):
            continue
        parts = urlsplit(f.get("url") or "")
        path = parts.path.rsplit("/", 1)[-1] if parts.scheme == "file" else parts.path or "/"
        seen.add(
            (f.get("token"), f.get("selector"), f.get("variant"), bool(f.get("stored")), path, bool(parts.query))
        )
    return len(seen)


def _finding_count(run: dict) -> int:
    outcomes = [
        o for o in run.get("outcomes") or () if isinstance(o, dict) and o.get("verdict") in FINDING_VERDICTS
    ]
    return len(outcomes) + _security_count(run)


def _result(run: dict, review: int, unchecked: int) -> dict:
    """A run in counts: what went wrong in it, what waits, and what never ran."""

    def items(key: str) -> list[dict]:
        return [i for i in run.get(key) or () if isinstance(i, dict)]

    security = _security_count(run)
    return {
        "security": security,
        "findings": _finding_count(run) - security,
        "failed_checks": sum(a.get("verdict") == ASSERTION_FAILED for a in items("assertions")),
        "stopped": len(items("stops")),
        "review": review,
        "unchecked": unchecked,
        "skipped": len(items("skipped_runs")),
    }


def _review_counts(
    run: dict, baselines: Path, cache: VerdictCache, deadline: float
) -> tuple[int, int]:
    """How many of a run's captures need review, and how many were not compared."""
    review = unchecked = 0
    test_name = run.get("test_name") or ""
    for capture in run.get("captures") or ():
        if not isinstance(capture, dict) or not capture.get("screenshot_path") or not capture.get("name"):
            continue
        verdict = cache.verdict(capture, baselines, test_name, deadline=deadline)
        if verdict is None or verdict == PASS:
            continue
        if verdict == UNCHECKED:
            unchecked += 1
        else:
            review += 1
    return review, unchecked


def _needs_a_look(result: Optional[dict]) -> bool:
    """Whether a run went wrong or has captures to review. Captures not
    compared yet and contexts that never ran are not a reason to look."""
    return result is not None and any(
        result[key] for key in ("security", "findings", "failed_checks", "stopped", "review")
    )


def _forms(pages: list[dict]) -> list[dict]:
    """The scan's forms in first-seen order, each with its pages and submit selectors."""
    forms: dict[tuple, dict] = {}
    for page in pages:
        if page.get("access") or page.get("error") or is_login_url(page["url"]):
            continue
        named = False
        on_page: dict[str, tuple[str, set[str]]] = {}
        for cta in page.get("ctas") or ():
            if not isinstance(cta, dict) or not isinstance(cta.get("form"), str):
                continue
            named = True
            label, submits = on_page.setdefault(
                cta["form"], ((cta.get("label") or "").strip(), set())
            )
            if isinstance(cta.get("selector"), str):
                submits.add(cta["selector"])
        for selector, (label, submits) in on_page.items():
            form = forms.setdefault(
                ("form", selector, label),
                {"form": selector, "label": label or None, "pages": [], "submits": set()},
            )
            if page["url"] not in form["pages"]:
                form["pages"].append(page["url"])
            form["submits"] |= submits
        if (
            not named
            and not _names_forms(page)
            and isinstance(page.get("field_count"), int)
            and page["field_count"] > 0
        ):
            forms[("page", page["url"])] = {
                "form": None,
                "label": None,
                "pages": [page["url"]],
                "submits": set(),
            }
    return list(forms.values())


def _names_forms(page: dict) -> bool:
    """Whether the page was scanned after buttons named their form: its calls
    to action carry a `form` key, null for those that submit nothing."""
    return any(isinstance(c, dict) and "form" in c for c in page.get("ctas") or ())


def _form_title(form: dict) -> str:
    where = _path(form["pages"][0])
    if len(form["pages"]) > 1:
        where = f"{where} and {_plural(len(form['pages']) - 1, 'more page')}"
    if form["label"]:
        return f'The "{form["label"]}" form on {where} has no test'
    return f"The form on {where} has no test"


def next_up(
    project: Project,
    project_file: str | Path,
    *,
    limit: int = LIMIT,
    compare_budget_s: float = COMPARE_BUDGET_S,
    cache: Optional[VerdictCache] = None,
    clock: Callable[[], float] = time.monotonic,
) -> dict:
    """The project's next things to do, up to `limit`, and the pages they mark.

    Returns `items`, `more` (how many things did not fit), `marks`, a map
    from a scanned page's URL to the sorted marks on it, `tests`, every test
    that loads, and `scanned_at`, null without a saved scan that found a page.
    """
    cache = cache or VerdictCache(project_file, clock=clock)
    deadline = clock() + compare_budget_s
    tests = _load_tests(project)
    site_map = _scan(project) or {}
    pages = site_map.get("pages") or []
    index = _Pages(pages)
    marks: dict[str, set[str]] = {}

    def mark(urls: Iterable[object], tag: str) -> None:
        for url in urls:
            page = index.find(url)
            if page is not None:
                marks.setdefault(page, set()).add(tag)

    results: dict[str, dict] = {}
    items: list[dict] = []
    latest_first = sorted(tests, key=lambda info: -(info.ran_at or 0))
    for info in latest_first:
        if info.run is None:
            continue
        n = _finding_count(info.run)
        if n:
            items.append(
                {
                    "kind": FINDINGS,
                    "title": f"{_plural(n, 'finding')} in {info.name}",
                    "test": info.rel,
                    "count": n,
                    "action": OPEN_REPORT,
                }
            )
            mark(info.urls(), MARK_FINDING)

    baselines = project.baselines_resolved or (project.source_dir / DEFAULT_BASELINES_DIR)
    for info in latest_first:
        if info.run is None:
            continue
        review, unchecked = _review_counts(info.run, baselines, cache, deadline)
        results[info.rel] = _result(info.run, review, unchecked)
        if not review and not unchecked:
            continue
        if review and unchecked:
            title = (
                f"{_plural(review, 'capture')} to review in {info.name}, "
                f"{unchecked} not compared yet"
            )
        elif review:
            title = f"{_plural(review, 'capture')} to review in {info.name}"
        else:
            title = f"{_plural(unchecked, 'capture')} in {info.name} not compared yet"
        items.append(
            {
                "kind": REVIEW,
                "title": title,
                "test": info.rel,
                "count": review,
                "unchecked": unchecked,
                "action": OPEN_REPORT,
            }
        )
        mark(info.urls(), MARK_REVIEW)
    cache.save()

    submitted = set().union(*(t.submit_selectors() for t in tests)) if tests else set()
    visited = {index.find(u) for t in tests for u in t.urls()} - {None}
    forms = [
        f
        for f in _forms(pages)
        if not (f["submits"] & submitted) and not (f["form"] is None and f["pages"][0] in visited)
    ]
    order = {page["url"]: i for i, page in enumerate(pages)}
    forms.sort(key=lambda f: (len(f["pages"]), order.get(f["pages"][0], 0)))
    for form in forms:
        items.append(
            {
                "kind": UNTESTED_FORM,
                "title": _form_title(form),
                "page": form["pages"][0],
                "form": form["form"],
                "pages": len(form["pages"]),
                "action": TEST_FORM,
            }
        )
        mark(form["pages"][:1], MARK_UNTESTED_FORM)

    locked = [p["url"] for p in pages if p.get("access") == LOGIN_REQUIRED]
    expired = bool(site_map.get("login_expired"))
    if locked or expired:
        if expired:
            title = "The saved login no longer works"
        elif len(locked) == 1:
            title = f"{_path(locked[0])} needs a login"
        else:
            title = f"{len(locked)} pages need a login"
        items.append(
            {
                "kind": LOGIN,
                "title": title,
                "pages": locked,
                "count": len(locked),
                "expired": expired,
                "action": LOG_IN,
            }
        )
        mark(locked, MARK_LOGIN)

    for info in tests:
        if info.run is None:
            items.append(
                {
                    "kind": NEVER_RUN,
                    "title": f"{info.name} has never run",
                    "test": info.rel,
                    "action": RUN,
                }
            )

    return {
        "items": items[:limit],
        "more": max(0, len(items) - limit),
        "marks": {url: sorted(tags) for url, tags in marks.items()},
        "tests": [
            {
                "path": info.rel,
                "name": info.name,
                "kind": kind_of(info.test),
                "journey": is_journey(info.test),
                "variants": len(info.test.variants),
                "captures": sum(step.kind == CAPTURE for step in info.test.flow),
                "pages": _pages_visited(info, index),
                "ran_at": info.ran_at,
                "edited": info.edited,
                "attention": _needs_a_look(results.get(info.rel)),
                "result": results.get(info.rel),
            }
            for info in tests
        ],
        "scanned_at": saved_scan_at(project),
    }
