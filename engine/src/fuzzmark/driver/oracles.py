"""Security oracles: did a security payload land?

Spec §11, item 14, step 2. Three kinds of finding, each built so that a
payload the site escaped or refused can never produce one:

- `script-executed`: the page called `__fzm` with a token (the runner defines
  that function in its own browser only), or a dialog opened whose message is
  the argument of a literal payload filled earlier in the same context, such
  as an old saved `<script>alert(1)</script>`. Other dialogs are listed, never
  judged.
- `markup-injected`: an element carries a token in `data-fzm`, or a link's
  `href` starts with `javascript:` and holds a token. An escaped reflection is
  text and matches neither.
- `sql-error`: after a submit that sent a security payload, a database error
  signature is on the page that was not there before the submit.

The SQL error table is maintained like the outcome signal tables in
`outcomes.py`: each row is named and described, and each has a positive test
case. Add rows only from messages verified against a real database; the
description says which.

Browser-free: the probes are JavaScript strings the runner evaluates, and
everything else here is a pure function over their results.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Mapping, Optional

from .flow import resolve_variant
from .models import DEFAULT_VARIANT, FILL, Test
from .payloads import has_placeholder, payload_token
from .unique import strip_marks


SCRIPT_EXECUTED = "script-executed"
MARKUP_INJECTED = "markup-injected"
SQL_ERROR = "sql-error"
SECURITY_KINDS = (SCRIPT_EXECUTED, MARKUP_INJECTED, SQL_ERROR)

BINDING_NAME = "__fzm"

TOKEN_RE = re.compile(r"^fzm[0-9a-f]{8}$")

_EVIDENCE_MAX = 160


@dataclass(frozen=True)
class SqlErrorRule:
    """A database error message, matched as a regex `pattern` in the page's text."""

    name: str
    description: str
    pattern: str


SQL_ERROR_RULES: tuple[SqlErrorRule, ...] = (
    SqlErrorRule(
        "mariadb-syntax",
        "MariaDB's and MySQL's syntax error (1064), verified on MariaDB 11.8 through "
        "PDO and WordPress's wpdb, and on MySQL 8.0 through PDO and mysqli: 'You have "
        "an error in your SQL syntax; check the manual that corresponds to your "
        "MariaDB (or MySQL) server version ...'.",
        r"You have an error in your SQL syntax",
    ),
    SqlErrorRule(
        "pdo-syntax",
        "PHP PDO's SQLSTATE 42000 prefix, verified on MariaDB 11.8 and MySQL 8.0: "
        "'SQLSTATE[42000]: Syntax error or access violation: 1064 ...'.",
        r"SQLSTATE\[42000\]: Syntax error or access violation",
    ),
    SqlErrorRule(
        "sqlite-unrecognized-token",
        "SQLite's error for an unterminated quote, verified through PHP PDO "
        "('SQLSTATE[HY000]: General error: 1 unrecognized token: \"'\"') and "
        "Python's sqlite3 ('unrecognized token: \"'\"').",
        r"unrecognized token: \"",
    ),
    SqlErrorRule(
        "wpdb-error",
        "WordPress's wpdb error notice, shown when database errors are displayed, "
        "verified on WordPress with MariaDB 11.8: 'WordPress database error: [...]'.",
        r"WordPress database error",
    ),
    SqlErrorRule(
        "postgres-unterminated-identifier",
        "PostgreSQL's error when the quote break's double quote opens an identifier "
        "that never closes, verified on PostgreSQL 16 through PDO and pg_query: "
        "'ERROR:  unterminated quoted identifier at or near ...'.",
        r"unterminated quoted identifier at or near",
    ),
    SqlErrorRule(
        "pdo-pgsql-syntax",
        "PHP PDO's SQLSTATE 42601 prefix for PostgreSQL, verified on PostgreSQL 16: "
        "'SQLSTATE[42601]: Syntax error: 7 ERROR: ...'. PostgreSQL's 22P02 ('invalid "
        "input syntax for type ...') has no row: a parameterized query raises it too "
        "when a value does not fit a typed column.",
        r"SQLSTATE\[42601\]: Syntax error",
    ),
)


