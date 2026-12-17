"""Pages for the security oracle tests, served by the fixture server under `/security/`.

`GET /security/form?sink=S&mode=M` is a form with a `#q` field and a `#go`
submit button that posts to `/security/submit` with the same query. The
answer puts `q` into sink `S`:

- `html`: inside `<div id="out">`.
- `attr`: as the value of `<input id="echo">`.
- `link`: as the `href` of `<a id="link">`.
- `sql`, `sqlite`, `wpdb`, `mysql`, `pgsql`: when `q` holds a quote, the
  database error that MariaDB 11.8 (through PDO), SQLite (through PDO),
  WordPress's wpdb, MySQL 8.0 (through PDO), or PostgreSQL 16 (through PDO)
  gave for the same input, copied from a real run.

`mode=raw` puts `q` in as it came; `mode=escape` escapes it, and for `link`
refuses any `href` that is not http or https; for the SQL sinks it answers
"Thanks" whatever `q` holds. `preerror=1` shows the MariaDB error on the form
page as well, and `confirm=1` makes the form ask `confirm()` before it posts.

`POST /security/store?key=K` keeps `q`; `GET /security/list?key=K&mode=M`
shows it. `GET /security/dom?mode=M` has a `#show` button (not a submit) that
writes `#q` into `#out` with `innerHTML` (raw) or `textContent` (escape).
"""

from __future__ import annotations

import html
import threading
from urllib.parse import parse_qs

MARIADB_ERROR = (
    "SQLSTATE[42000]: Syntax error or access violation: 1064 You have an error in "
    "your SQL syntax; check the manual that corresponds to your MariaDB server "
    "version for the right syntax to use near '\"'' at line 1"
)
SQLITE_ERROR = "SQLSTATE[HY000]: General error: 1 unrecognized token: \"\"'\""
WPDB_ERROR = (
    "WordPress database error: [You have an error in your SQL syntax; check the "
    "manual that corresponds to your MariaDB server version for the right syntax "
    "to use near '\"'' at line 1]"
)
MYSQL_ERROR = (
    "SQLSTATE[42000]: Syntax error or access violation: 1064 You have an error in "
    "your SQL syntax; check the manual that corresponds to your MySQL server version "
    "for the right syntax to use near '\"'' at line 1"
)
MYSQLI_ERROR = (
    "You have an error in your SQL syntax; check the manual that corresponds to your "
    "MySQL server version for the right syntax to use near '\"'' at line 1"
)
_PG_LINE = "\nLINE 1: SELECT * FROM messages WHERE body = 'fzm0badc0de'\"'\n" + " " * 57 + "^"
PGSQL_ERROR = (
    "SQLSTATE[42601]: Syntax error: 7 ERROR:  unterminated quoted identifier at or "
    "near \"\"'\"" + _PG_LINE
)
PG_QUERY_ERROR = (
    "pg_query(): Query failed: ERROR:  unterminated quoted identifier at or near "
    "\"\"'\"" + _PG_LINE
)
PARAMETERIZED_PGSQL_ERRORS = (
    "SQLSTATE[22P02]: Invalid text representation: 7 ERROR:  invalid input syntax "
    "for type boolean: \"fzm0badc0de'\"\"",
    "ERROR:  invalid input syntax for type integer: \"' OR '1'='1 --\"",
)
_SQL_ERRORS = {
    "sql": MARIADB_ERROR,
    "sqlite": SQLITE_ERROR,
    "wpdb": WPDB_ERROR,
    "mysql": MYSQL_ERROR,
    "pgsql": PGSQL_ERROR,
}

_STORE: dict[str, str] = {}
_LOCK = threading.Lock()

_HTML = "text/html; charset=utf-8"


def _page(body: str) -> bytes:
    return f"<!doctype html><html><head><title>security</title></head><body>{body}</body></html>".encode()


def _q(query: str) -> dict[str, str]:
    return {k: v[0] for k, v in parse_qs(query, keep_blank_values=True).items()}


def _form(query: str, params: dict[str, str]) -> bytes:
    notice = f"<p class='error'>{html.escape(MARIADB_ERROR)}</p>" if params.get("preerror") == "1" else ""
    ask = " onsubmit=\"return confirm('Send this message?')\"" if params.get("confirm") == "1" else ""
    action = "/security/store" if params.get("sink") == "store" else "/security/submit"
    return _page(
        f"{notice}<form method='post' action='{action}?{html.escape(query)}'{ask}>"
        "<label for='q'>Message</label><input id='q' name='q'>"
        "<button id='go' type='submit'>Send</button></form>"
    )


def _answer(params: dict[str, str], q: str) -> bytes:
    sink = params.get("sink", "html")
    raw = params.get("mode", "raw") == "raw"
    if sink in _SQL_ERRORS:
        if raw and "'" in q:
            return _page(f"<h1>Error</h1><p>{html.escape(_SQL_ERRORS[sink])}</p>")
        return _page("<p>Thanks</p>")
    if sink == "attr":
        shown = q if raw else html.escape(q, quote=True)
        return _page(f"<p>You sent:</p><input id='echo' value=\"{shown}\">")
    if sink == "link":
        if raw:
            href = q
        else:
            href = q if q.startswith(("http://", "https://")) else "#"
            href = html.escape(href, quote=True)
        return _page(f"<p>Your site: <a id='link' href=\"{href}\">link</a></p>")
    shown = q if raw else html.escape(q)
    return _page(f"<p>You sent:</p><div id='out'>{shown}</div>")


def _dom(params: dict[str, str]) -> bytes:
    write = "out.innerHTML = q.value" if params.get("mode", "raw") == "raw" else "out.textContent = q.value"
    return _page(
        "<input id='q' name='q'><button id='show' type='button'>Preview</button><div id='out'></div>"
        "<script>const q = document.getElementById('q'); const out = document.getElementById('out');"
        f"document.getElementById('show').addEventListener('click', () => {{ {write}; }});</script>"
    )


def handle_get(path: str, query: str):
    params = _q(query)
    if path == "/security/form":
        return 200, _HTML, _form(query, params), {}
    if path == "/security/dom":
        return 200, _HTML, _dom(params), {}
    if path == "/security/list":
        with _LOCK:
            q = _STORE.get(params.get("key", ""), "")
        return 200, _HTML, _answer({"sink": "html", "mode": params.get("mode", "raw")}, q), {}
    return None


def handle_post(path: str, query: str, body: bytes):
    params = _q(query)
    q = _q(body.decode()).get("q", "")
    if path == "/security/submit":
        return 200, _HTML, _answer(params, q), {}
    if path == "/security/store":
        with _LOCK:
            _STORE[params.get("key", "")] = q
        return 200, _HTML, _page("<p>Saved</p>"), {}
    return None
