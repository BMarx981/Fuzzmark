"""Journey ideas from a saved scan: pure, no browser."""

from __future__ import annotations

import ast
from pathlib import Path

import pytest

from fuzzmark.project.journeys import IDEA_FORM, IDEA_LIST, MAX_IDEAS, THEN_TEST_FORM, journey_ideas
from fuzzmark.server import RouteError, dispatch

SITE = "http://example.test"


def _link(selector: str, href: str, label: str, list_: dict | None = None) -> dict:
    cta = {"selector": selector, "kind": "link", "label": label, "href": href, "disabled": False}
    if list_ is not None:
        cta["list"] = list_
    return cta


def _page(path: str, parent: str | None, depth: int, *, ctas=(), fields=0, title=None, **extra) -> dict:
    return {
        "url": SITE + path,
        "depth": depth,
        "parent_url": SITE + parent if parent is not None else None,
        "title": title or path,
        "links": [],
        "ctas": list(ctas),
        "error": None,
        "field_count": fields,
        **extra,
    }


def _post_links(count: int, base: str = "/blog") -> list[dict]:
    return [
        _link(
            f"li.teaser.post-{i + 1} a",
            f"{base}/post-{i + 1}",
            f"Post {i + 1}",
            {"selector": f"ul > li.teaser > a >> nth={i}", "index": i + 1, "count": count},
        )
        for i in range(count)
    ]


def _site() -> dict:
    home = _page(
        "/",
        None,
        0,
        title="Home",
        ctas=[
            _link("nav a[href='/blog']", "/blog", "Blog"),
            _link("nav a[href='/contact']", "/contact", "Contact"),
            _link("nav a[href='/user/login']", "/user/login", "Log in"),
        ],
    )
    blog = _page("/blog", "/", 1, title="Blog", ctas=_post_links(4))
    posts = [_page(f"/blog/post-{i}", "/blog", 2, fields=3, title=f"Post {i}") for i in range(1, 5)]
    contact = _page("/contact", "/", 1, fields=4, title="Contact us")
    login = _page("/user/login", "/", 1, fields=2, title="Log in")
    return {"base_url": SITE + "/", "pages": [home, blog, *posts, contact, login]}


def _clicks(idea: dict) -> list[str]:
    return [s["step"]["selector"] for s in idea["steps"] if s["step"]["kind"] == "interact"]


def test_a_list_page_gets_an_idea_to_its_first_item() -> None:
    ideas = journey_ideas(_site())
    listing = [i for i in ideas if i["kind"] == IDEA_LIST]
    assert len(listing) == 1
    idea = listing[0]
    assert idea["page"] == SITE + "/blog"
    assert idea["steps"][0] == {"step": {"kind": "visit", "url": SITE + "/"}, "target": None, "url": SITE + "/"}
    assert _clicks(idea) == ["nav a[href='/blog']", "li.teaser.post-1 a"]
    assert idea["steps"][2]["list"] == {"selector": "ul > li.teaser > a >> nth=0", "index": 1, "count": 4}
    assert idea["steps"][2]["item_selector"] == "li.teaser.post-1 a"
    assert idea["steps"][2]["url"] == SITE + "/blog/post-1"
    assert idea["title"] == "Home › Blog › Post 1"
    assert idea["name"] == "blog-journey"
    assert "then" not in idea


def test_a_form_page_gets_an_idea_that_ends_in_test_this_form() -> None:
    forms = [i for i in journey_ideas(_site()) if i["kind"] == IDEA_FORM]
    by_page = {i["page"]: i for i in forms}
    contact = by_page[SITE + "/contact"]
    assert contact["then"] == THEN_TEST_FORM
    assert _clicks(contact) == ["nav a[href='/contact']"]
    assert contact["title"] == "Home › Contact › test the form"
    assert contact["name"] == "contact-form-journey"


def test_pages_that_share_a_pattern_share_one_form_idea() -> None:
    forms = [i for i in journey_ideas(_site()) if i["kind"] == IDEA_FORM]
    post_forms = [i for i in forms if i["page"].startswith(SITE + "/blog/")]
    assert len(post_forms) == 1
    assert _clicks(post_forms[0]) == ["nav a[href='/blog']", "li.teaser.post-1 a"]


