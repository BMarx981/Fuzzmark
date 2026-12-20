"""A capture never catches a CSS transition part way: a sidebar that slides
open after the page loads, as Drupal's admin navigation does after a
redirect, captures the same as the page with the sidebar already open.
Skipped unless `pytest --run-browser` is passed."""

from __future__ import annotations

from pathlib import Path

import pytest

from fuzzmark.compare import PASS, compare_images
from fuzzmark.driver import parse_test, run_flow

pytestmark = pytest.mark.browser

_PAGE = """<!doctype html>
<html><head><style>
  body {{ margin: 0; font-family: sans-serif; display: flex; }}
  nav {{ width: {start}px; height: 600px; background: #1565c0; overflow: hidden; transition: width 3s linear; }}
  nav.open {{ width: 240px; }}
  main {{ padding: 24px; }}
</style></head>
<body><nav id="nav"></nav><main><h1>Welcome</h1><p>Your message has been sent.</p></main>
<script>
  window.addEventListener('load', () => requestAnimationFrame(() => document.getElementById('nav').classList.add('open')));
</script></body></html>
"""


def _capture(tmp_path: Path, name: str, start: int) -> Path:
    page = tmp_path / f"{name}.html"
    page.write_text(_PAGE.format(start=start), encoding="utf-8")
    raw = {
        "name": name,
        "flow": [
            {"kind": "visit", "url": page.as_uri()},
            {"kind": "capture", "name": name},
        ],
    }
    result = run_flow(parse_test(raw), tmp_path / name, timeout_ms=5000)
    return Path(result.captures[0].screenshot_path)


def test_a_sliding_sidebar_captures_as_open(tmp_path: Path) -> None:
    opened = _capture(tmp_path, "already-open", 240)
    sliding = _capture(tmp_path, "sliding", 40)
    assert compare_images(opened, sliding).verdict == PASS