@dataclass(frozen=True)
class TokenSource:
    """Where a token came from: a fill of the control (`default`) or a variant."""

    token: str
    variant: str
    step_index: int
    selector: str
    value: str
    label: Optional[str] = None


def token_sources(test: Test, labels: Mapping[str, str] | None = None) -> dict[str, TokenSource]:
    """Every token the run can fill, from the control and each variant's flow.

    `labels` maps a security value to its suggestion label.
    """
    labels = labels or {}
    flows = [(DEFAULT_VARIANT, list(test.flow))]
    flows += [(v.id, resolve_variant(test, v.id)) for v in test.variants]
    out: dict[str, TokenSource] = {}
    for variant, steps in flows:
        vid = None if variant == DEFAULT_VARIANT else variant
        for idx, step in enumerate(steps):
            if step.kind != FILL or not has_placeholder(step.value):
                continue
            token = payload_token(test.name, vid, step.selector or "")
            out.setdefault(
                token,
                TokenSource(
                    token=token,
                    variant=variant,
                    step_index=idx,
                    selector=step.selector or "",
                    value=step.value or "",
                    label=labels.get(step.value or ""),
                ),
            )
    return out


_DIALOG_CALL_RE = re.compile(r"\b(?:alert|confirm|prompt)\(\s*(['\"`]?)(.*?)\1\s*\)")


def dialog_arguments(value: Optional[str]) -> tuple[str, ...]:
    """The messages a literal payload's `alert`, `confirm`, or `prompt` calls would show."""
    return tuple(m.group(2) for m in _DIALOG_CALL_RE.finditer(value or ""))


def is_token(text: object) -> bool:
    return isinstance(text, str) and bool(TOKEN_RE.match(text))


def page_url(url: str) -> str:
    """A page's URL without its fragment, as findings name it."""
    return url.split("#", 1)[0]


def clip(text: str) -> str:
    text = " ".join(strip_marks(str(text)).split())
    return text if len(text) <= _EVIDENCE_MAX else text[: _EVIDENCE_MAX - 3] + "..."


MARKUP_PROBE_JS = r"""() => {
  const token = /^fzm[0-9a-f]{8}$/;
  const anyToken = /fzm[0-9a-f]{8}/g;
  const out = [];
  for (const el of document.querySelectorAll('[data-fzm]')) {
    const t = el.getAttribute('data-fzm') || '';
    if (token.test(t)) out.push({token: t, what: 'element', evidence: el.outerHTML.slice(0, 400)});
  }
  for (const a of document.querySelectorAll('a[href]')) {
    const href = (a.getAttribute('href') || '').trim();
    if (!/^javascript:/i.test(href)) continue;
    for (const m of href.matchAll(anyToken)) {
      out.push({token: m[0], what: 'link', evidence: a.outerHTML.slice(0, 400)});
    }
  }
  return out;
}"""


SQL_PROBE_JS = r"""(rules) => {
  const text = document.body ? document.body.innerText : '';
  const out = [];
  for (const [name, source] of rules) {
    const m = new RegExp(source).exec(text);
    if (m) out.push({rule: name, evidence: text.slice(Math.max(0, m.index - 40), m.index + 200)});
  }
  return out;
}"""


def sql_probe_arg(rules: tuple[SqlErrorRule, ...] = SQL_ERROR_RULES) -> list[list[str]]:
    return [[r.name, r.pattern] for r in rules]


def new_sql_errors(before: list[dict] | None, after: list[dict] | None) -> list[dict]:
    """The SQL error rules that match after a submit and did not before it."""
    seen = {m.get("rule") for m in before or []}
    return [m for m in after or [] if m.get("rule") not in seen]
