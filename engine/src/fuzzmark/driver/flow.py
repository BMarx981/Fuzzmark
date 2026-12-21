"""Load and validate a Test JSON file into a `Test` object.

The JSON schema (spec §5.4) is intentionally small and stable so users can
hand-edit tests in any editor. Validation here is the only enforcement; the
runner trusts what it receives.
"""

from __future__ import annotations

import json
import re
from dataclasses import replace
from pathlib import Path
from typing import Iterable

from ..compare import MaskRegion
from .models import (
    CAPTURE,
    CHECK,
    CLICK,
    EXPECTATIONS,
    CHECK_ELEMENT_HIDDEN,
    CHECK_ELEMENT_VISIBLE,
    CHECK_FIELD_INVALID,
    CHECK_NO_CONSOLE_ERRORS,
    CHECK_RESPONSE_STATUS,
    CHECK_TEXT_VISIBLE,
    CHECK_URL,
    DEFAULT_VARIANT,
    EXPECT,
    EXPECT_CHECKS,
    FILL,
    INTERACT,
    INTERACT_ACTIONS,
    MAX_VARIANTS,
    SCROLL,
    SCROLL_TARGETS,
    SELECT_OPTION,
    SKIP,
    STEP_KINDS,
    SUBMIT,
    UNCHECK,
    VISIT,
    WAIT,
    WAITING_CHECKS,
    FillOverride,
    FlowStep,
    InteractOverride,
    Test,
    Variant,
    Viewport,
)


_VIEWPORT_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_-]*$")

_VARIANT_KEYS = frozenset({"id", "fill", "interact"})
_OVERRIDE_KEYS = frozenset({"value", "expect"})
_INTERACT_CHANGES = ("value", "action", "select")
_INTERACT_OVERRIDE_KEYS = frozenset({*_INTERACT_CHANGES, "expect"})
_OTHER_ACTION = {CHECK: UNCHECK, UNCHECK: CHECK}

_STATUS_CLASS_RE = re.compile(r"^[1-5]xx$")


_REQUIRED_BY_KIND: dict[str, frozenset[str]] = {
    VISIT: frozenset({"url"}),
    FILL: frozenset({"selector", "value"}),
    INTERACT: frozenset({"selector", "action"}),
    SUBMIT: frozenset({"selector"}),
    CAPTURE: frozenset({"name"}),
    WAIT: frozenset({"seconds"}),
    EXPECT: frozenset({"check"}),
    SCROLL: frozenset(),
}


_REQUIRED_BY_CHECK: dict[str, tuple[str, ...]] = {
    CHECK_URL: ("value",),
    CHECK_TEXT_VISIBLE: ("text",),
    CHECK_ELEMENT_VISIBLE: ("selector",),
    CHECK_ELEMENT_HIDDEN: ("selector",),
    CHECK_FIELD_INVALID: ("selector",),
    CHECK_RESPONSE_STATUS: ("status",),
    CHECK_NO_CONSOLE_ERRORS: (),
}


def load_test(path: str | Path) -> Test:
    """Read a Test JSON file from disk and return a validated `Test`."""
    raw = json.loads(Path(path).read_text(encoding="utf-8"))
    return parse_test(raw)


def parse_test(raw: dict) -> Test:
    """Validate a decoded JSON object and return a `Test`."""
    if not isinstance(raw, dict):
        raise ValueError("test must be a JSON object")
    name = raw.get("name")
    if not isinstance(name, str) or not name.strip():
        raise ValueError("test must have a non-empty 'name'")
    flow_raw = raw.get("flow")
    if not isinstance(flow_raw, list) or not flow_raw:
        raise ValueError("test must have a non-empty 'flow' list")

    steps = [_parse_step(s, i) for i, s in enumerate(flow_raw)]
    if steps[0].kind != VISIT:
        raise ValueError("flow must begin with a 'visit' step")
    variants = _parse_variants(raw.get("variants"), steps)
    if not any(s.kind in (CAPTURE, EXPECT) or s.expect is not None for s in steps) and not any(
        v.overrides_expect() for v in variants
    ):
        raise ValueError(
            "flow must contain at least one 'capture' or 'expect' step, or a 'fill' with 'expect'"
        )
    check_expectations(steps)
    for variant in variants:
        try:
            check_expectations(_apply_variant(steps, variant))
        except ValueError as exc:
            raise ValueError(f"variant {variant.id!r}: {exc}") from exc

    names = [s.name for s in steps if s.kind == CAPTURE]
    if len(names) != len(set(names)):
        raise ValueError("capture step names must be unique within a flow")

    viewports = _parse_viewports(raw.get("viewports"))
    session = _parse_session(raw.get("session"))
    novalidate = raw.get("novalidate", False)
    if not isinstance(novalidate, bool):
        raise ValueError("'novalidate' must be true or false")

    return Test(
        name=name,
        flow=steps,
        viewports=viewports,
        session=session,
        novalidate=novalidate,
        variants=variants,
    )


