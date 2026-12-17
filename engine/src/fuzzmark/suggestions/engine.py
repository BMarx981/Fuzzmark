"""Generate fuzzing suggestions for a field from rule tables + validation metadata."""

from __future__ import annotations

from typing import Iterable, Mapping, Optional

from ..extractor import Field
from .models import (
    ACCEPTED,
    BOUNDARY,
    CHOICE,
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

_NOT_AN_OPTION = "__not_a_real_option__"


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
    """Each option, the placeholder, and a value the list does not offer.

    The placeholder is the select's empty value, so a select gets no blank or
    whitespace rows: a browser can only choose an option the list has.

    The last expects `rejected` but needs `novalidate`: without it, the
    runner stops the variant, since a browser can only choose an option the
    list has.
    """
    out: list[Suggestion] = []
    for opt in field.options:
        if opt.value == "":
            out.append(
                Suggestion(EMPTY, "", f"placeholder option ({opt.label!r})", interact=("value", ""))
            )
        else:
            out.append(
                Suggestion(FORMAT_VALID, opt.value, f"option {opt.label!r}", interact=("value", opt.value))
            )
    out.append(
        Suggestion(
            FORMAT_INVALID,
            _NOT_AN_OPTION,
            "value not in options",
            expect=REJECTED,
            interact=("value", _NOT_AN_OPTION),
            needs_novalidate=True,
        )
    )
    return out


def _checkbox_suggestions(field: Field) -> list[Suggestion]:
    """Checked and unchecked; unchecked expects `rejected` on a required box."""
    return [
        Suggestion(CHOICE, "check", "checked", expect=NO_EXPECT, interact=("action", "check")),
        Suggestion(
            CHOICE,
            "uncheck",
            "unchecked",
            expect=REJECTED if field.validation.required else NO_EXPECT,
            interact=("action", "uncheck"),
        ),
    ]


def _radio_suggestions(field: Field, page_fields: Iterable[Field]) -> list[Suggestion]:
    """Every other radio in the field's group, then none chosen.

    The group is the radios on the page sharing the field's `name`. Each is a
    choice a real user can make, so it expects `accepted`; none chosen
    expects `rejected` when any radio in the group is required. The field's
    own radio is left out: choosing it is what the flow already does.
    """
    group = [
        f for f in page_fields
        if f.kind == "input" and f.type == "radio" and field.name and f.name == field.name
    ]
    out = [
        Suggestion(
            CHOICE,
            other.selector,
            f"option {(other.label or other.id or other.selector)!r} chosen",
            expect=ACCEPTED,
            interact=("select", other.selector),
        )
        for other in group
        if other.selector != field.selector
    ]
    required = field.validation.required or any(f.validation.required for f in group)
    out.append(
        Suggestion(
            CHOICE, "skip", "none chosen",
            expect=REJECTED if required else NO_EXPECT,
            interact=("select", "skip"),
        )
    )
    return out


def suggest(
    field: Field,
    tables: Optional[Mapping[str, tuple[Suggestion, ...]]] = None,
    page_fields: Iterable[Field] = (),
) -> list[Suggestion]:
    """Return ordered, deduplicated suggestions for a single field.

    Each suggestion's `expect` is resolved for this field: the row's own
    expectation, else its category's default (see `_resolve_expect`).

    Checkboxes (ARIA switches included) and radios get `choice`
    suggestions, which a variant applies with an interact override; a
    radio's come from its group among `page_fields`, the fields extracted
    from the same page. File inputs get none.

    The function is pure: same field in, same suggestions out, no I/O. Pass
    `tables` to override the built-in `TYPE_TABLES` map (e.g. with the result
    of `suggestions.custom.merge_tables`).
    """
    type_tables = tables if tables is not None else TYPE_TABLES
    if field.kind == "input" and field.type == "file":
        return []
    if field.kind == "input" and field.type == "checkbox":
        return [_resolve_expect(s, field).with_field(field.selector) for s in _checkbox_suggestions(field)]
    if field.kind == "input" and field.type == "radio":
        return [
            _resolve_expect(s, field).with_field(field.selector)
            for s in _radio_suggestions(field, page_fields)
        ]
    suggestions: list[Suggestion] = []
    if field.kind != "select":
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
    """Generate suggestions for every field, keyed by selector. `fields` come
    from one page, so each radio's group is found among them."""
    return {f.selector: suggest(f, tables=tables, page_fields=fields) for f in fields}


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
