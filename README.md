# Fuzzmark

Fuzzmark tests the forms and pages of a website. Give it a site's address and
it finds the pages and the form fields on them, suggests values to try in each
field, and runs tests that fill the forms in a real browser, submit them, and
take screenshots. Each run is compared with the screenshots you approved, and
each value with what the site should have done with it, so a layout that broke
or a form that took a bad value shows up. Nothing is installed on the site
under test.

It is a Mac app with an engine behind it that also runs from the command line
and from Claude Code.

## A first run in a minute

1. Open Fuzzmark and type the address of a site you can test under
   **Test a site**, such as `http://localhost:8000`.
2. Press **Start**. Fuzzmark makes a project for the site and scans it.
3. Under **Next up**, press **Test it** beside a form. The test builder opens
   with a test already drafted: a value each field should accept, the submit
   button, and a variant for each value worth trying.
4. Check the values, then **Save test** and **Run now**. The results show as
   the test runs: the screenshots, what the site did with each value, and what
   needs attention. Approve the screenshots that look right, and later runs are
   compared with them.

On a site Fuzzmark counts as production, tests that submit forms are refused.
Start with a copy of the site on your own machine or on a staging server.

## Read more

- [The user guide](docs/user-guide.md) walks through every screen, and covers
  Claude Code and the command line. The app's Help button opens it beside the
  screen you are on.
- [The specification](docs/fuzzmark-spec.md) says what Fuzzmark is for, how
  it works, and what was decided along the way.

## Building from source

Fuzzmark has two parts: the engine in `engine/` (Python) and the app in `app/`
(Flutter, macOS). The app starts the engine itself.

The engine:

```bash
cd engine
python3 -m venv .venv
source .venv/bin/activate
pip install -e '.[test]'
playwright install chromium
```

Check it with `fuzzmark extract "file://$(pwd)/fixtures/form.html"`, which
prints six form fields.

The app, from `app/` with the engine built:

```bash
flutter run -d macos
```

The app looks for `engine/.venv/bin/fuzzmark` above the folder it runs from.
To use another engine, set `FUZZMARK_BIN` to its path in the environment the
app starts in.

To use Fuzzmark from Claude Code in this repository, approve the `fuzzmark`
MCP server the first time `claude` asks: `.mcp.json` starts it from the
engine, and `.claude/skills/fuzzmark-qa` tells Claude how to use it.

The tests and how to run them are in [`CLAUDE.md`](CLAUDE.md).

## Layout

```
fuzzmark/
├── app/        The Mac app (Flutter)
├── docs/       The user guide and the specification
├── engine/     The engine and its command line (Python)
└── examples/   A sample project to try the command line on
```
