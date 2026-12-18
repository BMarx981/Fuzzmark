"""The page strip: a flow that crosses pages, shown as its captures in step order.

Pure: built from a run result's captures and stops and the report's entries.
The control's flow gets one strip per viewport when its captures show more
than one page or it stopped; each strip lists the captures with their
verdicts, then the stop, if any, with the page it stopped on.
"""

from __future__ import annotations

from typing import Iterable, Optional

from ..driver.models import page_url

STRIP_CAPTURE = "capture"
STRIP_STOP = "stop"


def page_strips(
    captures: Iterable[dict], entries: Iterable[dict], stops: Iterable[dict]
) -> list[dict]:
    """One strip per viewport of the control, in the order viewports first appear.

    Each strip is `{"viewport", "items"}`; an item is a capture
    (`kind`, `name`, `step_index`, `url`, `verdict`, `capture_path`) or the
    stop (`kind`, `step_index`, `reason`, `url`, `screenshot_path`).
    """
    captures = [c for c in captures if not c.get("variant")]
    stops = [s for s in stops if not s.get("variant")]
    verdicts = {
        (e.get("name"), e.get("viewport")): e for e in entries if not e.get("variant")
    }
    viewports = list(dict.fromkeys(i.get("viewport") for i in (*captures, *stops)))
    strips = []
    for viewport in viewports:
        mine = sorted(
            (c for c in captures if c.get("viewport") == viewport), key=lambda c: c["step_index"]
        )
        stop: Optional[dict] = next((s for s in stops if s.get("viewport") == viewport), None)
        pages = {page_url(c["url"]) for c in mine if c.get("url")}
        if len(pages) < 2 and stop is None:
            continue
        items: list[dict] = []
        for c in mine:
            entry = verdicts.get((c["name"], viewport), {})
            items.append(
                {
                    "kind": STRIP_CAPTURE,
                    "name": c["name"],
                    "step_index": c["step_index"],
                    "url": c.get("url"),
                    "verdict": entry.get("verdict"),
                    "capture_path": entry.get("capture_path") or c.get("screenshot_path"),
                }
            )
        if stop is not None:
            items.append(
                {
                    "kind": STRIP_STOP,
                    "step_index": stop["step_index"],
                    "reason": stop.get("reason"),
                    "url": stop.get("url"),
                    "screenshot_path": stop.get("screenshot_path"),
                }
            )
        strips.append({"viewport": viewport, "items": items})
    return strips
