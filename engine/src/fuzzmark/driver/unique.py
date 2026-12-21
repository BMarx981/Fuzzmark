"""The per-run mark on a `unique` fill (item 19).

A site that refuses a submission it has already seen (WordPress turns down a
comment whose text it has) judges a variant on its duplicate, not its value.
A fill step marked `unique` gets a mark appended on every run: zero-width
code points spelling a short random token, so the site sees text it has not
seen while a screenshot of the text looks the same. Saved tests, results,
and reports never hold the mark; only the browser does.
"""

from __future__ import annotations

import re
import secrets

MARK_CHARS = ("​", "‌", "‍", "⁠")
"""Zero-width space, non-joiner, joiner, and word joiner: one base-4 digit each."""

MARK_LENGTH = 12
"""Digits in a mark: 4**12, about 16.7 million marks, so two runs share one rarely."""


def new_mark() -> str:
    """A fresh mark for one run."""
    return "".join(secrets.choice(MARK_CHARS) for _ in range(MARK_LENGTH))


def with_mark(value: str, mark: str, max_length: int | None = None) -> str:
    """`value` with `mark` at its end, cut short first when the field's
    `max_length` would otherwise cut the mark off. An empty value stays
    empty, so a field left blank on purpose is still blank.

    `max_length` counts UTF-16 code units, as a browser's `maxlength` does;
    each mark character is one.
    """
    if not value:
        return value
    if max_length is not None and max_length >= 0:
        room = max_length - len(mark)
        if room <= 0:
            return value
        if _utf16_len(value) > room:
            value = _cut_utf16(value, room)
    return value + mark


def has_mark(value: str) -> bool:
    """Whether `value` ends in a whole mark."""
    tail = value[-MARK_LENGTH:]
    return len(tail) == MARK_LENGTH and all(c in MARK_CHARS for c in tail)


_MARKS = re.compile("(?:[" + "".join(MARK_CHARS) + "]{" + str(MARK_LENGTH) + "})+")


def strip_marks(text: str) -> str:
    """`text` without any whole mark, for page text a site echoed back.

    Shorter runs of the same characters, such as the zero-width layout
    payloads, are left alone.
    """
    return _MARKS.sub("", text)


def _utf16_len(text: str) -> int:
    return len(text.encode("utf-16-le")) // 2


def _cut_utf16(text: str, units: int) -> str:
    out = []
    used = 0
    for ch in text:
        size = 2 if ord(ch) > 0xFFFF else 1
        if used + size > units:
            break
        out.append(ch)
        used += size
    return "".join(out)
