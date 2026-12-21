"""Logging in for a scan: detection, project wiring, and the login job. No browser."""

from __future__ import annotations

import json
import stat
from pathlib import Path

import pytest

from fuzzmark.agent.summaries import scan_summary
from fuzzmark.jobs import get_job
from fuzzmark.project import load_project
from fuzzmark.scanner import CrawlBounds, bfs_crawl, classify_access, is_excluded
from fuzzmark.scanner.crawler import FetchResult
from fuzzmark.server import routes as server_routes
from fuzzmark.server.routes import RouteError, dispatch
from fuzzmark.sessions import LoginResult, SessionError

BASE = "http://shop.test/"
STATE = {"cookies": [{"name": "sid", "value": "s3cret"}], "origins": []}


class TestClassifyAccess:
    @pytest.mark.parametrize(
        "requested, final, status, login_form, expected",
        [
            ("http://x/account", "http://x/account", 200, False, None),
            ("http://x/account", "http://x/login?next=/account", 200, True, "login-required"),
            ("http://x/wp-admin/", "http://x/wp-login.php?redirect_to=a", 200, True, "login-required"),
            ("http://x/app", "https://id.corp/oauth2/v2.0/authorize", 200, False, "login-required"),
            ("http://x/app", "http://x/users/sign_in", 200, False, "login-required"),
            ("http://x/app", "http://x/app", 401, False, "login-required"),
            ("http://x/admin", "http://x/admin", 403, False, "access-denied"),
            ("http://x/admin", "http://x/admin", 403, True, "login-required"),
            ("http://x/old", "http://x/new", 200, False, None),
            ("http://x/a", "http://x/a/", 200, True, None),
            ("http://x/login", "http://x/login", 200, True, None),
            ("http://x/login", "http://x/user/login", 200, True, None),
            ("http://x/login", "http://x/dashboard", 200, False, None),
            ("http://x/go", "http://x/blogin-tips", 200, False, None),
        ],
    )
    def test_cases(self, requested, final, status, login_form, expected) -> None:
        assert (
            classify_access(requested, final, status=status, login_form=login_form) == expected
        )


class TestReusableLoginUrl:
    @pytest.mark.parametrize(
        "url, expected",
        [
            ("http://x/login?next=/a", "http://x/login"),
            ("http://x/wp-login.php", "http://x/wp-login.php"),
            ("http://x/user/reset/2/1797028311/zCWcQsaY3jP7F45YEe-5pr44rNL_nukQ/login", None),
            ("http://x/magic/eyJhbGciOiJIUzI1NiJ9abc123", None),
            ("http://x/account/customer-dashboard-login", "http://x/account/customer-dashboard-login"),
        ],
    )
    def test_cases(self, url, expected) -> None:
        from fuzzmark.sessions.login import reusable_login_url

        assert reusable_login_url(url) == expected


class TestLogoutRule:
    @pytest.mark.parametrize(
        "url",
        [
            "http://x/my-account/customer-logout/",
            "http://x/users/sign_out",
            "http://x/sign-out",
            "http://x/logoff",
            "http://x/account/LogOff",
            "http://x/logout.php",
            "http://x/?logout=1",
            "http://x/ucp.php?mode=logout&sid=1",
            "http://x/index.php?do=signout",
        ],
    )
    def test_links_that_end_the_session(self, url) -> None:
        assert is_excluded(url) == "logout"

    @pytest.mark.parametrize(
        "url",
        ["http://x/blogoutlet", "http://x/log-off-grid-cabins", "http://x/login", "http://x/signoffs"],
    )
    def test_lookalikes_allowed(self, url) -> None:
        assert is_excluded(url) is None


def _crawl(pages: dict[str, FetchResult], **kwargs):
    return bfs_crawl(
        BASE,
        kwargs.pop("bounds", CrawlBounds()),
        lambda url: pages.get(url, FetchResult(error="404")),
        **kwargs,
    )