def test_a_page_and_its_query_share_one_form_idea() -> None:
    site = _site()
    site["pages"] += [
        _page("/hello-world/", "/", 1, fields=5, title="Hello world!"),
        _page("/hello-world/?replytocom=1", "/hello-world/", 2, fields=5, title="Hello world!"),
    ]
    forms = [i for i in journey_ideas(site) if i["kind"] == IDEA_FORM]
    hello = [i for i in forms if "/hello-world/" in i["page"]]
    assert [i["page"] for i in hello] == [SITE + "/hello-world/"]


def test_idea_names_are_unique() -> None:
    site = {
        "base_url": SITE + "/",
        "pages": [
            _page("/", None, 0, title="Home", ctas=[
                _link("a.a", "/a/contact", "A"),
                _link("a.b", "/b/contact", "B"),
            ]),
            _page("/a/contact", "/", 1, fields=2),
            _page("/b/contact?x=1", "/", 1, fields=2),
        ],
    }
    names = [i["name"] for i in journey_ideas(site)]
    assert names == ["contact-form-journey", "contact-form-journey-2"]


def test_login_pages_get_no_idea() -> None:
    pages = {i["page"] for i in journey_ideas(_site())}
    assert SITE + "/user/login" not in pages


def test_fewer_than_three_items_is_not_a_list() -> None:
    site = _site()
    site["pages"][1]["ctas"] = _post_links(2)
    assert [i for i in journey_ideas(site) if i["kind"] == IDEA_LIST] == []


def test_pages_the_scan_could_not_see_get_no_idea() -> None:
    site = _site()
    site["pages"][1]["access"] = "login-required"
    contact = next(p for p in site["pages"] if p["url"].endswith("/contact"))
    contact["error"] = "net::ERR_FAILED"
    pages = {i["page"] for i in journey_ideas(site)}
    assert SITE + "/blog" not in pages
    assert SITE + "/contact" not in pages


def test_the_page_with_the_most_items_lists_a_pattern() -> None:
    site = _site()
    site["pages"][0]["ctas"] += [
        _link(f"p a[href='/blog/post-{i}']", f"/blog/post-{i}", f"Post {i}") for i in (1, 2, 3)
    ]
    listing = [i for i in journey_ideas(site) if i["kind"] == IDEA_LIST]
    assert [i["page"] for i in listing] == [SITE + "/blog"]


def test_a_link_missing_from_the_ctas_starts_the_journey_below_it() -> None:
    site = _site()
    site["pages"][0]["ctas"] = [c for c in site["pages"][0]["ctas"] if c["href"] != "/blog"]
    idea = next(i for i in journey_ideas(site) if i["kind"] == IDEA_LIST)
    assert idea["steps"][0]["step"] == {"kind": "visit", "url": SITE + "/blog"}
    assert _clicks(idea) == ["li.teaser.post-1 a"]
    assert idea["title"] == "Blog › Post 1"


def test_without_a_list_position_the_first_link_is_used() -> None:
    site = _site()
    for cta in site["pages"][1]["ctas"]:
        cta.pop("list")
    idea = next(i for i in journey_ideas(site) if i["kind"] == IDEA_LIST)
    assert _clicks(idea)[-1] == "li.teaser.post-1 a"
    assert "list" not in idea["steps"][-1]
    assert "item_selector" not in idea["steps"][-1]


def test_off_site_links_and_buttons_are_not_items() -> None:
    site = _site()
    site["pages"][1]["ctas"] = [
        _link(f"a.ext{i}", f"http://elsewhere.test/blog/x{i}", f"X {i}") for i in range(4)
    ] + [
        {"selector": f"button.b{i}", "kind": "button", "label": "Go", "href": f"/blog/b{i}", "disabled": False}
        for i in range(4)
    ]
    assert [i for i in journey_ideas(site) if i["kind"] == IDEA_LIST] == []


