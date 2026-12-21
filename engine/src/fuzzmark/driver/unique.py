"""The per-run mark on a `unique` fill (item 19).

A site that refuses a submission it has already seen (WordPress turns down a
comment whose text it has) judges a variant on its duplicate, not its value.
A fill step marked `unique` gets a mark appended on every run: ` fz-` and 8
random digits, so the site sees text it has not seen.

The mark is visible. An invisible one (zero-width characters) was tried
first, but MySQL's and MariaDB's Unicode collations give those characters no
weight, so WordPress's duplicate check still matched; every character those
collations count is drawn with a width. Instead the runner masks the mark
wherever a capture shows it (`MARK_BOXES_JS`), padded so the box covers
another run's digits too, and captures stay comparable. Saved tests,
results, and reports never hold the mark: only the browser does, and page
text echoed back into evidence has it removed (`strip_marks`).
"""

from __future__ import annotations

import re
import secrets

MARK_PREFIX = " fz-"
MARK_DIGITS = 8
"""10**8 marks, so two runs share one rarely."""

MARK_LENGTH = len(MARK_PREFIX) + MARK_DIGITS

_MARKS = re.compile(r" ?fz-\d{" + str(MARK_DIGITS) + r"}(?!\d)")


def new_mark() -> str:
    """A fresh mark for one run."""
    return MARK_PREFIX + "".join(secrets.choice("0123456789") for _ in range(MARK_DIGITS))


def with_mark(value: str, mark: str, max_length: int | None = None) -> str:
    """`value` with `mark` at its end, cut short first when the field's
    `max_length` would otherwise cut the mark off. An empty value stays
    empty, so a field left blank on purpose is still blank.

    `max_length` counts UTF-16 code units, as a browser's `maxlength` does.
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
    match = _MARKS.search(value)
    return match is not None and match.end() == len(value)


def strip_marks(text: str) -> str:
    """`text` without any mark, for page text a site echoed back."""
    return _MARKS.sub("", text)


MARK_BOXES_JS = r"""([mark, fullPage]) => {
  const token = mark.trim();
  const dx = fullPage ? window.scrollX : 0;
  const dy = fullPage ? window.scrollY : 0;
  const boxes = [];
  const add = (r) => {
    if (r.width <= 0 || r.height <= 0) return;
    const pad = Math.max(4, r.width * 0.25);
    boxes.push({x: r.left + dx - 2, y: r.top + dy - 1, width: r.width + pad + 2, height: r.height + 2});
  };
  const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    let at = node.data.indexOf(token);
    while (at >= 0) {
      const range = document.createRange();
      range.setStart(node, at);
      range.setEnd(node, at + token.length);
      for (const r of range.getClientRects()) add(r);
      at = node.data.indexOf(token, at + token.length);
    }
  }
  for (const el of document.querySelectorAll('input, textarea')) {
    if (typeof el.value === 'string' && el.value.includes(token)) add(el.getBoundingClientRect());
  }
  return boxes;
}"""
"""The boxes a capture should mask: each place the page shows `mark` as
text, and each field whose value holds it, in the screenshot's pixels."""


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
