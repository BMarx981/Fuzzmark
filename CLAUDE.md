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
pip install -e .
playwright install chromium
```

## Run and verify

- Smoke test: `fuzzmark extract "file://$(pwd)/fixtures/form.html"` — expect 6
  fields (`email`, `fullname`, `zip`, `age`, `state`, `message`); the hidden
  input and submit button are skipped.
- Tests: run `pytest` from `engine/`.
- Run the smoke test after any change to `extractor` or `cli`.
- App end to end (macOS, the `fuzzmark-drupal` DDEV site running), from `app/`:
  `flutter test integration_test/findings_flow_test.dart -d macos --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark`.
  Add `--dart-define=FUZZMARK_SHOTS=<dir>` for screenshots of each screen.
  `login_flow_test.dart` runs the same way and needs no site; it opens a
  browser window.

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

## Scope guardrails — current phase: 10 (findings)

- In scope: the environment guard, layout-breaking payloads, `expect` steps,
  expected outcomes with the ordered rejection rule, the `novalidate` bypass,
  and their app and agent surfaces. The steps are in the spec's §11, item 10;
  build them in order, one step per commit. The guard comes first: nothing
  that makes fuzzing more aggressive lands before it.
- Done: the third-party form guard (known vendor endpoints blocked on every
  environment unless `--allow-vendor-submit`), in the engine, agent, and app.
- Done: project logins (the user logs in by hand, the session is replayed by
  scans and tests). Session files hold live cookies: never commit, print, or
  put one in a job result.
- Done: the small gaps batch: spam checks shown in the app, stable
  selectors for links without an id, and vendor sandboxes (a project's
  `vendor_sandboxes` URL patterns, edited in the app's project screen,
  never by the agent).
- Out of scope until expected outcomes prove useful: data-driven variants
  (build step 4 so they fit later, as the spec describes), security oracles,
  and an in-app chat panel.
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
