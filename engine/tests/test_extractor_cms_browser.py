"""Browser-driven extractor coverage for invisible and spam-trap fields
typical of Drupal and WordPress forms.

Skipped unless `pytest --run-browser` is passed.
"""

from __future__ import annotations

import pytest

from fuzzmark.extractor import extract_fields

pytestmark = pytest.mark.browser


@pytest.fixture(scope="module")
def names(fixture_cms_form_url: str) -> set[str]:
    return {f.name for f in extract_fields(fixture_cms_form_url)}


def test_keeps_fillable_fields(names: set[str]) -> None:
    assert {"name", "mail", "message"} <= names


def test_keeps_visually_hidden_but_actionable_controls(names: set[str]) -> None:
    assert "subscribe" in names
    assert "topic" in names


@pytest.mark.parametrize("name", ["conditional", "vis_hidden", "in_details", "in_hidden_iframe"])
def test_skips_invisible_fields(names: set[str], name: str) -> None:
    assert name not in names


@pytest.mark.parametrize(
    "name",
    ["url", "ak_hp_textarea", "input_4", "website", "company", "fax", "nick"],
)
def test_skips_honeypots(names: set[str], name: str) -> None:
    assert name not in names


def test_exact_field_set(names: set[str]) -> None:
    assert names == {"name", "mail", "subscribe", "topic", "message"}
