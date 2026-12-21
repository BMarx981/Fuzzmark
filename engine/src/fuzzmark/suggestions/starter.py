"""A starter test for one form on a page: a draft, never saved or run.

`starter_test` takes the page's extracted fields and buttons. A page whose
fields belong to more than one form answers with the forms (`forms`) to
choose from; pass `form` (a form's selector, or None for the fields in no
form) to choose one.

The draft's flow visits the page, gives each field a control value, clicks
the form's submit button, and captures the page after it:

- A field the browser types into gets its first `format-valid` suggestion
  that expects `accepted`, else a plain value for its type, guessed from its
  label for a plain text field ("Your name" gets `Ada Lovelace`), and kept
  within its length and number bounds.
- A select chooses its first option with a value; a required checkbox is
  checked; a radio group chooses its first radio. A checkbox that is not
  required is left as it is, and so is a file input.

Every suggestion with an expectation becomes a variant of the field it is
for, except one that changes nothing (the control's own value) and one that
needs `novalidate`, which the draft leaves off. Past `MAX_VARIANTS`, fields
take turns, so each keeps some; `left_out` counts what was left off.

No success signal is guessed: the outcome rules and the project's success
selector and text decide, as they do for any test.
"""

from __future__ import annotations

import re
from typing import Iterable, Mapping, Optional
from urllib.parse import urlsplit

from ..extractor.models import CTA, Field
from .engine import suggest_all
from .models import ACCEPTED, FORMAT_VALID, Suggestion

MAX_VARIANTS = 100

_NOT_TYPED = frozenset({"checkbox", "radio", "file", "submit", "button", "reset", "image", "hidden"})

_PLAIN = {
    "text": "Fuzzmark test",
    "search": "Fuzzmark",
    "textarea": "Testing this form with Fuzzmark.",
    "password": "Fuzzmark-Test-2026!",
    "email": "user@example.com",
    "url": "https://example.com",
    "tel": "+15555550123",
    "date": "2025-06-15",
    "time": "09:30",
    "datetime-local": "2025-06-15T09:30",
    "month": "2025-06",
    "week": "2025-W24",
    "color": "#336699",
}

_TEXT_HINTS = (
    (re.compile(r"e ?mail"), "user@example.com"),
    (re.compile(r"user ?name|login"), "ada_lovelace"),
    (re.compile(r"first ?name|given ?name|forename"), "Ada"),
    (re.compile(r"last ?name|surname|family ?name"), "Lovelace"),
    (re.compile(r"phone|mobile|\btel\b"), "+15555550123"),
    (re.compile(r"zip|postal|post ?code"), "94103"),
    (re.compile(r"\bcity\b|\btown\b"), "London"),
    (re.compile(r"company|organi[sz]ation|business"), "Example Ltd"),
    (re.compile(r"website|\burl\b|homepage"), "https://example.com"),
    (re.compile(r"subject|title"), "Hello"),
    (re.compile(r"address|street"), "1 Main Street"),
    (re.compile(r"name"), "Ada Lovelace"),
)

_ASK = object()


class StarterError(ValueError):
    """The page has no form a starter test can be made for."""


def forms_on_page(fields: Iterable[Field], ctas: Iterable[CTA]) -> list[dict]:
    """Each form with a field a starter test sets, in page order: its selector
    (None for fields in no form), its fields' names, and its submit button's label."""
    out = []
    ctas = list(ctas)
    for key, members in _groups(fields).items():
        usable = [f for f in members if _usable(f)]
        if not usable:
            continue
        submit = _submit_for(key, ctas)
        out.append(
            {
                "form": key,
                "fields": [_display_name(f) for f in usable],
                "field_count": len(usable),
                "submit": submit.label if submit is not None else None,
            }
        )
    return out


