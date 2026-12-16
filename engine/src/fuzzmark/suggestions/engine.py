"""Generate fuzzing suggestions for a field from rule tables + validation metadata."""

from __future__ import annotations

from typing import Mapping, Optional

from ..extractor import Field
from .models import (
    ACCEPTED,
    BOUNDARY,
    EMPTY,
    FORMAT_INVALID,
    FORMAT_VALID,
    LAYOUT,
    NO_EXPECT,
    REJECTED,
    SECURITY,
    Suggestion,
)
from .tables import RETIRED_SECURITY_VALUES, TEXTAREA_TABLE, TYPE_TABLES


_TYPED_INPUTS = frozenset(
    {
        "email",
        "url",
        "tel",
        "number",
        "range",
        "date",
        "time",
        "datetime-local",
        "month",
        "week",
        "color",
    }
)


def _is_typed(field: Field) -> bool:
    """True when the field's type defines what a valid value looks like.

    Free-text fields (text, search, textarea, password) do not: a plain text
    input may hold a name or a ZIP code, so no value is certain to be valid.
    """
    if field.kind == "select":
        return True
    return field.kind != "textarea" and field.type in _TYPED_INPUTS


def _category_default(s: Suggestion, field: Field) -> str | None:
    if s.category == EMPTY:
        return REJECTED if field.validation.required else None
    if s.category == FORMAT_INVALID:
        return REJECTED
    if s.category == FORMAT_VALID:
        return ACCEPTED if _is_typed(field) else None
    return None


def _resolve_expect(s: Suggestion, field: Field) -> Suggestion:
    """Set the suggestion's final expectation for this field.

    A row's own `expect` wins over its category default; `NO_EXPECT` clears
    it. A field with a `pattern` gets no `accepted` expectations, since no
    table value is written against the site's pattern.
    """
    if s.expect == NO_EXPECT:
        return s.with_expect(None)
    expect = s.expect if s.expect is not None else _category_default(s, field)
    if expect == ACCEPTED and field.validation.pattern:
        expect = None
    return s.with_expect(expect)


_STRIPS_WHITESPACE = ("email", "url")

_TOGGLED = frozenset({"checkbox", "radio", "file"})


def _empty_required(field: Field) -> list[Suggestion]:
    """Blank and whitespace-only rows for a required field.

    Browsers strip the whitespace from an email or URL field's value, so a
    whitespace-only row there would send a blank, the same as the blank row.
    """
    if not field.validation.required:
        return []
    out = [Suggestion(EMPTY, "", "blank")]
    if field.type not in _STRIPS_WHITESPACE:
        out.append(Suggestion(EMPTY, "   ", "whitespace only"))
    return out


def _length_boundaries(field: Field) -> list[Suggestion]:
    """Boundary suggestions driven by minlength/maxlength.

    Values outside the limits are expected rejected. A run of `a` at a limit
    is expected accepted only on a free-text field; on a typed field it is
    not a valid value at any length. An empty value is outside `minlength`
    only when the field is required, since `minlength` skips empty values.
    """
    v = field.validation
    at_limit = NO_EXPECT if _is_typed(field) else ACCEPTED
    out: list[Suggestion] = []
    if v.minlength is not None and v.minlength > 0:
        under = "a" * (v.minlength - 1)
        under_expect = REJECTED if under or v.required else NO_EXPECT
        out.append(Suggestion(BOUNDARY, under, f"one under minlength ({v.minlength - 1})", expect=under_expect))
        out.append(Suggestion(BOUNDARY, "a" * v.minlength, f"exactly minlength ({v.minlength})", expect=at_limit))
    if v.maxlength is not None and v.maxlength > 0:
        out.append(Suggestion(BOUNDARY, "a" * v.maxlength, f"exactly maxlength ({v.maxlength})", expect=at_limit))
        out.append(Suggestion(BOUNDARY, "a" * (v.maxlength + 1), f"one over maxlength ({v.maxlength + 1})", expect=REJECTED))
    return out


def _numeric_boundaries(field: Field) -> list[Suggestion]:
    """Boundary suggestions driven by min/max on a numeric field.

    A range input clamps values outside its limits, so only `number` fields
    expect the out-of-range rows to be rejected.
    """
    v = field.validation
    outside = NO_EXPECT if field.type == "range" else REJECTED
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
        out.append(Suggestion(BOUNDARY, str(lo - 1), f"one under min ({lo - 1})", expect=outside))
        out.append(Suggestion(BOUNDARY, str(lo), f"exactly min ({lo})", expect=ACCEPTED))
    if hi is not None:
        out.append(Suggestion(BOUNDARY, str(hi), f"exactly max ({hi})", expect=ACCEPTED))
        out.append(Suggestion(BOUNDARY, str(hi + 1), f"one over max ({hi + 1})", expect=outside))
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
    out.append(
        Suggestion(FORMAT_INVALID, "__not_a_real_option__", "value not in options", expect=NO_EXPECT)
    )
    return out


def suggest(
    field: Field,
    tables: Optional[Mapping[str, tuple[Suggestion, ...]]] = None,
) -> list[Suggestion]:
    """Return ordered, deduplicated suggestions for a single field.

    Each suggestion's `expect` is resolved for this field: the row's own
    expectation, else its category's default (see `_resolve_expect`).

    Checkboxes, radios (ARIA switches included), and file inputs get none:
    they take a check, uncheck, or file, never a typed value.

    The function is pure: same field in, same suggestions out, no I/O. Pass
    `tables` to override the built-in `TYPE_TABLES` map (e.g. with the result
    of `suggestions.custom.merge_tables`).
    """
    type_tables = tables if tables is not None else TYPE_TABLES
    if field.kind == "input" and field.type in _TOGGLED:
        return []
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
        deduped.append(_resolve_expect(s, field).with_field(field.selector))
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
    `fill` step keeps only its value, not the category it came from. Retired
    built-in values are included, so tests saved with them stay guarded.
    """
    rows: list[Suggestion] = list(TEXTAREA_TABLE)
    for table in TYPE_TABLES.values():
        rows.extend(table)
    for table in (tables or {}).values():
        rows.extend(table)
    return RETIRED_SECURITY_VALUES | frozenset(s.value for s in rows if s.category == SECURITY)


def security_labels(
    tables: Optional[Mapping[str, tuple[Suggestion, ...]]] = None,
) -> dict[str, str]:
    """Each security-category value in the built-in tables and `tables`, with its label.

    A value in several tables keeps its first label. Retired values have none.
    """
    rows: list[Suggestion] = list(TEXTAREA_TABLE)
    for table in TYPE_TABLES.values():
        rows.extend(table)
    for table in (tables or {}).values():
        rows.extend(table)
    out: dict[str, str] = {}
    for s in rows:
        if s.category == SECURITY:
            out.setdefault(s.value, s.label)
    return out
