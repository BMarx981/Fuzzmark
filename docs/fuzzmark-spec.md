# Fuzzmark — Product Specification

**Name:** Fuzzmark
**Document status:** Draft v1
**Owner:** Brian / Hawkstreak Studio

---

## 1. Summary

The app is a self-hosted desktop tool that lets anyone point at a website — a local development site or a live URL — automatically discover its pages and forms, and run repeatable tests that combine **form-input fuzzing** with **visual-regression checking**. It captures each screen as it interacts with the site, compares those screens against an approved baseline, and surfaces both visual changes and runtime errors in a reviewable report.

Its distinguishing idea is **scan-first authoring**: instead of requiring the user to write tests before they know what to check, the app crawls the target, extracts every form field, and presents rule-based QA suggestions ("fuzzing chips") beside each field. The user assembles tests by accepting, editing, or ignoring those suggestions. This takes a user from a bare URL to a running test suite without writing a line of test code.

All comparison and suggestion logic is **deterministic and rule-based**. There is no AI agent operating inside the app or inside the site under test.

---

## 2. Positioning and target user

**Primary user:** small teams, solo developers, and digital agencies that ship content-managed sites (Drupal, WordPress, and similar) and have no dedicated QA engineer. These users feel two pains acutely: they don't have time to author test suites from scratch, and CMS theme or content changes silently break layouts at specific breakpoints.

**The wedge:** competing tools (Playwright, Cypress, Applitools, Percy, mabl, BrowserStack) are strong at *running* or *diffing* tests but nearly all assume the user has already authored the tests. The app inverts that: discovery and suggestion come first. That is the feature users will remember and the reason to choose it.

**Explicit non-goal of the positioning:** the app does not try to out-feature the incumbents on scale, cloud orchestration, or CI integration in early versions. It wins on time-to-first-test for people who currently have zero tests.

---

## 3. Core concepts and glossary

| Term | Meaning |
|---|---|
| **Target** | A website under test, identified by a base URL. Either a local dev site or a live site. |
| **Project** | A saved configuration for one target: its base URL, scan results, tests, masks, and baselines. |
| **Scan** | The crawl-and-extract pass that discovers pages and the form fields on them. |
| **Page** | A single discovered URL within a target. |
| **Field** | An interactive form control on a page (`input`, `select`, `textarea`) with its extracted metadata. |
| **Suggestion** | A rule-generated candidate test value for a field (e.g. an over-length string, an injection payload). Shown as a chip. |
| **Test** | A named flow plus, for each field involved, a chosen value or a deliberate empty. |
| **Flow** | The ordered sequence of steps a test performs (visit page, fill fields, submit, capture). |
| **Run** | One execution of a test or set of tests, producing captures and a verdict per step. |
| **Baseline** | The approved reference screenshot for a given step, viewport, and target state. |
| **Verdict** | The classification of a captured screen against its baseline (pass, size-shift, content-change, layout-break, error). |
| **Mask** | A region or DOM selector excluded from comparison to ignore legitimately dynamic content. |
| **Report** | The reviewable output of a run: captures, diffs, verdicts, and collected errors. |

---

## 4. System architecture

Two cooperating processes on the user's machine, no cloud dependency:

**Engine (local service).** Owns crawling, field extraction, suggestion generation, browser driving, screen capture, error collection, image comparison, and the baseline store. This is where the computer-vision work lives. Runs as a local process exposing a local HTTP/WebSocket API.

**Frontend (desktop app).** The user-facing application: project management, the scan view, the test builder with the suggestion panel, run controls, and the diff review interface. Communicates with the engine over the local API only.

**Site under test.** Driven externally through a real browser (web) or device simulator (mobile, later phase). The app never injects an agent, SDK, or instrumentation into the site. Authentication, when needed, is handled by replaying a saved browser session captured once by the user.

This split keeps the heavy automation and CV in the runtime best suited to them while keeping the interface in a single cross-platform desktop codebase.

---

## 5. Functional specification

### 5.1 Scanner

- Accepts a base URL (local or live) plus crawl bounds.
- Honors `robots.txt` and a user-configurable rate limit.
- Produces a **site map**: the set of reachable pages with their titles and link graph.
- Returns control to the user for selection; the user chooses which discovered pages enter the project. The scanner never auto-tests everything it finds.

**Default crawl bounds.** The primary risk crawling content-managed sites is not volume but *crawler traps*: faceted search and filters produce near-infinite URL permutations, calendars expose endless navigation links, and pagination can run unbounded. Defaults are therefore conservative, trap-aware, and never destructive:

| Bound | Default | Notes |
|---|---|---|
| Max depth | 3 | Link-hops from the start URL; covers most small-site templates. |
| Max pages | 50 | Soft cap, user-raisable; guarantees a fast first scan. |
| Scope | same-origin only | No wandering to external domains. |
| `robots.txt` | respected | One-click override for local dev. |
| URL de-duplication | on | Normalize URLs (strip fragments and tracking params, collapse query-string variants); key on normalized path so one template is not captured many times. |
| Exclude list | starter set shipped | Logout/session-destroying links (path or `action=logout` query), admin destructive actions (delete/edit/clone, plus WordPress-style `action=trash/delete/deactivate` queries), GET links carrying a CSRF token (`_wpnonce`, `token`), links that run cron (Drupal `/cron/<key>`, `wp-cron.php`), WordPress plugin and theme directory browsing, code editors, and theme previews (endless pages, and previews that write to the database), faceted-filter query params, pagination beyond a small N (`?page=N` or `/page/N/`). |
| Rate limit | modest for live, relaxed for local | Avoids hammering production. |

The principle: a first scan is fast, safe, and non-destructive by default; the user raises limits deliberately.

**Scanning behind a login.** A project can hold a saved login, captured by the user in a browser window the engine opens, and a scan with one starts from both the base URL and the page the login led to, since public pages often don't link to the account area. A page that redirects to a login, or answers 401 or 403, is marked as such and left unselected, so a login form is never mistaken for the page behind it. If the page the login led to asks for a login again, the scan reports the login as expired.

### 5.2 Field extractor

For each selected page, parse the rendered DOM and emit, per interactive control:

- Control kind (`input`, `select`, `textarea`) and `type` attribute.
- `name` / `id` and the associated `<label>` text.
- Validation metadata: `required`, `maxlength`, `minlength`, `min`, `max`, `step`, `pattern`, `accept`.
- For `select`: the option set.
- A stable selector for later driving, preferring accessibility-friendly anchors over brittle positional ones. Ids the CMS or framework generates per request (Drupal `--2` / `--<random>` suffixes, React `useId`, UUIDs) are not used as anchors; Drupal's `data-drupal-selector`, `name`, and `name` + `value` are tried first, scoped under a stable ancestor when they clash. Links, which rarely carry a name or value, anchor on `aria-label` and the href: per-request tokens and tracking parameters are cut off and the rest matched as a prefix, and an absolute link to the site's own host drops its origin so the selector holds after the project's `base_url` changes. A repeated href is scoped under a stable ancestor or a unique landmark (`header`, `footer`, `main`, `nav[aria-label=…]`), then narrowed by the link text with Playwright's `:has-text()`; only then does a tag chain add `:nth-child`, at as few steps as it can.

Controls the driver cannot act on are skipped: invisible ones (empty box or `visibility:hidden`, including closed `<details>`), and spam-trap honeypots no human fills (CMS honeypot modules, off-screen, transparent, or 1px text inputs, "leave this blank" labels), since filling one gets the submission rejected as spam.

The extractor output is the input to the suggestion engine and the raw material the user composes tests from.

### 5.3 Suggestion engine (differentiator)

Pure rule-based generation, keyed off field type and validation metadata. No model. The engine encodes standard QA practice — boundary-value analysis, equivalence partitioning, injection and internationalization probes — as lookup tables. Each suggestion carries a **category** so the UI can group and color them.

Suggestion categories:

| Category | Purpose | Representative values |
|---|---|---|
| **Empty / required** | Probe required-field handling | blank, whitespace-only |
| **Boundary** | Test length and numeric limits | one under `maxlength`, exactly at, one over; `min`-1, `min`, `max`, `max`+1 |
| **Format-invalid** | Test format validation | malformed email, letters in numeric field, impossible date |
| **Format-valid** | Confirm the happy path | a well-formed value matching `type`/`pattern` |
| **Security** | Probe injection handling | script-tag payload, SQL-style payload, `javascript:` URL |
| **Internationalization** | Probe encoding and direction | emoji, RTL text, CJK characters, accented Latin |
| **Type-specific** | Domain quirks per field type | leading-zero numbers, plus-addressed email, international phone formats |

Type-to-suggestion mapping is table-driven and extensible: adding support for a new field type means adding a table row, not new logic. Checkboxes (ARIA switches included) and radios get `choice` suggestions instead of typed values: a checkbox gets checked and unchecked (unchecked expects `rejected` when the box is required), and a radio gets every other radio in its `name` group, each expecting `accepted`, then none chosen (expecting `rejected` when the group is required). Each choice suggestion, and each select suggestion, carries the interact override a variant applies (item 16). A select gets its options and its placeholder, with no blank or whitespace rows, and a value not in its options, which expects `rejected` and is marked as needing `novalidate`. File inputs get no suggestions. `choice` is not a category custom tables can use. The **curated built-in tables are the product's selling point and ship in the MVP** — a strong, opinionated default set out of the box. User-authored custom tables are a later phase, not a v1 requirement.

**Input model.** Manual entry is the baseline behavior, not a fallback. Every field accepts a free-typed value from the user at any point, whether or not any suggestion is involved. Suggestions are optional shortcuts layered on top of that:

- A field always presents an editable value input.
- Suggestions appear alongside as chips; selecting one is a one-click way to *populate* the field's value.
- A selected suggestion is never locked. Once applied it becomes an ordinary editable value the user can modify, replace, or clear — selecting a chip and then editing the result is a normal, expected path.
- The user can ignore suggestions entirely and type their own value, or mark the field deliberately empty.

