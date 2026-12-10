"""Generate fuzzing suggestions for a field from rule tables + validation metadata."""

from __future__ import annotations

from typing import Mapping, Optional

from ..extractor import Field
from .models import (
    BOUNDARY,
    EMPTY,
    FORMAT_INVALID,
    FORMAT_VALID,
    LAYOUT,
    SECURITY,
    Suggestion,
)
from .tables import TEXTAREA_TABLE, TYPE_TABLES


def _empty_required(field: Field) -> list[Suggestion]:
    if not field.validation.required:
        return []
    return [
        Suggestion(EMPTY, "", "blank"),
        Suggestion(EMPTY, "   ", "whitespace only"),
    ]


def _length_boundaries(field: Field) -> list[Suggestion]:
    """Boundary suggestions driven by minlength/maxlength."""
    v = field.validation
    out: list[Suggestion] = []
    if v.minlength is not None and v.minlength > 0:
        out.append(Suggestion(BOUNDARY, "a" * (v.minlength - 1), f"one under minlength ({v.minlength - 1})"))
        out.append(Suggestion(BOUNDARY, "a" * v.minlength, f"exactly minlength ({v.minlength})"))
    if v.maxlength is not None and v.maxlength > 0:
        out.append(Suggestion(BOUNDARY, "a" * v.maxlength, f"exactly maxlength ({v.maxlength})"))
        out.append(Suggestion(BOUNDARY, "a" * (v.maxlength + 1), f"one over maxlength ({v.maxlength + 1})"))
    return out


def _numeric_boundaries(field: Field) -> list[Suggestion]:
    """Boundary suggestions driven by min/max on a numeric field."""
    v = field.validation
    out: list[Suggestion] = []

    def _as_number(raw: str | None) -> int | float | None:
        if raw is None:
            return None
        try:
            if "." in raw or "e" in raw.lower():
                return float(raw)
            return int(raw)
        except ValueError:
            return None

    lo = _as_number(v.min)
    hi = _as_number(v.max)
    if lo is not None:
        out.append(Suggestion(BOUNDARY, str(lo - 1), f"one under min ({lo - 1})"))
        out.append(Suggestion(BOUNDARY, str(lo), f"exactly min ({lo})"))
    if hi is not None:
        out.append(Suggestion(BOUNDARY, str(hi), f"exactly max ({hi})"))
        out.append(Suggestion(BOUNDARY, str(hi + 1), f"one over max ({hi + 1})"))
    return out


def _fits_maxlength(s: Suggestion, field: Field) -> bool:
    """False for a layout row longer than the field's `maxlength`.

    Length is counted in UTF-16 code units, as the browser counts `maxlength`.
    The field's own boundary rows already probe that length.
    """
    maxlength = field.validation.maxlength
    if s.category != LAYOUT or maxlength is None:
        return True
    return len(s.value.encode("utf-16-le")) // 2 <= maxlength


def _select_suggestions(field: Field) -> list[Suggestion]:
    out: list[Suggestion] = []
    for opt in field.options:
        if opt.value == "":
            out.append(Suggestion(EMPTY, "", f"placeholder option ({opt.label!r})"))
        else:
            out.append(Suggestion(FORMAT_VALID, opt.value, f"option {opt.label!r}"))
    out.append(Suggestion(FORMAT_INVALID, "__not_a_real_option__", "value not in options"))
    return out


def suggest(
    field: Field,
    tables: Optional[Mapping[str, tuple[Suggestion, ...]]] = None,
) -> list[Suggestion]:
    """Return ordered, deduplicated suggestions for a single field.

    The function is pure: same field in, same suggestions out, no I/O. Pass
    `tables` to override the built-in `TYPE_TABLES` map (e.g. with the result
    of `suggestions.custom.merge_tables`).
    """
    type_tables = tables if tables is not None else TYPE_TABLES
    suggestions: list[Suggestion] = []
    suggestions.extend(_empty_required(field))

    if field.kind == "select":
        suggestions.extend(_select_suggestions(field))
    elif field.kind == "textarea":
        suggestions.extend(TEXTAREA_TABLE)
        suggestions.extend(_length_boundaries(field))
    else:
        key = field.type or "text"
        table = type_tables.get(key) or type_tables.get("text", TYPE_TABLES["text"])
        suggestions.extend(table)
        if field.type in ("number", "range"):
            suggestions.extend(_numeric_boundaries(field))
        else:
            suggestions.extend(_length_boundaries(field))

    seen: set[tuple[str, str]] = set()
    deduped: list[Suggestion] = []
    for s in suggestions:
        dedup_key = (s.category, s.value)
        if dedup_key in seen or not _fits_maxlength(s, field):
            continue
        seen.add(dedup_key)
        deduped.append(s.with_field(field.selector))
    return deduped


def suggest_all(
    fields: list[Field],
    tables: Optional[Mapping[str, tuple[Suggestion, ...]]] = None,
) -> dict[str, list[Suggestion]]:
    """Generate suggestions for every field, keyed by selector."""
    return {f.selector: suggest(f, tables=tables) for f in fields}


def security_values(
    tables: Optional[Mapping[str, tuple[Suggestion, ...]]] = None,
) -> frozenset[str]:
    """Every security-category value in the built-in tables, plus those in `tables`.

    The environment guard matches fill values against this set, since a saved
    `fill` step keeps only its value, not the category it came from.
    """
    rows: list[Suggestion] = list(TEXTAREA_TABLE)
    for table in TYPE_TABLES.values():
        rows.extend(table)
    for table in (tables or {}).values():
        rows.extend(table)
    return frozenset(s.value for s in rows if s.category == SECURITY)
