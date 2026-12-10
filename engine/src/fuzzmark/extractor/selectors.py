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

  const anchoredAncestor = (el, root) => {
    for (let cur = el.parentNode; cur && cur !== root && cur.nodeType === 1; cur = cur.parentNode) {
      const a = anchorFor(cur);
      if (a && matchesOnly(root, a, cur)) return { node: cur, sel: a };
    }
    return null;
  };

  const localSelectorFor = (el, root) => {
    const tag = el.tagName.toLowerCase();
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
