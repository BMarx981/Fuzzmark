"""Extract clickable CTAs (buttons + link-CTAs) from a rendered page.

Sibling to `fields.py`. The walker descends through the same DOM regions
— open shadow roots and same-origin iframes — and emits one record per
clickable element. Selectors across boundaries are joined with ` >>> `
matching the convention used for fields.

Detection runs in two passes per element. The semantic pass catches
native `<button>`, `<input type=submit|button>`, `role="button"`, and
`<a>` with a non-empty `href`. The heuristic pass catches non-semantic
clickables that real-world apps emit as styled `<div>`/`<span>`: any
element with an inline `onclick` handler, or a computed
`cursor: pointer` combined with a visible accessible name. To avoid
double-counting wrapper + child, a heuristic match is suppressed if any
already-recorded ancestor exists within the same root.

`label` is the accessible name (aria-labelledby → aria-label →
textContent → input value → title). `disabled` is true when the element
carries `[disabled]` or `aria-disabled="true"`.

A CTA that is one item of a list gets `list`: its 1-based position, the
item count, and a selector for that position. An item is the CTA or an
ancestor up to 5 levels above it whose parent holds at least 3 children of
the same shape (tag plus the classes without digits, since CMSes number
per-item classes) and no text of its own between them, since links in a
sentence are not a list; the position selector is the parent, the item shape, and
the tag chain down to the CTA, then Playwright's `nth=`. It is kept only
when it matches exactly one CTA of the same kind in each item. Links and
buttons inside `nav`, `header`, `footer`, or a navigation or banner role
are menus, not lists, and get none.

A button that submits a form gets `form`, the selector of that form, which
is the selector its fields' `form` gives. Left out otherwise.
"""

from __future__ import annotations

from .models import CTA, ListPosition
from .selectors import splice


_EXTRACT_CTAS_JS = splice(r"""
() => {
  const cssEscape = (s) =>
    (window.CSS && CSS.escape) ? CSS.escape(s) : s.replace(/([^a-zA-Z0-9_-])/g, '\\$1');

  const strAttr = (el, a) => (el.hasAttribute(a) ? el.getAttribute(a) : null);
  const boolAria = (el, a) => {
    if (!el.hasAttribute(a)) return false;
    const v = (el.getAttribute(a) || '').toLowerCase();
    return v === '' || v === 'true';
  };
  const trimTxt = (s) => (s || '').replace(/\s+/g, ' ').trim();

  const resolveId = (root, id) => {
    if (!id) return null;
    if (root.getElementById) return root.getElementById(id);
    return root.querySelector('#' + cssEscape(id));
  };

  const accessibleName = (el, root) => {
    const lb = el.getAttribute('aria-labelledby');
    if (lb) {
      const text = lb.split(/\s+/)
        .map((id) => resolveId(root, id))
        .filter(Boolean)
        .map((r) => trimTxt(r.textContent))
        .filter(Boolean)
        .join(' ')
        .trim();
      if (text) return text;
    }
    const aria = el.getAttribute('aria-label');
    if (aria && aria.trim()) return aria.trim();
    const tag = el.tagName.toLowerCase();
    if (tag === 'input') {
      const v = strAttr(el, 'value');
      if (v && v.trim()) return v.trim();
    }
    const txt = trimTxt(el.textContent);
    if (txt) return txt;
    const title = strAttr(el, 'title');
    if (title && title.trim()) return title.trim();
    return null;
  };

/*SELECTOR_HELPERS*/

  const isDisabled = (el) =>
    el.hasAttribute('disabled') || boolAria(el, 'aria-disabled');

  const classify = (el) => {
    const tag = el.tagName.toLowerCase();
    if (tag === 'button') return 'button';
    if (tag === 'input') {
      const t = el.type;
      if (t === 'submit' || t === 'button') return 'button';
      return null;
    }
    if (tag === 'a') {
      const href = strAttr(el, 'href');
      return href && href.trim() ? 'link' : null;
    }
    const role = (el.getAttribute('role') || '').toLowerCase();
    if (role === 'button') return 'button';
    return null;
  };

  const HEURISTIC_SKIP_TAGS = new Set([
    'html', 'body', 'head', 'script', 'style', 'meta', 'link', 'title',
    'input', 'select', 'textarea', 'option', 'optgroup', 'label',
    'form', 'fieldset', 'legend',
    'a', 'button',
  ]);

  const classifyHeuristic = (el, root) => {
    const tag = el.tagName.toLowerCase();
    if (HEURISTIC_SKIP_TAGS.has(tag)) return null;
    if (el.hasAttribute('onclick')) return 'button';
    let cursor = null;
    try { cursor = getComputedStyle(el).cursor; } catch (_) {}
    if (cursor === 'pointer') {
      const name = accessibleName(el, root);
      if (name) return 'button';
    }
    return null;
  };

  const LIST_MIN = 3;
  const LIST_DEPTH = 5;
  const MENU_SCOPE =
    'nav, header, footer, [role="navigation"], [role="banner"], [role="contentinfo"]';

  const shapeOf = (n) =>
    n.tagName.toLowerCase() + Array.from(n.classList)
      .filter((c) => !/\d/.test(c))
      .sort()
      .map((c) => '.' + cssEscape(c))
      .join('');

  const hasOwnText = (n) =>
    Array.from(n.childNodes).some((c) => c.nodeType === 3 && c.textContent.trim());

  const listSelectorFor = (parent, root) => {
    const shape = shapeOf(parent);
    if (shape.includes('.') && matchesOnly(root, shape, parent)) return shape;
    return localSelectorFor(parent, root);
  };

  const listOf = (el, kind, root, pathPrefix) => {
    if (el.closest && el.closest(MENU_SCOPE)) return null;
    let item = el;
    for (let depth = 0; depth <= LIST_DEPTH && item && item !== root; depth++) {
      const parent = item.parentElement;
      if (!parent) return null;
      const shape = shapeOf(item);
      const items = Array.from(parent.children).filter((c) => shapeOf(c) === shape);
      if (items.length >= LIST_MIN && !hasOwnText(parent)) {
        const chain = [];
        for (let n = el; n !== item; n = n.parentElement) chain.unshift(n.tagName.toLowerCase());
        const css = listSelectorFor(parent, root) + ' > ' + [shape, ...chain].join(' > ');
        let found = [];
        try { found = Array.from(root.querySelectorAll(css)); } catch (_) { found = []; }
        const index = found.indexOf(el);
        if (
          index >= 0
          && found.length === items.length
          && found.every((f) => classify(f) === kind)
        ) {
          return {
            selector: pathPrefix + css + ' >> nth=' + index,
            index: index + 1,
            count: found.length,
          };
        }
      }
      item = parent;
    }
    return null;
  };

  const out = [];

  // The form a button sends: a <button> whose type is submit (the default)
  // or an <input type=submit|image>, by its own `form`, which follows a
  // `form` attribute. Other buttons send nothing.
  const submitsForm = (el, root, pathPrefix) => {
    const type = (el.getAttribute('type') || '').toLowerCase();
    const sends = (el.tagName === 'BUTTON' && (type === '' || type === 'submit'))
      || (el.tagName === 'INPUT' && (type === 'submit' || type === 'image'));
    const form = sends ? el.form : null;
    if (!form || form.getRootNode() !== el.getRootNode()) return null;
    return pathPrefix + localSelectorFor(form, root);
  };

  const walk = (root, pathPrefix) => {
    if (!root) return;
    const recorded = new WeakSet();
    const hasRecordedAncestor = (el) => {
      let p = el.parentElement;
      while (p && p !== root) {
        if (recorded.has(p)) return true;
        p = p.parentElement;
      }
      return false;
    };
    root.querySelectorAll('*').forEach((el) => {
      let kind = classify(el);
      if (!kind && !hasRecordedAncestor(el)) {
        kind = classifyHeuristic(el, root);
      }
      if (kind) {
        const rec = {
          selector: pathPrefix + localSelectorFor(el, root),
          kind: kind,
          label: accessibleName(el, root),
          href: kind === 'link' ? strAttr(el, 'href') : null,
          disabled: isDisabled(el),
          list: listOf(el, kind, root, pathPrefix),
          form: kind === 'button' ? submitsForm(el, root, pathPrefix) : null,
        };
        out.push(rec);
        recorded.add(el);
      }
      if (el.shadowRoot) {
        walk(el.shadowRoot, pathPrefix + localSelectorFor(el, root) + ' >>> ');
      }
      if (el.tagName === 'IFRAME') {
        let doc = null;
        try { doc = el.contentDocument; } catch (_) { doc = null; }
        if (doc) walk(doc, pathPrefix + localSelectorFor(el, root) + ' >>> ');
      }
    });
  };

  walk(document, '');
  return out;
}
""")