def test_at_most_five_ideas_lists_first() -> None:
    pages = [
        _page(
            "/",
            None,
            0,
            ctas=[_link(f"nav .s{n}", f"/s{n}", f"Section {n}") for n in range(6)]
            + [_link(f"nav .f{n}", f"/form{n}", f"Form {n}") for n in range(6)],
        )
    ]
    for n in range(6):
        pages.append(_page(f"/s{n}", "/", 1, ctas=_post_links(3, base=f"/s{n}/items")))
        pages.append(_page(f"/form{n}", "/", 1, fields=2))
    ideas = journey_ideas({"pages": pages})
    assert len(ideas) == MAX_IDEAS
    assert [i["kind"] for i in ideas] == [IDEA_LIST] * 3 + [IDEA_FORM] * 2


def test_a_scan_with_no_pages_has_no_ideas() -> None:
    assert journey_ideas({}) == []
    assert journey_ideas({"pages": [{"url": SITE + "/"}]}) == []


def test_ideas_use_only_the_scans_selectors() -> None:
    site = _site()
    recorded = {c["selector"] for p in site["pages"] for c in p["ctas"]}
    for idea in journey_ideas(site):
        assert set(_clicks(idea)) <= recorded


def test_the_module_imports_no_browser() -> None:
    source = Path(__file__).parents[1] / "src" / "fuzzmark" / "project" / "journeys.py"
    tree = ast.parse(source.read_text(encoding="utf-8"))
    names = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom):
            names.add(node.module or "")
        elif isinstance(node, ast.Import):
            names.update(a.name for a in node.names)
    assert not any("playwright" in n or "driver" in n or "extractor" in n for n in names)


class TestJourneyIdeasRoute:
    def _project(self, tmp_path: Path, site_map: dict | None) -> str:
        path = str(tmp_path / "project.json")
        dispatch("POST", "/api/projects/init", {"path": path, "name": "demo", "base_url": SITE + "/"})
        if site_map is not None:
            dispatch("POST", "/api/projects/scan/save", {"path": path, "site_map": site_map})
        return path

    def test_returns_the_ideas(self, tmp_path: Path) -> None:
        path = self._project(tmp_path, _site())
        body = dispatch("POST", "/api/projects/journey-ideas", {"path": path})
        assert body["ideas"] == journey_ideas(_site())
        assert body["ideas"]

    def test_requires_a_saved_scan(self, tmp_path: Path) -> None:
        path = self._project(tmp_path, None)
        with pytest.raises(RouteError) as excinfo:
            dispatch("POST", "/api/projects/journey-ideas", {"path": path})
        assert excinfo.value.status == 400
        assert "scan" in excinfo.value.message


def test_an_added_page_s_idea_starts_there_under_its_own_name() -> None:
    site = _site()
    site["pages"].append(_page("/landing", None, 0, fields=2, title="Spring offer", source="added"))
    site["pages"].append(_page("/promo", None, 0, fields=2, title="Promo", source="sitemap"))
    by_page = {i["page"]: i for i in journey_ideas(site) if i["kind"] == IDEA_FORM}
    landing = by_page[SITE + "/landing"]
    assert landing["title"] == "Spring offer › test the form"
    assert landing["steps"][0]["url"] == SITE + "/landing"
    assert _clicks(landing) == []
    assert by_page[SITE + "/promo"]["title"] == "Promo › test the form"
    assert by_page[SITE + "/contact"]["title"] == "Home › Contact › test the form"


def test_only_the_base_url_is_home() -> None:
    site = _site()
    site["pages"].append(_page("/user/2", None, 0, fields=3, title="My account"))
    by_page = {i["page"]: i for i in journey_ideas(site) if i["kind"] == IDEA_FORM}
    assert by_page[SITE + "/user/2"]["title"] == "My account › test the form"
    del site["base_url"]
    by_page = {i["page"]: i for i in journey_ideas(site) if i["kind"] == IDEA_FORM}
    assert by_page[SITE + "/user/2"]["title"] == "Home › test the form"
