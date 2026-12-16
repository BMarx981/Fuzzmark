"""Per-type fuzzing suggestion tables.

Pure data: every entry is a fixed (category, value, label) row keyed off a
field's `type`. Boundary suggestions that depend on a field's own validation
attributes are computed in `engine.py`, not stored here.

Layout rows are values that make a page's layout break where the input is
shown again: a word with no break opportunities, about 5,000 characters of
text, invisible and stacked characters, and long real-world names. They
belong to free-text fields only. `engine.py` drops any that are longer than a
field's `maxlength`, since the boundary rows already cover that length.

A row's expectation defaults to its category's (see `engine.suggest`). Rows
set `expect` only to override it: values a real visitor sends that a form
must accept, and values whose validity depends on the site's own policy,
which carry `NO_EXPECT`.

Security rows that inject markup or script carry the `{fzm}` placeholder,
which the runner replaces with a token naming the test, variant, and field
(see `driver/payloads.py`). They call `__fzm`, a function only Fuzzmark's
browser defines, and mark their element with `data-fzm`, so a payload left
in a site's database does nothing visible when a person views it. No row
opens a dialog or sends a request to another host. The literal payloads they
replaced are in `RETIRED_SECURITY_VALUES`, which the environment guard still
refuses on production.
"""

from __future__ import annotations

from .models import (
    ACCEPTED,
    FORMAT_INVALID,
    FORMAT_VALID,
    I18N,
    LAYOUT,
    NO_EXPECT,
    SECURITY,
    TYPE_SPECIFIC,
    Suggestion,
)


_UNBROKEN_WORD = "Pneumonoultramicroscopicsilicovolcanoconiosis" * 3

_LONG_TEXT = ("The quick brown fox jumps over the lazy dog. " * 112).rstrip()

_STACKED_MARKS = "\u0301\u0316\u0327\u0336\u0350\u0363\u0489"


_LAYOUT: tuple[Suggestion, ...] = (
    Suggestion(LAYOUT, _UNBROKEN_WORD, f"long unbroken word ({len(_UNBROKEN_WORD)} characters)"),
    Suggestion(
        LAYOUT,
        "María Guadalupe del Carmen Fernández-Rodríguez de la Santísima Trinidad",
        "long multi-part name",
    ),
    Suggestion(LAYOUT, "Hubert Blaine Wolfeschlegelsteinhausenbergerdorff Sr.", "long surname"),
    Suggestion(LAYOUT, "zero\u200bwidth\u200cjoin\u200dand\ufeffmarks", "zero-width characters inside text"),
    Suggestion(LAYOUT, "\u200b\u200b\u200b", "only zero-width characters"),
    Suggestion(LAYOUT, "".join(c + _STACKED_MARKS for c in "Zalgo"), "stacked combining marks"),
    Suggestion(LAYOUT, _LONG_TEXT, f"long text ({len(_LONG_TEXT):,} characters)"),
)


_TOKEN = "{fzm}"

_SCRIPT_TAG = Suggestion(
    SECURITY, f"<script data-fzm=\"{_TOKEN}\">__fzm('{_TOKEN}')</script>", "script tag"
)
_IMG_ONERROR = Suggestion(
    SECURITY,
    f"<img src=x data-fzm=\"{_TOKEN}\" onerror=\"__fzm('{_TOKEN}')\">",
    "image onerror",
)
_ATTRIBUTE_BREAKOUT = Suggestion(
    SECURITY,
    f"\" autofocus onfocus=\"__fzm('{_TOKEN}')\" data-fzm=\"{_TOKEN}",
    "attribute breakout",
)
_JAVASCRIPT_URL = Suggestion(SECURITY, f"javascript:__fzm('{_TOKEN}')", "javascript: URL")
_SQL_STYLE = Suggestion(SECURITY, "' OR '1'='1 --", "SQL-style payload")
_SQL_QUOTE = Suggestion(SECURITY, f"{_TOKEN}'\"", "SQL quote break")


RETIRED_SECURITY_VALUES: frozenset[str] = frozenset({
    "<script>alert(1)</script>",
    "javascript:alert(1)",
    "data:text/html,<script>alert(1)</script>",
})


