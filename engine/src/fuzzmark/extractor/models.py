"""Data models for extracted form fields."""

from __future__ import annotations

from dataclasses import asdict, dataclass, field
from typing import Optional


@dataclass
class Validation:
    """Validation metadata read from a control's HTML attributes."""

    required: bool = False
    maxlength: Optional[int] = None
    minlength: Optional[int] = None
    min: Optional[str] = None
    max: Optional[str] = None
    step: Optional[str] = None
    pattern: Optional[str] = None
    accept: Optional[str] = None


@dataclass
class Option:
    """A single option within a select control."""

    value: str
    label: str


@dataclass
class Field:
    """An interactive form control discovered on a page."""

    selector: str
    kind: str
    type: Optional[str]
    name: Optional[str]
    id: Optional[str]
    label: Optional[str]
    validation: Validation
    options: list[Option] = field(default_factory=list)

    def to_dict(self) -> dict:
        return asdict(self)


@dataclass
class ListPosition:
    """Where a CTA sits in a list of items of the same shape.

    `index` is 1-based among `count` items. `selector` is the engine's
    selector for that position: it matches whichever item is `index`th when
    a run reaches the page, while the CTA's own selector names this item.
    """

    selector: str
    index: int
    count: int


@dataclass
class CTA:
    """A clickable call-to-action discovered on a page.

    `kind` is `"button"` (native `<button>`, `<input type=submit|button>`,
    a `role="button"` element, or a non-semantic clickable matched
    heuristically via `onclick` / `cursor: pointer`) or `"link"` (an
    `<a>` with an `href`). `label` is the accessible name; `href` is set
    only for links. `disabled` captures `[disabled]` or
    `aria-disabled="true"`. `list` is set when the CTA is one item of a
    list (see `ListPosition`), and left out of `to_dict` otherwise.
    """

    selector: str
    kind: str
    label: Optional[str]
    href: Optional[str] = None
    disabled: bool = False
    list: Optional[ListPosition] = None

    def to_dict(self) -> dict:
        out = asdict(self)
        if self.list is None:
            del out["list"]
        return out