def starter_test(
    page_url: str,
    fields: Iterable[Field],
    ctas: Iterable[CTA],
    *,
    tables: Optional[Mapping[str, tuple[Suggestion, ...]]] = None,
    form: object = _ASK,
) -> dict:
    """A draft test for one form on the page, or `{"forms": [...]}` to choose from."""
    fields = list(fields)
    ctas = list(ctas)
    forms = forms_on_page(fields, ctas)
    if not forms:
        raise StarterError("no form on this page has a field a test can fill or choose")
    keys = [f["form"] for f in forms]
    if form is _ASK:
        if len(forms) > 1:
            return {"forms": forms}
        form = keys[0]
    elif form not in keys:
        raise StarterError(f"no form {form!r} on this page; its forms are {keys}")

    members = [f for f in _groups(fields)[form] if _usable(f)]
    suggestions = suggest_all(members, tables=tables)
    flow: list[dict] = [{"kind": "visit", "url": page_url}]
    rows: list[dict] = []
    per_field: list[tuple[Field, list[tuple[str, str, dict, str]]]] = []
    needs_novalidate = 0
    radio_groups: set[str] = set()

    for f in members:
        sugg = suggestions.get(f.selector, [])
        variants: list[tuple[str, str, dict, str]] = []
        with_expect = [s for s in sugg if s.expect is not None]
        needs_novalidate += sum(1 for s in with_expect if s.needs_novalidate)
        with_expect = [s for s in with_expect if not s.needs_novalidate]
        if f.kind == "select":
            option = next((o for o in f.options if o.value != ""), None)
            if option is None:
                continue
            flow.append({"kind": "interact", "selector": f.selector, "action": "select_option", "value": option.value})
            control = option.label or option.value
            for s in with_expect:
                key, value = s.interact or ("value", s.value)
                if key == "value" and value != option.value:
                    variants.append(("interact", f.selector, {"value": value, "expect": s.expect}, s.label))
        elif _is_checkbox(f):
            if not f.validation.required:
                continue
            flow.append({"kind": "interact", "selector": f.selector, "action": "check"})
            control = "checked"
            for s in with_expect:
                key, value = s.interact or ("action", s.value)
                if key == "action" and value != "check":
                    variants.append(("interact", f.selector, {"action": value, "expect": s.expect}, s.label))
        elif _is_radio(f):
            group = f.name or f.selector
            if group in radio_groups:
                continue
            radio_groups.add(group)
            flow.append({"kind": "interact", "selector": f.selector, "action": "check"})
            control = _display_name(f)
            for s in with_expect:
                key, value = s.interact or ("select", s.value)
                if key == "select" and value != f.selector:
                    variants.append(("interact", f.selector, {"select": value, "expect": s.expect}, s.label))
        else:
            value = control_value(f, sugg)
            fill = {"kind": "fill", "selector": f.selector, "value": value}
            if f.kind == "textarea":
                fill["unique"] = True
            flow.append(fill)
            control = value
            for s in with_expect:
                if s.value != value:
                    variants.append(("fill", f.selector, {"value": s.value, "expect": s.expect}, s.label))
        rows.append({"selector": f.selector, "label": _display_name(f), "control": control})
        per_field.append((f, variants))

    submit = _submit_for(form, ctas)
    if submit is not None:
        flow.append({"kind": "interact", "selector": submit.selector, "action": "click"})
    name = f"{_page_slug(page_url)}-form"
    capture = f"{name}-after-submit"
    flow.append({"kind": "capture", "name": capture})

    picked, over_cap = _take_turns(per_field, MAX_VARIANTS)
    variants_json = _variant_json(picked)
    counts: dict[str, int] = {}
    for f, _v in picked:
        counts[f.selector] = counts.get(f.selector, 0) + 1
    for row in rows:
        row["variants"] = counts.get(row["selector"], 0)

    test: dict = {"name": name, "flow": flow}
    if variants_json:
        test["variants"] = variants_json
    out: dict = {
        "form": form,
        "name": name,
        "capture": capture,
        "test": test,
        "submit": {"selector": submit.selector, "label": submit.label} if submit is not None else None,
        "submits": 1 + len(variants_json),
        "fields": rows,
    }
    left_out = {k: v for k, v in (("needs_novalidate", needs_novalidate), ("over_cap", over_cap)) if v}
    if left_out:
        out["left_out"] = left_out
    if submit is None:
        out["note"] = "No button on the page submits this form: pick the one that sends it."
    return out


def control_value(field: Field, suggestions: Iterable[Suggestion]) -> str:
    """The value a field is given in the control run."""
    kind = "textarea" if field.kind == "textarea" else (field.type or "text")
    candidates = [s.value for s in suggestions if s.category == FORMAT_VALID and s.expect == ACCEPTED]
    if kind in ("number", "range"):
        value = next((c for c in candidates if _in_bounds(c, field)), None) or _number_in_bounds(field)
    else:
        value = next(iter(candidates), None)
        if value is None and kind == "text":
            value = _text_hint(field)
        if value is None:
            value = _PLAIN.get(kind, _PLAIN["text"])
    return _fit_length(value, field)


