"""Browser tests for the vendor guard: requests to known form vendors are aborted.

The pages post to a `.invalid` domain that the test guard treats as a vendor,
so nothing ever leaves the machine. Skipped unless `pytest --run-browser`.
"""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.driver import (
    ACCEPTED,
    REJECTED,
    VERDICT_UNDETERMINED,
    Guard,
    parse_test,
    run_flow,
)
from fuzzmark.driver.outcomes import REASON_VENDOR_BLOCKED
from fuzzmark.project.vendors import VendorRule, parse_sandbox

from tests.outcome_pages import VENDOR_DOMAIN

pytestmark = pytest.mark.browser

GUARD = Guard(vendor_rules=(VendorRule("test-vendor", "Test Vendor", (VENDOR_DOMAIN,)),))


def _run(tmp_path: Path, url: str, guard: Guard = GUARD):
    test = parse_test({
        "name": "vendor",
        "flow": [
            {"kind": "visit", "url": url},
            {"kind": "fill", "selector": "#email", "value": "user@example.com", "expect": ACCEPTED},
            {"kind": "submit", "selector": "#go"},
            {"kind": "capture", "name": "after"},
        ],
    })
    return run_flow(test, tmp_path, guard=guard)


def test_an_embedded_vendor_post_is_blocked_and_its_error_is_not_a_finding(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = _run(tmp_path, f"{fixture_http_url}/outcome/vendor-xhr")
    [blocked] = result.blocked_requests
    assert (blocked.step_index, blocked.vendor, blocked.method) == (2, "Test Vendor", "POST")
    assert blocked.url == f"https://forms.{VENDOR_DOMAIN}/submit"
    assert result.failed_requests == []
    [o] = result.outcomes
    assert o.outcome == REJECTED
    assert (o.verdict, o.reason) == (VERDICT_UNDETERMINED, REASON_VENDOR_BLOCKED)
    assert result.captures and result.environment["allow_vendor_submit"] is False


def test_a_form_that_posts_to_a_vendor_is_blocked(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(tmp_path, f"{fixture_http_url}/outcome/vendor-post")
    assert [(b.step_index, b.method) for b in result.blocked_requests] == [(2, "POST")]
    [o] = result.outcomes
    assert (o.verdict, o.reason) == (VERDICT_UNDETERMINED, REASON_VENDOR_BLOCKED)


def test_a_site_without_vendors_blocks_nothing(tmp_path: Path, fixture_http_url: str) -> None:
    result = _run(tmp_path, f"{fixture_http_url}/outcome/plain")
    assert result.blocked_requests == []
    assert result.outcomes[0].reason != REASON_VENDOR_BLOCKED


def _sandbox_guard(fixture_http_url: str) -> Guard:
    """The local fixture server plays the vendor, so a sandbox send lands on its sink."""
    host = fixture_http_url.split("//", 1)[1].split(":", 1)[0]
    rules = (VendorRule("local-vendor", "Local Vendor", (host,)),)
    return Guard(
        vendor_rules=rules,
        vendor_sandboxes=(parse_sandbox(f"{host}/outcome/vendor-sink/111/*", rules),),
    )


def test_a_sandbox_portal_is_sent_and_judged_as_usual(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = _run(
        tmp_path, f"{fixture_http_url}/outcome/vendor-sandbox?portal=111", _sandbox_guard(fixture_http_url)
    )
    assert result.blocked_requests == [] and result.failed_requests == []
    [sent] = result.sandbox_requests
    assert (sent.step_index, sent.vendor, sent.method) == (2, "Local Vendor", "POST")
    assert sent.pattern.endswith("/outcome/vendor-sink/111/*")
    assert sent.url == f"{fixture_http_url}/outcome/vendor-sink/111/form"
    [o] = result.outcomes
    assert o.reason != REASON_VENDOR_BLOCKED
    assert result.environment["vendor_sandboxes"] == [sent.pattern]


def test_another_portal_of_the_same_vendor_is_still_blocked(
    tmp_path: Path, fixture_http_url: str
) -> None:
    result = _run(
        tmp_path, f"{fixture_http_url}/outcome/vendor-sandbox?portal=222", _sandbox_guard(fixture_http_url)
    )
    assert result.sandbox_requests == []
    [blocked] = result.blocked_requests
    assert blocked.url == f"{fixture_http_url}/outcome/vendor-sink/222/form"
    [o] = result.outcomes
    assert (o.verdict, o.reason) == (VERDICT_UNDETERMINED, REASON_VENDOR_BLOCKED)
