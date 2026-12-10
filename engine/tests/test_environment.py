"""Tests for the environment host table and project environment resolution."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fuzzmark.project import (
    DEFAULT_HOST_RULES,
    LOCAL,
    PRODUCTION,
    STAGING,
    ProjectError,
    classify_url,
    init_project,
    load_project,
    parse_project,
    resolve_environment,
)


HOST_CASES: list[tuple[str, str, str | None]] = [
    ("file:///Users/me/site/form.html", LOCAL, "file"),
    ("http://localhost:8000/", LOCAL, "localhost"),
    ("http://LOCALHOST/", LOCAL, "localhost"),
    ("http://app.localhost/", LOCAL, "localhost"),
    ("http://127.0.0.1:5000/form", LOCAL, "loopback-ip"),
    ("http://127.8.9.10/", LOCAL, "loopback-ip"),
    ("http://[::1]:8080/", LOCAL, "loopback-ip"),
    ("https://mysite.ddev.site/contact", LOCAL, "ddev"),
    ("https://shop.test/", LOCAL, "dot-test"),
    ("https://staging.shop.test/", LOCAL, "dot-test"),
    ("http://printer.local/", LOCAL, "dot-local"),
    ("https://staging.example.com/", STAGING, "staging-subdomain"),
    ("https://stage.example.com/form", STAGING, "staging-subdomain"),
    ("https://dev.example.co.uk/", STAGING, "staging-subdomain"),
    ("https://Staging.Example.com:8443/", STAGING, "staging-subdomain"),
    ("https://staging.example.com./", STAGING, "staging-subdomain"),
    ("https://dev-acme.pantheonsite.io/", STAGING, "pantheon-dev-test"),
    ("https://test-acme-site.pantheonsite.io/", STAGING, "pantheon-dev-test"),
    ("https://acme.flywheelstaging.com/", STAGING, "flywheel-staging"),
    ("https://example.com/", PRODUCTION, None),
    ("https://www.example.com/", PRODUCTION, None),
    ("https://live-acme.pantheonsite.io/", PRODUCTION, None),
    ("https://feature-x-acme.pantheonsite.io/", PRODUCTION, None),
    ("https://staging.com/", PRODUCTION, None),
    ("https://dev.to/", PRODUCTION, None),
    ("https://devices.example.com/", PRODUCTION, None),
    ("https://notstaging.example.com/", PRODUCTION, None),
    ("https://example.dev/", PRODUCTION, None),
    ("https://www.staging.example.com/", PRODUCTION, None),
    ("https://acme.flywheelsites.com/", PRODUCTION, None),
    ("https://example.com.ddev.site.evil.com/", PRODUCTION, None),
    ("https://localhost.example.com/", PRODUCTION, None),
    ("http://192.168.1.20/", PRODUCTION, None),
    ("https://test/", PRODUCTION, None),
]


@pytest.mark.parametrize("url,environment,rule", HOST_CASES)
def test_host_table(url: str, environment: str, rule: str | None) -> None:
    got = classify_url(url)
    assert got.environment == environment
    assert got.rule == rule


def test_every_rule_has_a_positive_case() -> None:
    covered = {rule for _, _, rule in HOST_CASES if rule is not None}
    missing = [r.name for r in DEFAULT_HOST_RULES if r.name not in covered]
    assert not missing, f"host rules with no test case: {missing}"


def test_rule_names_are_unique() -> None:
    names = [r.name for r in DEFAULT_HOST_RULES]
    assert len(names) == len(set(names))


def test_unknown_host_defaults_to_production() -> None:
    got = classify_url("https://client-site.com/contact")
    assert (got.environment, got.host, got.source) == (PRODUCTION, "client-site.com", "default")


def test_url_without_host_is_production() -> None:
    got = classify_url("about:blank")
    assert got.environment == PRODUCTION
    assert got.source == "no-host"


class TestResolveEnvironment:
    def test_project_setting_applies_to_its_own_host(self) -> None:
        got = resolve_environment(
            "https://client-site.com/contact?x=1",
            base_url="https://client-site.com/",
            environment=STAGING,
        )
        assert (got.environment, got.source) == (STAGING, "project")

    def test_project_setting_ignores_port(self) -> None:
        got = resolve_environment(
            "https://client-site.com:8443/", base_url="https://client-site.com/", environment=LOCAL
        )
        assert got.environment == LOCAL

    def test_project_setting_does_not_cover_other_hosts(self) -> None:
        got = resolve_environment(
            "https://www.client-site.com/",
            base_url="https://client-site.com/",
            environment=STAGING,
        )
        assert (got.environment, got.source) == (PRODUCTION, "default")

    def test_project_can_mark_a_table_host_production(self) -> None:
        got = resolve_environment(
            "https://staging.example.com/", base_url="https://staging.example.com/",
            environment=PRODUCTION,
        )
        assert got.environment == PRODUCTION

    def test_file_urls_share_one_host(self) -> None:
        got = resolve_environment(
            "file:///a/form.html", base_url="file:///b/index.html", environment=PRODUCTION
        )
        assert got.environment == PRODUCTION

    def test_no_setting_falls_back_to_table(self) -> None:
        got = resolve_environment("https://dev.example.com/", base_url="https://dev.example.com/")
        assert (got.environment, got.source) == (STAGING, "rule:staging-subdomain")


class TestProjectEnvironment:
    def test_absent_is_none_and_resolves_from_base_url(self, tmp_path: Path) -> None:
        p = parse_project({"name": "x", "base_url": "https://acme.com/"}, tmp_path)
        assert p.environment is None
        assert p.environment_resolved.environment == PRODUCTION
        assert "environment" not in p.to_dict()

    @pytest.mark.parametrize("value", [LOCAL, STAGING, PRODUCTION])
    def test_accepts_known_values(self, tmp_path: Path, value: str) -> None:
        p = parse_project({"name": "x", "base_url": "https://acme.com/", "environment": value}, tmp_path)
        assert p.environment == value
        assert p.environment_resolved.environment == value
        assert p.to_dict()["environment"] == value

    @pytest.mark.parametrize("value", ["prod", "", 3, "Staging"])
    def test_rejects_unknown_values(self, tmp_path: Path, value: object) -> None:
        with pytest.raises(ProjectError, match="environment"):
            parse_project({"name": "x", "base_url": "https://acme.com/", "environment": value}, tmp_path)

    def test_init_writes_environment(self, tmp_path: Path) -> None:
        path = tmp_path / "project.json"
        init_project(path, name="x", base_url="https://acme.com/", environment=STAGING)
        assert json.loads(path.read_text())["environment"] == STAGING
        assert load_project(path).environment == STAGING

    def test_init_rejects_unknown_environment(self, tmp_path: Path) -> None:
        with pytest.raises(ProjectError):
            init_project(tmp_path / "p.json", name="x", base_url="https://acme.com/", environment="qa")
