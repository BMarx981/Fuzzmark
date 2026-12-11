"""Tell a page the crawl really reached from one a login or a permission hid.

A protected page rarely answers with an error: it usually redirects to the
login form, which then looks like an ordinary page under the protected URL.
Pure, so the scanner and the login check share it without a browser.
"""

from __future__ import annotations

import re
from typing import Optional
from urllib.parse import urlsplit

LOGIN_REQUIRED = "login-required"
ACCESS_DENIED = "access-denied"

_LOGIN_PATH = re.compile(
    r"(?i)(^|[/_.-])((log|sign)[-_]?(in|on)|sso|saml2?|oauth2?|authorize|authenticate)(?![a-z])"
)

# A login form shows one password field. A form to change or set a password
# shows two or three, or marks the one as a new password.
LOGIN_FORM_JS = r"""
() => {
  const shown = Array.from(document.querySelectorAll('input[type="password"]')).filter((el) => {
    const box = el.getBoundingClientRect();
    return box.width > 1 && box.height > 1 && getComputedStyle(el).visibility !== 'hidden';
  });
  return shown.length === 1 && shown[0].autocomplete !== 'new-password';
}
"""


def classify_access(
    requested_url: str,
    final_url: str,
    *,
    status: Optional[int] = None,
    login_form: bool = False,
) -> Optional[str]:
    """Return `login-required`, `access-denied`, or None for a reachable page.

    A login page the crawl asked for by its own URL is an ordinary page, so a
    password field or a login-like address counts only after a redirect.
    """
    if status == 401:
        return LOGIN_REQUIRED
    if status == 403:
        return LOGIN_REQUIRED if login_form else ACCESS_DENIED
    if not _moved(requested_url, final_url) or is_login_url(requested_url):
        return None
    if login_form or is_login_url(final_url):
        return LOGIN_REQUIRED
    return None


def is_login_url(url: str) -> bool:
    """True when the path names a login or single sign-on page."""
    return _LOGIN_PATH.search(urlsplit(url).path) is not None


def _moved(requested_url: str, final_url: str) -> bool:
    a, b = urlsplit(requested_url), urlsplit(final_url)
    return (a.netloc.lower(), a.path.rstrip("/")) != (b.netloc.lower(), b.path.rstrip("/"))