def _to_cta(raw: dict) -> CTA:
    position = raw.get("list")
    return CTA(
        selector=raw["selector"],
        kind=raw["kind"],
        label=raw.get("label"),
        href=raw.get("href"),
        disabled=bool(raw.get("disabled", False)),
        form=raw.get("form"),
        list=(
            ListPosition(
                selector=position["selector"],
                index=int(position["index"]),
                count=int(position["count"]),
            )
            if position
            else None
        ),
    )


def extract_ctas(
    url: str,
    timeout_ms: int = 15000,
    headless: bool = True,
    *,
    session: str | None = None,
) -> list[CTA]:
    """Load a page and return the clickable CTAs found on it.

    Discovers native `<button>` and `<input type=submit|button>`,
    `role="button"` widgets, and `<a>` with `href`. Also picks up
    non-semantic clickables: any element with an inline `onclick`
    handler, or a computed `cursor: pointer` paired with a visible
    accessible name. Heuristic matches nested inside an already-recorded
    clickable are suppressed so wrapper + child are not both emitted.

    Pierces open shadow roots and same-origin iframes; cross-boundary
    selectors are joined with ` >>> `. When `session` is a path to a
    Playwright storage_state file, its cookies and origins are restored.
    """
    from playwright.sync_api import (
        TimeoutError as PlaywrightTimeoutError,
        sync_playwright,
    )

    with sync_playwright() as pw:
        browser = pw.chromium.launch(headless=headless)
        try:
            context = browser.new_context(storage_state=session) if session else browser.new_context()
            page = context.new_page()
            try:
                page.goto(url, wait_until="domcontentloaded", timeout=timeout_ms)
                try:
                    page.wait_for_load_state("load", timeout=3000)
                except PlaywrightTimeoutError:
                    pass
                raw = page.evaluate(_EXTRACT_CTAS_JS)
            finally:
                context.close()
        finally:
            browser.close()

    return [_to_cta(item) for item in raw]