_GENERIC_TEXT: tuple[Suggestion, ...] = (
    _SCRIPT_TAG,
    _IMG_ONERROR,
    _ATTRIBUTE_BREAKOUT,
    _JAVASCRIPT_URL,
    _SQL_STYLE,
    _SQL_QUOTE,
    Suggestion(I18N, "naïve café", "accented Latin"),
    Suggestion(I18N, "日本語テスト", "CJK characters"),
    Suggestion(I18N, "مرحبا بالعالم", "RTL Arabic"),
    Suggestion(I18N, "🚀🎉🔥", "emoji"),
)


_TEXT: tuple[Suggestion, ...] = _GENERIC_TEXT + (
    Suggestion(FORMAT_VALID, "Quick brown fox", "ordinary text"),
) + _LAYOUT


_EMAIL: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "user@example.com", "ordinary email"),
    Suggestion(FORMAT_INVALID, "not-an-email", "missing @"),
    Suggestion(FORMAT_INVALID, "user@", "missing domain"),
    Suggestion(FORMAT_INVALID, "user@@example.com", "double @"),
    Suggestion(FORMAT_INVALID, "user @example.com", "internal whitespace"),
    Suggestion(TYPE_SPECIFIC, "user+tag@example.com", "plus-addressed", expect=ACCEPTED),
    Suggestion(TYPE_SPECIFIC, "user@例え.テスト", "internationalized domain", expect=ACCEPTED),
    Suggestion(SECURITY, '"<script>"@example.com', "script in local part"),
    Suggestion(I18N, "日本語@example.com", "non-ASCII local part"),
)


_NUMBER: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "42", "ordinary integer"),
    Suggestion(FORMAT_INVALID, "abc", "letters in numeric field"),
    Suggestion(FORMAT_INVALID, "1.5e3", "scientific notation", expect=NO_EXPECT),
    Suggestion(FORMAT_INVALID, "--1", "double sign"),
    Suggestion(TYPE_SPECIFIC, "007", "leading zeros"),
    Suggestion(TYPE_SPECIFIC, "-0", "negative zero"),
)


_TEL: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "+15555550123", "E.164"),
    Suggestion(FORMAT_VALID, "(555) 555-0123", "US formatted"),
    Suggestion(FORMAT_INVALID, "not-a-phone", "letters"),
    Suggestion(FORMAT_INVALID, "555 555 0123 ext 99", "trailing extension text", expect=NO_EXPECT),
    Suggestion(TYPE_SPECIFIC, "+44 20 7946 0958", "UK international", expect=ACCEPTED),
    Suggestion(TYPE_SPECIFIC, "+81-3-1234-5678", "JP international", expect=ACCEPTED),
) + tuple(s for s in _GENERIC_TEXT if s.category == SECURITY)


_URL: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "https://example.com", "ordinary https"),
    Suggestion(FORMAT_VALID, "http://example.com/path?q=1", "with path and query"),
    Suggestion(FORMAT_INVALID, "example.com", "missing scheme"),
    Suggestion(FORMAT_INVALID, "https://", "scheme only"),
    Suggestion(FORMAT_INVALID, "https://exa mple.com", "internal whitespace"),
    Suggestion(TYPE_SPECIFIC, "https://例え.テスト/パス", "internationalized host", expect=ACCEPTED),
    Suggestion(TYPE_SPECIFIC, "https://user:pass@example.com", "userinfo in authority"),
    _JAVASCRIPT_URL,
    Suggestion(SECURITY, f"data:text/html,<script>__fzm('{_TOKEN}')</script>", "data: URL with script"),
    Suggestion(SECURITY, "file:///etc/passwd", "file: URL"),
)


_PASSWORD: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "Hunter2!Hunter2", "ordinary strong password"),
    Suggestion(FORMAT_INVALID, "password", "common weak password", expect=NO_EXPECT),
    Suggestion(FORMAT_INVALID, "12345678", "all-digits weak", expect=NO_EXPECT),
    Suggestion(TYPE_SPECIFIC, " leading space", "leading whitespace"),
    Suggestion(TYPE_SPECIFIC, "trailing space ", "trailing whitespace"),
    Suggestion(TYPE_SPECIFIC, "a" * 200, "very long password"),
    _SQL_STYLE,
    _SQL_QUOTE,
    _SCRIPT_TAG,
    Suggestion(I18N, "пароль🔑", "non-ASCII password"),
)


