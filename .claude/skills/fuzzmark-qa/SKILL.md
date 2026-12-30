---
name: fuzzmark-qa
description: Load first for any Fuzzmark task, before calling a tool. Use when the user asks to run, write, fuzz, or check a Fuzzmark test, build a journey through a site, scan a site for pages and form fields, review visual changes against baselines, or approve baselines. Covers the mcp__fuzzmark__* tool order, how to read verdicts, and the safety rules.
---

# Fuzzmark QA workflow

The `fuzzmark` MCP tools (`mcp__fuzzmark__<name>`) drive the Fuzzmark engine.
Call them as tools, not as shell commands, and don't fall back to the
`fuzzmark` CLI. Their descriptions cover parameters; this is the order to use
them in and the rules that go with them.

## Order

1. `open_project` on the project.json (or its folder). Every later call uses it.
2. Find the test:
   - Existing test: `list_tests`.
   - New test: `scan_site` (if the project has no scan) → `list_pages` →
     `extract_fields` / `extract_ctas` on the page → `suggest_values` →
     `save_test`. Fix and resave if the engine rejects it. A long value
     comes as a `value_ref`; put that on the fill step or variant override in
     place of `value`. Name each capture after its test (`contact-email-after-submit`,
     not `after-submit`): every test in a project shares one baselines folder,
     so a capture name another test already uses is refused. Rename your own
     capture; never edit the other test.
   - A page the user names that `list_pages` doesn't have (a landing page,
     a form no link reaches): add it with `add_page`, then read it like any
     scanned page. Never guess selectors for a page the scan hasn't seen.
     `list_pages` tags such pages with `source`: `added` or `sitemap`.
   - New test for one form: `starter_test` on the page drafts it (see
     Starter tests below).
   - A path through the site (log in, choose a link, scroll, open an item):
     a journey (see Journeys below).
3. `run_test`. If it comes back still running, call `wait_job` with its
   `job_id` until it finishes.
4. Read the report. For every capture in `needs_review`, call `view_capture`
   (the `diff` kind shows what moved, `baseline` shows the approved image)
   before describing the change. Don't describe a change you haven't looked at.

