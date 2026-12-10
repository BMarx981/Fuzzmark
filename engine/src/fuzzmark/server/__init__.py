"""Local HTTP API exposing the engine to the Flutter desktop frontend.

The transport (`app.py`) is stdlib-only; the routes pull in `scanner.crawl`
when a scan is requested, which is the one path that needs Playwright at
runtime — every other route stays browser-free. The Flutter app talks to
this server over HTTP on 127.0.0.1 by default; long-running work streams
progress over Server-Sent Events. Local agent bridges find the same engine
through the discovery file (`discovery.py`) and authenticate with its token.
"""

from .app import make_server, serve_forever
from .discovery import EngineInfo, default_discovery_path, read_discovery
from .routes import RouteError, dispatch

__all__ = [
    "EngineInfo",
    "RouteError",
    "default_discovery_path",
    "dispatch",
    "make_server",
    "read_discovery",
    "serve_forever",
]
