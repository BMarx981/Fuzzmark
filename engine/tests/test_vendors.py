"""The known form vendor table: which requests send data to a vendor."""

from __future__ import annotations

import pytest

from fuzzmark.project.vendors import DEFAULT_VENDOR_RULES, match_vendor, vendor_url_pattern


@pytest.mark.parametrize(
    ("method", "url", "rule"),
    [
        ("POST", "https://forms.hsforms.com/submissions/v3/public/submit/formsnext/multipart/1/abc", "hubspot"),
        ("POST", "https://forms-eu1.hsforms.com/submissions/v3/public/submit/formsnext/multipart/1/abc", "hubspot"),
        ("POST", "https://forms.hubspot.com/collected-forms/submit/form", "hubspot"),
        ("POST", "https://api.hsforms.com/submissions/v3/integration/submit/1/abc", "hubspot"),
        ("POST", "https://app-ab12.marketo.com/index.php/leadCapture/save2", "marketo"),
        ("POST", "https://go.pardot.com/l/123/2024-01-01/abc", "pardot"),
        ("POST", "https://webto.salesforce.com/servlet/servlet.WebToLead?encoding=UTF-8", "salesforce-web-to-lead"),
        ("GET", "https://acme.my.salesforce.com/servlet/servlet.WebToCase?orgid=1", "salesforce-web-to-lead"),
        ("POST", "https://acme.us1.list-manage.com/subscribe/post?u=1&id=2", "mailchimp"),
        ("GET", "https://acme.us1.list-manage.com/subscribe/post-json?u=1&id=2&c=cb", "mailchimp"),
        ("GET", "https://docs.google.com/forms/d/e/abc/formResponse?entry.1=x", "google-forms"),
        ("POST", "https://api.typeform.com/forms/abc/complete-submission", "typeform"),
        ("POST", "https://submit.jotform.com/submit/123/", "jotform"),
        ("POST", "https://formspree.io/f/abc", "formspree"),
        ("POST", "https://a.klaviyo.com/client/subscriptions/?company_id=x", "klaviyo"),
        ("POST", "https://manage.kmail-lists.com/subscriptions/subscribe", "klaviyo"),
        ("POST", "https://crm.zoho.eu/crm/WebToLeadForm", "zoho"),
        ("POST", "https://forms.zohopublic.com/acme/form/Contact/formperma/abc/htmlRecords/submit", "zoho"),
        ("POST", "https://acme.formstack.com/forms/index.php", "formstack"),
    ],
)
def test_vendor_submissions_are_matched(method: str, url: str, rule: str) -> None:
    matched = match_vendor(method, url)
    assert matched is not None and matched.name == rule
    assert vendor_url_pattern().search(url)


@pytest.mark.parametrize(
    ("method", "url"),
    [
        ("GET", "https://js.hsforms.net/forms/embed/v2.js"),
        ("GET", "https://forms.hsforms.com/embed/v3/form/1/abc/json"),
        ("GET", "https://app-ab12.marketo.com/js/forms2/js/forms2.min.js"),
        ("OPTIONS", "https://forms.hsforms.com/submissions/v3/public/submit/formsnext/multipart/1/abc"),
        ("POST", "https://acme.my.salesforce.com/services/data/v60.0/query"),
        ("GET", "https://acme.us1.list-manage.com/track/open.php?u=1"),
        ("POST", "https://docs.google.com/document/d/abc/save"),
        ("POST", "https://notpardot.com/l/123"),
        ("POST", "https://pardot.com.evil.example/l/123"),
        ("POST", "http://fuzzmark-drupal.ddev.site/contact"),
        ("POST", "file:///tmp/form.html"),
    ],
)
def test_reads_and_other_hosts_are_not(method: str, url: str) -> None:
    assert match_vendor(method, url) is None


def test_the_url_pattern_skips_lookalike_hosts() -> None:
    pattern = vendor_url_pattern()
    assert not pattern.search("https://pardot.com.evil.example/l/1")
    assert not pattern.search("https://evil.example/?next=https://formspree.io/f/1")
    assert pattern.search("https://FORMS.HSFORMS.COM:443/submit")


def test_every_rule_has_a_domain_and_a_name() -> None:
    names = [r.name for r in DEFAULT_VENDOR_RULES]
    assert len(names) == len(set(names))
    assert all(r.domains and r.vendor for r in DEFAULT_VENDOR_RULES)