def _groups(fields: Iterable[Field]) -> dict[Optional[str], list[Field]]:
    groups: dict[Optional[str], list[Field]] = {}
    for f in fields:
        groups.setdefault(f.form, []).append(f)
    return groups


def _usable(f: Field) -> bool:
    if f.kind == "select":
        return any(o.value != "" for o in f.options)
    if _is_checkbox(f):
        return f.validation.required
    if _is_radio(f):
        return True
    return f.kind == "textarea" or (f.kind == "input" and (f.type or "text") not in _NOT_TYPED)


def _is_checkbox(f: Field) -> bool:
    return f.kind == "input" and f.type == "checkbox"


def _is_radio(f: Field) -> bool:
    return f.kind == "input" and f.type == "radio"


def _submit_for(form: Optional[str], ctas: list[CTA]) -> Optional[CTA]:
    if form is None:
        return None
    return next((c for c in ctas if c.kind == "button" and c.form == form and not c.disabled), None)


def _display_name(f: Field) -> str:
    return f.label or f.name or f.id or f.selector


def _variant_name(f: Field) -> str:
    return f.name or f.label or f.selector


def _take_turns(per_field, cap: int) -> tuple[list[tuple[Field, tuple]], int]:
    """Up to `cap` variants, taking one from each field in turn; then back in field order."""
    total = sum(len(v) for _f, v in per_field)
    chosen: set[tuple[int, int]] = set()
    depth = 0
    while len(chosen) < min(cap, total):
        for i, (_f, variants) in enumerate(per_field):
            if depth < len(variants) and len(chosen) < cap:
                chosen.add((i, depth))
        depth += 1
    picked = [
        (f, variants[j])
        for i, (f, variants) in enumerate(per_field)
        for j in range(len(variants))
        if (i, j) in chosen
    ]
    return picked, total - len(picked)


def _variant_json(picked) -> list[dict]:
    taken = {"default"}
    out = []
    for f, (kind, selector, override, label) in picked:
        base = _id_slug(f"{_variant_name(f)}-{label}")
        vid = base
        n = 2
        while vid.lower() in taken:
            vid = f"{base}-{n}"
            n += 1
        taken.add(vid.lower())
        out.append({"id": vid, kind: {selector: {k: v for k, v in override.items() if v is not None}}})
    return out


def _id_slug(raw: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", raw.lower()).strip("-")
    return slug or "variant"


def _text_hint(f: Field) -> Optional[str]:
    words = " ".join(x for x in (f.label, f.name, f.id) if x).lower().replace("_", " ").replace("-", " ")
    return next((value for pattern, value in _TEXT_HINTS if pattern.search(words)), None)


def _number(raw: Optional[str]) -> Optional[float]:
    try:
        return float(raw) if raw not in (None, "") else None
    except ValueError:
        return None


def _in_bounds(value: str, f: Field) -> bool:
    n = _number(value)
    if n is None:
        return False
    low, high = _number(f.validation.min), _number(f.validation.max)
    if (low is not None and n < low) or (high is not None and n > high):
        return False
    if f.validation.step == "any":
        return True
    steps = (n - (low if low is not None else 0.0)) / (_number(f.validation.step) or 1.0)
    return abs(steps - round(steps)) < 1e-9


def _number_in_bounds(f: Field) -> str:
    for raw in (f.validation.min, f.validation.max):
        if _number(raw) is not None:
            return raw
    return "1"


def _fit_length(value: str, f: Field) -> str:
    v = f.validation
    if v.minlength:
        base = value or "x"
        while len(value) < v.minlength:
            value = f"{value} {base}".strip()
    if v.maxlength is not None:
        value = value[: v.maxlength]
    return value


def _page_slug(url: str) -> str:
    segments = [s for s in urlsplit(url).path.split("/") if s]
    if not segments:
        return "home"
    slug = re.sub(r"[^a-z0-9]+", "-", segments[-1].lower()).strip("-")
    return slug or "page"
