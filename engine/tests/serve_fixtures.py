"""Serve the test fixture pages, the `/journey/` site included, for the app's
integration tests: `python -m tests.serve_fixtures` from `engine/`.

It listens on a free loopback port, prints `http://127.0.0.1:<port>` as its
first line, and serves until it is stopped. `--port` picks the port.
"""

from __future__ import annotations

import argparse
from http.server import ThreadingHTTPServer

from .conftest import _FixtureHandler


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(prog="python -m tests.serve_fixtures")
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args(argv)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), _FixtureHandler)
    server.daemon_threads = True
    print(f"http://127.0.0.1:{server.server_address[1]}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
