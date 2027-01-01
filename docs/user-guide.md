# Fuzzmark user guide

Fuzzmark tests the forms and pages of a website you are building or looking after. You give it the address of the site. It finds the pages and the form fields on them, suggests values to try in each field, and runs tests that fill the forms in a real browser, submit them, and take screenshots. Each run's screenshots are compared with the ones you approved, so a change you didn't mean to make shows up. Each value is checked against what the site should have done with it, so a form that takes a bad email address, or refuses a good one, shows up as well.

Nothing is installed on the site. Fuzzmark visits it the way a person does, through a browser on your Mac.

This guide follows the app from the first screen to a reviewed run, then covers a few things that apply everywhere, using Fuzzmark from Claude Code, and the command line. Every screen has a Help button (the question mark at the top right) that opens this guide beside the screen at the part about it.

## Words Fuzzmark uses

- **Project**: one site you test, kept in a folder with a `project.json` file. Its tests, saved scan, baselines, and runs live in the same folder.
- **Scan**: Fuzzmark following the links on your site to find its pages and the form fields on each.
- **Test**: a saved list of steps that visits a page, fills its form, clicks, and takes screenshots. A **journey** is a test that moves through several pages.
- **Control**: the values in a test that the form should accept. Each run fills them first.
- **Variant**: the same test run again with one value changed, such as an email address with no `@`. A test can have up to 100.
- **Capture**: a screenshot a test takes at a step you choose.
- **Baseline**: a capture you approved. Later runs are compared with it.
- **Verdict**: what a comparison or a check found. `pass` means the capture matched its baseline, or the site did what it should have with a value.
- **Finding**: something that looks like a bug: the site took a value it should have refused, refused one it should have taken, failed with an error, or let a security value do something in the page.

## Projects

The projects screen is the first thing Fuzzmark shows. While it starts, it says "Starting fuzzmark engine…"; if that fails, it says why and offers **Retry**.

