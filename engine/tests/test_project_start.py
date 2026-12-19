"""Starting a project from a typed URL (item 17, step 7), the recent-projects
summaries, and renaming a project."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.project import ProjectError
from fuzzmark.project.start import (
    default_root,
    folder_name,
    normalize_start_url,
    project_name,
    same_site,
    start_project,
    summarize_project,
)
from fuzzmark.server import RouteError, dispatch


@pytest.mark.parametrize(
    "typed, url",
    [
        ("fuzzmark-drupal.ddev.site", "http://fuzzmark-drupal.ddev.site/"),
        ("localhost:8000", "http://localhost:8000/"),
        ("127.0.0.1:5000/app", "http://127.0.0.1:5000/app"),
        ("example.com", "https://example.com/"),
        ("staging.example.com/shop", "https://staging.example.com/shop"),
        ("  https://Example.COM  ", "https://example.com/"),
        ("http://example.com:80/", "http://example.com/"),
        ("https://example.com:8443/a?b=1#top", "https://example.com:8443/a?b=1"),
        ("HTTP://Site.Test/x/", "http://site.test/x/"),
    ],
)
def test_typed_addresses_become_base_urls(typed: str, url: str) -> None:
    assert normalize_start_url(typed) == url


@pytest.mark.parametrize(
    "typed, message",
    [
        ("", "type the address"),
        ("   ", "type the address"),
        ("file:///tmp/form.html", "More options"),
        ("ftp://example.com/", "More options"),
        ("http://", "not a web address"),
        ("https://user:secret@example.com/", "user name and password"),
        ("http://example.com:99999/", "not a web address"),
    ],
)
def test_addresses_start_refuses(typed: str, message: str) -> None:
    with pytest.raises(ProjectError, match=message):
        normalize_start_url(typed)


@pytest.mark.parametrize(
    "url, name, folder",
    [
        ("http://fuzzmark-drupal.ddev.site/", "fuzzmark-drupal.ddev.site", "fuzzmark-drupal.ddev.site"),
        ("http://localhost:8000/", "localhost:8000", "localhost-8000"),
        ("https://example.com/shop", "example.com", "example.com"),
        ("http://[::1]:8080/", "::1:8080", "1-8080"),
    ],
)
def test_names_and_folders_come_from_the_host(url: str, name: str, folder: str) -> None:
    assert project_name(url) == name
    assert folder_name(url) == folder


def test_same_site_ignores_scheme_default_port_case_and_trailing_slash() -> None:
    assert same_site("http://Example.com/", "https://example.com")
    assert same_site("https://example.com:443/shop/", "http://example.com/shop")
    assert not same_site("https://example.com/shop", "https://example.com/")
    assert not same_site("http://localhost:8000/", "http://localhost:8001/")
    assert not same_site("not a url", "not a url")


def test_default_root_is_fuzzmark_in_home() -> None:
    assert default_root() == Path.home() / "Fuzzmark"


def test_start_makes_a_project_named_after_the_host(tmp_path: Path) -> None:
    result = start_project("fuzzmark-drupal.ddev.site", root=tmp_path)
    assert result.created
    assert result.path == (tmp_path / "fuzzmark-drupal.ddev.site" / "project.json").resolve()
    saved = json.loads(result.path.read_text(encoding="utf-8"))
    assert saved == {"name": "fuzzmark-drupal.ddev.site", "base_url": "http://fuzzmark-drupal.ddev.site/",
                     "baselines": "baselines"}
    assert result.project.baselines_resolved == (tmp_path / "fuzzmark-drupal.ddev.site" / "baselines").resolve()
    env = result.project.environment_resolved
    assert (env.environment, env.source) == ("local", "rule:ddev")


def test_an_unknown_host_is_left_to_the_host_table_as_production(tmp_path: Path) -> None:
    result = start_project("client.example.com", root=tmp_path)
    assert "environment" not in json.loads(result.path.read_text(encoding="utf-8"))
    env = result.project.environment_resolved
    assert (env.environment, env.source) == ("production", "default")


def test_a_taken_folder_gets_a_number(tmp_path: Path) -> None:
    (tmp_path / "localhost-8000").mkdir()
    (tmp_path / "localhost-8000" / "notes.txt").write_text("mine", encoding="utf-8")
    (tmp_path / "localhost-8000-2").mkdir()
    result = start_project("localhost:8000", root=tmp_path)
    assert result.created
    assert result.path.parent.name == "localhost-8000-3"
    assert (tmp_path / "localhost-8000" / "notes.txt").read_text(encoding="utf-8") == "mine"


def test_starting_the_same_site_again_opens_the_project(tmp_path: Path) -> None:
    first = start_project("http://localhost:8000/", root=tmp_path)
    again = start_project("LOCALHOST:8000", root=tmp_path)
    assert not again.created
    assert again.path == first.path
    assert sorted(p.name for p in tmp_path.iterdir()) == ["localhost-8000"]


def test_a_numbered_folder_for_the_site_is_found(tmp_path: Path) -> None:
    (tmp_path / "localhost-8000").mkdir()
    second = start_project("localhost:8000", root=tmp_path)
    assert second.path.parent.name == "localhost-8000-2"
    again = start_project("http://localhost:8000", root=tmp_path)
    assert (again.created, again.path) == (False, second.path)


def test_a_recent_project_elsewhere_opens_instead(tmp_path: Path) -> None:
    elsewhere = tmp_path / "work" / "drupal" / "project.json"
    elsewhere.parent.mkdir(parents=True)
    elsewhere.write_text(
        json.dumps({"name": "My Drupal", "base_url": "https://fuzzmark-drupal.ddev.site"}),
        encoding="utf-8",
    )
    root = tmp_path / "Fuzzmark"
    result = start_project("fuzzmark-drupal.ddev.site/", root=root, recent=[str(elsewhere)])
    assert not result.created
    assert result.path == elsewhere.resolve()
    assert result.project.name == "My Drupal"
    assert not root.exists()


def test_recent_projects_for_other_sites_missing_or_broken_are_passed_over(tmp_path: Path) -> None:
    other = tmp_path / "other" / "project.json"
    other.parent.mkdir()
    other.write_text(json.dumps({"name": "o", "base_url": "http://localhost:9000/"}), encoding="utf-8")
    broken = tmp_path / "broken" / "project.json"
    broken.parent.mkdir()
    broken.write_text("{not json", encoding="utf-8")
    recent = [str(other), str(broken), str(tmp_path / "gone" / "project.json")]
    result = start_project("localhost:8000", root=tmp_path / "root", recent=recent)
    assert result.created
    assert result.path.parent.parent == (tmp_path / "root").resolve()


def test_a_bad_address_writes_nothing(tmp_path: Path) -> None:
    with pytest.raises(ProjectError):
        start_project("ftp://example.com", root=tmp_path / "root")
    assert not (tmp_path / "root").exists()


def test_summaries_give_name_url_environment_and_tests(tmp_path: Path) -> None:
    path = tmp_path / "p" / "project.json"
    path.parent.mkdir()
    path.write_text(
        json.dumps({"name": "Shop", "base_url": "http://shop.test/", "tests": ["tests/a.json", "tests/b.json"]}),
        encoding="utf-8",
    )
    broken = tmp_path / "b.json"
    broken.write_text(json.dumps({"base_url": "http://x/"}), encoding="utf-8")
    gone = tmp_path / "gone" / "project.json"
    assert summarize_project(path) == {
        "path": str(path), "name": "Shop", "base_url": "http://shop.test/",
        "environment": "local", "tests": 2,
    }
    assert summarize_project(gone) == {"path": str(gone), "missing": True}
    assert "non-empty 'name'" in summarize_project(broken)["error"]


def test_start_route_makes_then_opens(tmp_path: Path) -> None:
    body = dispatch("POST", "/api/projects/start", {"url": "localhost:8000", "root": str(tmp_path)})
    assert body["created"] is True
    assert body["name"] == "localhost:8000"
    assert body["base_url"] == "http://localhost:8000/"
    assert body["path"] == str((tmp_path / "localhost-8000" / "project.json").resolve())
    assert body["resolved"]["environment"]["environment"] == "local"
    again = dispatch(
        "POST", "/api/projects/start",
        {"url": "http://localhost:8000", "root": str(tmp_path / "elsewhere"), "recent": [body["path"]]},
    )
    assert again["created"] is False
    assert again["path"] == body["path"]
    assert not (tmp_path / "elsewhere").exists()


@pytest.mark.parametrize(
    "payload, status, message",
    [
        ({}, 400, "'url' is required"),
        ({"url": ""}, 400, "type the address"),
        ({"url": "localhost", "recent": "x"}, 400, "'recent' must be"),
        ({"url": "localhost", "recent": [1]}, 400, "'recent' must be"),
        ({"url": "localhost", "root": ""}, 400, "'root' must be"),
        ({"url": "file:///tmp/x.html"}, 400, "More options"),
    ],
)
def test_start_route_refuses_bad_payloads(payload: dict, status: int, message: str) -> None:
    with pytest.raises(RouteError) as info:
        dispatch("POST", "/api/projects/start", payload)
    assert info.value.status == status
    assert message in str(info.value)


def test_start_route_reports_a_folder_it_cannot_make(tmp_path: Path) -> None:
    blocker = tmp_path / "file"
    blocker.write_text("x", encoding="utf-8")
    with pytest.raises(RouteError) as info:
        dispatch("POST", "/api/projects/start", {"url": "localhost", "root": str(blocker)})
    assert info.value.status == 400


def test_summaries_route(tmp_path: Path) -> None:
    made = dispatch("POST", "/api/projects/start", {"url": "shop.test", "root": str(tmp_path)})
    body = dispatch("POST", "/api/projects/summaries", {"paths": [made["path"], str(tmp_path / "no.json")]})
    assert body["projects"][0]["name"] == "shop.test"
    assert body["projects"][0]["tests"] == 0
    assert body["projects"][1]["missing"] is True
    with pytest.raises(RouteError):
        dispatch("POST", "/api/projects/summaries", {"paths": "x"})


def test_rename_through_settings(tmp_path: Path) -> None:
    made = dispatch("POST", "/api/projects/start", {"url": "shop.test", "root": str(tmp_path)})
    body = dispatch("POST", "/api/projects/settings", {"path": made["path"], "name": "  The shop  "})
    assert body["name"] == "The shop"
    for bad in (None, "   "):
        with pytest.raises(RouteError) as info:
            dispatch("POST", "/api/projects/settings", {"path": made["path"], "name": bad})
        assert info.value.status == 400
    assert json.loads(Path(made["path"]).read_text(encoding="utf-8"))["name"] == "The shop"


def test_start_module_needs_no_browser() -> None:
    import fuzzmark.project.start as start

    source = Path(start.__file__).read_text(encoding="utf-8")
    assert "playwright" not in source
    assert "extractor" not in source and "driver" not in source
