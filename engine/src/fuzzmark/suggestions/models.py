"""Data models for generated fuzzing suggestions."""

from __future__ import annotations

from dataclasses import asdict, dataclass, replace
from typing import Optional


EMPTY = "empty"
BOUNDARY = "boundary"
FORMAT_VALID = "format-valid"
FORMAT_INVALID = "format-invalid"
SECURITY = "security"
I18N = "i18n"
TYPE_SPECIFIC = "type-specific"
LAYOUT = "layout"
CHOICE = "choice"

ACCEPTED = "accepted"
REJECTED = "rejected"

EXPECTATIONS = (ACCEPTED, REJECTED)

NO_EXPECT = "none"

CATEGORIES = (
    EMPTY,
    BOUNDARY,
    FORMAT_VALID,
    FORMAT_INVALID,
    SECURITY,
    I18N,
    TYPE_SPECIFIC,
    LAYOUT,
)


@dataclass(frozen=True)
class Suggestion:
    """A rule-generated candidate value for a field.

    `expect` is what a correct form does with the value: `accepted`,
    `rejected`, or None for no expectation. In a table row, None means "use
    the category's default" and `NO_EXPECT` means "no expectation, whatever
    the category"; `engine.suggest` resolves both, so the suggestions it
    returns carry only `accepted`, `rejected`, or None.

    `interact` is set on a select, checkbox, or radio suggestion: the change
    a variant's interact override makes, as a `(key, value)` pair such as
    `("value", "praise")`, `("action", "uncheck")`, or `("select", "skip")`.
    `needs_novalidate` marks one that only a test with `novalidate` can
    send. Both are left out of `to_dict` when unset, so other suggestions
    keep their shape.

    `CHOICE` is not in `CATEGORIES`: only the engine makes choice
    suggestions, never a custom table.
    """

    category: str
    value: str
    label: str
    field_ref: Optional[str] = None
    expect: Optional[str] = None
    interact: Optional[tuple[str, str]] = None
    needs_novalidate: bool = False

    def to_dict(self) -> dict:
        out = asdict(self)
        if self.interact is None:
            del out["interact"]
        else:
            out["interact"] = {self.interact[0]: self.interact[1]}
        if not self.needs_novalidate:
            del out["needs_novalidate"]
        return out

    def with_field(self, selector: str) -> "Suggestion":
        return replace(self, field_ref=selector)

    def with_expect(self, expect: Optional[str]) -> "Suggestion":
        return replace(self, expect=expect)