class TestCrawlWithLanding:
    def test_landing_page_is_a_second_start(self) -> None:
        site = _crawl(
            {
                BASE: FetchResult(),
                f"{BASE}account": FetchResult(links=["/account/orders"]),
                f"{BASE}account/orders": FetchResult(),
            },
            landing_url=f"{BASE}account",
        )
        assert [(p.url, p.depth) for p in site.pages] == [
            (BASE, 0),
            (f"{BASE}account", 0),
            (f"{BASE}account/orders", 1),
        ]
        assert site.login_expired is False

    def test_landing_page_that_asks_for_a_login_means_expired(self) -> None:
        events: list[dict] = []
        site = _crawl(
            {BASE: FetchResult(), f"{BASE}account": FetchResult(access="login-required")},
            landing_url=f"{BASE}account",
            on_event=events.append,
        )
        assert site.login_expired is True
        assert site.to_dict()["login_expired"] is True
        assert events[-1]["access"] == "login-required"

    def test_another_page_that_asks_for_a_login_does_not(self) -> None:
        site = _crawl(
            {BASE: FetchResult(links=["/staff"]), f"{BASE}staff": FetchResult(access="login-required")},
            landing_url=BASE,
        )
        assert site.login_expired is False
        assert site.pages[1].access == "login-required"

    def test_landing_on_another_origin_is_ignored(self) -> None:
        site = _crawl({BASE: FetchResult()}, landing_url="http://id.test/home")
        assert [p.url for p in site.pages] == [BASE]

    def test_relative_links_resolve_against_the_final_url(self) -> None:
        site = _crawl(
            {
                BASE: FetchResult(links=["orders"], final_url=f"{BASE}account/home"),
                f"{BASE}account/orders": FetchResult(),
            }
        )
        assert [p.url for p in site.pages] == [BASE, f"{BASE}account/orders"]


@pytest.fixture
def project(tmp_path: Path) -> str:
    path = str(tmp_path / "project.json")
    dispatch("POST", "/api/projects/init", {"path": path, "name": "shop", "base_url": BASE})
    return path


def _wait(handle: dict) -> dict:
    job = get_job(handle["job_id"])
    for _ in job.stream():
        pass
    return job.snapshot()


def _fake_login(captured: dict):
    def fake(login_url, *, site_url, done, cancel, on_event):
        captured.update(login_url=login_url, site_url=site_url)
        on_event({"event": "login_window_opened", "url": login_url})
        assert done.wait(5), "the job was never told the user is done"
        return LoginResult(login_url, f"{BASE}account", 1, 0, STATE)

    return fake


def _log_in(project: str, monkeypatch: pytest.MonkeyPatch, **payload) -> tuple[dict, dict]:
    captured: dict = {}
    monkeypatch.setattr(server_routes, "_capture_login", _fake_login(captured))
    handle = dispatch("POST", "/api/jobs/login", {"path": project, **payload})
    dispatch("POST", f"/api/jobs/{handle['job_id']}/done", {})
    return _wait(handle), captured


