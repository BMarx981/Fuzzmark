"""Shared in-page selector builder for the field and CTA extractors.

`SELECTOR_JS` is a JavaScript fragment spliced into each extractor's
`page.evaluate` body. It defines `localSelectorFor(el, root)`, which returns a
selector that matches `el` uniquely within `root` (a document or shadow root)
and stays valid across page loads.

Anchor preference: a stable `id`; Drupal's `data-drupal-selector` (the id
before Drupal de-duplicated or randomized it); a unique `name`; `name` plus
`value` (Drupal gives every submit button `name="op"`, radio groups share a
name); for button-like elements, `type` plus `value` (Contact Form 7 renders
`<input type="submit" value="Submit">` with no name or id) and `aria-label`
(icon buttons); any of those scoped under the nearest ancestor with a stable
anchor, where a button may also be matched by its bare type
(`#search button[type="submit"]`); and finally a `:nth-child` chain up to that
ancestor.

Links take their own path, since they rarely carry a name or value: a stable
`id`; `aria-label`; the href, cleaned of per-request tokens and tracking
parameters (matched as a prefix up to the first one) and, for an absolute
link to the page's own host, stripped of its origin and matched as a suffix;
either scoped under the nearest stable ancestor or unique landmark (`header`,
`footer`, `main`, `aside`, `nav`, a landmark `role`, optionally with its
`aria-label`); the href plus the link text as Playwright's `:has-text()`; and
a tag chain from that ancestor that adds `:nth-child` only at the steps that
need it. Link selectors may therefore use `:has-text()`, which only
Playwright locators resolve.

An `id` counts as unstable when the CMS or framework generates it per
request: Drupal's `--2` de-duplication counters and `--<random>` suffixes on
AJAX-rebuilt forms, React `useId` values, and UUIDs. Such ids still match on
the page they were read from, but not reliably on the next load.
"""

from __future__ import annotations

SPLICE_MARKER = "/*SELECTOR_HELPERS*/"