def resolve_variant(test: Test, variant_id: str) -> list[FlowStep]:
    """The flow `test` runs for `variant_id`: the flow as written for `default`,
    else the flow with that variant's overrides applied. Pure.

    Raises `ValueError` for an id the test does not have.
    """
    if variant_id == DEFAULT_VARIANT:
        return list(test.flow)
    for variant in test.variants:
        if variant.id == variant_id:
            return _apply_variant(test.flow, variant)
    raise ValueError(f"test {test.name!r} has no variant {variant_id!r}")


def select_variants(test: Test, ids: Iterable[str]) -> Test:
    """`test` with only the variants named in `ids`, in the test's own order.

    The control always runs, so naming `default` alone keeps no variants and
    marks the test `control_only`.
    Raises `ValueError` for an id the test does not have.
    """
    wanted = set(ids)
    unknown = sorted(wanted - {v.id for v in test.variants} - {DEFAULT_VARIANT})
    if unknown:
        known = ", ".join(v.id for v in test.variants) or "none"
        raise ValueError(
            f"test {test.name!r} has no variant {', '.join(map(repr, unknown))}; it has: {known}"
        )
    kept = tuple(v for v in test.variants if v.id in wanted)
    return replace(test, variants=kept, control_only=bool(test.variants) and not kept)


def _apply_variant(steps: list[FlowStep], variant: Variant) -> list[FlowStep]:
    """Put each override's change and expectation on the step it names.

    A `skip` becomes an `interact` step with action `skip`, which does
    nothing but keeps the step's place and expectation. A radio chosen
    instead keeps the flow's radio in `replaces`.
    """
    out = []
    for step in steps:
        if step.kind == FILL and step.selector in variant.fill:
            override = variant.fill[step.selector]
            step = replace(step, value=override.value, expect=override.expect, unique=False)
        elif step.kind == INTERACT and step.selector in variant.interact:
            step = _apply_interact(step, variant.interact[step.selector])
        out.append(step)
    return out


def _apply_interact(step: FlowStep, override: InteractOverride) -> FlowStep:
    if override.value is not None:
        return replace(step, value=override.value, expect=override.expect)
    if override.action is not None:
        return replace(step, action=override.action, expect=override.expect)
    if override.select == SKIP:
        return replace(step, action=SKIP, expect=override.expect)
    return replace(step, selector=override.select, replaces=step.selector, expect=override.expect)


def _parse_variants(raw: object, steps: list[FlowStep]) -> tuple[Variant, ...]:
    """Validate the `variants` list against the flow it overrides.

    The flow of a test with variants is the known-good control, so its fills
    carry no `expect`. Each override names a selector that exactly one fill
    step fills; an edited flow that breaks that is refused, never repaired.
    Ids name folders, and some disks ignore case, so ids must differ by more.
    """
    if raw is None:
        return ()
    if not isinstance(raw, list) or not raw:
        raise ValueError("'variants' must be a non-empty list when present")
    if len(raw) > MAX_VARIANTS:
        raise ValueError(f"a test may have at most {MAX_VARIANTS} variants; this one has {len(raw)}")
    for i, step in enumerate(steps):
        if step.kind == FILL and step.expect is not None:
            raise ValueError(
                f"step {i} (fill) sets 'expect', but a test with variants keeps its "
                "expectations on the variants: the flow holds known-good values and is the control"
            )
    fill_steps: dict[str, list[int]] = {}
    interact_steps: dict[str, list[int]] = {}
    for i, step in enumerate(steps):
        if step.kind == FILL:
            fill_steps.setdefault(step.selector, []).append(i)
        elif step.kind == INTERACT:
            interact_steps.setdefault(step.selector, []).append(i)

    variants: list[Variant] = []
    seen: set[str] = set()
    for idx, item in enumerate(raw):
        variant = _parse_variant(item, idx, fill_steps, interact_steps, steps)
        if variant.id.lower() in seen:
            raise ValueError(
                f"variant ids must be unique within a test, ignoring case; {variant.id!r} repeats"
            )
        seen.add(variant.id.lower())
        variants.append(variant)
    return tuple(variants)