class TestLoginJob:
    def test_saves_the_login_and_wires_the_project(self, project, monkeypatch) -> None:
        snap, captured = _log_in(project, monkeypatch, login_url=f"{BASE}login")
        assert snap["state"] == "finished", snap
        assert captured == {"login_url": f"{BASE}login", "site_url": BASE}

        saved = load_project(project)
        assert saved.session == ".fuzzmark/project-session.json"
        assert saved.login_url == f"{BASE}login"
        assert saved.login_landing == f"{BASE}account"
        assert json.loads(saved.session_resolved.read_text()) == STATE

    def test_the_file_is_private_and_ignored_by_git(self, project, monkeypatch) -> None:
        _log_in(project, monkeypatch)
        session = load_project(project).session_resolved
        assert stat.S_IMODE(session.stat().st_mode) == 0o600
        assert (session.parent / ".gitignore").read_text() == "*\n"

    def test_cookies_stay_out_of_the_job(self, project, monkeypatch) -> None:
        snap, _ = _log_in(project, monkeypatch)
        job = get_job(snap["job_id"])
        assert "s3cret" not in json.dumps([snap, job.events])
        assert "s3cret" not in Path(project).read_text()

    def test_defaults_to_the_last_login_url_then_the_base_url(self, project, monkeypatch) -> None:
        _, captured = _log_in(project, monkeypatch)
        assert captured["login_url"] == BASE
        _log_in(project, monkeypatch, login_url=f"{BASE}signin")
        _, captured = _log_in(project, monkeypatch)
        assert captured["login_url"] == f"{BASE}signin"

    def test_a_one_time_link_keeps_the_login_url_before(self, project, monkeypatch) -> None:
        _log_in(project, monkeypatch, login_url=f"{BASE}signin")
        monkeypatch.setattr(
            server_routes,
            "_capture_login",
            lambda *_a, **_kw: LoginResult(None, None, 1, 0, STATE),
        )
        assert _wait(dispatch("POST", "/api/jobs/login", {"path": project}))["state"] == "finished"
        assert load_project(project).login_url == f"{BASE}signin"

    def test_a_failed_login_keeps_the_one_before(self, project, monkeypatch) -> None:
        _log_in(project, monkeypatch)
        before = Path(project).read_text()

        def fail(*_a, **_kw):
            raise SessionError("still asks for a login")

        monkeypatch.setattr(server_routes, "_capture_login", fail)
        snap = _wait(dispatch("POST", "/api/jobs/login", {"path": project}))
        assert snap["state"] == "error"
        assert "still asks for a login" in snap["error"]
        assert Path(project).read_text() == before
        assert load_project(project).session_resolved.exists()

    @pytest.mark.parametrize("url", ["file:///etc/passwd", "javascript:alert(1)", "shop.test", 7])
    def test_login_url_must_be_http(self, project, url) -> None:
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/jobs/login", {"path": project, "login_url": url})
        assert exc.value.status == 400

    def test_a_job_that_ends_on_its_own_cant_be_told_done(self, project, monkeypatch) -> None:
        monkeypatch.setattr(
            server_routes, "_crawl", lambda base, bounds, **_kw: _crawl({BASE: FetchResult()})
        )
        handle = dispatch("POST", "/api/jobs/scan", {"path": project})
        _wait(handle)
        with pytest.raises(RouteError) as exc:
            dispatch("POST", f"/api/jobs/{handle['job_id']}/done", {})
        assert exc.value.status == 400
        with pytest.raises(RouteError) as exc:
            dispatch("POST", "/api/jobs/nope/done", {})
        assert exc.value.status == 404

    def test_clear_deletes_the_login_and_keeps_the_url(self, project, monkeypatch) -> None:
        _log_in(project, monkeypatch, login_url=f"{BASE}login")
        session = load_project(project).session_resolved
        body = dispatch("POST", "/api/projects/login/clear", {"path": project})
        assert "session" not in body and "login_landing" not in body
        assert body["login_url"] == f"{BASE}login"
        assert not session.exists()

    def test_clear_leaves_a_hand_made_session_file(self, project, tmp_path) -> None:
        mine = tmp_path / "auth.json"
        mine.write_text(json.dumps(STATE))
        raw = json.loads(Path(project).read_text()) | {"session": "auth.json"}
        Path(project).write_text(json.dumps(raw))
        assert "session" not in dispatch("POST", "/api/projects/login/clear", {"path": project})
        assert mine.exists()


class TestUsingTheLogin:
    def test_scan_replays_the_login_from_the_landing_page(self, project, monkeypatch) -> None:
        _log_in(project, monkeypatch)
        seen: dict = {}

        def fake(base_url, bounds, *, headless, session, landing_url, on_event, cancel, skip_urls, on_progress, **_kw):
            seen.update(session=session, landing_url=landing_url)
            return _crawl({BASE: FetchResult()})

        monkeypatch.setattr(server_routes, "_crawl", fake)
        assert _wait(dispatch("POST", "/api/jobs/scan", {"path": project}))["state"] == "finished"
        assert seen == {
            "session": str(load_project(project).session_resolved),
            "landing_url": f"{BASE}account",
        }

    @pytest.mark.parametrize("kind", ["scan", "extract", "ctas"])
    def test_a_missing_login_file_is_explained(self, project, monkeypatch, kind) -> None:
        _log_in(project, monkeypatch)
        load_project(project).session_resolved.unlink()
        with pytest.raises(RouteError) as exc:
            dispatch("POST", f"/api/jobs/{kind}", {"path": project, "url": BASE})
        assert exc.value.status == 400
        assert "log in again" in exc.value.message


class TestAgentSummary:
    def _site(self, **kwargs) -> dict:
        page = {"url": BASE, "depth": 0, "access": "login-required"}
        return {"base_url": BASE, "pages": [page], "skipped": [], **kwargs}

    def test_says_when_pages_need_a_login(self) -> None:
        out = scan_summary(self._site())
        assert out["pages"][0]["access"] == "login-required"
        assert "1 page(s) need a login" in out["login_note"]

    def test_says_when_the_login_expired(self) -> None:
        out = scan_summary(self._site(logged_in=True, login_expired=True))
        assert "expired" in out["login_note"]

    def test_silent_when_nothing_was_hidden(self) -> None:
        site = self._site()
        site["pages"][0]["access"] = None
        assert "login_note" not in scan_summary(site)