_DATE: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "2025-06-15", "ordinary date"),
    Suggestion(FORMAT_INVALID, "2025-02-30", "impossible day"),
    Suggestion(FORMAT_INVALID, "2025-13-01", "month 13"),
    Suggestion(FORMAT_INVALID, "not-a-date", "letters"),
    Suggestion(FORMAT_INVALID, "06/15/2025", "US slash format"),
    Suggestion(TYPE_SPECIFIC, "2024-02-29", "leap day"),
    Suggestion(TYPE_SPECIFIC, "0001-01-01", "year 1"),
    Suggestion(TYPE_SPECIFIC, "9999-12-31", "far future"),
)


_TIME: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "09:30", "ordinary time"),
    Suggestion(FORMAT_INVALID, "25:00", "hour over 23"),
    Suggestion(FORMAT_INVALID, "12:60", "minute 60"),
    Suggestion(FORMAT_INVALID, "9-30", "wrong separator"),
    Suggestion(TYPE_SPECIFIC, "00:00", "midnight"),
    Suggestion(TYPE_SPECIFIC, "23:59:59", "with seconds"),
    Suggestion(TYPE_SPECIFIC, "12:00:00.500", "with milliseconds"),
)


_DATETIME_LOCAL: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "2025-06-15T09:30", "ordinary datetime"),
    Suggestion(FORMAT_INVALID, "2025-06-15 09:30", "space instead of T"),
    Suggestion(FORMAT_INVALID, "2025-02-30T09:30", "impossible day"),
    Suggestion(FORMAT_INVALID, "2025-06-15T25:00", "hour over 23"),
    Suggestion(TYPE_SPECIFIC, "2025-06-15T09:30:00", "with seconds"),
    Suggestion(TYPE_SPECIFIC, "2024-02-29T00:00", "leap day midnight"),
)


_MONTH: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "2025-06", "ordinary month"),
    Suggestion(FORMAT_INVALID, "2025-13", "month 13"),
    Suggestion(FORMAT_INVALID, "2025-00", "month 0"),
    Suggestion(FORMAT_INVALID, "2025/06", "wrong separator"),
    Suggestion(TYPE_SPECIFIC, "0001-01", "year 1"),
    Suggestion(TYPE_SPECIFIC, "9999-12", "far future"),
)


_WEEK: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "2025-W24", "ordinary week"),
    Suggestion(FORMAT_INVALID, "2025-W54", "week 54"),
    Suggestion(FORMAT_INVALID, "2025-W00", "week 0"),
    Suggestion(FORMAT_INVALID, "2025-24", "missing W marker"),
    Suggestion(TYPE_SPECIFIC, "2020-W53", "53-week year"),
)


_COLOR: tuple[Suggestion, ...] = (
    Suggestion(FORMAT_VALID, "#ff0000", "red"),
    Suggestion(FORMAT_VALID, "#000000", "black"),
    Suggestion(FORMAT_INVALID, "red", "color name"),
    Suggestion(FORMAT_INVALID, "rgb(255,0,0)", "rgb() notation"),
    Suggestion(FORMAT_INVALID, "#f00", "3-digit hex"),
    Suggestion(FORMAT_INVALID, "not-a-color", "garbage"),
    Suggestion(TYPE_SPECIFIC, "#FFFFFF", "uppercase hex"),
)


TYPE_TABLES: dict[str, tuple[Suggestion, ...]] = {
    "text": _TEXT,
    "search": _TEXT,
    "url": _URL,
    "email": _EMAIL,
    "password": _PASSWORD,
    "number": _NUMBER,
    "range": _NUMBER,
    "tel": _TEL,
    "date": _DATE,
    "time": _TIME,
    "datetime-local": _DATETIME_LOCAL,
    "month": _MONTH,
    "week": _WEEK,
    "color": _COLOR,
}


TEXTAREA_TABLE: tuple[Suggestion, ...] = _TEXT + (
    Suggestion(I18N, "line one\nline two\nline three", "embedded newlines"),
)