The chip is a convenience for getting a good value into the field fast; the field's value is always the user's to edit.

### 5.4 Test and data model

A **test** is a named flow. A **flow** is an ordered list of steps. Step kinds:

- **Visit** a page.
- **Fill** a field with a chosen value (or explicit empty).
- **Interact** (click a button, toggle, select an option).
- **Submit** a form.
- **Wait** a fixed number of seconds (for time-based spam protection on forms).
- **Capture** the current screen.

The same flow with different field values is a different case. This is the core of how the user expresses "each test has these fields filled or left empty." A test may carry **variants**: the flow holds known-good values, and each variant names fill steps by selector and gives them other values with their own expected outcomes, so one test covers many values (see §11, item 11). Tests are saved per project and re-runnable.

**Storage format.** Tests are stored as **JSON** — one human-readable, hand-editable file per test (or per suite). The format is the single source of truth: a user can edit a test in place in the app, edit the JSON directly in an editor, commit it to version control, or run it through the app, and all paths operate on the same file. The schema is stable and documented so direct editing is safe — see [`test-json-schema.md`](test-json-schema.md) for the field-by-field reference.

### 5.5 Driver

- **Web:** a headless-capable real browser engine drives any URL regardless of backend framework, because it operates on rendered output, not source. Auto-waits for network and DOM stability before capture.
- **Mobile (later phase):** device simulator driving via OS-level screenshot and input tooling, no app instrumentation.

### 5.6 Capture

- Full-page or element screenshots at each capture step.
- Collection of console output, uncaught exceptions, and failed network requests during the run.
- Detection of framework error states (e.g. server error pages, CMS error screens) as a distinct signal feeding the **error** verdict.

### 5.7 Comparison engine

A tiered pipeline, cheapest checks first, producing a verdict and a visual heatmap per captured step:

1. **Normalize** — resize to baseline dimensions and normalize color so DPI/scale differences do not register as changes.
2. **Align** — feature-match to find a global transform. If a small translation or scale explains most of the difference, classify as **size-shift** rather than a content regression.
3. **Perceptual diff** — anti-aliasing-aware pixel diff plus a structural-similarity score; catches color and content changes as **content-change**.
4. **Structural diff** — detect element bounding boxes and compare layout structure; distinguishes a broken layout (**layout-break**) from a mere text change.
5. **Masks** — exclude user-defined dynamic regions, by DOM selector (preferred, survives layout shifts) or by region, before scoring.

Verdicts: `pass`, `size-shift`, `content-change`, `layout-break`, `error`. Thresholds are tunable per project.

### 5.8 Baseline store

- Baselines stored as image files keyed by **capture name + viewport**, and for a variant's captures also by **test + variant**:
  - the flow as written: `<baselines>[/<viewport>]/<name>.png`
  - a variant: `<baselines>[/<viewport>]/@<test>/<variant>/<name>.png`
- Approval can be narrowed by capture name and by variant, with `default` naming the flow as written.
- No two tests in a project share a baseline key: saving, running against the project's baselines, and approving refuse a test whose capture would use another test's file (see §11, item 13).
- Stored in a version-controllable directory layout so baselines live alongside the project in source control.
- Approving an intentional change writes a new baseline; the diff against the previous one is preserved in history by the user's VCS.

### 5.9 Reporting and review

- Per-step result with side-by-side baseline/capture, an overlay slider, and a difference heatmap.
- A panel listing collected console errors, exceptions, failed requests, and detected error states.
- Per-step approve action that promotes a capture to the new baseline.
- Run summary: counts by verdict, with fast navigation to failures first.
- For a test with variants, a grid first: one row per variant, grouped by field, with the value, expected and actual outcome, visual verdict, and errors. Captures are then grouped by variant.

---

## 6. User workflow

1. **Create a project** by entering a target base URL (local or live).
2. **Scan** — the app crawls within bounds and shows the discovered site map.
3. **Select pages** to bring into the project.
4. **Build tests** — for each page, the extracted fields appear with suggestion chips alongside. The user assembles flows: visit, fill (accept a suggestion / edit / type / leave empty), interact, submit, capture.
5. **Define masks** for known dynamic regions.
6. **Run** the test or suite.
7. **Review** the report: diffs, verdicts, errors. Approve intended changes to update baselines; investigate regressions.
8. **Re-run** later against a new build to catch what moved.

---

## 7. UI / UX design

### 7.1 Principles

- **Clean, calm, and legible.** A QA tool is read closely under pressure; clarity beats decoration. Generous whitespace, a restrained palette, strong typographic hierarchy.
- **The field-suggestion panel is the signature surface.** It should feel immediate and a little delightful — chips that invite clicking, clearly color-coded by category, with the dangerous ones (security, boundary) visually distinct from the safe ones.
- **Diff review is the second signature surface.** Comparison must be effortless to read: slider and side-by-side modes, a heatmap toggle, and failures surfaced first.
- **Progressive disclosure.** A first-time user sees URL → Scan → suggestions without configuration. Advanced controls (crawl bounds, thresholds, masks) are present but tucked away until wanted.

### 7.2 Primary screens

1. **Projects / home.** List of saved projects with last-run status at a glance. Prominent "New project" entry taking just a URL.
2. **Scan view.** Progress while crawling, then the discovered site map as a selectable list or graph. Crawl-bound controls available but collapsed by default.
3. **Test builder.** A two-region layout: the flow being assembled on one side; the current page's extracted fields on the other. Each field shows an editable value input as its primary control, with suggestion chips alongside. The user can type directly into any field at any time. Selecting a chip populates that field's input with the suggestion's value, which then remains fully editable in place — chips are a fast way to fill the input, never a replacement for it.
4. **Run view.** Live progress of the executing flow with the screen being captured visible as it goes.
5. **Report / review.** Per-step results, verdict-first ordering, the side-by-side / slider / heatmap diff viewer, and the error panel. Approve-baseline actions inline.

### 7.3 Visual direction

- Neutral base surface with a single confident accent color for primary actions.
- A small, consistent verdict color language reused everywhere: pass, size-shift, content-change, layout-break, error each get one fixed hue and icon, so a user learns the vocabulary once.
- Suggestion categories get their own consistent secondary palette, distinct from the verdict palette to avoid confusion.
- Typography: one clear UI typeface; a monospaced face for field values, selectors, and payloads so test data reads unambiguously.
- Dark and light themes from the outset, since QA work happens in long sessions.

---

## 8. Technology stack and rationale

**Engine: Python.** Strongest single-runtime pairing of browser automation and computer vision. Browser driving, simulator driving, and the image-analysis libraries all have first-class support, and the CV tooling materially exceeds the alternatives. This is where comparison quality is won.

**Frontend: Flutter desktop.** One cross-platform native codebase (macOS first, with Windows/Linux reachable), in the owner's strongest stack. Talks to the engine over the local API. Delivers the "anyone can download and run it" goal as a clean local desktop app.

**Communication:** local HTTP/WebSocket between frontend and engine.

**Rejected alternative:** an all-TypeScript/Electron single binary. Easier to package, but weaker computer-vision libraries and less-documented simulator driving. For a tool whose entire value is comparison quality and field intelligence, that trade is wrong.

---

## 9. Data model sketch

```
Project
  id, name, base_url, created_at
  scan: { pages[], crawl_bounds }
  viewports[]
  masks[]            (per page or global; selector or region)
  tests[]
  baselines/         (directory, VCS-tracked)

Page
  url, title, fields[]

Field
  selector, kind, type, name, label
  validation: { required, maxlength, minlength, min, max, step, pattern, accept }
  options[]          (for select)

Suggestion
  field_ref, category, value, label

Test
  id, name, flow[]
  variants[]         (id, fill: { selector: { value, expect } })

FlowStep
  kind             (visit | fill | interact | submit | capture)
  page_ref, field_ref, value, interaction

Run
  id, test_ref, started_at
  results[]        (per capture step)

Result
  step_ref, viewport, verdict, capture_path, baseline_path, diff_path
  errors[]
```

---

## 10. MVP scope and non-goals

### 10.1 In scope for MVP

The smallest build that proves the wedge is real:

1. One target URL, **single page** (no crawl yet).
2. Scan that page and extract its form fields.
3. Suggestion engine for the **common field types** (text, email, number, tel, select).
4. Fill, submit, capture, and collect console errors.
5. Basic visual diff and a reviewable report.

The MVP succeeds if pointing it at a real form and seeing per-field suggestions appear feels obviously useful. If it does, the rest layers onto a proven core. If it doesn't, that is learned in weeks rather than months.

### 10.2 Definition of done — MVP diff quality

Measured against a small fixture set: a few known-stable pages plus a few with deliberately injected changes (a moved button, a broken breakpoint, a color change, a text change, an added element). Two gates:

- **No false positives:** 20 consecutive captures of the same unchanged page all return `pass`. This flakiness gate is the one that sinks these tools in practice.
- **Catches the obvious:** every injected regression returns a non-`pass` verdict — 100% catch on deliberate breakage.

The MVP bar is **catch, not classify**. Correctly distinguishing size-shift from layout-break is Phase 3 work; the MVP only has to reliably notice a change and reliably stay quiet on identical input, using a single tunable threshold. If no single threshold separates the stable set from the changed set, that is the signal that the alignment and structural passes are needed — i.e. the trigger to begin Phase 3.

### 10.3 Explicit non-goals for MVP

- Full-site crawling (single page only at first).
- Authenticated / logged-in testing.
- Multi-viewport matrix.
- Dynamic-content masking.
- Mobile / simulator support.
- The polished Flutter UI (a minimal interface or generated report suffices to validate the core).
- Accounts, cloud, multi-tenant, or CI integration of any kind.

---

## 11. Phase ladder

