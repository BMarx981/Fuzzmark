# Item 17 mockups: from URL to first test, and journeys

Screen sketches for the spec's §11, item 17. They show layout and wording,
not final styling; the app keeps its current theme. Step numbers refer to
the item's steps.

## 1. Projects screen: start from a URL (step 7)

```
+--------------------------------------------------------------------+
|  Fuzzmark                                                          |
|                                                                    |
|   Test a site                                                      |
|   +-------------------------------------------------+ +---------+  |
|   | http://fuzzmark-drupal.ddev.site                | |  Start  |  |
|   +-------------------------------------------------+ +---------+  |
|   Creates ~/Fuzzmark/fuzzmark-drupal.ddev.site and scans it.       |
|   Name and folder can be changed later.                            |
|                                                                    |
|   Recent projects                          [Open project file...]  |
|   > fuzzmark-wp           local    3 tests    2 findings           |
|   > examples              local    2 tests                         |
+--------------------------------------------------------------------+
```

`Start` makes the project and opens the project screen with the scan
already running. An existing project for the same host opens instead of
a second one being made.

## 2. Project screen while the scan runs (steps 8 and 9)

```
+--------------------------------------------------------------------+
| <  fuzzmark-drupal.ddev.site                                       |
|    Environment: LOCAL  [change]          Logged in as saved login  |
+--------------------------------------------------------------------+
| Scanning... 14 pages found        [Stop]  |  NEXT UP               |
|                                           |  1 Contact form never  |
| PAGES                                     |    tested   [Test it]  |
|  /                       0 forms  12 links|  2 3 captures to review|
|  |- /blog                0 forms  24 links|    in blog-to-post     |
|  |  |- /blog/post-a      1 form    6 links|              [Review] |
|  |  |- /blog/post-b      1 form    6 links|  3 /admin needs a login|
|  |  '- ... 8 more                         |    [Log in]            |
|  |- /contact        (!)  1 form    4 links|                        |
|  '- /admin          (lock)                |  JOURNEY IDEAS         |
|                                           |  > Home > Blog > a post|
| TESTS                                     |  > Home > Contact >    |
|  blog-to-post   journey  3 need review    |    send the form       |
|  contact-email  form     1 finding        |                        |
+--------------------------------------------------------------------+
  (!) = a form never tested   (lock) = needs a login
```

Pages appear in the tree as the scan finds them; any row opens before the
scan ends. Nothing needs saving: the user removes a page with its row menu.

## 3. Journey builder: walking the site (steps 2 and 3)

```
+--------------------------------------------------------------------+
| <  New journey: blog-to-post                [Run 1x]  [Save]       |
+------------------------------+-------------------------------------+
| STEPS                        |  /blog   "Blog | Fuzzmark Drupal"   |
|  1 Start at /    (logged in) |  +-------------------------------+  |
|    [capture: home]           |  | Blog                          |  |
|  2 Click "Blog"              |  | +---------------------------+ |  |
|    [capture: blog]           |  | | Post A   <- hover outline | |  |
|  3 Scroll to bottom          |  | +---------------------------+ |  |
|  4 > you are here (/blog)    |  | | Post B                    | |  |
|                              |  | | Post C                    | |  |
|  Add: [Scroll] [Capture]     |  | [Load more]                   |  |
|       [Check text] [Wait]    |  +-------------------------------+  |
|       [Test this form]       |  LINKS AND BUTTONS (24)   [filter]  |
|                              |  > Post A      item 1 of 10 in list |
|  [Undo last step]            |  > Post B      item 2 of 10 in list |
|                              |  > Load more   button               |
|                              |  FIELDS (0)                         |
+------------------------------+-------------------------------------+
```

Clicking an outlined element on the picture, or a row in the list, runs
it in the engine's browser and adds the step. A list item asks once:

```
+------------------------------------------------+
|  "Post A" is item 1 of 10 in a list.           |
|  ( ) This post, every run                      |
|      Captures stay comparable; fails if the    |
|      post is removed.                          |
|  ( ) The 1st item of the list, every run       |
|      Follows the newest post; its captures     |
|      change when the list does.                |
|                              [Cancel]  [Click] |
+------------------------------------------------+
```

Clicking an earlier step opens it for editing; the steps after it are kept
and replayed once the edit is made, and a step that no longer works is
marked. On a production host the walk follows links but refuses submits
and security values, as runs do.

## 4. Starter test for a form (step 6)

```
+--------------------------------------------------------------------+
| <  New test: contact-form                [Run: 34 submits]  [Save] |
+--------------------------------------------------------------------+
| Started from the form on /contact. Check the values before the     |
| first run: every run really submits the form.                      |
|                                                                    |
| FIELD          VALUE (the control)         VARIANTS                |
| Your name      Ada Lovelace                8 (empty, long, ...)    |
| Your email     ada@example.com             12 (no @, plus-tag,...) |
| Subject        Hello                       6                       |
| Message        Testing the contact form.   7                       |
| Submit         "Send message"                                      |
| Capture        contact-form-after-submit                           |
|                                                                    |
| [ ] Bypass browser validation                                      |
+--------------------------------------------------------------------+
```

It is a draft in the existing builder: nothing runs or saves until the user
presses a button, and the run button shows how many submits a run makes.

## 5. Journey run and report (step 4)

```
+--------------------------------------------------------------------+
| <  blog-to-post   run 14:02          2 pass  1 needs review         |
+--------------------------------------------------------------------+
|  1 /          2 /blog        4 /blog/post-a                         |
|  +-------+    +-------+      +-------+                              |
|  | thumb |--> | thumb | ---> | thumb |                              |
|  +-------+    +-------+      +-------+                              |
|   pass         pass          content-change                         |
|                                                                    |
|  When a step fails:                                                |
|  +-------+    +-------+      +- - - -+                              |
|  | thumb |--> | thumb | -X-> | stop  |  Step 4 could not find       |
|  +-------+    +-------+      +- - - -+  "Post A" on /blog.          |
|                                         [See the page it stopped on]|
+--------------------------------------------------------------------+
```
