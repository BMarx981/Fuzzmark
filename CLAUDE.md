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
  browser tests and `--run-gate` for the definitions of done: the security
  oracles' (`tests/test_security_dod.py`, each breakage payload 3 times; set
  `FUZZMARK_SECURITY_TRIALS=20` for the spec's full gate) and journeys'
  (`tests/test_journey_dod.py`, 20 identical runs). A test must not
  share a port, file, or directory with another test: use port 0 and
  `tmp_path`.
- Which tests to run:
  - Each step: the non-browser suite, plus the browser tests for the
    modules the step touched.
  - The full browser suite (`-n auto --run-browser`): after a change to a
    shared module (`driver/runner.py`, `extractor`, `guard`, `server`), and
    at acceptance.
  - The gate (`--run-browser --run-gate`; `--run-gate` alone skips it): at
    acceptance, and after a change to the oracles, the security payloads,
    walks, or journey runs.
- Run the smoke test after any change to `extractor` or `cli`.
- App end to end (macOS, the `fuzzmark-drupal` DDEV site running), from `app/`:
  `flutter test integration_test/findings_flow_test.dart -d macos --dart-define=FUZZMARK_BIN=$PWD/../engine/.venv/bin/fuzzmark`.
  Add `--dart-define=FUZZMARK_SHOTS=<dir>` for screenshots of each screen.
  `variants_flow_test.dart` runs the same way against the same site.
  `login_flow_test.dart` runs the same way and needs no site; it opens a
  browser window. `security_flow_test.dart` runs the same way and needs no
  site: it uses the engine's `fixtures/security/` pages.
  `journey_flow_test.dart` runs the same way and needs no site: it serves
  the engine's fixture pages with `python -m tests.serve_fixtures` and goes
  from a typed URL to a saved and run journey, adding the contact page no
  link reaches on the way. With
  `--dart-define=FUZZMARK_SITE=<url>` it instead times Start on that site to
  a finished first run (under two minutes): a starter test on the form
  Next up offers, which submits it there, or else a journey of the home page.
  `guide_screens_test.dart` runs the same way and needs no site: it serves a
  made-up bakery site itself, opens Help on every screen, and checks it lands
  on that screen's section of `docs/user-guide.md`. With
  `--dart-define=FUZZMARK_THEME=light --dart-define=FUZZMARK_SHOTS=<dir>` it
  saves the guide's screenshots. Git keeps every version of a picture, so
  copy one into `docs/images/guide/` only when the guide names it and its
  screen has really changed: a new port in the address, a new time, or a
  file that merely differs is no reason. At most once per item is enough
  when several steps change the same screens. Shrink each picture copied to
  256 colors, about a fifth of the size, from `engine/` with its venv on:
  `python -c "import sys; from PIL import Image; [Image.open(f).convert('RGB').quantize(256, dither=0).save(f, optimize=True) for f in sys.argv[1:]]" ../docs/images/guide/<name>.png`.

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

## Scope guardrails — nothing under way; items up to 26 are done (spec §11)

- Done: smooth and safe, the spec's §11, item 26 (all 8 steps, acceptance
  included), from the findings in `docs/ux-review.md`. Ask the user as
  little as possible: a change happens at once and can be undone, and a
  dialog asks only before what can't be. Both builders keep a draft
  (`state/drafts.dart`) at every change, so neither needs a prompt to leave;
  a password field's value is never written to disk. Every change in a
  builder goes through its undo history: `Journey.record` before it, or
  `setState` in the test builder, which compares snapshots. An approval
  through the engine keeps the baseline it replaces in
  `.fuzzmark/replaced/`, never in the baselines folder, and undoing one
  never touches a baseline changed since. The app shows no engine names:
  verdicts and reasons have words, with the engine's name in a tooltip, and
  every error goes through `plainError` (`app/lib/api/errors.dart`). Red
  means a bug, never a visual change. A scan whose start page doesn't show
  the site fails (`StartPageError`) and leaves the saved scan as it was; an
  empty scan file counts as no scan. Editing a saved test keeps its name and
  its captures' names, so its baselines match, and keeps every step the
  builder can't show (`state/test_edit.dart`, `Journey.fromTest`): never
  rebuild a saved flow from what a builder shows. It saves with the file's
  `version`, so a file changed since is replaced only when the user says so.
  In a builder, what keeps the work from being saved shows as it arises, a
  button that is off says why (`WhyOff`), and changes made in quick
  succession in a journey replay it once (`_changeQuickly`). A screen's ⌘
  keys go through `ScreenKeys`. A dialog's Enter goes through `EnterSubmits`,
  which a dialog that asks before what can't be undone leaves out.
