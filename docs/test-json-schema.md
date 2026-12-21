# Test JSON schema

Per spec [§5.4](fuzzmark-spec.md#54-test-and-data-model), the Test JSON file is
the single source of truth for a test. The app reads and writes it; users can
also edit it directly in any editor and commit it to version control. The
loader in [`engine/src/fuzzmark/driver/flow.py`](../engine/src/fuzzmark/driver/flow.py)
is the only validator — what passes it is what runs.

This document is what that loader accepts, in human-readable form.

## File shape

```json
{
  "name": "feedback-happy-path",
  "flow": [
    { "kind": "visit", "url": "http://localhost:8000/feedback.html" },
    { "kind": "capture", "name": "blank-form" },
    { "kind": "fill", "selector": "#email", "value": "ada@example.com" },
    { "kind": "interact", "selector": "#topic", "action": "select_option", "value": "praise" },
    { "kind": "submit", "selector": "button[type='submit']" },
    { "kind": "capture", "name": "thank-you" }
  ]
}
```

A test is a JSON object. The required top-level keys are `name` and `flow`; the others are optional.

| Field | Type | Required | Notes |
|---|---|---|---|
| `name` | string | yes | Non-empty after trimming. Used in run results and reports. |
| `flow` | array | yes | Non-empty list of step objects. |
| `session` | string | no | Path to a Playwright `storage_state` JSON (produced by `fuzzmark session …`). Replayed into the browser context so the flow runs authenticated. Overrides the CLI `--session` flag when set. |
| `novalidate` | boolean | no | Default `false`. When `true`, the browser's own form validation is bypassed so values reach the server: every form gets `noValidate` before each submit or interaction, and each field loses its `maxlength` before it is filled. Outcomes then judge the server's validation. Site scripts that validate are left alone, and a native number, date, or colour input still refuses a value it can't hold. |
| `variants` | array | no | More runs of the same flow with other fill values; see [Variants](#variants). |

## Flow rules

The loader enforces these whole-flow invariants:

- The **first step must be a `visit`**.
- The flow must contain **at least one `capture` step, `expect` step, or
  `fill` with `expect`**.
- A **`fill` with `expect` must be followed by a `submit` or an `interact`
  click before the next `visit`**, and **only one `fill` with `expect` may
  come before each submit**: fuzz one field at a time, with known-good values
  in the others.
- **Capture step `name`s must be unique** within a flow — they key screenshots,
  baselines, and report entries.

The runner walks the flow in order, top to bottom. To run the same flow with
other field values, give the test `variants` rather than saving a copy per
value.

### When a step cannot run

A step the page can't carry out, such as a click on an element the page no
longer has, stops the flow in that context. The run's `stops` lists each
stop with its `step_index`, a `reason` (`nothing on the page matches
<selector>` when the element is missing, else the browser's message), the
page's `url`, and `screenshot_path`, a full-page screenshot of where the flow
got to, under `_stopped/` in the run folder. That screenshot is shown, never
compared or approved. A stop in the flow as written fails the run:
`fuzzmark run` and `fuzzmark check` exit 1. A run that does not stop has no
`stops` key.

When a run of the flow captured more than one page, or stopped, each capture
in the result carries its page's `url`, and the report shows the control's
captures in step order as a strip of pages with their verdicts, ending with
the page it stopped on. A run whose captures all show one page keeps the
result it had before.

## Step kinds

Every step is a JSON object whose `kind` selects which other fields apply.
Unknown fields are ignored.

### `visit`

Load a URL. Always the first step.

| Field | Type | Required | Notes |
|---|---|---|---|
| `kind` | `"visit"` | yes | |
| `url` | string | yes | Any URL the driver can open: `http://`, `https://`, `file://`. |

```json
{ "kind": "visit", "url": "http://localhost:8000/feedback.html" }
```

### `fill`

Type a literal string into an input, textarea, or contenteditable element.

| Field | Type | Required | Notes |
|---|---|---|---|
| `kind` | `"fill"` | yes | |
| `selector` | string | yes | A CSS selector. The driver waits for it before filling. |
| `value` | string | yes | Empty string is allowed and means "leave it blank deliberately." |
| `expect` | string | no | `"accepted"` or `"rejected"`: what a correct form does with this value. Judged after the next submit; see below. |
| `unique` | boolean | no | `true` makes the value new on every run; see below. Not with `expect`. |

```json
{ "kind": "fill", "selector": "#email", "value": "ada@example.com" }
{ "kind": "fill", "selector": "#email", "value": "not-an-email", "expect": "rejected" }
{ "kind": "fill", "selector": "#comment", "value": "Testing this form with Fuzzmark.", "unique": true }
```

Some sites refuse a submission they have already seen: WordPress turns down
a comment whose text and author match one on the post. A known-good value
marked `unique` gets a mark on every run (the control, each variant, and each
viewport alike): ` fz-` and 8 random digits, appended at the end (an empty
value stays empty), so the site sees new text. Wherever a capture shows the
mark, as text on the page or in a field, the runner masks it (source
`unique`), so captures stay comparable from run to run. When the field's
`maxlength` has no room for the mark, the value is cut short to make room.
The mark is visible rather than zero-width because MySQL's and MariaDB's
Unicode collations ignore zero-width characters, so WordPress would still
see a duplicate. Only the browser sees the mark:
the saved test, results, reports, and the agent show the value as written,
and page text echoed back into evidence has the mark removed. A variant that
overrides the field fills its own value with no mark. Starter tests set
`unique` on a textarea's control value.

Suggestions carry an `expect` where the field's type or validation makes the
answer certain; copy it onto the step. After the submit settles, the runner
judges the outcome by the first rule that matches: a 5xx or CMS error screen
is `error`; the project's success selector or text (or Contact Form 7's sent
state) is `accepted`; a new invalid signal on the field is `rejected`; a new
form-level error region is `rejected`; a URL change or a form that is gone is
`accepted`; anything else is `undetermined`. Only signals that appear after
the submit count, and spam protection or a CAPTCHA never counts as a
rejection. The signal tables are in
[`engine/src/fuzzmark/driver/outcomes.py`](../engine/src/fuzzmark/driver/outcomes.py).

Each result lands in the run's `outcomes` with a verdict: `pass`,
`accepted-invalid`, `rejected-valid`, `error`, or `undetermined` (with a
`reason`). `fuzzmark check` fails on the first three. When the browser
changed the value before the submit, the site never saw it, and the verdict
is `undetermined`: `value-truncated` when `maxlength` cut it short,
`value-changed` when the browser emptied it (an email or URL field strips a
whitespace-only value). A rewrite that keeps the meaning, such as a punycode
domain, is still judged. When a request to a known form vendor was blocked
during the submit (see the vendor guard in `project-json-schema.md`), the
verdict is `undetermined` with reason `vendor-blocked`. To test the server's validation as well as the browser's, set `novalidate` on the test.

#### The `{fzm}` placeholder

Security suggestions that inject markup or script carry the placeholder
`{fzm}`. Keep it as written: just before filling, the runner replaces it
with a token made from the test name, the variant id (`default` for the
control), and the step's selector, `fzm` plus 8 hex characters. The token is
the same on every run, so captures stay stable, and a token seen in a page
names the test, variant, and field it came from.

```json
{ "kind": "fill", "selector": "#edit-name", "value": "<img src=x data-fzm=\"{fzm}\" onerror=\"__fzm('{fzm}')\">" }
```

The payloads call `__fzm`, which exists only in Fuzzmark's browser, so a
payload stored by the site does nothing visible when a person views it. No
built-in payload opens a dialog or sends a request to another host. Any
value carrying `{fzm}` counts as a security payload, so the environment
guard refuses it on production, as it does every built-in security value and
the retired ones (`<script>alert(1)</script>`, `javascript:alert(1)`, and the
`data:` URL that called `alert`). The run result lists each token it filled
in `payload_tokens`, with the step, selector, and variant; a run that filled
none leaves the key out.

The runner watches every page for payloads that landed and lists them in
`security_findings`: `script-executed` (the page called `__fzm`, or a dialog
showed a literal payload's `alert` argument), `markup-injected` (an element
with a token in `data-fzm`, or a `javascript:` link holding one), and
`sql-error` (a database error that appeared after a submit sending a
security payload). Each names the field and payload when the run knows them,
and is `stored` when it showed after a later `visit` than its fill. Other
dialogs are listed in `dialogs` and dismissed. `fuzzmark check` fails on a
security finding. In a test with variants, each run in `variants` lists in
`security` the fields it filled with a security payload, and the report's
grid gives those rows a security verdict: the worst finding's kind, or
`clean` when no oracle fired, which does not mean the field is safe.

### `interact`

Click a button, toggle a checkbox, or choose a select option. Use `fill` for
text entry; `interact` is for non-text controls.

| Field | Type | Required | Notes |
|---|---|---|---|
| `kind` | `"interact"` | yes | |
| `selector` | string | yes | CSS selector for the target element. |
| `action` | string | yes | One of `click`, `check`, `uncheck`, `select_option`. |
| `value` | string | required when `action` is `select_option` | The option `value` to pick. |

```json
{ "kind": "interact", "selector": "#topic", "action": "select_option", "value": "praise" }
```

A click on a link waits for the next page's `load` event before the next
step, so a flow can cross pages: a journey is a flow that visits one page and
clicks its way to others.

To click an item of a list, use a selector from `extract_ctas`. A link or
button that is one of at least 3 items of the same shape carries `list`:
`index` (from 1), `count`, and `selector`, the selector for that position.
The CTA's own `selector` clicks this item on every run, so its captures stay
comparable; `list.selector` clicks whichever item is at that position, so it
follows a list whose items change, such as newest posts first. Position
selectors end in Playwright's `>> nth=N`. Links and buttons in `nav`,
`header`, `footer`, or a navigation or banner role get no `list`.

```json
{ "kind": "interact", "selector": "ul.post-list > li.post-teaser > h2 > a >> nth=0", "action": "click" }
```

`extract_fields` gives a field in a form `form`, that form's selector, and
`extract_ctas` gives the same `form` to a button that submits it, so the
fields and the button that sends them can be matched. Both leave `form` out
otherwise. It is never a step's selector.

### `submit`

Submit the form that contains the named element. Equivalent to clicking the
matched submit button.

| Field | Type | Required | Notes |
|---|---|---|---|
| `kind` | `"submit"` | yes | |
| `selector` | string | yes | Usually a submit button; any element inside the form works. |

```json
{ "kind": "submit", "selector": "button[type='submit']" }
```

### `wait`

Pause the flow for a fixed time. Use it before a submit or click on forms
with time-based spam protection, which reject anything sent too soon after
the page loaded (Drupal's Honeypot module defaults to 5 seconds). Prefer the
driver's own auto-waiting for page loads; this step is for deliberate delays.
When Honeypot still refuses a click and states a longer limit, the driver
waits that long and clicks once more; each such wait is listed in the run's
`spam_checks` and in the app's Spam protection panel, live while it waits.

Honeypot counts failed submissions per account, or per IP for anonymous
visitors, so a fresh browser context does not reset its limit. When a test
runs at several viewports or with variants, a limit one context met is waited
out before the same click in each later context (`waited_ahead` in `spam_checks`), so they
are not refused and the limit stops rising. Drupal's contact flood control
(by default 5 sent messages an hour) is listed as `rate_limited`, and an
expectation it refused is `undetermined` with reason `rate-limited`, not a
rejection. Once Honeypot asks for longer than the driver's 60-second cap, or
the flood limit is hit, the later contexts are not started; each is listed in
the run's `skipped_runs` with its viewport and reason (`spam-limit` or
`rate-limited`). `fuzzmark check` lists skipped runs without failing.

| Field | Type | Required | Notes |
|---|---|---|---|
| `kind` | `"wait"` | yes | |
| `seconds` | number | yes | Must be greater than 0. Fractions allowed. |

```json
{ "kind": "wait", "seconds": 5 }
```

### `scroll`

Scroll the page, so content that loads as it comes into view is there before
the next step. `"to": "bottom"` scrolls to the end, waits for the requests
the scroll started, and repeats while the page keeps growing, at most 10
times or 15 seconds, so a list that loads more items as you scroll is
complete. `selector` brings one element into view and waits for the requests
that started. Give exactly one of the two.

| Field | Type | Required | Notes |
|---|---|---|---|
| `kind` | `"scroll"` | yes | |
| `to` | `"bottom"` | one of `to` and `selector` | Scroll to the end until the page stops growing. |
| `selector` | string | one of `to` and `selector` | Bring this element into view. |

```json
{ "kind": "scroll", "to": "bottom" }
```

### `capture`

Take a screenshot and produce one entry in the run result. Capture names key
into the baseline store and the report.

The flow as written keys its baseline by capture name and viewport only, so two
tests in a project with a capture of the same name at the same viewport would
read and write one baseline file. The engine refuses that: saving such a test
answers 409, and running it against the project's baselines or approving its
captures is refused, naming the other test. Name captures after their test.

| Field | Type | Required | Notes |
|---|---|---|---|
| `kind` | `"capture"` | yes | |
| `name` | string | yes | Unique within the flow. Becomes the screenshot filename and baseline key. In a project, unique across its tests at each viewport too, since they share one baselines folder (see below). |
| `full_page` | boolean | no, default `true` | `false` captures only the visible viewport. |
| `mask_selectors` | array of strings | no | CSS selectors whose bounding boxes are blanked before comparison. Preferred over `mask_regions` — they survive layout shifts. |
| `mask_regions` | array of region objects | no | Fixed pixel rectangles blanked before comparison. See below. |

A mask region object:

| Field | Type | Required | Notes |
|---|---|---|---|
| `x`, `y` | integer | yes | Top-left in pixels, relative to the capture. |
| `width`, `height` | integer | yes | Must both be positive. |
| `source` | string | no, default `"region"` | Free-text label that appears in the report. |

```json
{
  "kind": "capture",
  "name": "thank-you",
  "mask_selectors": [".timestamp"],
  "mask_regions": [
    { "x": 0, "y": 0, "width": 320, "height": 48, "source": "header" }
  ]
}
```

Masks only apply to `capture` steps; setting them on any other kind is a
validation error.

### `expect`

Check the page and record `pass` or `assertion-failed` in the run's
`assertions`; the run goes on either way. `fuzzmark check` fails on a failed
assertion. All but the last two checks retry for up to `timeout_s` seconds (default 5).

| `check` | Needs | Passes when |
|---|---|---|
| `url` | `value` | The page URL contains `value`. |
| `text_visible` | `text`, optional `selector` | The text is visible (inside `selector` when given). |
| `element_visible` / `element_hidden` | `selector` | A match is visible / no match is visible. |
| `field_invalid` | `selector` | The field is `:invalid` or has `aria-invalid="true"`. |
| `response_status` | `status` | The last submit's response has that status: a number or a class like `"4xx"`. |
| `no_console_errors` | | No console or page errors since the last `visit`. |

```json
{ "kind": "expect", "check": "text_visible", "text": "Thank you" }
{ "kind": "expect", "check": "response_status", "status": "2xx" }
```

## Variants

A test can carry many values for its fields without a copy per value. The
flow holds known-good values; each variant names fill steps by selector and
gives them other values, each with its own expectation. A variant can also
change what an `interact` step does to a select, checkbox, or radio; see
[Interact overrides](#interact-overrides).

```json
{
  "name": "contact-email",
  "flow": [
    { "kind": "visit", "url": "https://fuzzmark-drupal.ddev.site/contact" },
    { "kind": "fill", "selector": "#edit-name", "value": "Ada Lovelace" },
    { "kind": "fill", "selector": "#edit-mail", "value": "ada@example.com" },
    { "kind": "interact", "selector": "#edit-submit", "action": "click" },
    { "kind": "capture", "name": "after-submit" }
  ],
  "variants": [
    { "id": "email-plus", "fill": { "#edit-mail": { "value": "ada+tag@example.com", "expect": "accepted" } } },
    { "id": "email-no-at", "fill": { "#edit-mail": { "value": "ada.example.com", "expect": "rejected" } } }
  ]
}
```

A variant object:

| Field | Type | Required | Notes |
|---|---|---|---|
| `id` | string | yes | Matches `[A-Za-z0-9][A-Za-z0-9_-]*`, unique within the test. `default` is reserved for the flow as written. |
| `fill` | object | no | Non-empty when present. Each key is the selector of a `fill` step in the flow; each value is an override. |
| `interact` | object | no | Non-empty when present. Each key is the selector of an `interact` step in the flow; each value is an [interact override](#interact-overrides). A variant has `fill`, `interact`, or both. |

An override:

| Field | Type | Required | Notes |
|---|---|---|---|
| `value` | string | yes | Replaces the fill step's value. Empty means leave it blank. |
| `expect` | string | no | `"accepted"` or `"rejected"`, as on a `fill` step. |

The loader holds variants to these rules:

- At most 100 variants. Variant and override objects take only the keys
  above, so a misspelled key is an error, not silently ignored.
- **The flow is the control.** In a test with variants, no `fill` step in the
  flow sets `expect`: the flow holds known-good values, and expectations live
  on the variants.
- **An override names exactly one fill step.** Its selector must be the
  selector of one `fill` step in the flow, not an `interact` and not a
  selector the flow fills twice. A variant changes values the flow already
  fills; it cannot add a step.
- **An override replaces the value and the expectation together.** One
  without `expect` leaves that step with none, since an expectation belongs
  to a value. It also drops the step's `unique`: the variant's own value is
  filled as written.
- **Each variant's flow passes the flow rules.** With its overrides applied,
  every variant must satisfy the rules above, so at most one override per
  submit carries `expect`. Other overrides in the same variant may change
  known-good values without one.

Variants are matched to steps by selector, not position, so inserting or
reordering steps leaves them on their fields. If an edit leaves an override
whose selector no fill step fills, or two do, the test is refused on load,
naming the variant and the selector; fix the variant or the flow.

### Interact overrides

An interact override changes what one `interact` step does, with the same
rules as a fill override: it names exactly one `interact` step by selector,
it replaces that step's expectation too, and its `expect` is judged after
the submit that follows, as a fill's is. It has exactly one of `value`,
`action`, or `select`, and an optional `expect`:

| The step | Override | What the variant does |
|---|---|---|
| `select_option` | `{"value": "complaint"}` | Chooses that option instead. `""` chooses the empty option, such as a "- Select -" placeholder. |
| `check` | `{"action": "uncheck"}` | Unchecks the box instead. |
| `uncheck` | `{"action": "check"}` | Checks the box instead. |
| `check` or `uncheck` | `{"action": "skip"}` | Leaves the control as the page set it. |
| `check` on a radio | `{"select": "#contact-phone"}` | Selects that radio instead. |
| `check` on a radio | `{"select": "skip"}` | Selects no radio, leaving the group as the page set it. |

```json
"variants": [
  { "id": "topic-placeholder", "interact": { "#edit-topic": { "value": "", "expect": "rejected" } } },
  { "id": "consent-unchecked", "interact": { "#edit-consent": { "action": "skip", "expect": "rejected" } } },
  { "id": "contact-phone", "interact": { "#edit-contact-email": { "select": "#edit-contact-phone", "expect": "accepted" } } }
]
```

The loader refuses:

- an override of a `click` step: a variant never clicks a different button
  or link;
- an override that gives the step's own action, or a key the step cannot
  take, such as `value` on a checkbox or `select` on an `uncheck` step;
- a `select` that names the radio the flow already selects;
- more than one `expect` before the same submit, counting fill and interact
  overrides together.

A flow's own `interact` steps still take no `expect`; only an override gives
one. Saved tests without `interact` load and run as before.

### How variants run

The control runs first, at every viewport, then each variant in order, each in
a fresh browser context. `fuzzmark run` and `fuzzmark check` take
`--variant <id>` (repeatable) to run only some; the control always runs, and
`--variant default` runs it alone, to check the known-good values.

- **The control is judged too.** Each submit the control makes is judged as
  if it expected `accepted`, and any field's error counts. Its result has
  `"control": true` and names the submit step.
- **A rejected control holds variants back.** Where the control was rejected
  or errored, a variant's rejection that is not tied to its own field is
  `undetermined` with reason `control-rejected`: a known-good value may be
  what the form refused. A rejection on the fuzzed field itself stands.
- **`expect` steps run in the control only.** "Thank you" is not on the page
  after a value the form should refuse.
- **A step that cannot run stops that variant, not the run.** When the flow
  goes on to a page a refused value never reaches, the variant ends at that
  step and keeps the results it had, and its row links to the page it
  stopped on. The same failure in the control fails the run, as in a test
  without variants (see [When a step cannot run](#when-a-step-cannot-run)),
  and the variants are not run: each is `skipped` with reason
  `control-stopped`.
- **The environment guard checks every variant before the browser starts.**
  One refusal refuses the whole run and names the variant.
- **A choice the page can't take stops that variant.** Before an interact
  override's step runs, the page is checked:
  - A select value the list does not offer, by value or label, stops the
    variant with a reason starting `option-not-offered`. On a test with
    `novalidate`, the runner adds the option to the select just before
    choosing it, as `novalidate` drops `maxlength`, so the server's own check
    is what gets tested.
  - A radio chosen with `select` must be a radio in the same `name` group,
    in the same form, as the radio the flow selects. Anything else stops the
    variant with a reason starting `radio-not-in-group`.
  - A selector the page doesn't have stops the variant, as a missing fill
    field does.

Every result a variant produced carries `variant`; the control's do not. The
run's `variants` has one row per variant, the control first as `default`, with
its overrides (`fill`, and `interact` when it has any), a `status` (`ran`,
`stopped`, or `skipped`, with the step and reason), and its error counts.
Screenshots land under `@<id>/`.

The report opens with a grid of those rows: the control, then the variants
grouped by field, each with its value, expected outcome, actual outcome and
the rule that decided it, outcome verdict, visual verdict, errors, and whether
it ran. A row shows its worst result; where viewports differ, the cell lists
each one. The row links to the variant's captures and outcomes below. A
choice override shows as the control's selector and what the variant did:
a select's option, `(empty option)`, `checked`, `unchecked`, `left as the
page set it`, another radio's selector with `chosen`, or `no radio chosen`.

### Variant baselines

The control keeps the baselines it would have without variants,
`<baselines>[/<viewport>]/<name>.png`. A variant's go under
`<baselines>[/<viewport>]/@<test>/<id>/<name>.png`, with any character of the
test's name that a path can't hold replaced by `-`.

`fuzzmark approve` approves every capture in the run. `--variants <id>,<id>`
narrows it to some variants, with `default` for the control, and combines with
`--captures`. Renaming a test or a variant leaves its old baselines where they
are, and its captures start again as `no-baseline`.

## Worked example

End-to-end, the two tests under
[`examples/contact-form/tests/`](../examples/contact-form/tests/) — one
happy-path flow that fills every field and submits, plus one negative flow that
leaves a required field blank — show the schema in motion against a real form.

## When to edit by hand

The schema is small enough that hand-editing is a first-class workflow:
duplicating a test to vary one field value, renaming captures, adding masks
around a known-dynamic region. The app round-trips the JSON byte-for-byte
through the same loader — anything you write in an editor that the loader
accepts is what the app sees.
