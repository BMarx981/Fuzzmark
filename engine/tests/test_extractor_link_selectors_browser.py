"""Browser-driven coverage for link selectors without an id.

Links rarely carry a name or value, so they anchor on a cleaned href, scope
under a stable ancestor or landmark, add the link text, and only then fall
back to a chain that positions as few steps as it can. The fixture puts a
fresh nonce in its logout link on every load. Skipped unless
`pytest --run-browser` is passed.
"""

from __future__ import annotations

import pytest

from fuzzmark.extractor import extract_ctas

pytestmark = pytest.mark.browser


@pytest.fixture(scope="module")
def links(fixture_link_selectors_url: str):
    return [c for c in extract_ctas(fixture_link_selectors_url) if c.kind == "link"]


def _selector(links, label: str) -> str:
    return next(c.selector for c in links if c.label == label)


def _selectors(links, label: str) -> list[str]:
    return sorted(c.selector for c in links if c.label == label)


def test_stable_id_kept(links) -> None:
    assert _selector(links, "All posts") == "#post-link"


def test_unique_href_used_and_drupal_behavior_hook_ignored(links) -> None:
    assert _selector(links, "Shop") == 'a[href="/shop/"]'


def test_aria_label_used(links) -> None:
    assert _selector(links, "Close banner") == 'a[aria-label="Close banner"]'


def test_repeated_href_scoped_under_labelled_nav(links) -> None:
    assert _selectors(links, "About") == [
        'nav[aria-label="Footer"] a[href="/about/"]',
        'nav[aria-label="Primary"] a[href="/about/"]',
    ]
    assert _selector(links, "Contact") == 'nav[aria-label="Primary"] a[href="/contact/"]'
    assert _selector(links, "Contact us") == 'nav[aria-label="Footer"] a[href="/contact/"]'


def test_repeated_href_scoped_under_landmark(links) -> None:
    assert _selector(links, "Acme") == 'header a[href="/"]'
    assert _selector(links, "Home") == 'nav[aria-label="Breadcrumb"] a[href="/"]'


def test_same_origin_absolute_href_drops_its_origin(links) -> None:
    sel = _selector(links, "Hello world")
    assert sel.startswith('a[href$="/') and sel.endswith('/fixtures/posts/hello/"]')
    assert "file:" not in sel


def test_volatile_params_cut_to_a_prefix(links) -> None:
    assert _selector(links, "Log out") == 'a[href^="/wp-login.php?action=logout&"]'
    assert _selector(links, "Sale") == 'a[href^="/sale/?"]'


def test_repeated_href_adds_link_text(links) -> None:
    assert _selector(links, "2 comments on Hello world") == (
        'a[href="/posts/hello/#comments"]:has-text("2 comments on Hello world")'
    )
    assert _selector(links, "Join the conversation") == (
        'a[href="/posts/hello/#comments"]:has-text("Join the conversation")'
    )


def test_placeholder_href_with_hidden_label_uses_text(links) -> None:
    assert _selector(links, "LinkedIn") == 'a[href="#"]:has-text("LinkedIn")'
    assert _selector(links, "Mastodon") == 'a[href="#"]:has-text("Mastodon")'


def test_identical_links_fall_back_to_a_minimal_chain(links) -> None:
    assert _selectors(links, "Promo") == [
        '#content > div > div > a[href="/promo/"]',
        '#content > section > a[href="/promo/"]',
    ]
    assert _selectors(links, "News") == [
        '#content > ul > li:nth-child(1) > a[href="/tag/news/"]',
        '#content > ul > li:nth-child(2) > a[href="/tag/news/"]',
    ]


def test_selectors_resolve_to_the_same_link_on_a_fresh_load(
    fixture_link_selectors_url: str, links
) -> None:
    from playwright.sync_api import sync_playwright

    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        try:
            page = browser.new_page()
            page.goto(fixture_link_selectors_url)
            for link in links:
                locator = page.locator(link.selector)
                assert locator.count() == 1, link.selector
                assert link.label in (locator.text_content() or "") or (
                    locator.get_attribute("aria-label") == link.label
                ), link.selector
        finally:
            browser.close()


def test_selectors_survive_siblings_inserted_after_load(
    fixture_link_selectors_url: str, links
) -> None:
    """Themes and plugins add icons, wrappers, and menu items after load."""
    from playwright.sync_api import sync_playwright

    stable = [c for c in links if ":nth-child" not in c.selector]
    assert len(stable) == len(links) - 2
    with sync_playwright() as pw:
        browser = pw.chromium.launch()
        try:
            page = browser.new_page()
            page.goto(fixture_link_selectors_url)
            for i, link in enumerate(stable):
                page.locator(link.selector).evaluate(
                    "(el, i) => { el.dataset.probe = String(i); }", i
                )
            page.evaluate(
                """() => {
                  document.querySelectorAll('a').forEach((a) => {
                    const p = a.parentElement;
                    p.insertBefore(document.createElement('span'), a);
                    const gp = p.parentElement;
                    if (gp) gp.insertBefore(document.createElement(p.tagName), p);
                  });
                }"""
            )
            for i, link in enumerate(stable):
                locator = page.locator(link.selector)
                assert locator.count() == 1, link.selector
                assert locator.get_attribute("data-probe") == str(i), link.selector
        finally:
            browser.close()
