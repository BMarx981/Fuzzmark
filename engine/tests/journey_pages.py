"""Pages for the journey browser tests, served under `/journey/`.

A small site to walk from start to finish: a home page with a menu, a list
of posts that loads more as it scrolls into view, a page per post, and a
comment form on each post.

- `/journey/` is the home page. Its `<nav>` menu links Home and Posts, and
  a sentence links three posts, which is not a list.
- `/journey/posts` lists the first 6 of 18 posts. Each post is
  `li.post-teaser.post-<n>` (the numbered class is the kind CMSes add per
  item) holding a title link. Scrolling the end of the list into view
  fetches the next 6 from `/journey/items` and appends them, until all 18
  are shown. `?order=reversed` lists the posts newest first,
  `?order=without-<slug>` lists them without that post, and
  `?slow_ms=N` passes `slow_ms` on to the first 6 posts' links.
- `/journey/posts/<slug>` shows one post: its title, a slow image that
  holds back the page's `load` event by `slow_ms` (default 0), text the
  page adds on `load`, a related section far down the page that loads its
  text when scrolled into view, and a comment form.
- `POST /journey/posts/<slug>/comment` answers "Your comment was received."
- `/journey/login` has a username and a password field.
- `/journey/contact`, linked from no page, has three forms: a search form,
  a contact form (name, email, topic select, a required radio group, a
  required and an optional checkbox, a Preview button that submits nothing,
  and Send message), with its message textarea placed after the form and
  joined to it by `form="contact"`, and a newsletter field in no form with
  a `role="button"` Join. `POST /journey/contact` answers "Your message was
  sent." when the required fields are set; when one is missing or only
  whitespace, it shows the page again with a `role="alert"` message naming it.
- `/journey/moved` redirects to `/journey/contact`, and `/journey/away` to
  `/journey/away-2` and from there to another host. `/journey/drop`, served
  by `conftest.py`, closes the connection without an answer.
  `/journey/leaves` opens, then its script goes to another host.
- Every page's footer links to another host, which a walk must not follow.
"""

from __future__ import annotations

import base64
import html
import json
import time
from urllib.parse import parse_qs

SLUGS = (
    "alpha", "bravo", "charlie", "delta", "echo", "foxtrot",
    "golf", "hotel", "india", "juliet", "kilo", "lima",
    "mike", "november", "oscar", "papa", "quebec", "romeo",
)
PAGE_SIZE = 6

_PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
)

_STYLE = """
<style>
  body { font-family: sans-serif; margin: 0; }
  nav { display: flex; gap: 16px; padding: 12px; background: #eee; }
  main { padding: 16px; }
  .post-teaser { height: 200px; border-bottom: 1px solid #ccc; }
  .spacer { height: 1500px; }
  #more { height: 40px; }
</style>
"""

_MENU = (
    '<nav aria-label="Main"><a href="/journey/">Home</a>'
    '<a href="/journey/posts">Posts</a></nav>'
)


_FOOTER = '<footer><a href="http://elsewhere.invalid/" id="elsewhere">Elsewhere</a></footer>'


def _page(title: str, body: str, script: str = "") -> bytes:
    return (
        "<!doctype html><html><head><meta charset='utf-8'>"
        f"<title>{html.escape(title)}</title>{_STYLE}</head>"
        f"<body>{_MENU}<main>{body}</main>{_FOOTER}{script}</body></html>"
    ).encode()


def _ordered(order: str) -> list[str]:
    if order == "reversed":
        return list(reversed(SLUGS))
    if order.startswith("without-"):
        return [s for s in SLUGS if s != order[len("without-"):]]
    return list(SLUGS)


def _teaser(slug: str, suffix: str = "") -> str:
    n = SLUGS.index(slug) + 1
    title = slug.capitalize()
    return (
        f'<li class="post-teaser post-{n}"><h2><a href="/journey/posts/{slug}{suffix}">{title}</a></h2>'
        f"<p>Teaser for {title}.</p></li>"
    )