![The projects screen with a site's address typed under Test a site](images/guide/start.png)

### Test a site

Type the address of a site you can test under **Test a site**, such as `http://localhost:8000`, and press **Start** (or Enter). Fuzzmark makes a project for it in a folder under `~/Fuzzmark` named after the site, and starts scanning it straight away. If you already have a project for that site, Start opens it instead, and scans it if no scan has found its pages yet. When Fuzzmark can't use what you typed, the reason shows under the field.

> **Tip:** Start with a copy of the site on your own machine or a staging server. On a site Fuzzmark counts as production, tests that submit forms are refused: see [The environment guard](#the-environment-guard).

### Recent projects

Projects you have opened are listed under **Recent projects**, with a picture of their home page, the site's address, when it was last scanned, their environment, and how many tests they have. Rest the pointer on a name to see where the project's file is. Click a project to open it. The cross on the right, **Forget**, takes it off the list and leaves its folder alone; **Undo** puts it back. **Open project file** opens a project from its `project.json`, for example one a colleague shared.

![Recent projects, with the bakery site's project](images/guide/projects.png)

### A project by hand

**More options** opens **New project**, for when you want to choose the name and folder yourself. Give it a **Name** and the **Address of the site**, and press **Create**. Fuzzmark makes a folder named after the project in `~/Fuzzmark`, or in the one you pick with **Change folder**, and scans the site.

### Appearance

The appearance button at the top right of every screen chooses **Match macOS**, **Light**, or **Dark**. Fuzzmark remembers the choice, and the size and place of its window, from one launch to the next.

## A project

A project opens on its **Overview**: what needs you first, then its tests, then ideas for journeys.

![The overview of a project: Next up's cards at the top, then the tests with their latest results](images/guide/project.png)

At the head of the overview are **New journey** and **New test**, with the site's address below. Before the first scan, the overview offers **Scan** and **Log in…** instead of what's next.

### Finding your way around

Every screen of a project has the same frame. The line at the top says where you are, such as Projects / Bakery / Pages / Contact. Click any part of it to go back to that screen, or press **⌘[** to go back one screen.

The sidebar on the left goes to each part of the project:

- **Overview**: what to do next, every test, and journey ideas.
- **Pages**: the pages of the site, as a tree or a grid, with **Add a page**.
- **Tests**: the tests of one page or form.
- **Journeys**: the tests that move through several pages, and journey ideas.
- **Runs**: each test's latest run, newest first. Click one to open its results. The red label beside **Runs**, such as **2 to check**, is how many of them went wrong or have captures to review.
- **Settings**: the environment, the login, the scan settings, and the project's files.

The numbers count what each part holds. At the foot of the sidebar is the scan: when the site was last scanned, how many pages it has, and **Re-scan** (**Scan** the first time).

On the test builder, the journey builder, and results, the sidebar shrinks to icons to leave more room; rest the pointer on one to see its name. The arrow at the top of the sidebar shrinks or widens it on any screen. Fuzzmark remembers one choice for those three screens and one for the rest.

> **Tip:** Leaving the test builder or the journey builder keeps what you haven't saved as a draft. A run that is going keeps you on its screen until it finishes or you cancel it.

### Jump to

Press **⌘K** on any screen of a project, or click **Jump to a page, test, or run** at the top, to go straight to something by name. In a narrow window that box is only a magnifying glass.

![Jump to, with what matches "contact"](images/guide/jump-to.png)

Type part of a name, or of a page's address. The list has the project's pages, tests, journeys, latest runs, and the parts of the sidebar, and what each one is shows on the right; adding a word such as **test** or **run** keeps only those. Press Enter to open the one marked, the up and down arrows to mark another, or click one. Escape closes the list.

Each opens where the sidebar lists it, so a page opens under **Pages**. A test or a run opens its latest results, and a test that has never run opens ready to run.

### Keyboard shortcuts

- **⌘S** saves in the test builder and the journey builder.
- **⌘R** runs: the test on its results, or in a builder, after saving it.
- **⌘.** cancels the run that is going.
- **⌘Z** and **⇧⌘Z** undo and redo in a builder. On results, ⌘Z takes back the last approval.
- **⌘K** opens Jump to, and **⌘[** goes back.
- **Enter** presses a dialog's main button, and **Escape** closes the dialog. In a box of several lines Enter starts a new line, and **⌘Enter** presses the button. The two questions about something that can't be undone, removing a login and replacing a test that changed meanwhile, wait for a click.

The keys that work while you compare captures are under [Comparing a capture](#comparing-a-capture).

### The lists of tests

**Overview**, **Tests**, **Journeys**, and a page's own screen list tests the same way: the test's name and kind, the result of its latest run, and when that was. Small pictures show the pages the test visits, in order: the first three, then how many more. Rest the pointer on one to see it larger. Click a test to open its latest results. **Run…** opens them too, with **Run again** as the main button, and you start the run there. The pencil opens the test to change it: see [Changing a saved test](#changing-a-saved-test).

A test or journey you left before saving it is listed above the others as **not saved yet**, with how long ago you left it. Changes to a saved test that you left are listed the same way, as **changes not saved yet**. **Continue** opens it as it was. The cross throws it away, and **Undo** brings it back.

The latest result says what went wrong, such as **2 security findings**, **3 values mishandled** (the site took a value it should have refused, or refused a good one), or **1 failed check**, and what waits for you, such as **3 to review**. **All pass** means none of that. **Not compared yet** means Fuzzmark hasn't compared those captures with their baselines so far; opening the results does.

### Scanning the site

A scan follows the links from the site's address to find its pages, and notes the form fields on each. Pages appear under **Pages** as they are found. The foot of the sidebar counts them, on whichever screen you are, and **Stop** there ends the scan early, keeping what it found. Scan again whenever the site has changed. You can close the project while it scans: the scan goes on, and it is there when you open the project again.

When the start address doesn't open, answers with an error, or leads to another site, the scan fails and says why, and the pages of the last scan stay. Check that the site is running and that the address is right, then scan again.

A scan only visits pages on the site's own host, follows the site's `robots.txt`, and stops after a number of pages. It doesn't submit forms.

### Scan settings

**Scan** and **Re-scan** open **Scan the site** first.

![Scan the site, with More settings open](images/guide/scan-settings.png)

- **Start address** is where the scan begins. Changing it changes the project's address.
- **Most pages** stops the scan after that many pages. It starts at 50.
- **More settings** shows the rest: **Link depth** (how many clicks from the start address to follow, 3 to start with), **Seconds between pages** (to go easy on a slow server), **Ignore robots.txt**, **Follow links to other hosts**, **Read the sitemap**, and **Page pictures**.

With **Page pictures** ticked, as it is to start with, the scan keeps a small picture of the top of each page in the project's `thumbnails` folder, and the next scan replaces it. A page that didn't load, refused the scan, or is a login page gets none, and Fuzzmark shows an icon in its place. So does a project last scanned before Fuzzmark took pictures: re-scan it to get them. Pictures of pages behind a login may show account details, so git ignores the folder. If you untick it, no pictures are taken, and the old ones are deleted when the next scan finishes.

The settings are saved with the project when the scan starts, so the next one starts with them. **Settings** shows the ones saved now, and **Change and scan…** there opens the same window. **Use the defaults** puts the hidden ones back.

### The page tree

![The page tree, with a page from the sitemap and one added by hand](images/guide/pages.png)

**Pages** lists what the scan found, each page under the page it was found on. A page shows how many form fields it has, or "no fields", "needs a login", or "access denied". A page that didn't load says "didn't open", or the error the site answered with, such as "error 404"; rest the pointer on it to see why. Marks beside a page say a test on it has findings or captures to review, that it has a form no test submits yet (a pencil), or that it needs a login. Click a page to open it: see [A page](#a-page).

A site with 8 pages or more has a search above the tree: type part of a page's title or address. **With form fields** leaves only the pages that have some. Both work in the grid too.

Each page has a small picture from the last scan. Rest the pointer on it to see it larger.

**Grid**, at the top right, shows the pages as cards with bigger pictures instead, and **Tree** goes back. Fuzzmark remembers which you chose. The cards leave out the tests and the number of links.

![The same pages as a grid of cards](images/guide/pages-grid.png)

In the tree, the tests that visit a page are listed under it, each with how its latest run went, the worst first. Click one to open its latest results, or press its play button to open it ready to run. A test that visits no page in the scan is still under **Tests** or **Journeys**.

To leave a page out, use the **⋮** menu beside it and **Remove from the tree**. Later scans skip it and the links on it. **Restore…** at the top brings removed pages back.

### Adding a page

A scan only finds pages that something links to. For a page nothing links to, like an email landing page or a form in a menu the theme hides, press **Add a page** and type its address or its path on the site.

![Add a page, with the path of a landing page](images/guide/add-page.png)

Fuzzmark visits it at once and adds it to the tree with the tag **added**, and every later scan visits it too. A page found in the site's sitemap, and not through a link, is tagged **sitemap**. Adding a page never reaches another host or a login page.

### Next up

**Next up**, at the top of the overview, has a card for each thing that is waiting, most urgent first: findings, captures to review, forms no test submits yet, pages behind a login, and tests that have never run. The latest run comes first among findings and among captures to review. Each card shows the page it is about, and for a test the first page it visits. Its button takes you there: **Review**, **Open results**, **Test it**, **Log in**, or **Run…**. The first five show, and a button below them opens the rest.

> **Tip:** After the first scan, Next up usually offers **Test it** on a form. That's the quickest way to a first test: it opens the test builder with a test already drafted.

### Journey ideas

**Journey ideas** suggests a few paths through the site from what the scan found, such as a list and one of its items, or a page with a form, each with a picture of that list or form page. Click one to open it in the journey builder, already walked.

### Logging in

Some pages only show to someone logged in. Press **Log in…** under **Settings**, or on the note above the page tree when a scan met a login, and give the address of the site's login page, then **Open browser**. A browser window opens: log in as you normally would, two-factor step included, and once you can see your account, press **I'm logged in** in Fuzzmark. Fuzzmark checks that the login works and saves it with the project. Scans, tests, and journeys then open the site logged in. Press **Re-scan** on the message that follows to reach the pages behind the login.

![Log in to the site](images/guide/login.png)

Fuzzmark never asks for or saves your password: it keeps the site's cookies in a private file that git ignores. Use a test account with few permissions, because scans follow links and tests submit forms as that account. When a login stops working, Next up and **Pages** say so, and you can log in again from either.

### Project settings

Open **Settings** in the sidebar to see the project's name, its environment, its success signal, its login, its scan settings, its form service sandboxes, and its files. **Edit**, beside the name, opens **Project settings**.

![Project settings](images/guide/project-settings.png)

- **Name**: the project's name. To move a project, move its folder and open its `project.json` from the new place.
- **Environment**: **Auto** goes by the site's address; otherwise choose **local**, **staging**, or **production**. See [The environment guard](#the-environment-guard).
- **Element shown after a successful submit** and **Text shown after a successful submit**: something only a successful submit shows, such as `.contact-thanks` (a CSS selector) or "Your message has been sent". Fuzzmark knows the usual signs of WordPress and Drupal forms; on other sites, setting one tells an accepted value apart from a refused one.

### Form service sandboxes

Forms that send to a service such as HubSpot or Marketo reach your real account there from every copy of a site, so test runs block those requests. If the service gives you a sandbox account, **Edit sandboxes** lists it, one pattern per line without `https://`, for example `*.hsforms.com/submissions/*/12345678/*`. The pattern has to name your own sandbox, such as its portal or form id, because services share their hosts across accounts.

## A page

Clicking a page in the tree or the grid opens it: its picture from the last scan, its address, how many form fields it has, and the tests that visit it. Click the picture to see it larger; **Esc** closes it.

![A page with a contact form](images/guide/page.png)

- **Open in browser** opens the page in your own browser.
- **Start a journey here** opens the journey builder on this page.
- **Test this form** opens the test builder with a test drafted for the page's form: values, variants, and the submit button. It is there when the page has form fields.
- **New test** opens the test builder on this page with nothing filled in.
- **Log in…** is there when the scan met a login instead of the page. Once the login is saved, **Re-scan** takes its place.

## The test builder

The test builder makes a test for one page's form: the values to fill, the variants to try, the button that submits it, and the checks to make after.

![The test builder with a drafted test for the contact form](images/guide/test-builder.png)

The pages from the scan are on the left, each with its picture, its path, and how many form fields it has. Rest the pointer on a picture to see it larger. Pick a page to read its fields, buttons, and links. Each page keeps its own work: pick another page, or leave the builder, and what you did stays as a draft, marked **Draft** in the list. Come back and it carries on where you left off; **Start over** clears it. When you came from **Test this form** or Next up's **Test it**, the page is picked and a test is drafted: every field has a value it should accept, the form's submit button is ticked, and a variant is added for each suggestion that comes with an expected outcome. A note at the top says so. Check the values before the first run, because every run really submits the form.

When a page has more than one form, **Which form?** asks which one to test.

### Fields and their values

Each field under **FIELDS** has its label, its kind, its selector, and a box for its value. The values here are the control: what a real person would type, which the form should accept. A checkbox can be left, checked, or unchecked, a radio button selected, and a dropdown set to one of its options. Tests don't set file inputs.

**New each run**, on text fields and text areas, adds a short code to the value (` fz-` and 8 digits), new on every run. Some sites refuse text they have already seen, as WordPress does with a repeated comment; the code makes each run's text new. Captures cover the code, and results show the value without it.

**Wait after filling**, below the fields, adds a pause before the clicks, for forms with a time-based spam check, such as Drupal's Honeypot (5 seconds).

### Suggestion chips

Under each field are suggestion chips: values worth trying in that kind of field. Their colours say what kind of value they are:

- **Teal**: values the field should accept, in other formats or languages.
- **Violet**: values the field should refuse, such as an email address with no `@`.
- **Olive**: edges, such as the longest value allowed or one long enough to break the layout.
- **Grey**: empty values and choices.
- **Navy, with a shield**: security values (see [Security checks](#security-checks)).

Hover over a chip to see its value and what the site is expected to do with it. Click a chip to add it as a variant: it gets a tick, and clicking it again takes the variant out. **Add all with an expectation** adds every chip that has one.

A chip that tries an option a dropdown doesn't offer stays off until you turn on **Bypass browser validation** at the bottom, because a browser can only choose the options a list offers.

### Variants

Each variant runs the test again with one field changed, so a refusal can only be blamed on that field. **VARIANTS** lists them: the field, the variant's name, its value, which you can edit, and what the site should do with it: **accepted**, **rejected**, or **not set**. Changing a value clears what the site should do with it, since that was said of the old value. The cross removes a variant.

![Variants: each row changes one field, with the value to try and what the site should do with it](images/guide/test-builder-variants.png)

> **Tip:** Every variant submits the form once more. The run button at the bottom shows how many submits a run makes.

Without variants, a field's **Expected outcome** can say whether the site should accept or reject its value. Only one field at a time can have one. It waits while there are variants, which each have their own, and is back once they are gone.

### Buttons and links

**BUTTONS AND LINKS** lists what can be clicked on the page. Tick the button that submits the form. Variants and expected outcomes need it, because they are judged after the submit.

### Checks after the clicks

**Add check** adds something to check once the clicks are done: **Text is visible**, **URL contains**, **Element is visible**, **Element is hidden**, **Field is marked invalid**, **Response status is**, or **No console errors**. A check that fails is reported, and the run goes on.

### Undo and drafts

**Undo** at the bottom takes back your last change, whether that was a value, a variant you removed, or a check, and the arrow beside it makes it again. ⌘Z and ⇧⌘Z do the same; while you type in a field they work on that field's text. **Remove all** beside **Variants** clears them in one go, and Undo brings them back.

You never have to save before leaving. A test you haven't saved is kept as a draft, also when you quit Fuzzmark, until you save it or throw it away. Drafts are kept by Fuzzmark on this Mac, not in the project's folder. A password you typed is kept only until you quit.

### Saving and running

**Bypass browser validation** turns off the browser's own form checks, so a value reaches the server and the server's checks are tested too.

When something keeps the test from being saved, such as variants without a submit button or an empty check, a line above the buttons says so as soon as it happens. **Show** goes to it, and so do the save buttons. Rest the pointer on a button that is switched off to see why.

**Save test** asks for a **Test name** and a **Capture name**, the name of the screenshot taken after the submit. Two tests in a project can't share either, and the dialog says when a name is taken.

![Save test](images/guide/save-test.png)

After saving, **Run now** runs the test. **Save and run** at the bottom asks for the same names, then saves and runs the test in one go. It says how many times that submits the form.

### Changing a saved test

The pencil beside a test in any list, or **Edit** on its results, opens it in the test builder with everything it holds. Change what you like, then press **Save changes**. The test is saved over itself and asks nothing: it keeps its name and its captures' names, so its baselines still match. **Undo** in the message that follows puts the test back as it was. **Save and run** saves and runs it in one go.

**Also in this test**, at the bottom, lists any steps the builder has no field or button for, such as a second screenshot or a field the page only shows later. Saving keeps them as they are, and the cross removes one. A variant that changes several fields at once is kept as it is too.

You can leave without saving here as well: **Edit** or **Continue** brings your changes back, and **Start over** drops them. If the test's file was changed somewhere else in the meantime, for example by Claude, Fuzzmark asks before it replaces that version.

Until you run the test again, its results say that it has changed since.

## The journey builder

A journey is a test that goes through the site the way a visitor does: open a list, choose an item, scroll, fill in a form at the end. You build one by walking the site in the journey builder, so every step is something Fuzzmark has already seen work.

![The journey builder: the pages of the journey in a row, and the selected page below them](images/guide/journey-builder.png)

**New journey** on the overview or under **Journeys** starts at the site's address; **Start a journey here** on a page starts there; a journey idea opens with its steps already walked. Give the journey a name at the top left: it names the test and its captures. The box says when another test has that name.

### Walking the site

The row across the top is the journey: a numbered card for each page it goes through, with the page's picture, how the journey got there (**Start**, the link it clicked, or **Go to**), and what it does on the page. **You are here** marks the last one, where the journey goes on.

Below the row is the page you selected, with an outline around everything you can click or fill. Beside it are **LINKS AND BUTTONS** and **FIELDS**, with a **Filter** box. A link shows a small picture of the page it leads to when the scan has one. Click an outline or a row to take that step. A link that opens a new page adds a card, and a capture of the page.

When the link is one item in a list, Fuzzmark asks which you mean: **This item, every run**, which keeps the captures comparable, or **The 1st item of the list, every run** (2nd, 3rd, and so on), which follows whatever is in that place.

The buttons above the page add more to it:

- **Scroll** scrolls to the bottom, for a list that loads more as you scroll.
- **Capture** takes a screenshot of the page as it is now.
- **Check text** checks, on every run, that the page shows some text.
- **Wait** pauses, for spam checks that time how long a form took.
- **Test this form** fills the page's form with values it should accept, submits it, and adds a variant for each value worth trying, as the test builder's draft does.
- **Record in a browser**: see below.

A button that is switched off says why when you rest the pointer on it: the page may have no form, for example.

**Go to an address…**, after the last card, goes to a page of the site by its address or its path, for a page no link here reaches, such as an email landing page. It takes a capture there, and the journey carries on from that page. An address on another site, a login page, or a page scans never visit, such as a logout link, is refused for the same reasons as in **Add a page**, and the journey stays where it was. Going to an address doesn't add the page to the project; to have scans visit it too, use **Add a page**.

Fields are filled with values a form should accept; variants try the others. A journey never fills a password field, because the project's login handles that, and can't upload files.

### Adding to an earlier page

Click a card to go back to that page. **Capture**, **Check text**, **Scroll**, **Wait**, and a field's value join the journey there, before the step that leaves the page. A scroll, a wait, or a value replays the journey, which submits any form in it again; one that doesn't work there is taken out, and Fuzzmark says why. If it works but stops a later step, such as a scroll that hides the menu the journey clicks next, that later step is marked: undo, or edit it.

Links and buttons, **Test this form**, and **Record in a browser** go on from the last page only. An arrow marks the link the journey leaves an earlier page by. **Show the last page** goes back to where you were.

### Moving pages and steps

A page you went to with **Go to an address…** starts a group: that page and the pages you clicked on to from it. A group moves as one. Drag its first card to a gap between two groups, or use the arrows at the top of that card, which the Tab key also reaches. The start page and the pages clicked from it stay first, so the arrows show once there are two groups after them. A page reached by a click then shows a lock, because it stays right after the page it was clicked from. Dragging a card that can't move says why.

Under **Show steps** the steps are listed page by page. Drag a step by its handle to put it somewhere else on its page, or reach the handle with the Tab key and press ⌥↑ or ⌥↓. The step that goes on to the next page stays last, and **Start at** or **Go to** stays first, so those show a lock instead of a handle.

![Two pages the journey went to by address: their arrows move them, and the clicked pages before them show a lock](images/guide/journey-groups.png)

After a move the journey replays, as it does after an edit, and a step that no longer works is marked. Make several moves, or press **Undo** several times, and it replays once, when you pause: a replay submits any form in the journey again. **Undo** puts the order back. A capture keeps its name wherever it moves.

### Recording in a browser

**Record in a browser** opens a browser window that replays the journey so far, then records what you do there. Each link or button you click, field you fill, and choice you make joins the steps as you go, and so does a scroll that loads more. Each new page gets a capture.

![Recording in the browser window](images/guide/recording.png)

**Capture**, **Check text**, and **Wait** still work while recording; they add a step at the page the window is on. When you are done, press **Stop recording** or close the window. The whole journey then replays, and any step that didn't work is marked. **Discard what it recorded** throws away everything since recording began; **Undo** brings it back.

A recording keeps the same rules as walking: a link to another site isn't followed, password and file fields are never recorded, and something Fuzzmark can't repeat, such as typing an address or pressing Back, is noted beside the steps instead of recorded.

### Editing steps

**Show steps** opens the list of every step in order, under the page each runs on. Click a step to change its value, its wait, or the text it checks, or to remove it. The address of a **Go to** step can't be changed: remove it and go to another. The steps after it are kept and run again. Removing one step of a form added with **Test this form** removes that whole test, and the step says so first. **Undo** takes back the last thing you did, whether you added, changed, moved, or removed something, and the arrow beside it makes it again; ⌘Z and ⇧⌘Z do the same. Rest the pointer on either to see what it changes. If a step stops working, the steps open with it in red and its page is selected, and the journey can't go on until you edit it, remove it, or undo.

### Leaving a journey

You can leave the builder at any time. A journey you haven't saved is kept as a draft and listed on **Overview** and **Journeys** as **not saved yet**. **Continue** walks its steps again, which submits any form in it, and carries on from there. Leaving while you record closes the window and keeps what was recorded.

### Saving a journey

**Save** saves the journey as a test. It needs at least one capture or check. Saved journeys run, report, and are reviewed like any other test.

### Changing a saved journey

The pencil beside a journey, or **Edit** on its results, opens it in the journey builder and walks its steps, which submits any form in it. Add, change, move, or remove steps as in a new journey, then press **Save changes** or **Save and run**. The journey keeps its name, and the captures it has keep theirs, so their baselines still match. A capture you add has no baseline until you approve one. Leaving keeps your changes, as in [Changing a saved test](#changing-a-saved-test).

## Results

A test has one results screen. It shows a run as it goes, and once the run ends, how its captures compare with their baselines. Click a test in any list to open its latest results. **Run…** beside a test, the play buttons in the page tree, and Next up's **Run…** open the screen to run the test, with the last results still on view; **Run now** after saving starts the run.

![The results of a run after the site changed: a security finding, three invalid values accepted, and a visual change on every capture](images/guide/results.png)

### Running a test

- **Run test** (or **Run again**) starts a run. Pressed while the last results are still being read, it starts once they are in.
- **Cancel** stops a run, once the step it is on is done. Until then the screen says **Cancelling**. A run that is cancelled or fails leaves the results of the last finished run as they were, and **Latest results** brings them back.
- **Watch run** opens a browser window so you can follow along, with clicks slowed a little. Turn it off for faster runs out of sight. Fuzzmark remembers the choice.
- While it runs, the bar and "Step 3/5 · variants 2/12" show how far it has got, the clock on the right how long it has taken, and what it finds shows as it is found.

When the run ends, Fuzzmark compares each capture with its baseline.

> **Tip:** A Drupal form with Honeypot refuses a submit that comes too quickly after the page opened. Fuzzmark waits and tries again, and says so under **Spam protection**. Adding a wait before the submit avoids the retry.

### What needs attention

The line at the top says what to look at: security findings, invalid values the site accepted, valid ones it rejected, failed checks, and visual changes to review. **Everything passed** means there is nothing. Smaller print under it counts what is only worth knowing, such as undetermined outcomes, blocked requests to form services, and errors the page logged.

The chips below narrow the results to one kind, such as **Accepted invalid input 3** or **Visual change 15**; **All** shows everything again. In a test with variants the numbers count rows of the grid, and otherwise captures. **Review** and **Approve** act only on what is shown.

Below come any security findings, the pages the run visited, the variants grid, expected outcomes and checks, spam protection it met, requests to form services it blocked, a card for each capture to review with the ones that changed first, the captures that match their baselines in a short list, and the errors the page logged. Click a capture to see it in full.

### The variants grid

The **Variants** grid has one row for the control and one for each variant: a small picture of the page after its submit, the field and value it tried, what was expected, what happened, the visual verdict, and how many errors it logged. Hold the pointer over a reason cut short to read all of it. **Compare** opens the row's capture beside its baseline, and **View** opens one that has none yet. The eye at the start of a row shows only that row below the grid, and Review and Approve then take only what is shown; press it on several rows to see those, or **Show all** to go back.

The picture has an outline in the color of the visual verdict when that isn't a pass, so rows that changed stand out. Click it to open the capture. A row that stopped shows the page it stopped on.

A variant can be **skipped** when the site's spam limit or flood control ran out, or **stopped** when it couldn't finish its steps, often because a refused value never reached the next page; **Page it stopped on** shows where.

### Verdicts

Each capture gets one visual verdict. Hold the pointer over one for the name that reports, the command line, and Claude Code use for it, given here in brackets:

- **pass**: it matches its baseline.
- **moved slightly** (`size-shift`): the whole page moved or scaled a little, but lines up once aligned. Usually harmless, such as a font rendering a pixel differently; still worth a look.
- **content changed** (`content-change`), in amber: the layout is the same, but something inside it changed, such as text or a colour.
- **layout changed** (`layout-break`), in orange: blocks moved, appeared, or disappeared. Usually the most serious.
- **no baseline** (`no-baseline`): nothing has been approved for this capture yet. This isn't a failure: it is new.
- **couldn't compare** (`error`): the capture couldn't be compared.

A capture's card also says how alike the two pictures are, such as "98.7% alike, passes from 99%".

Red is kept for bugs: a finding, a failed check, or a security finding. A visual change is never red, because it may be one you meant to make.

Each value a test tried also gets an outcome verdict:

- **as expected**: the site did what it should have.
- **accepted invalid input**: the site took a value it should have refused. A finding.
- **rejected valid input**: the site refused a value a real person could enter, such as a plus-addressed email or an international phone number. A finding: real messages and sign-ups get lost.
- **error**: the server answered with an error, or the CMS showed its error page, after the submit. A finding, whatever was expected.
- **undetermined**: Fuzzmark couldn't tell what the site did, and doesn't guess. The reason is shown. If the page gave no sign either way, name something only a successful submit shows in [Project settings](#project-settings).

![Expected outcomes: what each value should have done, and what the site did](images/guide/expected-outcomes.png)

When the control itself is refused, the variants can't be judged: check the control's values before calling it a bug.

### Comparing a capture

**Review** at the top of the results opens the viewer on the first capture that isn't a pass. **←** and **→** move between them, and **A** approves the one shown and goes on to the next. When you have approved them all, **Done** closes the viewer. A click on a capture's pictures, or **Compare** in the grid, opens the viewer there. It compares in three ways:

- **Side-by-side** (**1**) shows the baseline, the capture, and the difference next to each other. Pinch or use the mouse wheel to zoom, and drag to pan: all three move together, so they show the same part of the page. **0** shows the whole page again.
- **Slider** (**2**) lays the capture over the baseline: drag the divider to compare, or press **⇧←** and **⇧→**.
- **Diff** (**3**) shows only the difference: black is unchanged, and the brighter a part is, the more it changed.

**Show in Finder** above a picture opens the folder it is in.

![The slider: the baseline on the left, and on the right the capture after the site added a notice bar](images/guide/capture-slider.png)

![The difference on its own](images/guide/capture-diff.png)

### Approving baselines

A capture that changed on purpose, or a new one, becomes the baseline when you approve it. Approve captures one at a time in the viewer, or together with **Approve all** at the top. Every capture that isn't a pass starts out included; the **Include in approval** box on each card adds it or takes it out, and the button then says how many it will approve. A chip above the grid, or the eye on its rows, narrows the approval to what is shown. A capture's viewports are always approved together.

Approved something by mistake? **Undo** in the viewer, or **Undo approval** at the top of the results, puts back the baselines that were there before; ⌘Z does the same. It takes back the last approval, until you run the test again or leave its results. A baseline that something else has changed since is left alone, and Fuzzmark says so.

The first run of a test has nothing to compare with, so every capture has **no baseline**. Look at them, approve the ones that look right, and later runs are compared with those.

![The first run's results: no baselines yet](images/guide/results-first-run.png)

Baselines are kept in the `baselines` folder beside the project, so they can go into version control with the tests.

### Findings

Findings are counted at the top of the results and in the page tree. **Expected outcomes** lists each value with what was expected and what happened. In a test with variants it shows the ones that didn't go as expected, and **Show** lists the rest, which the grid has too; the line under each says which sign Fuzzmark went by, such as "the page moved on" or "an error message appeared by the field". What the site did, **accepted** or **rejected**, is gray; the colored badge after it says whether that was right. **screenshot** shows the page after the submit.

### Security checks

The navy chips with a shield are security values: a script tag, an attribute that breaks out of its quotes, a quote that breaks a database query. Each one carries a token naming the test, variant, and field, and calls a function that only Fuzzmark's own browser has. It never opens a dialog or reaches another site. If the value does something in the page, a card under **Security findings** names the field, the value, the page, and what happened:

- **script ran**: the value's script ran.
- **reached the page as markup**: the value became part of the page's own code, even if nothing ran.
- **database error shown**: a database error showed after the value was sent.

What one value did on one page is one finding, even when it did two of these. **Details** on the card shows the evidence: the step, the page's full address, and the markup or error itself.

![A security finding: the name the form was sent appeared on the thanks page as markup](images/guide/security-findings.png)

A finding marked **stored** fired on a later page, such as a list of comments. **nothing found** means none of the checks found anything; it doesn't prove the field is safe.

> **Tip:** Copy security values from the chips as they are. A value you write or edit yourself isn't judged or guarded.

## The environment guard

Fuzzmark sorts every site into **local**, **staging**, or **production** by its host, and refuses anything risky on production:

- **local**: `localhost` and `127.0.0.1`, `*.localhost`, DDEV sites (`*.ddev.site`), `.test` and `.local` addresses, and files on your Mac.
- **staging**: hosts starting `staging.`, `stage.`, or `dev.`, and the staging addresses of hosts such as Pantheon and Flywheel.
- **production**: everything else.

On production, scans and journeys still visit pages and follow links, but tests and journeys don't submit forms, and security values are never sent. If a site Fuzzmark counts as production is really a test copy, set its **Environment** to **staging** or **local** in [Project settings](#project-settings). That covers the project's own host only; any other host a test reaches is judged by the list above.

Requests to form services such as HubSpot and Marketo are blocked on every environment unless the project lists a sandbox for them (see [Form service sandboxes](#form-service-sandboxes)). The results list what was blocked.

## Help

The Help button at the top right of every screen opens this guide beside the screen, at the part about that screen. The guide stays open as you move between screens; press Help again, or the cross, to close it. The contents button at the top of the panel jumps to any part of the guide.

![Help open beside the project screen](images/guide/help.png)

## Using Fuzzmark from Claude Code

Claude Code can use Fuzzmark for you: scan a site, read a page's fields, write and run tests, walk journeys, look at captures, and tell you what changed. It works through the same engine as the app, so when the app is open, what Claude starts shows up there too. A strip at the top of the window says what Claude is doing, such as "Claude is running contact-form", with **Watch** to follow a run live.

### Connecting Claude Code

Fuzzmark's engine command, `fuzzmark`, has an MCP server built in. Add it to Claude Code once:

```
claude mcp add --scope user fuzzmark -- fuzzmark mcp
```

If `fuzzmark` isn't on your `PATH`, use its full path. Fuzzmark also comes with a Claude Code skill, `fuzzmark-qa`, that tells Claude the order to use the tools in and the rules to keep; put its folder in `~/.claude/skills/`. Then start `claude` and ask, for example:

- "Open my Fernhill project and run the contact form test."
- "Scan http://localhost:8000 and test the newsletter form."
- "Build a journey from the home page to a post's comment form."
- "What changed in the last run? Show me the diff."
- "Approve the captures I selected in the app."

### What Claude can do

- Open a project, list its tests and pages, and add a page the scan missed.
- Scan a site, read a page's fields, buttons, and links, and suggest values.
- Draft a starter test for a form, save tests, and run them.
- Walk a journey step by step and save it.
- Read a run's report and look at its captures, baselines, and differences.
- See which report and captures you have open in the app.
- Approve baselines.

### What stays with you

- Approving baselines changes what later runs are compared with, so leave Claude Code asking you before `approve_baseline` each time, and let Claude approve only captures you have seen.
- Logging in and recording are yours: Claude can't open the login or recording windows.
- Only you change a project's environment or form service sandboxes, and the production guard applies to Claude as it does to the app.
- A submit is real. Claude should tell you how many times a run submits a form, and ask before submitting to a site that isn't on your own machine.

## The command line

The engine behind the app is also a command, `fuzzmark`, for scripts and continuous integration. Its commands take flags and never stop to ask a question. Add `--help` to any of them to see all its flags.

### Commands

- `fuzzmark scan <url>` follows a site's links and prints the pages it found. `--project` scans a project's site with its settings and login.
- `fuzzmark extract <url>` prints a page's form fields, and `fuzzmark ctas <url>` its buttons and links.
- `fuzzmark suggest <url>` prints the suggested values for each field.
- `fuzzmark run <test.json> --out <folder>` runs a test, writes its captures in the folder, and prints the result, which `report` and `approve` read: `fuzzmark run tests/contact-form.json --project project.json --out runs/1 > runs/1/result.json`.
- `fuzzmark report <result.json> --out <folder>` writes an HTML report of a run, compared with `--baselines`.
- `fuzzmark approve <result.json>` makes a run's captures the baselines; `--captures` and `--variants` narrow it, and `--dry-run` shows what it would do.
- `fuzzmark check <test.json> --out <folder>` runs a test, writes its HTML report, prints the report's results, and exits with 1 if any capture isn't a pass. This is the one for continuous integration.
- `fuzzmark capture <url> <out.png>` takes a single screenshot.
- `fuzzmark compare <baseline.png> <capture.png>` compares two screenshots and exits with 1 if they differ.
- `fuzzmark project init <path> --name <name> --base-url <url>` writes a new `project.json`, and `fuzzmark project show <path>` prints one.
- `fuzzmark session --project <project.json>` opens a browser to log in and saves the login to the project, as **Log in…** does.
- `fuzzmark serve` runs the engine for the app, and `fuzzmark mcp` for Claude Code. You don't need to start either yourself.

### In continuous integration

Run `check` with the project, so the test gets the project's viewports, login, environment, and baselines:

```
fuzzmark check tests/contact-form.json --project project.json --out runs/ci
```

It exits with 0 when every capture passes, 1 when one doesn't (a capture with no baseline counts as a failure), and 2 when the environment guard refuses the test. The HTML report is in `runs/ci/report`. A project made in the app keeps its baselines in its `baselines` folder; for one made with `project init`, add `--baselines baselines` to `approve` and `check`.

The guard's refusals can only be lifted on the command line, for one run: `--allow-submit` lets a test submit forms on production, `--allow-security` lets it send security values there, and `--allow-vendor-submit` lets requests through to form services. Use them only on a site you are sure about.

## When something goes wrong

- **"Fuzzmark didn't start"**: the app couldn't start its engine. The message says why; press **Retry**.
- **A scan fails at once**: the message says what happened at the start address. Open that address in your own browser to check it, and change **Start address** under **Scan** if it is wrong.
- **A page says "needs a login"**: log in from **Pages** or **Settings**, then re-scan.
- **The saved login no longer works**: Next up and **Pages** say so. Log in again from either, then re-scan.
- **An outcome is undetermined because the page gave no sign**: name something only a successful submit shows in [Project settings](#project-settings).
- **A test is refused on production**: the site's host counts as production. If it's a test copy, set its environment in [Project settings](#project-settings).
- **Variants were skipped**: the site's spam limit or flood control ran out. Wait a few minutes and run again, or add a wait before the submit.
- **A journey step turned red**: the page changed since the journey was built. Click the step to change it, or remove it. For a saved journey, press **Edit** on its results first.
- **Copy an error**: every red error message has a copy button, for pasting into a bug report. It copies the technical error behind the message too.