- Done: journeys as a filmstrip, the spec's §11, item 25 (all 4 steps,
  acceptance included), which saves only ordinary steps. A
  group is the start or a Go to's page with the pages clicked from it,
  and moves as one; a page's steps move only before the one that leaves
  it. From the first move on a capture keeps its number, so its name and
  baseline follow it. The builder's cards are
  `Journey.pages`, worked out from the step that opened each page
  (`JourneyStep.opened`), never saved. A walk's rebuild answers with every
  page it leaves, so each card keeps its picture. Steps that go on to
  another page are added at the end only. Go to an address adds a `visit` partway through a
  journey. Adding a page and a walk's later visits share one check,
  `scanner/addresses.py`; a walk's start is only checked for the host, so
  journeys that start today still start. A visit that is refused or doesn't
  open leaves the walk on the page it was on.
- Done: page thumbnails, the spec's §11, item 24 (all 5 steps, acceptance
  included). A saving scan writes `thumbnails/` beside the project file;
  only a finished scan of the whole site deletes pictures, and only ones
  named from the URLs of pages the project knew. No MCP tool or job result
  gives a picture or its path. Pictures may show account details: never
  commit one. The app shows a page with `PageThumb` or `PagePeek`, and a
  capture through `TimedFileImage`, never a plain `Image.file`: scans, runs,
  and approvals write over the same paths, so the cache needs the file's
  time.
- Done: navigation and layout, the spec's §11, item 23 (all 5 steps,
  acceptance included). Every screen past the projects screen opens inside
  `ProjectFrame` as a `FrameRoute`, never with a push of its own, and a
  screen that can't be left yet says why with `LeaveGuard`. ⌘K lists its
  targets in `_jumpTargets`, and each opens in the section that lists it.
  A screen has one filled button at most. Screens to read use
  `ReadingScroll` (1120 px); the builders and results fill the window.
  Lists of tests are a `TestTable`. A test has one results screen,
  `ResultsScreen`, live during a run and compared with the baselines after
  it; what it shows comes from `ResultsData`, and its counts agree with the
  engine's in `next_up.py`.
- Done: a user guide with Help in the app, the spec's §11, item 22 (all 4
  steps, acceptance included). `docs/user-guide.md` is written for someone
  with the app installed, and the app bundles it with its screenshots from
  `docs/images/guide/`. The guide keeps to the Markdown the Help panel
  draws, and every screen's Help opens at its own heading: a test fails on
  anything else. A change to a screen, a label, or a flow updates the guide
  and, where the guide shows it, its screenshot (see `guide_screens_test`).
- Done: a recorder, the spec's §11, item 21 (all 4 steps, acceptance
  included). A recorded step is the step a walk writes, with a selector
  from extraction; a recorded textarea value is new each run, as a starter
  test writes it; a password or file field is never read; a recording
  keeps a walk's rules on every environment. The MCP tools never open a
  recording.
- Done: UX, the spec's §11, item 20 (all 5 steps, acceptance included).
  Colors, type, radii, and verdict hues come from `app/lib/theme/`; screens
  don't pick their own. Geist and Geist Mono are bundled under the OFL.
  The limits a scan starts with are saved as `scan_settings`; projects
  without them scan as before.
- Done: unique values each run, and polish, the spec's §11, item 19 (all 4
  steps, acceptance included). The mark on a `unique` fill is ` fz-` and 8
  digits, new on every run and variant, masked in every capture that shows
  it, and never shown in results, reports, or agent output; a variant's
  own value carries none. (An invisible zero-width mark failed at
  acceptance: MariaDB's collation ignores it.) Saved tests without
  `unique` run and report exactly as before.
- Done: pages the scan can't reach, the spec's §11, item 18 (all 5 steps,
  acceptance included). Added pages (`start_pages`) and sitemap pages carry a `source`; a link
  crawl's pages have none. Sitemap files are read with plain GETs, never
  the project's login cookies, and only same-origin URLs robots and the
  exclude rules allow are kept. Adding a page never reaches another host
  or a login page.
- Done: from URL to first test, and journeys, the spec's §11, item 17 (all
  11 steps, acceptance included), with sketches in
  `docs/item-17-mockups.md`. A journey is a test; every selector in one
  comes from extraction. Saved tests and projects from before item 17
  load, run, and report exactly as before. Not built: giving each run's
  known-good values something unique, so WordPress comment variants that
  keep the control's text come back `duplicate`.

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
- A run through the engine writes to its own folder under `runs/<test>/`, and
  only a finished one replaces `result.json` (`server/run_files.py`): never
  write a picture to a path a saved result names. Comparing or approving a
  result whose pictures are gone answers 409.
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
