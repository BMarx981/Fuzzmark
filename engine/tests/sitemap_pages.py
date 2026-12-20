"""A small site with sitemaps, served by the `sitemap_site_url` fixture on its own port.

- `/` links `/about` and `/blog/post-1`; nothing links `/hidden`, which has
  a contact form, or the other posts.
- `/robots.txt` disallows `/private/` and names two sitemaps: the index on
  this origin and one on another host, which must never be fetched.
- `/sitemaps/index.xml` lists `/sitemaps/pages.xml`, the gzipped
  `/sitemaps/posts.xml.gz`, and a sitemap on another host.
- `pages.xml` lists `/`, `/about`, `/hidden`, `/private/secret` (robots
  refuses it), `/user/logout` (an exclude rule refuses it), and a page on
  another host, with an `&amp;` entity in one address.
- `posts.xml.gz` lists `/blog/post-1` through `/blog/post-20`.
- `/redirect-away` redirects to the same path on `localhost`, another origin
  for a site served on 127.0.0.1.
"""

from __future__ import annotations

import gzip
import html

POSTS = 20
OFF_SITE = "http://other.invalid"


def _page(title: str, body: str = "") -> bytes:
    return (
        f"<!doctype html><html><head><title>{html.escape(title)}</title></head>"
        f"<body><h1>{html.escape(title)}</h1>{body}</body></html>"
    ).encode()


def _urlset(locs: list[str]) -> bytes:
    items = "".join(f"<url><loc>{loc}</loc></url>" for loc in locs)
    return (
        '<?xml version="1.0" encoding="UTF-8"?>'
        f'<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">{items}</urlset>'
    ).encode()


def handle_get(path: str, origin: str, port: int):
    """`(status, content_type, body, headers)` for a GET, or None for a 404."""
    if path == "/":
        links = '<a href="/about">About</a> <a href="/blog/post-1">First post</a>'
        return 200, "text/html; charset=utf-8", _page("Home", links), {}
    if path == "/about":
        return 200, "text/html; charset=utf-8", _page("About"), {}
    if path == "/hidden":
        form = (
            '<form id="contact" method="post" action="/hidden">'
            '<label>Email <input name="email" type="email" required></label>'
            '<label>Message <textarea name="message"></textarea></label>'
            '<button type="submit">Send</button></form>'
        )
        return 200, "text/html; charset=utf-8", _page("Hidden contact", form), {}
    if path.startswith("/blog/post-"):
        return 200, "text/html; charset=utf-8", _page(path.rsplit("/", 1)[1]), {}
    if path == "/robots.txt":
        text = (
            "User-agent: *\nDisallow: /private/\n"
            f"Sitemap: {origin}/sitemaps/index.xml\nSitemap: {OFF_SITE}/sitemap.xml\n"
        )
        return 200, "text/plain", text.encode(), {}
    if path == "/sitemaps/index.xml":
        locs = [f"{origin}/sitemaps/pages.xml", f"{origin}/sitemaps/posts.xml.gz", f"{OFF_SITE}/s.xml"]
        items = "".join(f"<sitemap><loc>{loc}</loc></sitemap>" for loc in locs)
        body = (
            '<?xml version="1.0" encoding="UTF-8"?>'
            f'<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">{items}</sitemapindex>'
        ).encode()
        return 200, "application/xml", body, {}
    if path == "/sitemaps/pages.xml":
        locs = [f"{origin}/", f"{origin}/about", f"{origin}/hidden?from=map&amp;x=1",
                f"{origin}/hidden", f"{origin}/private/secret", f"{origin}/user/logout",
                f"{OFF_SITE}/offsite"]
        return 200, "application/xml", _urlset(locs), {}
    if path == "/sitemaps/posts.xml.gz":
        body = gzip.compress(_urlset([f"{origin}/blog/post-{n}" for n in range(1, POSTS + 1)]))
        return 200, "application/x-gzip", body, {}
    if path == "/redirect-away":
        return 302, "text/plain", b"", {"Location": f"http://localhost:{port}/sitemaps/pages.xml"}
    return None