_LIST_SCRIPT = """
<script>
  const list = document.querySelector('.post-list');
  const more = document.getElementById('more');
  const order = new URLSearchParams(location.search).get('order') || '';
  let loading = false;
  let done = false;
  const observer = new IntersectionObserver(async (entries) => {
    if (!entries.some((e) => e.isIntersecting) || loading || done) return;
    loading = true;
    const offset = list.children.length;
    const res = await fetch('/journey/items?offset=' + offset + '&order=' + order);
    const items = await res.json();
    if (!items.length) { done = true; observer.disconnect(); }
    list.insertAdjacentHTML('beforeend', items.join(''));
    loading = false;
  });
  observer.observe(more);
</script>
"""


def _list_page(order: str, slow_ms: str) -> bytes:
    suffix = f"?slow_ms={int(slow_ms)}" if slow_ms else ""
    first = "".join(_teaser(s, suffix) for s in _ordered(order)[:PAGE_SIZE])
    body = f'<h1>Posts</h1><ul class="post-list">{first}</ul><div id="more"></div>'
    return _page("Posts", body, _LIST_SCRIPT)


_POST_SCRIPT = """
<script>
  window.addEventListener('load', () => {
    const ready = document.createElement('p');
    ready.textContent = 'All images loaded';
    document.querySelector('main').appendChild(ready);
  });
  const related = document.getElementById('related');
  const observer = new IntersectionObserver(async (entries) => {
    if (!entries.some((e) => e.isIntersecting)) return;
    observer.disconnect();
    const res = await fetch('/journey/related');
    related.querySelector('p').textContent = (await res.json()).text;
  });
  observer.observe(related);
</script>
"""


def _post_page(slug: str, slow_ms: int) -> bytes:
    title = slug.capitalize()
    body = (
        f"<h1>{title}</h1><p>The full text of {title}.</p>"
        f'<img src="/journey/slow.png?ms={slow_ms}" alt="" width="1" height="1">'
        '<div class="spacer"></div>'
        '<section id="related"><h2>Related posts</h2><p>Loading</p></section>'
        f'<form method="post" action="/journey/posts/{slug}/comment">'
        '<label for="comment-name">Name</label><input id="comment-name" name="name" required>'
        '<label for="comment-text">Comment</label><textarea id="comment-text" name="comment" required></textarea>'
        '<button type="submit" id="comment-submit">Post comment</button>'
        "</form>"
    )
    return _page(title, body, _POST_SCRIPT)


_REDIRECTS = {
    "/journey/moved": "/journey/contact",
    "/journey/away": "/journey/away-2",
    "/journey/away-2": "http://elsewhere.invalid/",
}