`engine_status` shows `source=shared` when the desktop app is open: jobs you
start appear there and the user can watch them live. Say so when it applies.
When the user refers to what they see or selected in the app ("approve the
ones I picked", "what am I looking at"), call `get_review_state`: it shows the
report open in the app, the captures and variants selected there, and recent
approvals (`undone` marks one the user took back: it no longer stands).

## Visual verdicts

- `pass`: matches the baseline.
- `size-shift`: the whole page shifted or scaled slightly (font metrics, a
  pixel of padding) but lines up once aligned. Usually benign; still look.
- `content-change`: layout intact, pixels inside blocks changed (text, color).
- `layout-break`: blocks moved, appeared, or disappeared. Usually the most
  serious.
- `no-baseline`: nothing approved yet. Not a failure; it means the capture is
  new and can be approved once the user has looked at it.

## Expectations and outcomes

- **Fuzz one field at a time.** Give one field the fuzz value and every other
  field a known-good value, so a rejection is never blamed on the wrong
  field. For more than one value on a form, save one test with variants (see
  below), not one test per value.
- **`expect`** on a fill or an override comes from the suggestion's `expect`. Copy it
  exactly; when a suggestion has none, leave it off. Never decide yourself
  whether a site should accept a value.
- **Outcome verdicts** (in `findings` and `undetermined`):
  - `accepted-invalid`: the site took a value it should have refused. A bug.
  - `rejected-valid`: the site refused a value a real user could enter (a
    plus-addressed email, an international phone number). A bug: real
    signups or leads get lost.
  - `error`: a 5xx response or CMS error screen after the submit. A bug,
    whatever was expected.
  - `undetermined`: the engine couldn't tell, and doesn't guess. Report the
    `reason`. For `no-signal`, the user can set a success selector or
    success text on the project in the app; you don't set it.
- **`novalidate`** on a test turns off the browser's own form validation, so
  outcomes show what the server does. Suggest it when the browser blocks a
  value and the user wants the server checked too.
- **Expect steps** (`"kind": "expect"`) check a URL, text, element, field
  state, response status, or console errors. A failure is `assertion-failed`
  in `failed_assertions`; the run goes on.

## Variants

One test can try many values: its `flow` runs first as written, then once per
entry in `variants`, each in a fresh browser context. Every run submits the
form, so say how many submissions there will be before starting a long one.

- **The flow is the control.** Fill every field with a known-good value and put
  no `expect` in the flow. If the engine refuses a known-good value or the
  form rejects it, ask the user for one that works.
- **Each variant changes one field.** Name it `<field>-<what>`, like
  `email-no-at`, and put the suggestion's value and `expect` on its override.
- **Selects, checkboxes, and radios** are fuzzed with an `interact` override,
  not `fill`. The flow chooses a known-good option, checks a required box, and
  selects one radio with `interact` steps. A variant's `interact` maps that
  step's selector (for a radio, the radio the flow selects) to the chip's
  `interact` from `suggest_values`, with the chip's `expect` copied beside it:
  `{"#consent": {"action": "uncheck", "expect": "rejected"}}`. Use only the
  options and radios the chips give. Never add an option to a select or write
  one yourself: a chip with `needs_novalidate` runs only on a test with
  `novalidate`, so ask the user before setting it. Without it the variant
  stops with `option-not-offered`; a radio outside the flow's group stops with
  `radio-not-in-group`.
- **Reading the report.** `variant_counts` counts every row, the control
  (`default`) included. `entries` lists only captures that don't pass, and
  long lists are capped with a `_total`. The grid in `report_html` has every
  row; point the user there for the full picture.
- **`control-rejected`** means the form refused the flow's own values, so
  nothing can be said about the variant's value. The known-good values need
  fixing, not the site. A `rejected-valid` finding on `default` is the same
  thing: its `evidence` names the field, so check that value before calling it
  a bug. Fix the values and run again; `run_test` with `variants: ["default"]`
  checks the control alone.
- **Skipped variants** were not run because the site's spam limit or flood
  control was spent. Report how many and the reason (`skipped_by_reason`);
  they are not passes. **Stopped variants** could not finish the flow, often
  because a refused value never reaches the next page; report the step.
- **A stopped flow.** When the report has `stops` with a `stop_note`, the
  flow as written could not finish, so the run failed: report the step, the
  reason, and the page's URL. The report shows the page it stopped on. Any
  variants were skipped as `control-stopped`.
- **Captures belong to a variant.** Pass `variant` to `view_capture`; without
  it you see the control's. `approve_baseline` approves only the control's
  captures unless you pass `variants`. Name a variant there only after the
  user has seen that variant's captures and said yes.

## Starter tests

`starter_test` drafts a test for one form: a known-good value for each
field, the form's submit button, a capture, and a variant per suggestion
with an expected outcome. Nothing is saved or run. A page with several
forms answers with `forms`: ask the user which one, or pick the one they
named, and call again with `form`.

Before saving or running a draft, show the user each field's control value
and `submits`, the number of times a run submits the form (the control plus
one per variant), and say that every submit is real. Fix a control value
the user says won't pass. Then `save_test` with the draft's `test` and
`run_test`. A value shown as a `value_ref` stays a `value_ref`.

A textarea's control value comes with `"unique": true`: each run adds a
mark to it (` fz-` and 8 digits), new every time and masked in captures,
so a site that refuses text it has
seen (WordPress turns down a repeated comment) judges each variant on its
own value instead of coming back `duplicate`. Keep it when you save the
draft or walk its steps. Add it yourself to another known-good text value
a site may refuse twice, never with `expect`. Reports show the value
without the mark.

## Journeys

A journey is a test whose flow crosses pages; it is saved, run, and reported
like any test. Build one by walking the site, never by writing a flow from
memory:

1. `journey_ideas` lists up to 5 paths the scan suggests. Use one when it
   fits what the user asked for; otherwise start from the page they named.
2. `start_walk` opens a live browser on a page of the site (the base URL
   by default), with the project's saved login. It returns the page's
   links, buttons, and fields with their selectors and a screenshot path;
   pass that path to `view_capture` when you need to see the page.
3. Add a capture for the page with `walk_step` (`{"kind": "capture",
   "name": "<journey>-<n>-<page>"}`, like `blog-tour-2-posts`), then run the
   next step: click a link, fill, choose, or scroll (`{"kind": "scroll",
   "to": "bottom"}` loads a lazy list). Every step's selector must come from
   the page the last `start_walk` or `walk_step` returned. For a list item,
   its `selector` follows that item on every run and its captures stay
   comparable; its `position_selector` follows whichever item holds that
   place, such as the newest post. Use the item unless the user wants the
   position. For a page no link reaches, go there with `{"kind": "visit",
   "url": "<full address>"}`; prefer a link when the page has one, since a
   visitor would click it. Another origin, a login page, and pages like
   logout are refused, and the walk stays where it was.
4. Capture every new page the same way.
5. To test a form at the end, call `starter_test` with the `walk_id`, show
   the user its values and submit count as above, then run its fill,
   interact, and click steps with `walk_step` (not its visit or capture)
   and capture the page after the submit.
6. `close_walk` returns the journey. Save it with `save_test` as
   `{"name", "flow": journey}`, plus the starter draft's `variants` if you
   tested a form, then `run_test`.

A walk follows the environment guard like a run: on production it follows
links but refuses submits and security values. A submit in a walk really
sends the form, so the non-local host rule below applies to walks too. A
walk closes itself after 15 idle minutes; start a new one if a step says
it is closed.

## Security findings

Security values (the `security` category) carry a `{fzm}` placeholder. The
runner swaps it for a token that names the test, variant, and field, so the
oracles can tell which payload landed. The payloads call a function that only
Fuzzmark's browser defines: they never open a dialog or reach another host.

- **Copy security values exactly** as `suggest_values` gives them, through
  `value_ref` when they come as one. Never write a payload of your own and
  never edit a security value: only the table rows are tokened and guarded,
  so a hand-written payload is neither judged nor refused on production.
- **Kinds.** `script-executed`: the payload's script ran. `markup-injected`:
  it reached the page as markup, even if nothing ran. `sql-error`: a
  database error appeared after the submit that sent it; `rule` names the
  error. Each is a bug.
- **Report each finding** with its kind, field (`selector`), payload
  (`label` and `value`), and page (`url`), plus the variant. A `stored`
  finding fired on a later page than the one it was filled on (a
  submissions list, say) or came from an earlier run: say which page it
  fired on. One without a `selector` carries a token this run did not fill.
- **`clean` is not safe.** A grid row marked `clean` filled a payload and no
  oracle fired. Never tell the user a field is secure or not vulnerable.
- **`dialogs`** are dialogs the page opened by itself, such as a confirm on
  submit. They are not findings; list them only if the user asks.

## Other run results

Console errors, page errors, and failed requests are separate from visual
verdicts. A run can pass visually and still have them; report them in their
own section. `spam_checks` means a honeypot made the run wait and resubmit.

## Safety

- **Non-local hosts.** Local means `file://`, `localhost`, loopback
  addresses (`127.0.0.1`, `::1`), `*.ddev.site`, `*.test`, and `*.local`.
  For any other host, confirm with the user before running a test that
  fills fuzz values or submits a form, and before running any security
  payload. The payloads are really submitted to that site. The same goes
  for a walk step that submits a form.
- **Environment guard.** `open_project` and each report show the target's
  `environment` (`local`, `staging`, `production`). Unknown hosts count as
  production, and on production the engine refuses tests that submit forms
  or fill security payloads. When `run_test` is refused, tell the user the
  refusal as written. Never change the project's `environment`, and never
  run the `fuzzmark` CLI with `--allow-submit` or `--allow-security`
  yourself: whether to fuzz a production site is the user's decision. The
  user can mark the environment on the app's project screen.
- **Form vendors.** On every environment, the engine blocks requests that
  would send data to a known form vendor (HubSpot, Marketo, Pardot, and
  similar), since those land in the vendor's production portal. They show
  up in `blocked_requests`, and an expectation they affected is
  `undetermined` with reason `vendor-blocked`. Tell the user which vendor was
  blocked; never run the CLI with `--allow-vendor-submit` yourself. A portal
  the user names in the project's `vendor_sandboxes` is let through and
  listed in `sandbox_requests`; only the user edits that list, in the app's
  project screen or the project file, so never add an entry yourself.
- **Logins.** When a scan's `login_note` says pages need a login or the saved
  login has expired, tell the user to log in on the app's project screen, then
  scan again. Never ask for a password, fill in a login form to get past it,
  or read the session file. With a saved login, scans and tests act as that
  account: say so before submitting forms.
- **Approving baselines.** Never call `approve_baseline` until the user has
  seen the captures (show them with `view_capture`) and said yes. Name the
  captures you are approving, and pass `captures` when approving only some
  and `variants` for any variant's.
- **Watching.** If the user wants to watch, pass `headed=true` to `run_test`
  or `scan_site`.
- **Selectors.** Use only selectors returned by `extract_fields`,
  `extract_ctas`, `starter_test`, `journey_ideas`, or the walk's current
  page. Never write CSS selectors yourself.

## Final answer

1. Outcome first: passed, N need review, N findings, or errored. With
   variants, also how many ran, stopped, and were skipped.
2. Security findings, each with its kind, variant if any, field, payload,
   and page, and where a stored one fired. Say how many rows were `clean`
   and that clean is not proof.
3. Findings, each with the variant if any, field, value (or its `change`, what
   a choice variant did), expected and actual outcome, and the signal that
   decided it; then failed expect steps; then undetermined
   outcomes with their reasons.
4. Each capture that needs review, with what changed (from what you saw in
   `view_capture`).
5. Console errors, page errors, failed requests, if any.
6. The `report_html` path.
