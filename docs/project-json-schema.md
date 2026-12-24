# Project JSON schema

Per spec [§9](fuzzmark-spec.md#9-data-model-sketch), a Fuzzmark **project**
bundles the bits the CLI otherwise threads through as loose flags: a base URL,
a viewport list, paths to a saved session / custom suggestion tables / a
cached scan, the baselines directory, and the list of tests that belong to
the project. The loader in
[`engine/src/fuzzmark/project/load.py`](../engine/src/fuzzmark/project/load.py)
is the only validator — what passes it is what the rest of the engine sees.

A project file is a single JSON object stored next to its tests and
baselines. All path fields are interpreted relative to the directory
containing the project file, so the whole bundle is portable: copy the
folder, the project still works.

## File shape

```json
{
  "name": "contact-form",
  "base_url": "http://localhost:8000/",
  "environment": "local",
  "viewports": [
    { "name": "desktop", "width": 1280, "height": 800 },
    { "name": "mobile", "width": 375, "height": 667 }
  ],
  "session": "auth.json",
  "tables": "tables.json",
  "scan": "scan.json",
  "baselines": "baselines",
  "success_selector": ".contact-thanks",
  "tests": [
    "tests/happy.json",
    "tests/negative.json"
  ]
}
```

| Field | Type | Required | Notes |
|---|---|---|---|
| `name` | string | yes | Non-empty after trimming. |
| `base_url` | string | yes | Non-empty after trimming. Supplies the URL when a command's positional URL is omitted. |
| `environment` | string | no | `local`, `staging`, or `production`. Applies to the host of `base_url` only. When absent, the host table classifies `base_url`; see [Environment guard](#environment-guard). |
| `viewports` | array | no | Non-empty list of `{name, width, height}`. Names must be unique within the project. The first entry is the default viewport for `capture` and `run`. |
| `session` | string | no | Path to a Playwright `storage_state` JSON, replayed by every scan, extract, and run so they see the site logged in. Set by logging in; see [Logging in](#logging-in). |
| `login_url` | string | no | The page the user last logged in on; the default for the next login. |
| `login_landing` | string | no | The page that login led to, without its query string. A logged-in scan starts here as well as at `base_url`, and reports the login as expired when this page asks for one again. |
| `tables` | string | no | Path to a custom suggestion-tables JSON (see [`engine/src/fuzzmark/suggestions/custom.py`](../engine/src/fuzzmark/suggestions/custom.py)). |
| `scan` | string | no | Path to a cached site map produced by `fuzzmark scan`. |
| `baselines` | string | no | Directory of approved baseline PNGs keyed by capture name; a test's variants have [their own folders](test-json-schema.md#variant-baselines). Projects made in the app get `baselines`; when it is missing, approving in the app or by the agent sets it to `baselines` first. The CLI's `approve` still takes `--baselines`. |
| `tests` | array | no | List of paths to Test JSON files belonging to the project; entries must be unique. |
| `success_selector` | string | no | CSS selector of an element that appears only after a successful submit. Decides expected outcomes as `accepted`. |
| `success_text` | string | no | Text that appears only after a successful submit; same role as `success_selector`. |
| `vendor_sandboxes` | string[] | no | Vendor sandbox portals whose requests are sent instead of blocked: URL patterns written `host/path?query` without the scheme. See the environment guard below. |
| `removed_pages` | string[] | no | Page URLs the user took out of the scan's tree. The saved scan hides them, and later scans skip them and the links on them; a start page is still visited. Set through `POST /api/projects/pages/remove` and `/restore`. |
| `scan_settings` | object | no | What the project's scans start with, saved when a scan of the whole site starts with anything but the defaults: `max_depth` (3), `max_pages` (50), `rate_limit` (seconds between pages, 0), `ignore_robots` (false), `allow_cross_origin` (false), `use_sitemap` (true), and `page_pictures` (true; see below). A key left out takes its default. |

The app's project screen sets `name`, `environment`, `success_selector`, `success_text`, and `vendor_sandboxes` through `POST /api/projects/settings`; the MCP tools have no way to change them.

A scan started from the app or the agent writes the `scan` file as pages
arrive, adding `"incomplete": true` until it finishes, so a stopped scan keeps
what it found. Until then, pages of the previous scan it has not reached yet
stay in the file; a finished scan replaces them.

With `page_pictures` on, that scan also saves a picture of each page's first
viewport, a JPEG 640 px wide, in `thumbnails/` beside the project file, and
the page in the `scan` file gains `thumbnail`, the picture's path relative to
the project file. A page that failed to load, refused the scan, or is a login
page has none, and neither do scans from before pictures. Each picture is
named from its page's URL, so a re-scan replaces it. When a scan of the whole
site finishes, the pictures its map doesn't name are deleted, but only those
of pages the project knew: other files in the folder are left alone. A
stopped or failed scan, and adding a page, delete nothing. Pictures may show
account details, so the folder carries a `.gitignore` that keeps it out of
version control, and the MCP tools never return a picture or its path.
`fuzzmark scan` only prints its result, so it takes no pictures.

All path fields may be relative (resolved against the project file's
directory) or absolute. Unknown top-level fields are ignored.

## Logging in

Log in from the app's project screen, or with
`fuzzmark session [<login url>] --project project.json`. Both open a browser
window, wait while the user logs in by hand, replay the login once in a fresh
browser to prove it works, and only then save it. A login that doesn't replay
leaves the previous one in place. In the app the user confirms when they are
done; the CLI takes the first navigation away from the login page, or a URL
matching `--wait-for-url`.

The login is saved to `.fuzzmark/<project file name>-session.json`. It holds
live cookies, so treat it like a password: it is readable by its owner only,
and the folder carries a `.gitignore` that keeps it out of version control. A
fresh checkout therefore has no login, and commands say so until the user logs
in again. Passwords are never asked for or stored.

The same folder keeps `verdicts-<project file name>.json`: the visual verdict
of each capture of the latest runs, with the size and time of the capture and
baseline it was found for, so the project screen's "Next up" list does not
compare a capture twice. Deleting it only costs comparisons.

- Tests run logged in too. Baselines approved before the login may differ, for
  example by a toolbar or an account menu.
- Use a test account with few permissions: a scan follows links, and tests
  submit forms, as that account. The crawl's exclude list still skips logout,
  delete, and token-carrying links.
- On WordPress, a logged-in scan of `/wp-admin/` adds hidden auto-drafts:
  WordPress creates one whenever "Add New" or the dashboard's Quick Draft box
  is opened, and deletes them after a week. Nothing visible changes.
- Scanned pages carry `access`: `login-required` when the URL led to a login,
  `access-denied` on a 403, null otherwise.
- Not captured: logins a site keeps only in `sessionStorage`, and HTTP basic
  auth. The replay check reports the first kind instead of saving it.

## CLI integration

Every operating command accepts `--project <path>`, which loads the file and
uses it as a defaults provider. Explicit flags still win.

| Command | What `--project` provides |
|---|---|
| `scan` | `url` ← `base_url`; `--session` ← `session` |
| `extract` | `url` ← `base_url`; `--scan` ← `scan`; `--session` ← `session` |
| `suggest` | `url` ← `base_url`; `--scan` ← `scan`; `--tables` ← `tables`; `--session` ← `session` |
| `capture` | `--width`/`--height` ← first viewport; `--session` ← `session` |
| `run` | `--width`/`--height` ← first viewport; `--session` ← `session` (Test JSON `session` still wins); `environment` for the guard; `success_selector`/`success_text` for expected outcomes |
| `check` | as `run`, plus `--baselines` ← `baselines` |
| `report` | `--baselines` ← `baselines` |
| `approve` | `--baselines` ← `baselines` |

## Environment guard

Every run is judged against the environment of the host it acts on. The host
table in
[`engine/src/fuzzmark/project/environment.py`](../engine/src/fuzzmark/project/environment.py)
classifies hosts the project file does not cover:

- `local`: `file://`, `localhost`, loopback addresses, `*.ddev.site`, `*.test`, `*.local`.
- `staging`: a leftmost `staging.`, `stage.`, or `dev.` label; Pantheon `dev-` and
  `test-` `*.pantheonsite.io` hosts (`live-` stays production); `*.flywheelstaging.com`.
- `production`: every other host.

On `production`, `run` and `check` refuse a `submit` step, an `interact` click on a
form's submit button, and a `fill` with a security-category value (from the
built-in or the project's custom tables). `--allow-submit` and `--allow-security`
lift those refusals separately. A refusal exits with status 2 and names the host,
the environment, and how to change it. The project's `environment` only covers
its own `base_url` host, so a test that visits another host is judged by the
table. The app and the MCP tools never set the allow flags.

Known third-party form vendors (HubSpot, Marketo, Pardot, Salesforce Web-to-Lead,
Mailchimp, Typeform, Jotform, Google Forms, Formspree, Klaviyo, Zoho, Formstack) are
guarded on every environment, since an embedded vendor form posts to the vendor's
production portal from every copy of a site. The driver aborts any request that
would send them data, lists it under `blocked_requests` in the run and report, and
goes on. `--allow-vendor-submit` lets those requests through; the project's own
host is never treated as a vendor.

`vendor_sandboxes` lets one vendor portal through without the flag, for a sandbox
account that is safe to send test data to. A leading `*.` in the host matches its
subdomains, and `*` elsewhere matches any run of characters, `/` included. A
pattern without `?` matches any query. Matching requests are sent, listed under
`sandbox_requests` with the pattern that matched, and judged as usual.

```json
"vendor_sandboxes": [
  "*.hsforms.com/submissions/*/12345678/*",
  "123-ABC-456.mktoresp.com"
]
```

The loader refuses a pattern whose host is not a known vendor's, since requests
there are never blocked, and a pattern that would let every account of a vendor
through: most vendors take all accounts' submissions on shared hosts, so the
path or query must name the sandbox, such as a HubSpot portal id or a form id.
Only hosts that belong to one account (Marketo Munchkin hosts like
`123-ABC-456.mktoweb.com`, Mailchimp account hosts like
`acme.us12.list-manage.com`) may stand alone.

Most refusals come before the browser starts. A click counts as a submit there
when a `fill` with `expect` comes before it; any other click is refused only
once the page shows it hit a submit button.

## Lifecycle

- `fuzzmark project init <path> --name N --base-url URL [--environment ENV] [--viewport NAME:WxH ...]`
  writes a starter file. Refuses to overwrite an existing file unless `--force`
  is passed.
- `fuzzmark project show <path>` loads the file and prints it with absolute
  resolved paths beside the original verbatim fields. Useful for verifying
  that relative paths point where you expect.
- After init, hand-edit the file to add `tests`, `baselines`, `session`,
  `tables`, or `scan` — the schema is small enough that direct editing is a
  first-class workflow, just like the [Test JSON](test-json-schema.md).

## When to edit by hand

The same principle as the Test JSON: the schema is small and stable, the
loader is the only validator, and the app and an editor see the same bytes.
Adding a viewport, a new test path, or wiring up a captured session is a
one-line edit.