def handle_get(path: str, query: str) -> tuple[int, str, bytes, dict] | None:
    params = parse_qs(query)
    if path in ("/journey", "/journey/"):
        body = (
            '<h1>Journey home</h1><p><a href="/journey/posts" id="read-posts">Read the posts</a></p>'
            '<p class="picks">Start with <a href="/journey/posts/alpha">Alpha</a>, '
            '<a href="/journey/posts/bravo">Bravo</a>, or <a href="/journey/posts/charlie">Charlie</a>.</p>'
        )
        return 200, "text/html; charset=utf-8", _page("Journey home", body), {}
    if path == "/journey/posts":
        order = params.get("order", [""])[0]
        slow_ms = params.get("slow_ms", [""])[0]
        return 200, "text/html; charset=utf-8", _list_page(order, slow_ms), {}
    if path == "/journey/items":
        offset = int(params.get("offset", ["0"])[0])
        order = params.get("order", [""])[0]
        items = [_teaser(s) for s in _ordered(order)[offset:offset + PAGE_SIZE]]
        return 200, "application/json", json.dumps(items).encode(), {}
    if path == "/journey/login":
        body = (
            '<form method="post" action="/journey/login">'
            '<label for="login-user">Username</label><input id="login-user" name="user">'
            '<label for="login-pass">Password</label><input id="login-pass" name="pass" type="password">'
            '<button type="submit" id="login-submit">Log in</button></form>'
        )
        return 200, "text/html; charset=utf-8", _page("Log in", body), {}
    if path == "/journey/contact":
        return 200, "text/html; charset=utf-8", _page("Contact", _CONTACT_BODY), {}
    if path == "/journey/leaves":
        script = "<script>location.href = 'http://elsewhere.invalid/';</script>"
        return 200, "text/html; charset=utf-8", _page("Leaves", "<p>Leaving</p>", script), {}
    if path in _REDIRECTS:
        return 302, "text/plain", b"", {"Location": _REDIRECTS[path]}
    if path == "/journey/related":
        return 200, "application/json", b'{"text": "Related posts loaded"}', {}
    if path == "/journey/slow.png":
        time.sleep(int(params.get("ms", ["0"])[0]) / 1000)
        return 200, "image/png", _PNG, {}
    if path.startswith("/journey/posts/"):
        slug = path.removeprefix("/journey/posts/")
        if slug not in SLUGS:
            return None
        slow_ms = int(params.get("slow_ms", ["0"])[0])
        return 200, "text/html; charset=utf-8", _post_page(slug, slow_ms), {}
    return None


_CONTACT_BODY = (
    '<form id="search" role="search" action="/journey/search">'
    '<label for="q">Search</label><input id="q" name="q" type="search">'
    '<button type="submit" id="search-go">Search</button></form>'
    '<h1>Contact</h1>'
    '<form id="contact" method="post" action="/journey/contact">'
    '<label for="c-name">Your name</label><input id="c-name" name="name" required>'
    '<label for="c-email">Your email</label><input id="c-email" name="email" type="email" required>'
    '<label for="c-topic">Topic</label><select id="c-topic" name="topic" required>'
    '<option value="">Choose</option><option value="praise">Praise</option><option value="bug">Bug</option>'
    '</select>'
    '<fieldset><legend>Reply by</legend>'
    '<label><input type="radio" name="reply" value="email" id="reply-email" required> Email</label>'
    '<label><input type="radio" name="reply" value="phone" id="reply-phone"> Phone</label></fieldset>'
    '<label><input type="checkbox" id="c-agree" name="agree" required> I agree</label>'
    '<label><input type="checkbox" id="c-news" name="news"> Send me news</label>'
    '<button type="button" id="c-preview">Preview</button>'
    '<button id="c-send">Send message</button></form>'
    '<label for="c-message">Message</label>'
    '<textarea id="c-message" name="message" form="contact" required></textarea>'
    '<div id="newsletter"><label for="nl-email">Newsletter email</label>'
    '<input id="nl-email" name="nl" type="email"><div role="button" id="nl-join">Join</div></div>'
)

_CONTACT_REQUIRED = ("name", "email", "topic", "reply", "agree", "message")


def handle_post(path: str, query: str, body: bytes) -> tuple[int, str, bytes, dict] | None:
    if path == "/journey/contact":
        form = parse_qs(body.decode("utf-8"))
        missing = [k for k in _CONTACT_REQUIRED if not form.get(k, [""])[0].strip()]
        if missing:
            alert = f'<div role="alert">Please fill in {missing[0]}.</div>'
            return 200, "text/html; charset=utf-8", _page("Contact", alert + _CONTACT_BODY), {}
        return 200, "text/html; charset=utf-8", _page("Contact", "<p>Your message was sent.</p>"), {}
    if path.startswith("/journey/posts/") and path.endswith("/comment"):
        slug = path.removeprefix("/journey/posts/").removesuffix("/comment")
        if slug not in SLUGS:
            return None
        page = _page(slug.capitalize(), "<p>Your comment was received.</p>")
        return 200, "text/html; charset=utf-8", page, {}
    return None