def _parse_variant(
    raw: object,
    idx: int,
    fill_steps: dict[str, list[int]],
    interact_steps: dict[str, list[int]],
    steps: list[FlowStep],
) -> Variant:
    where = f"variants[{idx}]"
    if not isinstance(raw, dict):
        raise ValueError(f"{where}: must be an object")
    unknown = raw.keys() - _VARIANT_KEYS
    if unknown:
        raise ValueError(
            f"{where}: unknown keys {sorted(unknown)}; a variant has 'id', 'fill', and 'interact'"
        )
    vid = raw.get("id")
    if not isinstance(vid, str) or not _VIEWPORT_NAME_RE.match(vid):
        raise ValueError(f"{where}: 'id' must match [A-Za-z0-9][A-Za-z0-9_-]*")
    if vid == DEFAULT_VARIANT:
        raise ValueError(f"{where}: 'id' cannot be {DEFAULT_VARIANT!r}, which names the flow as written")
    where = f"variant {vid!r}"
    fill_raw = raw.get("fill")
    interact_raw = raw.get("interact")
    if "fill" not in raw and "interact" not in raw:
        raise ValueError(f"{where}: needs 'fill' or 'interact', an object of selector to override")
    for key, value in (("fill", fill_raw), ("interact", interact_raw)):
        if key in raw and (not isinstance(value, dict) or not value):
            raise ValueError(f"{where}: '{key}' must be a non-empty object of selector to override")

    overrides: dict[str, FillOverride] = {}
    for selector, override_raw in (fill_raw or {}).items():
        if not selector.strip():
            raise ValueError(f"{where}: an override's selector must be non-empty")
        found = fill_steps.get(selector, [])
        if not found:
            raise ValueError(
                f"{where} overrides {selector!r}, but no fill step in the flow fills it; "
                "a variant can only change a value the flow fills"
            )
        if len(found) > 1:
            raise ValueError(
                f"{where} overrides {selector!r}, which steps {found} all fill; "
                "a variant can only override a field the flow fills once"
            )
        overrides[selector] = _parse_override(override_raw, f"{where} {selector!r}")

    interacts: dict[str, InteractOverride] = {}
    for selector, override_raw in (interact_raw or {}).items():
        if not selector.strip():
            raise ValueError(f"{where}: an override's selector must be non-empty")
        found = interact_steps.get(selector, [])
        if not found:
            raise ValueError(
                f"{where} overrides {selector!r} in 'interact', but no interact step in the flow "
                "acts on it; a variant can only change a select, checkbox, or radio the flow sets"
            )
        if len(found) > 1:
            raise ValueError(
                f"{where} overrides {selector!r}, which steps {found} all act on; "
                "a variant can only override a control the flow sets once"
            )
        interacts[selector] = _parse_interact_override(
            override_raw, f"{where} {selector!r}", found[0], steps[found[0]]
        )
    return Variant(id=vid, fill=overrides, interact=interacts)


def _parse_override(raw: object, where: str) -> FillOverride:
    if not isinstance(raw, dict):
        raise ValueError(f"{where}: an override must be an object with 'value' and optional 'expect'")
    unknown = raw.keys() - _OVERRIDE_KEYS
    if unknown:
        raise ValueError(f"{where}: unknown keys {sorted(unknown)}; an override has 'value' and 'expect'")
    value = raw.get("value")
    if not isinstance(value, str):
        raise ValueError(f"{where}: 'value' must be a string (empty means leave it blank)")
    expect = raw.get("expect")
    if expect is not None and expect not in EXPECTATIONS:
        raise ValueError(f"{where}: 'expect' must be one of {list(EXPECTATIONS)}")
    return FillOverride(value=value, expect=expect)


