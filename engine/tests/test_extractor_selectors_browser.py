"""Browser-driven coverage for selector stability on CMS-generated ids.

The fixture regenerates Drupal-style random id suffixes on every load, so a
selector read on one load must still resolve to the same single element on a
fresh load. Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import pytest

from fuzzmark.extractor import extract_ctas, extract_fields

pytestmark = pytest.mark.browser


@pytest.fixture(scope="module")
def fields(fixture_cms_selectors_url: str):
    return extract_fields(fixture_cms_selectors_url)


@pytest.fixture(scope="module")
def ctas(fixture_cms_selectors_url: str):
    return extract_ctas(fixture_cms_selectors_url)


def _by_label(fields, label):
    return next(f for f in fields if f.label == label)


def test_stable_ids_kept(fields) -> None:
    assert _by_label(fields, "Site search").selector == "#search--header"


def test_drupal_selector_used_when_unique(fields) -> None:
    assert _by_label(fields, "Password").selector == '[data-drupal-selector="edit-pass"]'
    assert _by_label(fields, "Message").selector == (
        '[data-drupal-selector="edit-message-0-value"]'
    )


def test_clashing_drupal_selector_scoped_under_form(fields) -> None:
    assert _by_label(fields, "Username").selector == (
        '[data-drupal-selector="user-login-form"] [data-drupal-selector="edit-name"]'
    )
    assert _by_label(fields, "Your name").selector == (
        '#contact-message-feedback-form [data-drupal-selector="edit-name"]'
    )


def test_radio_group_uses_name_and_value(fields) -> None:
    radios = sorted(f.selector for f in fields if f.name == "color")
    assert radios == [
        'input[name="color"][value="blue"]',
        'input[name="color"][value="red"]',
    ]


def test_generated_ids_without_name_anchor_on_stable_ancestor(fields) -> None:
    assert _by_label(fields, "Search").selector == "#react-root > input:nth-child(2)"
    assert "3f2b9c1e" not in _by_label(fields, "Notes").selector


def test_drupal_op_buttons_use_value(ctas) -> None:
    selectors = {c.label: c.selector for c in ctas}
    assert selectors["Log in"] == 'input[name="op"][value="Log in"]'
    assert selectors["Send message"] == 'input[name="op"][value="Send message"]'
    assert selectors["Preview"] == '[data-drupal-selector="edit-preview"]'


def test_selectors_resolve_uniquely_on_a_fresh_load(
    fixture_cms_selectors_url: str, fields, ctas
) -> None:
    from playwright.sync_api import sync_playwright

    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        try:
            page = browser.new_page()
            page.goto(fixture_cms_selectors_url)
            for item in [*fields, *ctas]:
                assert page.locator(item.selector).count() == 1, item.selector
        finally:
            browser.close()