SELECTOR_JS = r"""
  const UNSTABLE_ID_RES = [
    /--\d+$/,
    /--(?=[A-Za-z0-9_-]*[A-Z0-9_])[A-Za-z0-9_-]{10,}$/,
    /^(:r[0-9a-z]+:|«r[0-9a-z]+»|_r_[0-9a-z]+_)$/,
    /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i,
  ];
  const isStableId = (id) => !!id && !UNSTABLE_ID_RES.some((re) => re.test(id));

  const cssEscapeId = (s) =>
    (window.CSS && CSS.escape) ? CSS.escape(s) : s.replace(/([^a-zA-Z0-9_-])/g, '\\$1');
  const cssString = (s) => '"' + s.replace(/\\/g, '\\\\').replace(/"/g, '\\"') + '"';

  const matchesOnly = (root, sel, el) => {
    let found;
    try { found = root.querySelectorAll(sel); } catch (_) { return false; }
    return found.length === 1 && found[0] === el;
  };

  // A node's own stable anchor: a non-generated id, else Drupal's
  // `data-drupal-selector`, which carries the id before de-duplication.
  const anchorFor = (node) => {
    if (isStableId(node.id)) return '#' + cssEscapeId(node.id);
    const ds = node.getAttribute && node.getAttribute('data-drupal-selector');
    if (ds) return '[data-drupal-selector=' + cssString(ds) + ']';
    return null;
  };

  const BUTTON_INPUT_TYPES = new Set(['submit', 'button', 'reset', 'image']);

  // Returns null for anything that is not a button. `typed` is the tag plus
  // its explicit type attribute, used as a scoped-only fallback because an
  // unscoped `input[type="submit"]` breaks as soon as the page gains a second.
  const buttonCandidates = (el, tag) => {
    const type = el.getAttribute('type');
    const isButton = tag === 'button'
      || (tag === 'input' && BUTTON_INPUT_TYPES.has((type || '').toLowerCase()));
    if (!isButton) return null;
    const typed = type ? tag + '[type=' + cssString(type) + ']' : tag;
    const cands = [];
    const value = el.getAttribute('value');
    if (tag === 'input' && value) cands.push(typed + '[value=' + cssString(value) + ']');
    const aria = el.getAttribute('aria-label');
    if (aria && aria.trim()) cands.push(tag + '[aria-label=' + cssString(aria) + ']');
    return { cands, typed };
  };

  const LANDMARK_TAGS = new Set(['header', 'footer', 'main', 'aside', 'nav']);
  const LANDMARK_ROLES = new Set([
    'banner', 'contentinfo', 'main', 'complementary', 'navigation', 'search',
  ]);

  // Landmark scopes for links: the bare landmark first, then the landmark
  // with its aria-label (`nav[aria-label="Footer"]`) when the page has several.
  const landmarkAnchors = (node) => {
    const tag = node.tagName.toLowerCase();
    const role = node.getAttribute('role');
    let base = null;
    if (LANDMARK_TAGS.has(tag)) base = tag;
    else if (role && LANDMARK_ROLES.has(role.trim().toLowerCase())) base = '[role=' + cssString(role) + ']';
    if (!base) return [];
    const out = [base];
    const aria = node.getAttribute('aria-label');
    if (aria && aria.trim()) out.push(base + '[aria-label=' + cssString(aria) + ']');
    return out;
  };

  const anchoredAncestor = (el, root, withLandmarks) => {
    for (let cur = el.parentNode; cur && cur !== root && cur.nodeType === 1; cur = cur.parentNode) {
      const a = anchorFor(cur);
      if (a && matchesOnly(root, a, cur)) return { node: cur, sel: a };
      if (!withLandmarks) continue;
      for (const l of landmarkAnchors(cur)) {
        if (matchesOnly(root, l, cur)) return { node: cur, sel: l };
      }
    }
    return null;
  };

  // Query parameters that change per request or per visitor: CSRF and nonce
  // tokens, session ids, and campaign tracking.
  const VOLATILE_PARAM_RE =
    /^(_?wpnonce|nonce|_?token|form_token|_?csrf\w*|sid|session\w*|phpsessid|jsessionid|utm_\w+|gclid|fbclid|msclkid|_ga|_gl|mc_cid|mc_eid)$/i;
  const ORIGIN_RE = /^(?:[a-z][a-z0-9+.-]*:)?\/\/[^/?#]*/i;
  const WEB_PROTOCOLS = new Set(['http:', 'https:']);

  const paramKey = (part) => {
    const key = part.split('=')[0];
    try { return decodeURIComponent(key); } catch (_) { return key; }
  };

  // The href as an attribute selector that survives page loads. Volatile
  // parameters and everything after them are cut, matching the rest as a
  // prefix. An absolute link to the page's own host drops its origin so the
  // selector holds when the project moves to another host; a link to the
  // site root then has nothing left to anchor on.
  const hrefSelector = (el) => {
    const href = (el.getAttribute('href') || '').trim();
    if (!href) return null;
    let value = href;
    let prefix = false;
    const q = href.indexOf('?');
    if (q >= 0) {
      const hash = href.indexOf('#', q);
      const parts = href.slice(q + 1, hash >= 0 ? hash : href.length).split('&');
      const cut = parts.findIndex((p) => VOLATILE_PARAM_RE.test(paramKey(p)));
      if (cut >= 0) {
        value = href.slice(0, q + 1) + parts.slice(0, cut).map((p) => p + '&').join('');
        prefix = true;
      }
    }
    let suffix = false;
    if (ORIGIN_RE.test(href)) {
      let url = null;
      try { url = new URL(href, el.baseURI); } catch (_) {}
      const loc = el.ownerDocument.location;
      const sameProtocol = url && loc && (url.protocol === loc.protocol
        || (WEB_PROTOCOLS.has(url.protocol) && WEB_PROTOCOLS.has(loc.protocol)));
      if (sameProtocol && url.host === loc.host) {
        value = value.replace(ORIGIN_RE, '');
        if (!prefix && (value === '' || value === '/')) return null;
        suffix = true;
      }
    }
    const op = prefix ? (suffix ? '*=' : '^=') : (suffix ? '$=' : '=');
    return 'a[href' + op + cssString(value) + ']';
  };

  const normText = (s) => (s || '').replace(/\s+/g, ' ').trim();

  // A candidate is CSS plus optional link text. Text is matched the way
  // Playwright's `:has-text()` matches it: a case-insensitive substring of
  // the whitespace-normalized text content.
  const renderCand = (prefix, c) =>
    prefix + c.css + (c.text ? ':has-text(' + cssString(c.text) + ')' : '');

  const candMatchesOnly = (root, prefix, c, el) => {
    let found;
    try { found = Array.from(root.querySelectorAll(prefix + c.css)); } catch (_) { return false; }
    if (c.text) {
      const needle = c.text.toLowerCase();
      found = found.filter((n) => normText(n.textContent).toLowerCase().includes(needle));
    }
    return found.length === 1 && found[0] === el;
  };

  // A tag chain from the scope down to `leaf` that positions as few steps as
  // it can, so siblings inserted later do not shift it: plain tags, then one
  // :nth-child step tried at each level from the bottom up, then :nth-child
  // added level by level. With every step positioned it is the full chain.
  const minimalChain = (el, root, anc, leaf) => {
    const nodes = [];
    for (let cur = el; cur && cur !== root; cur = cur.parentNode) {
      const parent = cur.parentNode;
      if (!parent || !parent.children) break;
      nodes.push(cur);
      if (parent === root || (anc && parent === anc.node)) break;
    }
    const nth = nodes.map(() => false);
    const render = () => {
      const steps = nodes.map((n, i) => {
        const base = i === 0 ? leaf : n.tagName.toLowerCase();
        if (!nth[i]) return base;
        const idx = Array.prototype.indexOf.call(n.parentNode.children, n) + 1;
        return base + ':nth-child(' + idx + ')';
      }).reverse();
      if (anc && nodes.length && nodes[nodes.length - 1].parentNode === anc.node) steps.unshift(anc.sel);
      return steps.join(' > ');
    };
    let sel = render();
    if (matchesOnly(root, sel, el)) return sel;
    for (let i = 0; i < nodes.length; i++) {
      nth.fill(false);
      nth[i] = true;
      sel = render();
      if (matchesOnly(root, sel, el)) return sel;
    }
    nth.fill(false);
    for (let i = 0; i < nodes.length; i++) {
      nth[i] = true;
      sel = render();
      if (matchesOnly(root, sel, el)) return sel;
    }
    return sel;
  };

  // Links rarely carry a name or value. Preference: a stable id; aria-label;
  // the cleaned href; either scoped under the nearest stable ancestor or
  // landmark; the href plus the link text; and a minimal chain. Drupal's
  // `data-drupal-selector` on a link is a behavior hook shared by sibling
  // menu links, so it is not used as the link's own anchor.
  const linkSelectorFor = (el, root) => {
    if (isStableId(el.id)) return '#' + cssEscapeId(el.id);
    const cands = [];
    const aria = el.getAttribute('aria-label');
    if (aria && aria.trim()) cands.push({ css: 'a[aria-label=' + cssString(aria) + ']' });
    const href = hrefSelector(el);
    if (href) cands.push({ css: href });
    const text = normText(el.textContent);
    const texted = text && text.length <= 80 ? [{ css: href || 'a', text }] : [];

    const first = (prefix, list) => {
      for (const c of list) {
        if (candMatchesOnly(root, prefix, c, el)) return renderCand(prefix, c);
      }
      return null;
    };
    const anc = anchoredAncestor(el, root, true);
    const scope = anc ? anc.sel + ' ' : null;
    return first('', cands)
      || (scope && first(scope, cands))
      || first('', texted)
      || (scope && first(scope, texted))
      || minimalChain(el, root, anc, href || 'a');
  };

  const localSelectorFor = (el, root) => {
    const tag = el.tagName.toLowerCase();
    if (tag === 'a' && (el.getAttribute('href') || '').trim()) return linkSelectorFor(el, root);
    const cands = [];
    const own = anchorFor(el);
    if (own) cands.push(own);
    const name = el.getAttribute('name');
    if (name) {
      const byName = tag + '[name=' + cssString(name) + ']';
      cands.push(byName);
      const value = el.getAttribute('value');
      if (value !== null) cands.push(byName + '[value=' + cssString(value) + ']');
    }
    if (own && own[0] === '#') return own;
    const button = buttonCandidates(el, tag);
    if (button) cands.push(...button.cands);
    for (const c of cands) {
      if (matchesOnly(root, c, el)) return c;
    }
    const anc = anchoredAncestor(el, root);
    if (anc) {
      if (button) cands.push(button.typed);
      for (const c of cands) {
        const scoped = anc.sel + ' ' + c;
        if (matchesOnly(root, scoped, el)) return scoped;
      }
    }

    // :nth-child is position-among-siblings so it matches unambiguously,
    // unlike :nth-of-type used with a document-order index.
    const parts = [];
    let cur = el;
    while (cur && cur !== root) {
      const parent = cur.parentNode;
      if (!parent || !parent.children) break;
      const idx = Array.prototype.indexOf.call(parent.children, cur) + 1;
      parts.unshift(cur.tagName.toLowerCase() + ':nth-child(' + idx + ')');
      if (parent === root) break;
      if (anc && parent === anc.node) {
        parts.unshift(anc.sel);
        break;
      }
      cur = parent;
    }
    return parts.join(' > ');
  };
"""


def splice(js: str) -> str:
    """Insert `SELECTOR_JS` at the marker in an extractor's evaluate body."""
    if js.count(SPLICE_MARKER) != 1:
        raise ValueError("selector helper marker must appear exactly once")
    return js.replace(SPLICE_MARKER, SELECTOR_JS)