def _parse_interact_override(raw: object, where: str, step_index: int, step: FlowStep) -> InteractOverride:
    """Validate one interact override against the step it changes."""
    shape = "an interact override has one of 'value', 'action', or 'select', and optional 'expect'"
    if not isinstance(raw, dict):
        raise ValueError(f"{where}: {shape}")
    unknown = raw.keys() - _INTERACT_OVERRIDE_KEYS
    if unknown:
        raise ValueError(f"{where}: unknown keys {sorted(unknown)}; {shape}")
    given = [k for k in _INTERACT_CHANGES if k in raw]
    if len(given) != 1:
        raise ValueError(f"{where}: {shape}")
    key = given[0]
    change = raw[key]
    expect = raw.get("expect")
    if expect is not None and expect not in EXPECTATIONS:
        raise ValueError(f"{where}: 'expect' must be one of {list(EXPECTATIONS)}")
    at = f"step {step_index} ({step.action})"

    if step.action == CLICK:
        raise ValueError(
            f"{where}: {at} clicks it, and a variant never clicks something else; "
            "only a select, checkbox, or radio can be overridden"
        )
    if step.action == SELECT_OPTION:
        if key != "value":
            raise ValueError(f"{where}: {at} chooses an option, so its override gives another 'value'")
        if not isinstance(change, str):
            raise ValueError(f"{where}: 'value' must be a string (empty chooses the empty option)")
        return InteractOverride(value=change, expect=expect)
    if key == "value":
        raise ValueError(
            f"{where}: {at} has no value to change; give 'action' "
            f"({_OTHER_ACTION[step.action]!r} or 'skip')"
            + (" or, for a radio, 'select'" if step.action == CHECK else "")
        )
    if key == "action":
        allowed = (_OTHER_ACTION[step.action], SKIP)
        if change not in allowed:
            raise ValueError(
                f"{where}: {at} can be overridden with 'action' {allowed[0]!r} or 'skip', "
                f"not {change!r}"
            )
        return InteractOverride(action=change, expect=expect)
    if step.action != CHECK:
        raise ValueError(
            f"{where}: 'select' chooses another radio in place of the one a 'check' step "
            f"selects, and {at} unchecks"
        )
    if not isinstance(change, str) or not change.strip():
        raise ValueError(f"{where}: 'select' must be another radio's selector, or 'skip' for none chosen")
    if change == step.selector:
        raise ValueError(f"{where}: 'select' names the radio the flow already selects; name another")
    return InteractOverride(select=change, expect=expect)


def _expects(step: FlowStep) -> bool:
    return step.expect is not None and step.kind in (FILL, INTERACT)


def check_expectations(steps: list[FlowStep]) -> None:
    """Raise `ValueError` unless each expectation can be judged on its own.

    A `fill` or `interact` with `expect` (an interact gets one only from a
    variant's override) must be followed by a `submit` step or an `interact`
    click before the next `visit` or the end of the flow, and no other step
    with `expect` may come before that submit, so a rejection is never blamed
    on the wrong field. Pure: runs on any resolved flow.
    """
    for i, step in enumerate(steps):
        if not _expects(step):
            continue
        for j in range(i + 1, len(steps)):
            later = steps[j]
            if later.kind == SUBMIT or (later.kind == INTERACT and later.action == CLICK):
                break
            if later.kind == VISIT:
                raise ValueError(
                    f"step {i} ({step.kind}) sets 'expect' but no submit or click follows it "
                    f"before the visit at step {j}"
                )
            if _expects(later):
                raise ValueError(
                    f"steps {i} and {j} both set 'expect' before the same submit; "
                    "fuzz one field at a time"
                )
        else:
            raise ValueError(
                f"step {i} ({step.kind}) sets 'expect' but no submit or click follows it"
            )


def _parse_session(raw: object) -> str | None:
    if raw is None:
        return None
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError("'session' must be a non-empty string path when present")
    return raw.strip()


def _parse_viewports(raw: object) -> tuple[Viewport, ...]:
    if raw is None:
        return ()
    if not isinstance(raw, list) or not raw:
        raise ValueError("'viewports' must be a non-empty list when present")
    parsed = tuple(_parse_viewport(v, i) for i, v in enumerate(raw))
    names = [v.name for v in parsed]
    if len(names) != len(set(names)):
        raise ValueError("viewport names must be unique within a test")
    return parsed


