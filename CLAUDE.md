# Fuzzmark — CLAUDE.md

Operating guide for working in this repo. This file is *how* to work here; for
*what* Fuzzmark is and *why*, see [`docs/fuzzmark-spec.md`](docs/fuzzmark-spec.md)
(product scope, decisions, and the phase ladder). Don't restate the spec here.

## Project

Fuzzmark is a scan-first QA tool: it discovers a site's pages and form fields,
generates rule-based fuzzing suggestions per field, and runs tests that combine
form-input fuzzing with visual-regression checking. No agent runs inside the
site under test.

## Layout

- `engine/` — Python engine. All current work happens here.
- `engine/src/fuzzmark/` — the package; one subfolder per spec module.
- `app/` — Flutter desktop frontend. Phase 5. Do not scaffold it yet.
- `docs/` — specification.
- `examples/` — sample projects and configs.

## Environment

```
cd engine
python3 -m venv .venv
source .venv/bin/activate
pip install -e '.[test]'
playwright install chromium
```

## Run and verify

- Smoke test: `fuzzmark extract "file://$(pwd)/fixtures/form.html"` — expect 6
  fields (`email`, `fullname`, `zip`, `age`, `state`, `message`); the hidden
  input and submit button are skipped.
- Tests: run `pytest -n auto` from `engine/` (pytest-xdist, one worker per
  core; each worker has its own fixture server). Add `--run-browser` for the
  browser tests and `--run-gate` for the security oracles' definition of
  done (`tests/test_security_dod.py`, each breakage payload 3 times; set
  `FUZZMARK_SECURITY_TRIALS=20` for the spec's full gate). A test must not
  share a port, file, or directory with another test: use port 0 and
  `tmp_path`.
- Which tests to run:
  - Each step: the non-browser suite, plus the browser tests for the
    modules the step touched.
  - The full browser suite (`-n auto --run-browser`): after a change to a
    shared module (`driver/runner.py`, `extractor`, `guard`, `server`), and
    at acceptance.
  - The gate (`--run-gate`): at acceptance, and after a change to the
    oracles or the security payloads.
- Run the smoke test after any change to `extractor` or `cli`.
- App end to end (macOS, the `fuzzmark-drupal` DDEV site running), from `app/`:
  `flutter test integration_test/findings_flow_test.dart -d macos --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark`.
  Add `--dart-define=FUZZMARK_SHOTS=<dir>` for screenshots of each screen.
  `variants_flow_test.dart` runs the same way against the same site.
  `login_flow_test.dart` runs the same way and needs no site; it opens a
  browser window. `security_flow_test.dart` runs the same way and needs no
  site: it uses the engine's `fixtures/security/` pages.

## Conventions

- Package name is `fuzzmark`; use relative imports within the package.
- Scripts and the CLI are non-interactive: they take arguments and flags and
  never call `input()` or otherwise block on stdin. An interactive prompt would
  hang an automated session. Keep it that way. The one exception is
  `fuzzmark mcp`, which reads stdin because stdin is its MCP channel.
- No suggestion or TODO comments in code.
- The module folders `scanner`, `suggestions`, `driver`, `capture`, `compare`,
  `baselines`, and `report` are documented placeholders. Implement them in the
  spec's build order; do not jump ahead of the current phase.
- Keep logic modules importable without a browser. Only `extractor`, `driver`,
  and `capture` should depend on the browser; `suggestions`, `compare`,
  `baselines`, `report`, `project`, and `agent` should not.

## Scope guardrails — current phase: from URL to first test, and journeys

- Approved, in progress: the spec's §11, item 17, in 11 steps (scroll and
  list items, walks, journey builder, journey run and report, journey
  ideas, starter tests, start from a URL, pages as found, what to do next,
  agent surfaces, acceptance), with sketches in `docs/item-17-mockups.md`.
  One step per commit, in order; the user says "next" to advance. Saved
  tests and projects from before item 17 load, run, and report exactly as
  before.
- Future, not scheduled: a recorder that watches the user browse in a
  separate window and writes the same steps a walk does.
- Done: variants for choices, the spec's §11, item 16. A variant may
  override an `interact` step: a select's value, a checkbox's action or
  `skip`, a radio's chosen radio or `skip`; clicks are never overridden.
  Saved tests without `interact` overrides load, run, and report exactly
  as before.
- Done: MySQL and PostgreSQL rows, the spec's §11, item 15. Messages were
  verified on MySQL 8.0 and PostgreSQL 16; a `sql-error` row exists only
  for a verified message, and an error a parameterized query also raises
  (PostgreSQL's `invalid input syntax for type ...`) never gets one.
- Done: security oracles, the spec's §11, item 14. Tokened payloads call a
  function only Fuzzmark's browser defines; oracles report executed script,
  injected markup, and database errors in runs, reports, the agent, and
  the app. An oracle must never fire on an escaped or refused payload. No
  payload calls `alert` or reaches another host, and the guard keeps
  refusing every security value on production, the retired literal ones
  included. `clean` means no oracle fired, never that a field is safe.
  Waiting: the stored leg against the CMS sites' inboxes.
- Done: Phase 11 (variants), with the spec's item 12 (navigation) and item
  13 (one baseline per capture). Tests without variants stay unchanged: same
  result shape, same baseline keys, same agent output. Two tests in a
  project never share a baseline file: save, run against the project's
  baselines, and approve refuse it (409, or exit 2 on the CLI) rather than
  changing the key.
- Done: Phase 10 (findings): the environment guard, layout payloads,
  `expect` steps, expected outcomes, `novalidate`, the third-party form
  guard, project logins, and the small gaps batch. Session files hold live
  cookies: never commit, print, or put one in a job result. Only the user
  edits `environment` and `vendor_sandboxes`; the allow flags stay CLI-only.
- Out of scope: time-based and blind SQL injection, callbacks to an outside
  host, an in-app chat panel, replaying flows to land on a screen, and
  variants that click a different button.
- `file://` targets count as `local`; fixtures and the smoke test use them.
- Diff definition of done still holds: zero false positives across 20
  identical captures of an unchanged page, and 100% catch on the breakage
  fixtures.

## Permissions

Non-destructive commands (inspection, Python and tests, the `fuzzmark` CLI,
read-only and staging git, in-repo file reads and edits) auto-run via
`.claude/settings.json`. History-writing git (commit, push, checkout, rebase)
and `rm` prompt first. Destructive or external-effect commands (`rm -rf`,
`git reset --hard`, `git clean`, `sudo`, network fetch) are denied. The
read-only `fuzzmark` MCP tools are allowed by exact name; the write tools
prompt, and `approve_baseline` is in `ask` so no allow rule can silence it.
Personal overrides belong in `.claude/settings.local.json`, which is gitignored.