1. **MVP** — single-page scan, the curated suggestion tables for common types, fill/submit/capture, basic diff, report.
2. **Crawl** — multi-page discovery, site map, page selection.
3. **Robustness** — alignment + structural diff + masks; the smart verdict classification.
4. **Breadth** — multi-viewport matrix; full suggestion-category coverage; user-extensible suggestion tables; authenticated sessions.
5. **Frontend** — the polished Flutter desktop app: projects, scan view, test builder with the suggestion panel, run view, diff review.
6. **Component coverage** — widen passive extraction beyond native `input/select/textarea`: ARIA-role widgets (`combobox`, `listbox`, `textbox`, `switch`, `checkbox`, `radio`, `spinbutton`), `contenteditable` editors, shadow-DOM piercing, and same-origin iframe recursion. Closes the gap for component-library and web-component sites (Radix, Headless UI, MUI, Stencil, Lit).
7. **Interaction discovery** — active extraction pass that clicks reveal-triggers (elements toggling `aria-expanded`, dialog openers, "Add another" buttons, multi-step wizards) and re-extracts, plus first-class CTA/button modeling for click-driven flows. Bounded and idempotent so a scan stays deterministic.
8. **Mobile** — simulator-driven capture and comparison for native apps.
9. **Agent interface** — a Claude agent runs tests through the engine while the user chats with it, and the desktop app shows that work live. Steps: engine discovery file + bearer token + job listing; an MCP bridge (`fuzzmark mcp`) with read-only tools; run/report/view-capture tools; authoring tools (save test, scan, approve baseline behind a user prompt); a workflow skill; the app attaching to agent-started jobs. An in-app chat panel is deferred until these prove useful.
10. **Findings** — turn "looks different from last time" into "here is a bug", and make fuzzing safe to point at a client's site. Visual diff alone cannot tell that a form has always accepted invalid input, and a first run has no baseline to compare against. Steps, safety first so nothing more aggressive lands before the guard:
    1. **Environment guard.** Projects carry an `environment` (`local`, `staging`, `production`). `localhost`, `*.ddev.site`, `*.test`, and `*.local` default to `local`. A curated staging-host table, maintained like the crawl exclude list, defaults known staging hosts to `staging`: `staging.`, `stage.`, and `dev.` subdomains, Pantheon's `dev-` and `test-` `pantheonsite.io` hosts (its `live-` hosts stay `production`), `*.flywheelstaging.com`, and similar. Any other host defaults to `production` until marked otherwise. On `production` the driver refuses `submit` steps unless the run passes `--allow-submit`, and security-category values unless it also passes `--allow-security`; deliberately smoke-testing a live form is a separate decision from sending injection payloads to it. Both are flags, never prompts. Reports and agent summaries show the environment; the agent never sets either flag on its own. The host guard is keyed on the site's host, but embedded third-party forms (HubSpot, Marketo, and similar) post to the vendor, often to the same production portal even from staging. So a curated vendor table, maintained like the staging-host table, names known form vendors, and the driver aborts any request that would send them data, on every environment, unless the run passes `--allow-vendor-submit`. Reads (GET, HEAD, OPTIONS) go through, since embedded forms load that way; the project's own host is never a vendor. Aborted requests are listed as blocked, not failed. Known limit: a vendor reached through the site's own custom domain (a Pardot or Marketo tracker domain) is not recognized.
    2. **Layout-breaking payloads.** Table rows for a long unbroken word, ~5,000-character text, zero-width and combining characters, and long names, plus a rule that offers long-length probes when a field has no `maxlength` (most CMS fields set none). These are the payloads that make fuzzing produce visual findings.
    3. **`expect` steps.** Assertion step kinds: URL, text visible, element visible or hidden, field invalid, submit response status, no console errors. A failed assertion is a new verdict, distinct from the visual verdicts.
    4. **Expected outcomes.** The expectation lives on the `fill` step (`"expect": "rejected"` or `"accepted"`), so later variants can override it without a schema migration. Suggestions set it from category defaults: format-invalid, boundary-over, and empty-on-required are expected rejected; format-valid and exactly-at boundaries accepted. Individual values override their category: plus-addressed email, internationalized domains, and international phone numbers are expected accepted. Security payloads and ambiguous values (leading zeros, negative zero) carry no expectation; whether a payload is escaped is a separate check, not an accept/reject question. Tests fuzz one field at a time, with every other field filled with a known-good value, so a rejection is never blamed on the wrong field.

       After the submit settles (network idle, DOM stable, AJAX included), the driver judges the outcome by the first rule that matches:
       1. A 5xx response or a CMS error screen: `error`. The site crashed on the input, a bug whatever was expected.
       2. The project's success selector or success text is present: `accepted`.
       3. The fuzzed field shows invalid signals: `rejected`, attributed to that field. Signals are `:invalid`, `aria-invalid`, or visible error text tied to the field by structure, not by pixel distance: the field's `aria-describedby` or `aria-errormessage` target, or text inside its wrapper (`.form-item`, `.gfield`, `.wpcf7-form-control-wrap`).
       4. A form-level error region appears (`role="alert"`, `.messages--error`, CF7's response output in its error state): `rejected`, not attributed to a field.
       5. The URL changed or the form was replaced: `accepted`.
       6. Otherwise: `undetermined`, shown with its screenshot and a prompt to set a success selector. The tool does not guess; a false finding costs more trust than a missed one.

       Only signals that appeared after the submit count: the driver snapshots error signals before submitting, so cookie banners and leftover status messages are ignored. Honeypot waits (`spam_checks`) never count as rejection, and a detected CAPTCHA makes the outcome `undetermined` with that reason. Both mismatch kinds are top-level findings: "accepted invalid input" and "rejected valid input", the second because a form that bounces `user+tag@gmail.com` or a `+44` number silently loses real leads.
    5. **Bypass client-side validation.** An option to set `novalidate` on the form before submitting, so the server's validation is tested and not only the browser's.
    6. **App and agent surfaces.** Expect steps, per-fill expectations, and outcome badges (`accepted`, `rejected`, `undetermined`, `error`) in the test builder and report; the environment setting and success selector on the project screen; the new verdicts and outcomes in the `fuzzmark-qa` skill and MCP tools.

    Data-driven variants were deferred until expected outcomes proved useful; step 4 put the expectation on the `fill` step so they need no schema migration. They are item 11.
11. **Variants** — one test carries many values, so covering a field takes one test instead of one per value. A test keeps one flow, whose fills hold known-good values, plus a `variants` list. Each variant has an `id` and a `fill` object of overrides keyed by selector, each `{"value", "expect"?}`:

    ```json
    "variants": [
      { "id": "email-plus", "fill": { "#edit-mail": { "value": "ada+tag@example.com", "expect": "accepted" } } },
      { "id": "email-no-at", "fill": { "#edit-mail": { "value": "ada.example.com", "expect": "rejected" } } }
    ]
    ```

    The runner runs the flow as written (the default variant, which is the control) and then once per variant, each in a fresh browser context. The report shows a field × value grid of expected outcome, actual outcome, visual verdict, and errors. Steps, rate limits before anything multiplies submits:
    1. **Loader.** `variants` in the Test JSON, validated by `driver/flow.py` like everything else. An `id` matches the viewport-name pattern, is unique, and is not `default`, which names the control. At most 100 variants. Each override names a selector that exactly one `fill` step in the flow fills; an override cannot add a fill, override an `interact`, or change a select option. An override replaces the fill's value and expectation together, so one without `expect` clears it: an expectation belongs to a value. The flow of a test with variants carries no `expect` on its fills, since expectations live on the variants and the flow as written is the known-good control. Every resolved flow passes the whole-flow invariants, so one fill with `expect` per submit holds in each variant; a variant may override other fills too (a known-good value one case needs), but only one override per submit carries `expect`. Because variants key on selectors, not step indexes, inserting or reordering steps changes nothing; a flow edited so that no fill step fills an override's selector, or two do, is refused on load with the variant's id and the selector, never dropped or moved. `resolve_variant(test, id)` is pure, `Test.to_dict` round-trips the list, and `test-json-schema.md` and §5.4 gain the shape.
    2. **Rate limits across contexts.** Viewports already submit one form from several fresh contexts, and variants multiply that. Drupal Honeypot counts failed submissions per account, and per IP for anonymous visitors, over a five-minute window, and raises its limit to 5 + eⁿ − 1 seconds, so a fresh context does not reset it. The runner remembers, per form (the page URL without its query, plus the submit selector), the longest limit Honeypot stated in the run, and in each later context waits until that many seconds plus one have passed since the page loaded before clicking, so later submits do not fail and the limit stops rising. Each such wait is listed in `spam_checks` with outcome `waited_ahead`. Drupal's contact flood control (by default 5 sent messages per visitor per hour) answers with a form-level error that rule 4 would read as a rejection, so a rate-limit text table, maintained like the outcome signal tables, makes that outcome `undetermined` with reason `rate-limited`. Once a form's Honeypot limit passes the 60-second retry cap, or its flood limit is hit, later contexts that would submit it are not started; each is listed in the run's `skipped_runs` (and a `run_skipped` event) with reason `spam-limit` or `rate-limited`, since every further try fails or raises the limit. Skipped runs show in the report, the app's Spam protection panel, and agent summaries, and do not fail `fuzzmark check`. Built on the viewport loop, so it is in place before variants multiply submits.
    3. **Runner.** The control runs first at every viewport, then each variant at every viewport, each in its own context. `--variant <id>` (repeatable) on `fuzzmark run` and `fuzzmark check` runs a subset; the control always runs, and `--variant default` runs it alone, still judged. The guard's preflight checks every resolved flow before the browser starts, and any refusal refuses the whole run, naming the variant, so a run never yields a grid with holes the guard made. Each submit of the control is judged as if it expected `accepted`; where the control was rejected or errored at a submit, every variant's unattributed rejection at that submit is `undetermined` with reason `control-rejected`, because a known-good value elsewhere on the form may be what the form refused. Field-attributed rejections stand, since the fuzzed field itself said why. The control's judgement is anchored on the submit control, not one field, so an error on any field of its form is a rejection that names the field; its outcome carries `control: true`. A step that cannot run in a variant (a later page that a refused value never reaches) stops that variant and keeps its results so far, rather than failing the run; the same failure in the control fails the run, as today. `expect` steps run in the control only, since "Thank you is visible" is false in every expected-rejected variant; per-variant errors are the grid's errors column. Every result item (captures, outcomes, spam checks, blocked and sandbox requests, console errors, failed requests) carries `variant`, absent for the control, and `RunResult.variants` holds one row per variant: its overrides, whether it ran, stopped at a step, or was skipped and why, and its error counts. Captures land at `<out>[/<viewport>]/@<variant>/<name>.png`. Events carry `variant`; `started` lists the ids, and `variant_started`, `variant_finished`, and `variant_skipped` are new. `fuzzmark check` fails on a finding in any variant, including the control, and lists undetermined, stopped, and skipped variants without failing. A test without variants produces today's result shape.
    4. **Baselines.** The control keeps today's key, `<baselines>[/<viewport>]/<name>.png`, so existing tests need no migration. A variant's baseline is `<baselines>[/<viewport>]/@<test>/<variant>/<name>.png`, where `<test>` is the test's name made filename-safe the way runs and reports already are: neither a viewport name nor a baseline file can start with `@`. Approval takes a `variants` filter alongside `captures` (`default` names the control) on the CLI and the approve route; leaving it out approves every variant's captures. The review state takes the variants selected in the app (`selected_variants`) and records the ones approved. Variant ids must differ by more than case, because some disks ignore it. Renaming a test or a variant leaves its old baselines in place and its captures start as `no-baseline`; the engine never deletes a baseline. §5.8 gains the variant key.
    5. **Report.** A `variants` grid in the `Report`: one row per variant, the control first, grouped by the field that carries the expectation (else the first override), with the field, the value (a preview past 80 characters), the expected outcome, the actual outcome and the rule that decided it, the outcome verdict, the visual verdict (the worst across that variant's captures and viewports), error counts, and ran or skipped with the reason. With several viewports, a cell shows one chip per viewport where they differ. `variant_counts` counts rows by outcome verdict, or by why a row has none (`stopped`, `skipped`, `not-judged` without an expectation), so the counts add up to the rows. The HTML report puts the grid first; each row links to that variant's captures and outcome detail. A test without variants renders as today.
    6. **Agent surfaces.** `save_test` takes `variants` and expands a `value_ref` inside an override. `run_test` and the run route take `variants`. `view_capture` and `approve_baseline` take a variant and mean the control when none is named, so a variant's baselines change only when it is named; `approve_baseline` stays behind its prompt. `list_tests` shows each test's variant count, and `get_review_state` the grid rows selected in the app. Summaries stay small whatever the variant count: `variant_counts`; findings and undetermined outcomes capped at `LIST_LIMIT` with a total, each naming its variant; undetermined and skipped variants also counted by reason, and stopped ones listed, capped, with their step; `needs_review` capped with a total; for a test with variants, `entries` holds only non-pass captures, capped; run progress shows variants done of total and caps its capture list. Tests without variants keep today's output. The `fuzzmark-qa` skill: when fuzzing more than one value on a form, save one test with variants rather than one test per value; the flow holds known-good values; ids read `<field>-<what>`; `expect` is still copied from the suggestion, never decided; `control-rejected` means the known-good values need fixing, not that the site is wrong; skipped variants are reported with their reason; approve per variant only after `view_capture`.
    7. **Test builder.** A chip adds itself as a variant and leaves the field's value alone, since the field's value is the control; an empty field also takes the value of a chip expecting `accepted`, so the control starts from a value the form takes. A test without variants is built by typing a value and picking its expected outcome. Each field has "Add all with an expectation", which adds every suggestion for that field that carries one. A variants panel lists the rows (field, editable value, expectation, remove), with ids made from the field name and the suggestion label, de-duplicated. Once any variant exists the per-field expected outcome is off, as the loader requires, and the field values are the control. A test with variants still needs a submit CTA. Saving writes `variants`.
    8. **Run and report screens.** The run screen's grid fills live as variants finish, with the running variant marked, skipped rows and their reason, and Honeypot waits shown on their row. The report screen puts the grid above the captures; selecting rows narrows the captures, outcomes, and errors to those variants, approval acts on the selected rows, and the selection reaches `get_review_state`. Each capture card names its variant, and selecting one for approval selects that capture in that variant: approving sends one call per variant, each naming its captures. Page errors name no variant, so they show whatever rows are picked. A new `integration_test/variants_flow_test.dart` drives builder, run, and report against the Drupal DDEV site.
    9. **Acceptance.** On the local DDEV sites (`fuzzmark-wp` `/contact/`, `fuzzmark-drupal` `/contact`), with and without `novalidate`:
       1. One test per site carrying a variant for every suggestion with an expectation on every text field gives, value for value, the same verdicts as the Phase 10 one-field-at-a-time tests: no false findings, and the same undetermined values for the same reasons.
       2. On Drupal, run anonymously: Honeypot's stated limit rises at most once and later variants wait ahead, and the contact flood limit, if hit, shows as `rate-limited` outcomes and skipped rows, never as `rejected-valid`. Run again with the project's admin login, which bypasses both, for the full grid.
       3. Approve every variant's captures and run again: no non-pass visual verdict in any variant. An existing test without variants still passes against its old baselines, untouched.
       4. The guard: the same project marked `production` refuses a variant test with a security payload before the browser starts, naming the variant; a `file://` fixture with an embedded vendor form shows `vendor-blocked` on each row.
       5. Through the MCP tools, one variant test per site built from `suggest_values` (one override from a `value_ref`), run, reported with every list within `LIST_LIMIT`, and one variant's captures approved after `view_capture`.
       6. `pytest --run-browser`, the smoke test, and the app integration tests (`findings_flow_test`, `login_flow_test`, `variants_flow_test`) pass.

       Fixes found here land in this step's commit, with the spec and CLAUDE.md marking the phase done.

12. **Navigation** — the site's pages become the center of the project screen, so each screen leads to the next one. Today a finished scan ends at a button named after a file, the project screen shows the scan as a path, and nothing ties a test to its page. Built before item 11's step 7, since both change how the user enters and leaves the test builder. One step per commit:
    1. **Leaving the scan.** The save button reads "Save pages and continue"; it saves the selected pages and returns to the project screen, where "New test" is enabled. Leaving the scan screen with a finished scan that isn't saved asks first, and offers to save, to leave without saving, or to stay. A scan with no page that could be saved never asks.
    2. **Pages on the project screen.** The saved scan as a tree built from each page's `parent_url`, each page with its form field count and the tests that visit it. The scanner records the count per page; a page from an older scan shows no count rather than zero. A page the scan saw only as a login or a refusal says that instead of a count. Tests that visit no page in the saved scan, or whose file does not load, are listed apart, so every test stays reachable. Environment, success signal, sandboxes, login, and file path move into a collapsed settings section.
    3. **Opening a page.** A page shows its tests, with "New test" (the builder opens with that page picked), "Run" on each test, and "Open in browser".
    4. **After saving a test.** The builder offers "Run now" alongside returning to the project screen. Saving shows the test's path with "Run now", which closes the builder, opens the run screen, and starts the run, and a button back to where the builder was opened from ("Back to page" or "Back to project"). The save route returns the test's path as the project lists it (`test`), which is what the run route takes.

13. **One baseline per capture** — no two tests in a project use the same baseline file. The flow as written keys its baseline by capture name and viewport only, and every test in a project uses the project's baselines folder, so two tests with a capture of the same name at the same viewport read and write one file: approving one replaces the other's baseline, which then fails or passes against the wrong screenshot. The test builder names every capture `after-fill`, so any two tests built in the app collide. Fixed by refusing the collision rather than changing the key, so no baseline moves and §5.8 stands. Built before item 11's step 7, which rewrites the builder's save. One commit:
    - `baselines/conflicts.py`, browser-free: a test's baseline keys are its baseline paths relative to the baselines folder (each capture at each viewport tag, for the control and every variant), compared without case, since some disks ignore it. Two tests conflict when they share a key. The other tests are the project's `tests`, less the one being saved or run; a test file that does not load is passed over, as the project screen lists it apart.
    - Saving a test through the save route (so `save_test` too) answers 409 when it would share a key with another test in the project, naming the capture, the viewport, and the other test by name and path. Overwriting a test with `force` does not count the file it replaces.
    - When the project has a baselines folder, the run route and `fuzzmark check --project` refuse a test that shares a key before the browser starts, with the same message, since its report would compare against another test's baseline. So do the approve route and `fuzzmark approve --project`, checking the captures being approved: approving is what overwrites the other test's file. `fuzzmark run` compares nothing and is not checked, and neither is a `--baselines` folder other than the project's.
    - The test builder's default capture name is the test's name made filename-safe, and it follows the name field until the user edits it. A 409 on save shows in the builder like any other save error, and the save dialog says that capture names must differ between tests.
    - Existing tests that already share a key are refused until one capture is renamed and approved again. Their old baseline file is left in place.

14. **Security oracles** — say whether a security payload landed, not only that the page looks different. Today the security chips fill `<script>alert(1)</script>` and its kin, and nothing judges them: Playwright dismisses a dialog nobody listens for, an escaped reflection and a live one look alike in a screenshot, and a database error page counts as a rejection. This item adds oracles that watch for an injected payload doing something, using only what a real browser sees, so no agent goes into the site under test. Every oracle is built so that a correctly escaped or refused payload can never trip it; a missed vulnerability is possible, a false finding is not. The environment guard is unchanged: security payloads stay refused on production. One step per commit:
    1. **Tokened payloads.** A security value may carry the placeholder `{fzm}`; the runner replaces it, just before filling, with a token made from the test name, the variant id (`default` for the control), and the selector: `fzm` plus 8 hex characters of their hash. The token is the same on every run, so a payload shown back as text does not change the captures, and a token seen anywhere names the test, variant, and field it came from. The payloads call `__fzm('{fzm}')`, a function the runner defines in its own browser only, and carry a `data-fzm="{fzm}"` attribute: in any other browser, such as an editor viewing a stored submission, a payload that runs throws a `ReferenceError` and shows nothing, and no payload ever opens a dialog or sends a request to another host. The built-in security rows become: a script tag, an image with an `onerror` handler, an attribute breakout (`" autofocus onfocus=...`), a `javascript:` URL, and a quote break for SQL (`{fzm}'"`), alongside the existing SQL-style payload and the URL field's `data:` and `file:` rows. The old literal values (`<script>alert(1)</script>` and the rest) move to a retired list that the guard still refuses on production, so tests saved with them stay guarded. Substitution is a pure function in `driver`; saved tests and `value_ref`s keep the placeholder, the run result records the token per fill, and `test-json-schema.md` gains the placeholder.
    2. **Oracles in the runner.** Three oracles, each a finding with its own kind:
       - `script-executed`: `__fzm` was called with a token, or a dialog opened whose message is the argument of a literal payload filled earlier in that context (an old saved `alert(1)` test, so its dialogs are recorded rather than dismissed unseen). Any other dialog is listed in the run as `dialogs`, never a finding.
       - `markup-injected`: after each settle and at each capture, an element with a token in `data-fzm`, or a link whose `href` starts with `javascript:` and holds a token, is present in the page. This catches payloads that a Content Security Policy or a sanitizer stopped from running but that still reached the page as markup. An escaped reflection is text and never matches.
       - `sql-error`: after a submit that sent a security payload, a database error signature appears that was not on the page before it, read the same way as the outcome rules and from a table maintained like them. Rows come only from messages verified against a real database, and each has a positive test case. The first rows were verified on MariaDB 11.8 (through PDO and `wpdb`) and SQLite (through PDO and Python's `sqlite3`); PostgreSQL and MySQL rows wait until they can be verified on a real server. One submit gives at most one finding, naming every row that matched. A click counts as a submit for this oracle while a security payload waits to be sent, as it does for an expectation.
       Each finding names the variant that was running, the payload's field, variant (`payload_variant`), label, value, and token, the page URL, and the step. It is `stored` when it fires after a later `visit` step than its payload's fill, or before its own fill (a payload left by an earlier run or another variant); a token the run did not fill names no field. The oracles watch every run, so a test that only visits the page where a stored payload shows still finds it. The run result gains `security_findings` and `dialogs`, events gain `security_finding` and `dialog`, the report data carries both lists, and `fuzzmark check` fails on a security finding. A run where no oracle fired and no dialog opened produces today's result shape.
    3. **Report.** A security section above the outcome findings, one card per finding with the evidence (the element or message, the page, the step) and a link to the capture nearest it. In the variant grid, a row whose override is a security payload gets a security verdict instead of `not-judged`: the finding's kind, or `clean`, which means no oracle fired and is not a claim the field is safe. `variant_counts` counts those rows by it.
       The security section opens the report, above the grid and the captures, with a summary chip per kind in the header; cards go worst kind first (`script-executed`, `markup-injected`, `sql-error`), every value in them escaped, a stored one marked, and a token the run did not fill says so. The nearest capture is the first one taken in the finding's variant and viewport at its step or after, else the last one before; captures get anchors only in a report with a finding, so other reports keep today's page. Each variant run records in `security` the selectors it filled with a security payload (the control's own fill steps for the control), left out when there are none, and the grid reads it from there. A row counts as its worst finding's kind, which outranks an outcome verdict; then its outcome verdict; then `clean` for a payload row that ran; a stopped or skipped payload row is never `clean`. A finding counts on whatever row was running when it fired, so a stored one can mark a row without a payload. Each viewport cell carries its own `security` kind. Rows and cells without one leave the key out. Dialogs the page opened itself are listed in their own section, apart from the findings.
    4. **Agent surfaces.** Summaries list security findings first, capped at `LIST_LIMIT` with a total and counted by kind, and say `clean` rows are not proof. The `fuzzmark-qa` skill: report each finding with its field, payload, and page; a stored finding names where it fired; never write payloads of its own or edit a security value, since only the built-in and custom tables' rows are guarded and tokened; on a non-local host, confirm before running any security payload, as today.
       The report summary puts `security_counts`, `security_findings`, and a `security_note` right after the test and environment, worst kind first; each item names the kind, step, page, field, fill step, label, value (a preview when long), token, rule, and evidence, plus `stored` when true and the variant and payload variant in a test with variants. A `clean_note` appears when a grid row is `clean`, and `dialogs` are listed, capped, with the other run lists. Run progress counts `security_findings` by kind and `dialogs` as they arrive. A run without findings, clean rows, or dialogs keeps today's summary. `suggest_values` says to copy security values exactly and never write or edit one; `run_test` names the three kinds first and says `clean` is not proof. The skill gains a Security findings section, and its final answer puts security findings ahead of the outcome findings.
    5. **App.** Security findings in the run and report screens' findings panel, live from `security_finding` events, with stored ones marked; the grid's security verdict; and the test builder showing the payload with its placeholder and explaining the token in the chip's tooltip.
       The findings get a panel of their own at the top of both screens, above the grid, as in the HTML report, with a count pill in the header; worst kind first, each with its field, fill step, payload, page, and evidence, stored ones badged and saying where they fired, and a closing line that a field without a finding is not proven safe. The page's own dialogs are listed under it, apart from the findings. The `security_finding` event carries the whole finding (label, value, fill step, payload variant, evidence) so the live panel matches the report. The grid shows the security verdict above the outcome verdict; a live row turns `clean` only once the run result shows it ran with a payload. Picking grid rows narrows the findings and dialogs too. In the builder, a security chip's tooltip shows the payload with `{fzm}` and what the token is, and a variant whose value holds `{fzm}` says under it that the placeholder becomes a token when the test runs.
    6. **Acceptance.**
       1. Breakage fixtures, one per oracle, each caught on every run: a `file://` page that writes the input into `innerHTML`, one that writes it into an attribute unescaped, one that renders it as a link, a page that shows the input on a second page from `localStorage` (stored), and a local test server that answers a quote with a real MySQL, PostgreSQL, and SQLite error message.
       2. No false findings: the same fixtures with the input escaped or refused, a page whose own `confirm()` opens on submit, and a page that shows a database error before the submit.
       3. On the local DDEV sites, one variant test per site carrying every security payload on every text field, with and without `novalidate`, gives no security finding, and the site's own markup never trips `markup-injected`. Drupal's submissions list and WordPress's Flamingo inbox, visited by the flow after the submit with the project's admin login, give no stored finding.
       4. The guard still refuses every built-in and retired security value on production, before the browser starts.
       The breakage fixtures are `file://` pages in `engine/fixtures/security/`, each taking `?mode=escape` for its safe twin, and `tests/test_security_dod.py` runs them, each run a variant with its own context and token. The database errors come from the fixture server's `/security/` pages with the messages verified in step 2, and MySQL's and PostgreSQL's since item 15. The full gate is 20 runs per caught payload. The tests are marked `gate` and run only with `--run-gate`, at acceptance and after a change to the oracles or the security payloads; a gate run does 3 per payload, and `FUZZMARK_SECURITY_TRIALS=20` runs the full gate. The stored leg on the CMS sites waits until each site has an inbox (Drupal's `contact_storage`, WordPress's Flamingo) and the acceptance projects have a saved admin login; the `file://` stored fixture covers stored findings meanwhile.
       5. Through the MCP tools, a security variant test on a breakage fixture reports its findings with every list within `LIST_LIMIT`.
       6. `pytest --run-browser`, the smoke test, and the app integration tests pass.

       Fixes found here land in this step's commit, with the spec and CLAUDE.md marking the phase done.

    Out of scope: time-based and blind SQL injection, callbacks to an outside host, crawling to find where a stored payload shows up beyond the pages the flow visits, clicking injected links, header and CSP audits, and security payloads on production.

15. **MySQL and PostgreSQL error rows** — the `sql-error` oracle knows only the messages verified in item 14 (MariaDB 11.8, SQLite, and WordPress's wpdb), so a site on MySQL or PostgreSQL that shows its database error after a quote break goes unreported. This item verifies both against real servers and adds rows only for what they say, under item 14's rule: no row without a verified message and a positive test, and no false finding. One commit, after a verification pass:
    1. **Verify.** A throwaway DDEV project in the session's scratch folder, never under `~/Sites`, run once with MySQL 8.0 and once with PostgreSQL 16 (DDEV's `--database` setting; this downloads the two database images, which approving this item allows). A PHP script in the web container sends the quote break (`{fzm}'"` with a real token) and the SQL-style payload through each driver PHP offers for that database: PDO and `mysqli` for MySQL, PDO and the `pg_*` functions for PostgreSQL. It records each message exactly as the driver gives it. The project is deleted afterwards. If a Python driver for either database is installed in the engine's environment, it is verified too; none is installed for this item.
    2. **Rows.** A message an existing row already matches (MySQL's 1064 text matches `mariadb-syntax`'s pattern, if it reads as expected) becomes a verified case of that row, whose description then names MySQL; row names do not change, since findings and reports carry them. A message no row matches gets a new row in `SQL_ERROR_RULES`: PostgreSQL's unterminated quote and PDO's PostgreSQL prefix are the expected ones. Each pattern is as narrow as the verified text allows: words a page could show for other reasons, such as `syntax error` alone, are never a pattern. The fixture server gains `sink=mysql` and `sink=pgsql` answering a quote with the recorded messages, the browser tests and the definition-of-done test cover them caught and escaped, the spec records the verified messages in a Resolved entry, and item 14's note that MySQL and PostgreSQL wait is closed.

    Done: MySQL 8.0's messages are verified cases of `mariadb-syntax` (and `pdo-syntax` through PDO), with no new row; PostgreSQL 16 gets `postgres-unterminated-identifier` and `pdo-pgsql-syntax`. The messages are in the Resolved entry "MySQL and PostgreSQL verified".

16. **Variants for selects, checkboxes, and radios** — a variant can only change a value a `fill` step types, so dropdowns, checkboxes, and radio buttons are never fuzzed per row: the test builder's select chips (each option, the placeholder, a value the list does not offer) have nowhere to go, and a required consent box left unchecked can't be tried. This item lets a variant override an `interact` step, with the same rules as a fill override: the flow is the known-good control, each variant changes one control, and expectations come from suggestions, never from the agent. Clicking a different button, such as "Save draft" instead of "Send", stays out of scope. One step per commit:
    1. **Schema and resolution.** A variant may carry `interact` beside `fill`: `{selector: override}`, where the selector names exactly one `interact` step in the flow. A `select_option` step's override gives another `value`. A `check` or `uncheck` step's override gives the other `action`, or `skip` to leave the control as the page set it. A radio's override gives `select`: the selector of another radio, which the step clicks instead, or `skip` for none chosen. Each override may carry `expect` like a fill override, and an expectation on an interact override is judged after the submit that follows it, as a fill's is. `resolve_variant` applies interact overrides as it does fill overrides; a variant's `fill` may be absent when it has `interact`, but not both. Saved tests without `interact` load and run unchanged. `test-json-schema.md` gains the override shapes.
    2. **Runner.** A radio replacement must be a radio in the same `name` group as the radio the flow selects, checked in the page before the click; anything else stops that variant with a reason, as a missing selector does. A `select_option` value the list does not offer stops the variant with `option-not-offered`, unless the test has `novalidate`: then the runner adds the option to the select just before choosing it, as `novalidate` already removes `maxlength`, so the server's own check is what gets tested. The run result's variant rows record interact overrides beside fill ones, and the grid shows them as the row's field and value.
    3. **Suggestions.** Selects keep today's chips, and "value not in options" expects `rejected`, but only on a test with `novalidate`; without it, the chip says it needs `novalidate`. Checkboxes get "checked" and "unchecked", the latter expecting `rejected` when the box is required. Radio groups get one chip per option, expecting `accepted`, and "none chosen", expecting `rejected` when the group is required. Checkbox and radio chips are their own category, `choice`, so they never mix with typed values; the extractor already gives each option and each radio's group name.
    4. **Agent surfaces.** `save_test` takes interact overrides and refuses one that names no interact step, or an action the step cannot take, word for word as today. Summaries and `get_review_state` show interact overrides as a row's field and value. The `fuzzmark-qa` skill: fuzz a select, checkbox, or radio with an interact override from the suggestion's chip, copying its `expect`; never add an option to a select itself.
    5. **App.** In the builder, select, checkbox, and radio chips add variants, as text chips do; the variants panel edits an interact override's value, action, or chosen radio; the grid and report show them. A "value not in options" chip on a test without `novalidate` says why it is off.
    6. **Acceptance.** Fixture-server pages with a select, a required checkbox, and a required radio group, each validated by the server as well as by the browser: every chip's variant gives the expected outcome, with and without `novalidate`, and every saved test from before this item gives the same result as before. On the local Drupal site, the contact form's "Send yourself a copy" checkbox, checked and unchecked, gives no finding. Changing the WordPress form to add a select, a radio group, or an acceptance box is a change to the user's site, made only with the user's go-ahead.

    Done: every chip's variant gave its expected outcome on the fixture page, saved tests from before this item gave the same results, and the Drupal copy checkbox gave no finding either way. The WordPress form was left as it is, at the user's choice. The results are in the Resolved entry "Choice variants acceptance".

17. **From URL to first test, and journeys** — make it easy to point Fuzzmark at a site, scan it, and start working on its paths at once, where a path is a journey from start to finish: log in, choose a link, scroll the next page, choose something on it, and view its details. Today the first test takes many decisions: a project dialog with a name, URL, and folder; a scan with settings, then picking pages and saving them; opening a page; filling every field with a known-good value by hand; picking the submit button; naming the test and its capture; and only then running it, on one page. The goal is a first useful run within a minute or two of typing a URL, every page reachable as soon as the scan finds it, and journeys built by walking the site in the app. Screen sketches are in [`item-17-mockups.md`](item-17-mockups.md).

    A journey is a test whose flow crosses pages: the same file, runner, guards, captures, baselines, and variants as any test, so a form at a journey's end is fuzzed with variants as today. Saved tests and projects from before this item load, run, and report exactly as before. One step per commit:
    1. **Scroll and list items.** A new `scroll` step: `{"kind": "scroll", "to": "bottom"}` scrolls, waits for the requests the scroll started, and repeats until the page stops growing (at most 10 rounds or 15 seconds), so lazy and "load more on scroll" lists load before a capture; `{"kind": "scroll", "selector"}` brings one element into view. `extract_ctas` marks a link or button that is one of at least 3 siblings of the same shape with `list: {selector, index, count}`, and gives the engine-made selector for "the nth item of this list" beside the exact one, so a step can name this item or this position; a test never holds a hand-written selector. A click that starts a navigation is confirmed to wait for the next page, as a submit does. The fixture server gains `/journey/` pages: a home page, a list that loads more items on scroll and reorders them on a flag, and a page per item with a comment form. `test-json-schema.md` gains the step.
    2. **Walks (engine).** A walk is a live browser the builder drives one step at a time. `POST /api/walks` opens one on a project URL with the project's saved login and first viewport and returns the page: URL, title, a full-page screenshot, and its links, buttons, and fields with their boxes on the screenshot and list positions. `POST /api/walks/<id>/steps` runs one step (click, fill, interact, scroll, wait) and returns the step as a test would save it, with the engine's selector, and the new page. `POST /api/walks/<id>/rebuild` replays given steps in a fresh browser, for an edited earlier step or a walk that timed out, marking a step that no longer works. A walk follows the environment guard as a run does (on production it follows links but refuses submits and security values), blocks form vendors, stays on the project's host, and refuses a fill into a password field, since logins come from the project's saved login. At most 2 walks are open, each closed after 15 idle minutes; screenshots go under the project's `.fuzzmark/`, which git ignores, because they show logged-in pages. Replaying steps inside a walk is not the developer-facing "replay to land on a screen", which stays out of scope.
    3. **Journey builder (app).** "New journey" on the project screen and "Start a journey here" on a page open the builder of mockup 3: the steps on the left, the current page's picture on the right with its links, buttons, and fields outlined, and lists below it. Clicking an outlined element or a list row runs it and adds the step; a list item asks once whether to follow this item or this position, defaulting to this item, since its captures stay comparable. Each new page gets a capture named `<journey>-<n>-<page>`, which the user can remove. Buttons add scroll, capture, check text, and wait steps; "Undo last step" and editing an earlier step rebuild the walk. "Save" saves through the test routes; the one-page test builder is unchanged.
    4. **Journey run and report.** A control or variant that stops gets a screenshot of the page it stopped on, listed on its row and never compared or baselined; a run that does not stop gives the same result as before. When a flow visits more than one page, the run and report screens and the HTML report show the strip of mockup 5: each page's capture in step order with its verdict, and for a stop, the step, what it could not find, and that page's screenshot.
    5. **Journey ideas.** A pure function over the saved scan, with no browser, proposes up to 5 journeys: to each list page (one linking to at least 3 pages that share a URL pattern, such as `/blog/*`) by the scan's parent links, then its first item and a capture of it; and to each form page, ending in "Test this form". Ideas use only the scan's CTA selectors. The project screen lists them, and opening one rebuilds a walk with its steps so the user sees every page before saving.
    6. **Starter test for a form.** `POST /api/starter-test` returns a draft, never saved or run: each field's control value is its first format-valid suggestion expecting `accepted`, else a plain value for its type (a select's first real option, a required checkbox checked, a radio group's first radio); the form's submit button; a capture named after the page; and a variant for every suggestion with an expectation, up to the 100-variant cap. No success signal is guessed, because a wrong guess would turn every outcome wrong: the outcome rules and the project's success selector and text decide, as today. A page with several forms asks which. "Test this form" on a page opens the draft in the builder, as in mockup 4, whose run button shows how many submits a run makes; in a walk it adds the form's steps and variants to the journey.
    7. **Start from a URL.** The projects screen leads with a URL field (mockup 1). "Start" makes the project in `~/Fuzzmark/<host>` (with `-2` and so on if taken), names it after the host, classifies the environment by the existing rules, opens the project screen, and starts the scan with today's bounds; a recent project with the same base URL opens instead. The name and folder can be changed later, and the current dialog stays as "More options".
    8. **Pages as they are found.** The scan saves its map as pages arrive, so a stopped scan keeps what it found. The project screen shows the pages as a tree of paths while the scan runs, each with its form and link counts, and any page opens before the scan ends (mockup 2). The scan screen's "Save pages and continue" step goes; scan settings move to a dialog on the project screen. A page the user removes is kept out of the tree on later scans. Projects with a saved scan open unchanged.
    9. **What to do next.** `GET /api/projects/next` reads the project's files, with no browser, and lists up to 5 things in order: findings in the latest runs, captures to review, forms no test visits, pages that need a login, and tests never run, each with its action. The tree marks the same pages, and the list sits beside it (mockup 2).
    10. **Agent surfaces.** MCP gains `start_walk`, `walk_step`, and `close_walk`, which prompt like the other write tools, and the read-only `journey_ideas` and `starter_test`, whose draft goes to `save_test`. Walk steps follow the same guards, and their selectors come only from the walk's pages. The `fuzzmark-qa` skill gains journeys: walk the site, capture each page, and show a starter draft's values and submit count to the user before running it.
    11. **Acceptance.** On the fixture's `/journey/` pages, a journey built in the app passes 20 identical runs with no false visual verdict, the scroll-loaded list included; removing its item stops it at the right step with that page's screenshot; and a position step follows the reordered list. On the local WordPress site, a journey from the home page to a post and its comment form, with a starter test on that form, runs with no false finding; comments are stored on the site, so this needs the user's go-ahead. On the local Drupal site, logged in, a journey to the contact form does the same. Typing each site's URL into "Start" reaches a first run within two minutes. Saved tests and projects from before this item give the same results, and a new `journey_flow_test` drives the app from URL to a saved and run journey. `pytest -n auto --run-browser --run-gate` and the smoke test pass.

---

## 12. Open questions

- Visual identity: logo, palette, and type, building on the name Fuzzmark.
- Whether the per-test JSON splits into separate files per test or groups into per-suite files, and the exact on-disk directory layout alongside baselines.
- How much of crawl bounds / thresholds to expose by default versus hide behind advanced settings.
- The exact contents of the shipped suggestion tables and the starter crawl exclude list, to be finalized during MVP build.

### Resolved

- **Name:** Fuzzmark. Clear on PyPI and npm; domain and trademark checked.
- **Test format:** JSON, one source of truth, editable in place in the app or directly in an editor, version-controllable, runnable through the app.
- **Suggestion tables:** curated built-in set ships in the MVP; user-extensibility deferred to Phase 4.
- **Crawl bounds:** conservative trap-aware defaults (depth 3, 50-page soft cap, same-origin, robots respected, URL de-dup on, starter exclude list); see §5.1.
- **MVP diff definition of done:** zero false positives on repeated identical captures and 100% catch on a deliberate-breakage fixture set, single tunable threshold, catch-not-classify; see §10.2.
- **Unknown-host environment default:** `production`, so submits and security payloads are blocked until the user marks the target otherwise; known staging hosts default to `staging` via a curated table; see §11, item 10.
- **Rejection heuristic:** an ordered, first-match rule (error, success selector, field-level invalid, form-level error, URL change, else `undetermined`), counting only signals that appear after the submit; overridable per project with a success selector; see §11, item 10.
- **Where expectations live:** on the `fill` step, so variants can later override them without a schema migration; see §11, item 10.
- **Which suggestions carry an expectation:** only those whose field type or validation makes the answer certain. Free-text fields (text, search, textarea, password) and fields with a `pattern` get no `accepted` expectations, since a plain text input may hold a ZIP code; layout, i18n, and security rows carry none. One `fill` with `expect` per submit, enforced when the test loads. Contact Form 7's sent state is a built-in success signal; a CAPTCHA or spam rejection turns only a form-level rejection into `undetermined`. `fuzzmark check` fails on `accepted-invalid`, `rejected-valid`, and `error`, not on `undetermined`; see §11, item 10.
- **How the validation bypass works:** a test-level `novalidate` flag, so a test's captures and baselines always come from one mode. It sets `noValidate` on every form before each submit or interaction and removes `maxlength` from each field before filling it, since a browser cuts an over-long value short while typing. It adds no guard flag: `--allow-submit` covers it on production, and `--allow-security` still gates injection payloads. `:invalid` counts as a field signal only on the page the submit started from, because after a page load it describes the fresh field, not the server's answer; see §11, item 10.
- **App and agent surfaces:** the test builder holds one expected outcome per test. A suggestion chip sets it, setting it on another field moves it there, and retyping the value clears it. A test with one can't be saved without a CTA click to submit it. Checks go after the clicks, and the save dialog has the `novalidate` switch. The project screen sets `environment` and the success selector and text through `POST /api/projects/settings`, which the MCP tools never call. Allowing submits or security payloads on production stays CLI-only; see §11, item 10.
- **Third-party form guard:** a vendor submit is aborted and the run goes on, so captures of pages with embedded vendor forms still work. It applies on every environment, since the vendor's portal is production wherever the page is hosted. An expectation whose submit had a vendor request blocked is `undetermined` with reason `vendor-blocked`, because the vendor widget's own error is not the site's answer and would otherwise read as a rejection. The app's run and report screens list blocked requests in their own panel with a gray count, not among collected errors, since a block means the guard worked. Allowing vendor submits is a CLI flag only, like the other allowances, so the app has no switch for it; see §11, item 10.
- **Vendor sandboxes:** a project's `vendor_sandboxes` names sandbox portals whose requests are sent instead of blocked, without the CLI flag. Entries are URL patterns rather than hosts, because most vendors take every account's submissions on shared hosts: a HubSpot sandbox is told apart by the portal id in the path, at a depth that varies by embed. The loader refuses an entry whose host is not a known vendor's and one that would let every account of a vendor through; only a host that belongs to one account (a Marketo Munchkin host, a Mailchimp account host) may stand alone. Sandbox sends are listed apart from blocked requests with the pattern that matched, and their outcomes are judged as usual, since the sandbox's answer is real. The app's project screen edits the list through the settings route; the MCP tools never change it, since which portal is safe to send test data to is the user's decision.
- **Logging in:** the user logs in by hand and confirms when done, so two-factor and single sign-on work and no password is stored. The login is replayed once in a fresh browser before it is saved. It lives in `.fuzzmark/` next to the project file, owner-readable and ignored by git, because it holds live cookies. One login per project, used by scans and tests alike. The MCP tools can use a saved login but never start one; see §5.1.
- **Phase 10 acceptance:** on the local WordPress and Drupal sites, 68 one-field-at-a-time tests gave no false findings; the undetermined ones were values the browser changed before the submit. Email and URL fields get no whitespace-only row, since browsers strip it to a blank. The run route's preflight treats a click after an expectation as a submit, so a test built in the app is refused on production before the browser starts. Driven through the MCP tools, 8 tests on both sites matched their expectations and the guard refused both production runs before the browser started. `suggest_values` shows a value over 80 characters as a `value_ref` and a preview, and `save_test` puts the full value back, so the agent never copies a 5,000-character payload by hand.
- **Starting variants:** the Phase 10 acceptance pass (68 one-field-at-a-time tests on both local sites, no false findings) counts as expected outcomes proving useful, so variants follow as item 11. Security oracles, the in-app chat panel, and replaying flows to land on a screen stay deferred.
- **How a variant names its fill:** by selector, the field identity the extractor, suggestions, outcomes, and the app already share. A step index would silently move an override onto another field when a step is inserted, and a per-step id would add a field every fill must carry by hand. An override must match exactly one fill step, and a flow edited out from under a variant is refused on load with the variant and selector named, never repaired. Overrides touch fills only; varying select options or clicks waits until fills prove the shape.
- **The control:** the flow as written is the default variant and runs first. It holds known-good values and no `expect`, and each of its submits is judged as if it expected `accepted`. A rejected or errored control turns the variants' unattributed rejections at that submit into `undetermined` (`control-rejected`), because the form may have refused a known-good value elsewhere; a rejection shown on the fuzzed field itself stands. This keeps "one field at a time, every other field known-good" true for every variant, and checks it on every run. `expect` steps run in the control only.
- **A variant that cannot finish its flow:** it stops at that step and the run goes on, since a correct rejection often means the next page never loads. The row says where it stopped. A control that cannot finish fails the run; since item 17's step 4 it does so as a result rather than an error: the run records the step, the reason, and a screenshot of the page it stopped on, `fuzzmark run` and `fuzzmark check` exit 1, and the variants are skipped as `control-stopped`, since each would stop at the same step. Capture URLs go into a result only when its captures show more than one page or it stopped, so one-page results keep their shape.
- **Guards across variants:** the environment guard's preflight checks every variant's resolved flow before the browser starts, and one refusal refuses the whole run, so the grid never has holes the guard made; the allowances stay CLI flags. The vendor guard runs in every variant's context as it does per viewport: a blocked submit makes that row `vendor-blocked`, and each variant's send to a `vendor_sandboxes` portal is a real send, listed on its row.
- **Rate limits:** a fresh browser context does not reset Drupal Honeypot, which counts failures per account or per anonymous IP. So the runner carries the longest limit Honeypot stated in the run to every later context on that form and waits it out before the click, rather than failing and raising it. Drupal's contact flood message is `rate-limited`, not a rejection. Past Honeypot's 60-second retry cap or a hit flood limit, the remaining contexts on that form are skipped with the reason, not run into a wall. Skipped and undetermined variants do not fail `fuzzmark check`; they are listed.
- **Variant baselines:** `<baselines>[/<viewport>]/@<test>/<variant>/<name>.png`, with the control on today's flat key so no test migrates. The control's key leaves out the test, as it always has, so two tests with a capture of the same name would share a baseline; variant keys include the test so they do not inherit that, and item 13 refuses the control's collision. Approval filters by variant as well as capture name.
- **Variant summaries:** agent output stays within `LIST_LIMIT` per list whatever the variant count: counts by verdict and by reason, then capped lists that name the variant. Tests without variants keep today's output exactly.
- **Shared baselines:** two tests in a project may not use the same baseline file. Refusing the collision on save, run, and approval fixes it without moving a baseline or changing the §5.8 key; putting the test in every key would also fix it, but every existing baseline would have to move. The builder's default capture name follows the test's name, so tests built in the app do not collide by default; see §11, item 13.
- **Chips with variants:** a chip adds a variant and never changes the field's value, because the field's value is the control, and a control holding a fuzzed value makes its submit fail and every variant on the form `control-rejected`. An empty field takes an accepted chip's value, so the control starts from a value the form takes. A variant's expectation belongs to its value: typing a different value clears it. A field with a variant is filled in the control even when its value is empty, since each override needs a fill step.
- **MySQL and PostgreSQL verified:** a throwaway DDEV project (deleted afterwards) ran MySQL 8.0.40 and PostgreSQL 16.16, with PHP sending the quote break and the SQL-style payload through each driver, in an `INSERT`, a `SELECT`, and a `SELECT` with a clause after the value.
  - **MySQL:** PDO gave `SQLSTATE[42000]: Syntax error or access violation: 1064 You have an error in your SQL syntax; check the manual that corresponds to your MySQL server version for the right syntax to use near '"'' at line 1`, and `mysqli` threw the same text without the prefix. The existing patterns match both, so `mariadb-syntax` and `pdo-syntax` now name MySQL in their descriptions and gain no new row.
  - **PostgreSQL:** the quote break's `"` opens an identifier, so the error is `unterminated quoted identifier`, not `unterminated quoted string`. PDO gave `SQLSTATE[42601]: Syntax error: 7 ERROR:  unterminated quoted identifier at or near ...` followed by a `LINE 1:` line and a caret. `pg_query` warned `pg_query(): Query failed: ERROR:  unterminated quoted identifier at or near ...`. The new rows are `postgres-unterminated-identifier` (`unterminated quoted identifier at or near`) and `pdo-pgsql-syntax` (`SQLSTATE\[42601\]: Syntax error`). Only the verified identifier form is a pattern.
  - **SQL-style payload:** MySQL gave no error. PostgreSQL gave no error on a `SELECT`, but on an `INSERT` it gave `SQLSTATE[22P02]: Invalid text representation: 7 ERROR:  invalid input syntax for type boolean: ""`. That message gets no row: the same driver raises 22P02 for a parameterized query whenever a value does not fit a typed column, which was verified with both payloads against boolean and integer columns, and `tests/test_oracles.py` keeps those messages matching nothing. Parameterized queries on MySQL raised nothing.
  - No Python driver for either database is installed in the engine's environment, so none was verified.
- **Choice variants acceptance:** a browser test builds a variant from every select, checkbox, and radio chip on the fixture's `/outcome/choices` page, the way the app and the agent do, and runs them with and without `novalidate`: all 9 variants (4 expecting `accepted`, 4 `rejected`, 1 with no expectation) gave their expected outcome, and without `novalidate` the "value not in options" variant stopped with `option-not-offered`. Eight saved tests from before this item (the example project, the engine's fixture form, fill variants on the fixture's Drupal-style and choices pages, and a WordPress Contact Form 7 test with email variants) were run on the engine at `fa739fb` and on the current one: outcomes, variant rows (none with an `interact` key), the agent's summary, and every capture compared the same. On the local Drupal site, logged in as an editor, since the "Send yourself a copy" checkbox shows only to logged-in users, one test checked the box in its control with an "unchecked" variant and another did the reverse: all four rows sent the message, with no finding. Variants skip the flow's `expect` steps, so the variants' sent message was confirmed from their captures. The session's MCP bridge predated steps 3 to 5 and gave the checkbox no chips, so the chips came from the current engine and the tests ran through the CLI. The WordPress contact form has no select, radio group, or acceptance box, and the user chose to leave it as it is. The full engine suite with browser tests passed, as did the four app integration tests; `findings_flow_test` now turns on `novalidate` in the builder's footer, where step 5 moved the switch.
- **Journey ideas (item 17, step 5):** `POST /api/projects/journey-ideas` reads the saved scan with no browser. A URL pattern is a page's path with its last part as `*`, so pages at the root and pages with a query have none. A pattern listed on several pages gives one list idea, from the page with the most links to it; up to 3 list ideas come first, then form ideas, then any more list ideas, 5 in all. Form pages sharing a pattern share one idea, so a comment form on every post gives one, and login pages and pages the scan could not see (an error, a login, a refusal) get none. Every click names the link itself, the list's first item included, following the "this item" default; the builder still offers its position. When a parent link on the way is not among the scan's CTAs, the idea starts at the page below it. A form idea ends on the form page, where the builder points to "Test this form".
- **Starter tests (item 17, step 6):** forms are told apart by a `form` key the extractor now gives each field in a form and each button that submits one (a `<button>` of type submit, the default, or an `<input type=submit|image>`, following a `form` attribute), left out otherwise, so older extraction output keeps its shape. `POST /api/starter-test` reads the page itself with the project's login, or the page a walk is on, since the builder's own CTAs may come from a scan made before the key. A page with more than one form, the fields in no form counting as one, answers with the forms to choose from, and a form with no field to set is not offered. A plain text field's plain value is guessed from its label (a name, email, phone, ZIP code, city, company, website, subject, or address), else `Fuzzmark test`; values keep within `minlength`, `maxlength`, and number bounds. A checkbox that is not required and a file input are left alone. Variants leave off the control's own value and anything that needs `novalidate`, counting the latter; security payloads carry no expectation, so a starter never sends one. Past 100 variants, fields take turns. Fields in no form get no submit and a note to pick one. The test builder's run button saves and runs, showing 1 + variants submits, since runs use only the project's first viewport. In a walk, "Test this form" says how many submits a run will make, submits once in the walk, and keeps the variants with the steps that added them, so undoing those steps drops them; a form with a password field is refused there, as a walk never fills one, and variants that need `novalidate` are left off, since a journey does not set it. The fixture's `/journey/contact` page shows its form again with a `role="alert"` message on a refusal: an earlier version answered with a bare text page, which the outcome rules read as accepted.
- **Start from a URL (item 17, step 7):** `POST /api/projects/start` takes what the user typed and the app's recent project files. An address without a scheme gets `http://` when the host table calls its host local, since local sites often have no certificate, and `https://` otherwise; only http and https addresses are taken, so a `file://` target still goes through "More options", and a user name or password in the address is refused. Two base URLs are the same site when the host, port, and path match; the scheme, a default port, letter case, and a trailing slash do not count. The recent projects are searched first, then the folders under `~/Fuzzmark` named after the host (`<host>` and `<host>-<n>`), so a project the user forgot to keep in the list still opens instead of a second one. A new project is named after the host with its port (`localhost:8000`) in a folder that turns the port's colon into a hyphen (`localhost-8000`); a folder that exists for any reason counts as taken. The project file gets no `environment`, so the host table decides, as for any project without the setting. The project screen then opens the scan screen with the first scan running at the default bounds (depth 3, 50 pages); step 8 moves the scan onto the project screen. The name changes in the project settings, which now take `name`; the folder moves in the Finder, since every path in a project file is relative to it, and the settings dialog says so. Recent projects show their name, environment, and test count from `POST /api/projects/summaries`, which marks a file that is gone or does not load; findings join them in step 9. The app's `FUZZMARK_PROJECTS_ROOT` define points "Start" at another folder, for integration tests.
- **Planning item 17:** the user chose to build journeys by walking the site in the app, so every step's selector comes from extraction and the agent can walk the same way; a recorder that watches the user browse in a separate window may follow as its own item. The user also chose to keep all of item 17's pieces (start from a URL, pages as found, starter tests, what to do next, and journeys) in one item. A journey is a test, not a new file type. A list item defaults to "this item" over "this position", because its captures stay comparable from run to run. Projects started from a URL live in `~/Fuzzmark/<host>` by default. A starter test is a draft the user sees before anything runs or saves, and it guesses no success signal.
- **After security oracles:** the user chose, in order, to verify MySQL and PostgreSQL error rows (item 15), then variants for selects, checkboxes, and radios (item 16), and asked that making it easy to scan a site and start working on its paths at once go into the plan for the future (item 17, not scheduled). Items 15 and 16 are planned and wait for approval.
- **Security oracles acceptance:** the breakage fixtures were caught on every one of 20 runs per payload: the `innerHTML` page by the script tag (`markup-injected`) and the image `onerror` (both kinds), the unescaped attribute by the attribute breakout, the link by the `javascript:` URL, the `localStorage` inbox by the script tag and image as stored findings, and the fixture server's MariaDB, SQLite, and wpdb errors by the quote break; the SQL-style payload, which also holds a quote, was caught once per error page as well, and no other payload gave a finding on any page. The escaped and refused twins, the page with its own `confirm()` (listed under `dialogs`, one per run), and the page showing a MariaDB error before the submit gave no finding for any payload. On the local Drupal and WordPress sites, one variant test per site and mode carried all 19 security payloads on every text field and the email local part: all 80 rows ran, every payload was sent (both sites showed their sent message), and there was no security finding and no dialog; every payload row read `clean` and the controls `pass`. The stored leg against the sites' inboxes was deferred, since neither site stores submissions yet. The CLI refused all 12 built-in and retired security values on an unknown host with exit 2 in about 0.3 seconds, with no screenshot taken. A fresh `fuzzmark mcp` bridge, started on its own engine because the session's bridge predated these steps, saved and ran a raw and an escaped fixture test: the raw summary led with `security_counts` and `security_findings` naming field, payload, token, and page, with run progress counting them, and the escaped one gave none and the `clean_note`. The new `security_flow_test` drove the macOS app through a test built from the image `onerror` and quote break chips on the raw fixture page: the tooltip and token note showed, findings arrived live with the grid's `script-executed` and `clean` rows, and the report put the security panel above the grid.
- **Phase 11 acceptance:** on the local WordPress and Drupal sites, one test per site and mode (with and without `novalidate`) carried a variant for every suggestion with an expectation on every text field, 33 rows per mode, and gave the same verdict and reason as the matching one-field-at-a-time test on all 66 rows, with no findings; the undetermined rows were values the browser shortened to `maxlength`. On Drupal, run anonymously with no wait in the flow, Honeypot stopped the control once, which passed on retry, and every later variant waited the stated 6 seconds ahead with no second refusal. The site's contact flood limit is raised for local testing, so no run hit it, and the anonymous grid was already complete; the admin-login run was not made, since a saved login needs the user. Approving every variant's captures and running again gave no non-pass visual verdict, and a test without variants whose baseline the pre-variants engine approved still passed with the same entries; its check output gains an empty `skipped_runs`, which item 11's step 2 added for viewport contexts. The production guard refused the variant test before the browser started, naming the variant (the submit first, then the security payload once submits were allowed), and a `file://` form posting to HubSpot showed `vendor-blocked` on every row. Through the MCP tools, one variant test per site built from `suggest_values` with `value_ref` overrides ran with every list within `LIST_LIMIT`, and one variant's captures were approved after `view_capture` under that variant's own key. The browser test suite, the smoke test, and the three app integration tests passed; `variants_flow_test` now reads the finished run grid's row count, since its "N of M done" shows only while the run is live.
- **Starting security oracles:** after Phase 11, the user chose security oracles as the next phase (item 14), ahead of variants for clicks and selects, replaying flows to a screen, and the in-app chat panel.
- **How a payload reports itself:** a token from the test, variant, and selector, so captures stay stable across runs and a stored payload names its source; payloads call a function only Fuzzmark's browser defines, so a payload left in a site's database does nothing visible when a person views it, and no payload calls `alert` or reaches another host. The old literal payloads stay guarded through a retired list.