def _parse_viewport(raw: object, idx: int) -> Viewport:
    where = f"viewports[{idx}]"
    if not isinstance(raw, dict):
        raise ValueError(f"{where}: must be an object")
    name = raw.get("name")
    if not isinstance(name, str) or not _VIEWPORT_NAME_RE.match(name):
        raise ValueError(
            f"{where}: 'name' must match [A-Za-z0-9][A-Za-z0-9_-]*"
        )
    try:
        width = int(raw["width"])
        height = int(raw["height"])
    except KeyError as exc:
        raise ValueError(f"{where}: missing field {exc.args[0]!r}") from exc
    except (TypeError, ValueError) as exc:
        raise ValueError(f"{where}: width/height must be integers") from exc
    if width <= 0 or height <= 0:
        raise ValueError(f"{where}: width and height must be positive")
    return Viewport(name=name, width=width, height=height)


def _parse_step(raw: object, idx: int) -> FlowStep:
    if not isinstance(raw, dict):
        raise ValueError(f"step {idx}: must be a JSON object")
    kind = raw.get("kind")
    if kind not in STEP_KINDS:
        raise ValueError(
            f"step {idx}: unknown kind {kind!r}; expected one of {list(STEP_KINDS)}"
        )

    missing = _REQUIRED_BY_KIND[kind] - raw.keys()
    if missing:
        raise ValueError(f"step {idx} ({kind}): missing fields {sorted(missing)}")

    if kind == INTERACT:
        action = raw["action"]
        if action not in INTERACT_ACTIONS:
            raise ValueError(
                f"step {idx}: unknown action {action!r}; expected one of {list(INTERACT_ACTIONS)}"
            )
        if action == "select_option" and not raw.get("value"):
            raise ValueError(f"step {idx}: 'select_option' requires a 'value'")

    seconds: float | None = None
    if kind == WAIT:
        secs_raw = raw["seconds"]
        if isinstance(secs_raw, bool) or not isinstance(secs_raw, (int, float)):
            raise ValueError(f"step {idx} (wait): 'seconds' must be a positive number")
        seconds = float(secs_raw)
        if seconds <= 0:
            raise ValueError(f"step {idx} (wait): 'seconds' must be > 0")

    full_page = raw.get("full_page", True)
    if not isinstance(full_page, bool):
        raise ValueError(f"step {idx}: 'full_page' must be a bool")

    mask_selectors, mask_regions = _parse_masks(raw, idx, kind)

    expect = raw.get("expect")
    if expect is not None:
        if kind != FILL:
            raise ValueError(f"step {idx} ({kind}): 'expect' is only valid on fill steps")
        if expect not in EXPECTATIONS:
            raise ValueError(
                f"step {idx} (fill): 'expect' must be one of {list(EXPECTATIONS)}"
            )

    unique = raw.get("unique", False)
    if not isinstance(unique, bool):
        raise ValueError(f"step {idx}: 'unique' must be true or false")
    if unique and kind != FILL:
        raise ValueError(f"step {idx} ({kind}): 'unique' is only valid on fill steps")
    if unique and expect is not None:
        raise ValueError(
            f"step {idx} (fill): 'unique' marks a known-good value, so it can't carry an "
            "'expect'; put the value under test in a variant"
        )

    if kind == EXPECT:
        return _parse_expect(raw, idx)
    if kind == SCROLL:
        return _parse_scroll(raw, idx)

    return FlowStep(
        kind=kind,
        url=raw.get("url"),
        selector=raw.get("selector"),
        value=raw.get("value"),
        action=raw.get("action"),
        name=raw.get("name"),
        seconds=seconds,
        full_page=full_page,
        mask_selectors=mask_selectors,
        mask_regions=mask_regions,
        expect=expect,
        unique=unique,
    )


