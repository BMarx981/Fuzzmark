# UX review of the Fuzzmark app (2026-12-29)

A heuristic review of the macOS app, done from its code, the user guide, and
the guide's screenshots while the screen was locked. Each finding points at
the code it comes from (paths under `app/lib/` unless given). Severity:
**blocks** the user can't finish or loses work; **confuses** they may get it
wrong; **slows** extra steps or waiting; **polish**.

## Keep as is

- One field from a URL to a scanned project; a site already tested opens its
  project.
- Every refusal in the journey builder says why (locks, drags, Go to).
- Removing a page has Undo; the scan box says what a stopped scan kept.
- The results screen's one filled button moves to the next action (Review N
  changes, Run again).
- The viewer's keyboard flow: arrows between captures, A approves and jumps to
  the next unapproved one.
- Verdict badges carry an icon as well as a hue.
- Test this form drafts values and variants and warns that every run submits.

## 1. Work that can be lost

| # | Finding | Sev | Where |
|---|---|---|---|
| 1.1 (done, step 1) | Leaving the test builder (breadcrumb, sidebar, ⌘[, ⌘K) drops the test without asking; LeaveGuard holds only while saving | blocks | `screens/test_builder_screen.dart:692` |
| 1.2 (done, step 1) | Picking another page in the test builder's list wipes every value and variant without asking | blocks | `screens/test_builder_screen.dart:391-413` |
| 1.3 (done, step 1) | Leaving the journey builder drops every walked step, and an open recording | blocks | `screens/journey_builder_screen.dart:862`, `:134-141` |
| 1.4 (done, step 6) | A save refused for an existing name fails after the dialog closes, in raw engine words ("refusing to overwrite existing file: <path>"); the dialog's entries are lost; the default name `<path>-smoke` collides on a second test | confuses | `screens/test_builder_screen.dart:575-582`, `engine/.../server/routes.py:1188` |
| 1.5 (done, step 1) | Remove step on one field of Test this form removes the whole form test, its capture and its variants; the dialog names one step | confuses | `screens/journey_builder_screen.dart:723`, `:795`, `:2070` |
| 1.6 (done, step 1) | Journey Undo covers adds and moves only: after an edit it removes the last added click instead; no Redo, no ⌘Z; the guide says it "takes back the last thing you did" | confuses | `state/journey.dart:389-397`, `docs/user-guide.md:290` |
| 1.7 (done, step 1) | Discard what it recorded, beside Stop, drops a recording at once | confuses | `screens/journey_builder_screen.dart:1362` |
| 1.8 (done, step 1) | Remove login has no confirm or undo; getting it back means logging in again with any second step | confuses | `screens/login_panel.dart:60-64` |
| 1.9 (done, step 1) | Forget on the projects screen has no undo | polish | `screens/projects_screen.dart:151-154` |
| 1.10 (done, step 1) | Variants: up to 100, each removed by its own ✕, no undo or remove all | slows | `screens/test_builder_screen.dart:1372` |

## 2. Approving baselines

| # | Finding | Sev | Where |
|---|---|---|---|
| 2.1 (done, step 2) | Approving overwrites the old baseline with no copy kept, and the snackbar has no Undo; every non-pass capture, layout breaks included, starts selected, so Approve all is one click | confuses | `engine/.../baselines/approve.py:145`, `screens/results_screen.dart:204`, `:291-300` |
| 2.2 (done, step 2) | The card's "Approve" chip only selects; the grid's row checkboxes only filter what is shown, which silently changes what Approve all approves | confuses | `screens/capture_card.dart:84-88`, `screens/variant_grid.dart:330-336` |
| 2.3 (done, step 2) | After the last approval the viewer sits on a disabled button with no done state | polish | `screens/diff_viewer.dart:108` |

## 3. Words, numbers and colours

| # | Finding | Sev | Where |
|---|---|---|---|
| 3.1 (done, step 3) | Visual verdicts show engine names: layout-break, size-shift, content-change, no-baseline | confuses | `theme/fuzzmark_verdicts.dart:201` |
| 3.2 (done, step 3) | Layout changes share the bug red, so a grid of layout changes looks like a grid of failures, while the summary calls them amber | confuses | `theme/fuzzmark_verdicts.dart:26-28`, `:86-91`, `screens/results_summary.dart:62` |
| 3.3 (done, step 3) | Each finding row starts with a green ✓ "accepted" beside its red finding | confuses | `screens/findings_panel.dart:763` |
| 3.4 (done, step 3) | "clean: no oracle fired" is jargon and wears the pass check, which reads as safe | confuses | `screens/findings_panel.dart:106` |
| 3.5 (done, step 3) | Capture cards read "ssim 0.9876 / 0.9900" | confuses | `screens/capture_card.dart:67` |
| 3.6 (done, step 3) | The summary says 2 security findings, the chip says Security 1 | confuses | `screens/results_data.dart:312`, `:349-355` |
| 3.7 (done, step 3) | Raw exception text in banners: scans, runs, the journey builder, the boot screen ("scan job stream closed before a terminal event", SocketException …) | confuses | `state/scan_controller.dart:92,164,173`, `state/run_controller.dart:230,475,487`, `screens/journey_builder_screen.dart:169`, `main.dart:127` |
| 3.8 (done, step 3) | Settings jargon: "host table", "CMS rules only", "vendor submit", "Success selector" | confuses | `screens/project_screen.dart:467-483`, `:1123`, `:1167` |
| 3.9 (done, step 3) | Smaller: lone "list"/"form" on idea rows; "file missing"; "Starting fuzzmark engine…"; lock text "by Click "Menu""; a vague "N finding" in test lists; the vendor panel names a CLI flag | polish | `screens/pages_section.dart:222`, `screens/capture_card.dart:170`, `main.dart:126`, `state/journey.dart:130`, `screens/test_table.dart:28`, `screens/findings_panel.dart:387` |

## 4. First run and the project shell

| # | Finding | Sev | Where |
|---|---|---|---|
| 4.1 (done, step 4) | A wrong or unreachable address "succeeds": the scan reports 1 page, Next up says nothing is waiting, and the page's load error is never shown | blocks | `engine/.../project/start.py:39-75`, `scanner/crawler.py:207-238`, `screens/pages_section.dart:386-395` |
| 4.2 (done, step 4) | After a scan the filled button is New test (an empty builder), not Next up's Test it, the guide's quickest path | confuses | `screens/project_screen.dart:692-696` |
| 4.3 (done, step 4) | Start's refusals flash in a snackbar away from the field | confuses | `screens/projects_screen.dart:119-123` |
| 4.4 (done, step 4) | Recent projects show the project.json path, not the site or when it was last scanned | confuses | `screens/projects_screen.dart:350-358` |
| 4.5 (done, step 4) | Leaving a project mid-scan loses sight of a scan the engine keeps running | confuses | `state/scan_controller.dart:177-187` |
| 4.6 (done, step 4) | Rename is hidden in the Environment dialog | confuses | `screens/project_screen.dart:964-970` |
| 4.7 (done, step 4) | "Login saved. Re-scan …" has no Re-scan action; "N more after these" can't be opened; Next up's load failure has no retry | slows | `screens/project_screen.dart:334`, `screens/next_up_section.dart:61`, `:75-83` |
| 4.8 (done, step 4) | Scan progress has no end though the page limit is known; Runs shows two unlabelled numbers | polish | `screens/project_sidebar.dart:271`, `:170-193` |
| 4.9 (done, step 4) | More options opens a New project dialog with no default folder and no scan after Create | slows | `screens/projects_screen.dart:288-292`, `:468-547` |

## 5. Building a form test

| # | Finding | Sev | Where |
|---|---|---|---|
| 5.1 (done, step 5) | A saved test can't be opened again to change it; after a finding the only way is to rebuild it, and the old name is refused | blocks | no route; `screens/project_screen.dart:412` builds only new tests |
| 5.2 (done, step 6) | Clicking a chip shows nothing (the variant lands below the fold); chips never show which are already variants; only security chips show their value on hover, though the guide says all do | confuses | `screens/test_builder_screen.dart:1239-1251`, `:144-183`, `docs/user-guide.md:203` |
| 5.3 (done, step 6) | Problems wait until Save and come one at a time in a passing snackbar | confuses | `screens/test_builder_screen.dart:546-573` |
| 5.4 (done, step 6) | The expected outcome vanishes without a word when a variant is added or the value edited | confuses | `screens/test_builder_screen.dart:182`, `:348-353` |
| 5.5 (done, step 6) | A required field can be saved empty in the control after a refused chip | confuses | `screens/test_builder_screen.dart:657-668` |
| 5.6 (done, step 6) | The page list counts clickables, not form fields, so Contact looks like Home | slows | `screens/test_builder_screen.dart:918-933` |
| 5.7 (done, step 6) | "Run: 14 submits" saves too but doesn't say so, and only appears once a submit is ticked | confuses | `screens/test_builder_screen.dart:1595-1603` |
| 5.8 (done, step 6) | Reading a page is a bare spinner; three empty or error states have no action | slows | `screens/test_builder_screen.dart:752`, `:763`, `:815`, `:841` |
| 5.9 (done, step 8) | An empty scan shows "0 pages · re-scan to see which have form fields" and nothing else | confuses | `screens/pages_section.dart:54` |
| 5.10 (done, step 8) | Test rows in the page tree show a raw path and open Run, where TestTable opens the latest results | confuses | `screens/pages_section.dart:526-535` |
| 5.11 (done, step 8) | The orange (!) mark for an untested form reads as a fault; Pages has no search or forms-only filter | slows | `screens/pages_section.dart:368-381`, `:58` |
| 5.12 (done, step 6) | Variant rows show `name` attributes, not labels; the expectation column has no header; a spaces-only value looks empty | polish | `screens/test_builder_screen.dart:342-346`, `:1360` |
| 5.13 (done, step 6) | The save dialog's capture-name help is clipped; Filename is jargon; the wait setting lives only there | polish | `screens/test_builder_screen.dart:1852-1879` |
| 5.14 (done, step 8) | The page screen puts New test beside Test this form with nothing saying how they differ; a login-required page has no Log in button | confuses | `screens/page_screen.dart:65`, `:117-127`, `:156` |

## 6. Building a journey

| # | Finding | Sev | Where |
|---|---|---|---|
| 6.1 (done, step 6) | Each arrow press replays the whole journey and submits its forms again; three places means three replays | slows | `screens/journey_builder_screen.dart:529-571` |
| 6.2 (in part, step 6: what it is doing shows over the page) | Replays show no progress and can't be stopped; the busy text is a small caption far from the page | slows | `api/client.dart:3104`, `screens/journey_builder_screen.dart:1023` |
| 6.3 (done, step 6) | Switched-off buttons never say why (Test this form, Record, the add bar after a failed step, the first group's earlier arrow) | confuses | `screens/journey_builder_screen.dart:1032-1042`, `screens/journey_filmstrip.dart:279` |
| 6.4 (done, step 6) | The earlier-page note says links add to the last page; they are switched off | confuses | `screens/journey_builder_screen.dart:1544-1547` |
| 6.5 (done, step 6) | Locks and steps say "page 2", but cards show no numbers | confuses | `state/journey.dart:130`, `screens/journey_filmstrip.dart:346` |
| 6.6 (done, step 6) | A new journey gives no hint how to begin | confuses | `screens/journey_builder_screen.dart:1442` |
| 6.7 (done, step 6) | Every clicked-to page wears a lock even when nothing in the journey can move; movable cards show no grab cursor | polish | `screens/journey_filmstrip.dart:159-180` |
| 6.8 (done, step 6) | "After the move a step no longer works. Undo puts the order back." with Undo far away | slows | `screens/journey_builder_screen.dart:569` |
| 6.9 (done, step 6) | Steps move only by drag; groups have keys | polish | `screens/journey_builder_screen.dart:1165` |
| 6.10 (done, step 6) | The recorder's failure doesn't name the step; a capture's ✕ looks live while recording; step rows don't look clickable; an idea says "Opening the page…" while it walks | polish | `screens/journey_builder_screen.dart:393`, `:1393`, `:1220`, `:1410` |

## 7. Runs, the viewer and the keyboard

| # | Finding | Sev | Where |
|---|---|---|---|
| 7.1 (in part, step 7: elapsed time and Cancelling) | Long runs show no elapsed time or estimate; Cancel gives no feedback; the screen can't be left during a run | slows | `screens/results_summary.dart:67-83`, `state/run_controller.dart:260`, `screens/results_screen.dart:371` |
| 7.2 (done, step 7) | Run… opens a ready card that hides the last results | slows | `screens/test_table.dart:137-141`, `screens/results_screen.dart:530` |
| 7.3 (done, step 7) | Watch run is on by default and forgotten each time | polish | `screens/results_screen.dart:58` |
| 7.4 (done, step 7) | Side-by-side panels zoom and pan separately; the slider and modes have no keys; Diff has no legend; temp paths under every panel | slows | `screens/diff_viewer.dart:493-501`, `:377-388`, `:505` |
| 7.5 (done, step 8) | The results page repeats every outcome under the grid and gives each capture a full card | slows | `screens/results_screen.dart:615-644` |
| 7.6 (done, step 7) | No shortcuts outside the viewer and ⌘K: no ⌘S, ⌘R, ⌘., ⌘Z; Enter doesn't submit several dialogs | slows | `screens/` (no `SingleActivator` elsewhere) |

## Bigger ideas, beyond one item

- Replays and walk steps as jobs with progress events: "Replaying step 4 of
  12", Stop, a failed step marked as it fails, and one replay after quick
  moves.
- Runs and scans that keep going when you leave, shown in the sidebar, with a
  notice when they finish.
- A triage queue: findings first, then visual changes, by keyboard.
- ⌘K as a command palette with actions as well as places.
- A guided first run: the start page's picture as soon as the scan has it,
  then a short summary whose button is Test it on the best form.