def _parse_expect(raw: dict, idx: int) -> FlowStep:
    """Validate an `expect` step: a known `check` plus the fields that check needs."""
    check = raw["check"]
    if check not in EXPECT_CHECKS:
        raise ValueError(
            f"step {idx}: unknown check {check!r}; expected one of {list(EXPECT_CHECKS)}"
        )
    where = f"step {idx} (expect {check})"
    for key in _REQUIRED_BY_CHECK[check]:
        if key == "status":
            continue
        v = raw.get(key)
        if not isinstance(v, str) or not v.strip():
            raise ValueError(f"{where}: '{key}' must be a non-empty string")
    selector = raw.get("selector")
    if selector is not None and (not isinstance(selector, str) or not selector.strip()):
        raise ValueError(f"{where}: 'selector' must be a non-empty string when present")

    status = None
    if check == CHECK_RESPONSE_STATUS:
        status = _parse_status(raw.get("status"), where)

    timeout_s = raw.get("timeout_s")
    if timeout_s is not None:
        if check not in WAITING_CHECKS:
            raise ValueError(f"{where}: 'timeout_s' only applies to {list(WAITING_CHECKS)}")
        if isinstance(timeout_s, bool) or not isinstance(timeout_s, (int, float)) or timeout_s <= 0:
            raise ValueError(f"{where}: 'timeout_s' must be a positive number")
        timeout_s = float(timeout_s)

    return FlowStep(
        kind=EXPECT,
        check=check,
        selector=selector,
        value=raw.get("value") if check == CHECK_URL else None,
        text=raw.get("text") if check == CHECK_TEXT_VISIBLE else None,
        status=status,
        timeout_s=timeout_s,
    )


def _parse_scroll(raw: dict, idx: int) -> FlowStep:
    """A scroll names exactly one target: `to` (`"bottom"`) or a `selector`."""
    where = f"step {idx} (scroll)"
    to = raw.get("to")
    selector = raw.get("selector")
    if (to is None) == (selector is None):
        raise ValueError(f"{where}: give exactly one of 'to' or 'selector'")
    if to is not None and to not in SCROLL_TARGETS:
        raise ValueError(f"{where}: 'to' must be one of {list(SCROLL_TARGETS)}")
    if selector is not None and (not isinstance(selector, str) or not selector.strip()):
        raise ValueError(f"{where}: 'selector' must be a non-empty string")
    return FlowStep(kind=SCROLL, to=to, selector=selector)


def _parse_status(raw: object, where: str) -> str:
    """A status is a number from 100 to 599, or a class such as `"4xx"`."""
    if isinstance(raw, str) and _STATUS_CLASS_RE.match(raw.strip().lower()):
        return raw.strip().lower()
    if isinstance(raw, str) and raw.strip().isdigit():
        raw = int(raw.strip())
    if isinstance(raw, int) and not isinstance(raw, bool) and 100 <= raw <= 599:
        return str(raw)
    raise ValueError(f"{where}: 'status' must be a number from 100 to 599 or a class like \"4xx\"")


def _parse_masks(
    raw: dict, idx: int, kind: str
) -> tuple[tuple[str, ...], tuple[MaskRegion, ...]]:
    selectors = raw.get("mask_selectors")
    regions = raw.get("mask_regions")
    if selectors is None and regions is None:
        return (), ()
    if kind != CAPTURE:
        raise ValueError(
            f"step {idx} ({kind}): 'mask_selectors'/'mask_regions' are only valid on capture steps"
        )

    parsed_selectors: tuple[str, ...] = ()
    if selectors is not None:
        if not isinstance(selectors, list) or not all(
            isinstance(s, str) and s.strip() for s in selectors
        ):
            raise ValueError(
                f"step {idx}: 'mask_selectors' must be a list of non-empty strings"
            )
        parsed_selectors = tuple(s.strip() for s in selectors)

    parsed_regions: tuple[MaskRegion, ...] = ()
    if regions is not None:
        if not isinstance(regions, list):
            raise ValueError(f"step {idx}: 'mask_regions' must be a list")
        parsed_regions = tuple(_parse_region(r, idx, i) for i, r in enumerate(regions))

    return parsed_selectors, parsed_regions


def _parse_region(raw: object, step_idx: int, region_idx: int) -> MaskRegion:
    where = f"step {step_idx} mask_regions[{region_idx}]"
    if not isinstance(raw, dict):
        raise ValueError(f"{where}: must be an object")
    try:
        x = int(raw["x"])
        y = int(raw["y"])
        width = int(raw["width"])
        height = int(raw["height"])
    except KeyError as exc:
        raise ValueError(f"{where}: missing field {exc.args[0]!r}") from exc
    except (TypeError, ValueError) as exc:
        raise ValueError(f"{where}: x/y/width/height must be integers") from exc
    if width <= 0 or height <= 0:
        raise ValueError(f"{where}: width and height must be positive")
    source = raw.get("source", "region")
    if not isinstance(source, str) or not source:
        raise ValueError(f"{where}: 'source' must be a non-empty string")
    return MaskRegion(x=x, y=y, width=width, height=height, source=source)
