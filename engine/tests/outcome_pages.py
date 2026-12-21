"""Form pages for the expected-outcome browser tests, served under `/outcome/`.

Markup follows what the CMSes render: the Drupal page uses Olivero's status
messages and core's `aria-invalid` on fields with errors (Drupal 11.4); the
CF7 page mirrors Contact Form 7's form markup, and its script reproduces what
CF7's own script does with a feedback response (data-status and class on the
form, `.wpcf7-not-valid-tip` in the control wrap, `aria-invalid`,
`setCustomValidity`, the response output). Every page carries a cookie
banner with `role="alert"` that is already showing before any submit.
"""

from __future__ import annotations

import html
import json
import threading
from urllib.parse import parse_qs

_BANNER = '<div role="alert" class="cookie-banner">We use cookies.</div>'

_DRUPAL_FATAL = "The website encountered an unexpected error. Try again later."


def _page(body: str, script: str = "") -> bytes:
    return (
        "<!doctype html><html><head><meta charset='utf-8'><title>Outcome</title></head>"
        f"<body>{_BANNER}{body}{script}</body></html>"
    ).encode()


def _drupal_messages(kind: str, items: list[str]) -> str:
    if not items:
        return ""
    role = ' role="alert"' if kind == "error" else ""
    lis = "".join(f"<li>{html.escape(i)}</li>" for i in items)
    return (
        f'<div class="messages messages--{kind}" data-drupal-selector="messages" role="contentinfo">'
        f'<div class="messages__container"{role}><ul class="messages__list">{lis}</ul></div></div>'
    )


def _drupal_form(query: str, name: str, mail: str, invalid: set[str], messages: str) -> bytes:
    def attrs(field: str) -> str:
        return ' class="error" aria-invalid="true"' if field in invalid else ""

    return _page(
        f"""{messages}
<form id="contact-message-feedback-form" class="contact-message-form" method="post"
      action="/outcome/drupal{query}" novalidate>
  <div class="form-item form-item-name"><label for="edit-name">Your name</label>
    <input id="edit-name" name="name" type="text" value="{html.escape(name)}"{attrs("name")}></div>
  <div class="form-item form-item-mail"><label for="edit-mail">Your email address</label>
    <input id="edit-mail" name="mail" type="email" value="{html.escape(mail)}"{attrs("mail")}></div>
  <input type="submit" id="edit-submit" value="Send message">
</form>"""
    )


_CF7_SCRIPT = """<script>
const form = document.querySelector('form.wpcf7-form');
const statuses = {validation_failed: 'invalid', mail_sent: 'sent', spam: 'spam', mail_failed: 'failed'};
function setStatus(s) {
  const prev = form.getAttribute('data-status');
  if (prev) form.classList.remove(prev);
  form.setAttribute('data-status', s);
  form.classList.add(s);
}
form.addEventListener('submit', async (e) => {
  e.preventDefault();
  form.querySelectorAll('.wpcf7-not-valid-tip').forEach((t) => t.remove());
  form.querySelectorAll('[aria-invalid]').forEach((el) => el.setAttribute('aria-invalid', 'false'));
  form.querySelectorAll('.wpcf7-form-control').forEach((el) => el.setCustomValidity && el.setCustomValidity(''));
  setStatus('submitting');
  const res = await fetch('/outcome/cf7-feedback' + location.search, {
    method: 'POST', body: new URLSearchParams(new FormData(form)),
  });
  const body = await res.json();
  setStatus(statuses[body.status] || body.status);
  for (const f of body.invalid_fields || []) {
    const wrap = form.querySelector(`.wpcf7-form-control-wrap[data-name="${f.field}"]`);
    const tip = document.createElement('span');
    tip.className = 'wpcf7-not-valid-tip';
    tip.setAttribute('aria-hidden', 'true');
    tip.textContent = f.message;
    wrap.appendChild(tip);
    wrap.querySelectorAll('[aria-invalid]').forEach((el) => el.setAttribute('aria-invalid', 'true'));
    wrap.querySelectorAll('.wpcf7-form-control').forEach((el) => el.setCustomValidity(f.message));
  }
  if (body.status === 'mail_sent') form.reset();
  form.querySelector('.wpcf7-response-output').innerText = body.message;
});
</script>"""


_CF7_FORM = """<div class="wpcf7 js" id="wpcf7-f5-p6-o1" lang="en-US" dir="ltr">
<div class="screen-reader-response"><p role="status" aria-live="polite" aria-atomic="true"></p><ul></ul></div>
<form action="/outcome/cf7#wpcf7-f5-p6-o1" method="post" class="wpcf7-form init" novalidate="novalidate" data-status="init">
<p><label> Your name<br><span class="wpcf7-form-control-wrap" data-name="your-name"><input size="40"
  class="wpcf7-form-control wpcf7-text" aria-invalid="false" value="" type="text" name="your-name"></span></label></p>
<p><label> Your email<br><span class="wpcf7-form-control-wrap" data-name="your-email"><input size="40"
  class="wpcf7-form-control wpcf7-email wpcf7-validates-as-required wpcf7-text wpcf7-validates-as-email"
  aria-required="true" aria-invalid="false" value="" type="email" name="your-email"></span></label></p>
<p><input class="wpcf7-form-control wpcf7-submit has-spinner" type="submit" value="Submit"></p>
<div class="wpcf7-response-output" aria-hidden="true"></div>
</form></div>"""


_TOPICS = {"praise": "Praise", "complaint": "Complaint"}
_CONTACTS = {"email": "By email", "phone": "By phone"}


def _choices_form(query: str, form: dict, invalid: set[str], messages: str) -> bytes:
    """A Drupal-style form with a required select, consent box, and radio group.

    The browser enforces `required` on each, and the POST handler checks them
    again, so a value that gets past the browser (`novalidate`) meets the server.
    An optional second radio group, priority, gives a radio outside the first.
    """
    def attrs(field: str) -> str:
        return ' class="error" aria-invalid="true"' if field in invalid else ""

    topic = form.get("topic", "")
    options = '<option value="">- Select -</option>' + "".join(
        f'<option value="{v}"{" selected" if v == topic else ""}>{label}</option>'
        for v, label in _TOPICS.items()
    )
    radios = "".join(
        f'<div class="form-item"><input type="radio" id="edit-contact-{v}" name="contact" value="{v}" required'
        f'{" checked" if form.get("contact") == v else ""}{attrs("contact")}>'
        f'<label for="edit-contact-{v}">{label}</label></div>'
        for v, label in _CONTACTS.items()
    )
    consent = " checked" if form.get("consent") == "1" else ""
    return _page(
        f"""{messages}
<form id="contact-message-choices-form" method="post" action="/outcome/choices{query}">
  <div class="form-item"><label for="edit-name">Your name</label>
    <input id="edit-name" name="name" type="text" required value="{html.escape(form.get("name", ""))}"{attrs("name")}></div>
  <div class="form-item"><label for="edit-topic">Topic</label>
    <select id="edit-topic" name="topic" required{attrs("topic")}>{options}</select></div>
  <fieldset id="edit-contact"><legend>How should we reply?</legend>{radios}</fieldset>
  <fieldset id="edit-priority"><legend>Priority</legend>
    <div class="form-item"><input type="radio" id="edit-priority-normal" name="priority" value="normal">
      <label for="edit-priority-normal">Normal</label></div>
    <div class="form-item"><input type="radio" id="edit-priority-urgent" name="priority" value="urgent">
      <label for="edit-priority-urgent">Urgent</label></div></fieldset>
  <div class="form-item"><input type="checkbox" id="edit-consent" name="consent" value="1" required{consent}{attrs("consent")}>
    <label for="edit-consent">I agree to be contacted</label></div>
  <input type="submit" id="edit-submit" value="Send message">
</form>"""
    )


def _choices_post(query: str, form: dict) -> tuple[int, str, bytes, dict]:
    errors: list[str] = []
    invalid: set[str] = set()
    if not form.get("name", "").strip():
        errors.append("Your name field is required.")
        invalid.add("name")
    if form.get("topic") not in _TOPICS:
        errors.append("An illegal choice has been detected." if form.get("topic") else "Topic field is required.")
        invalid.add("topic")
    if form.get("contact") not in _CONTACTS:
        errors.append("How should we reply? field is required.")
        invalid.add("contact")
    if form.get("consent") != "1":
        errors.append("I agree to be contacted field is required.")
        invalid.add("consent")
    if errors:
        page = _choices_form(query, form, invalid, _drupal_messages("error", errors))
        return 200, "text/html; charset=utf-8", page, {}
    return 303, "text/plain", b"", {"Location": "/outcome/front"}


def _plain_form(action: str, extra: str = "", notice: str = "") -> bytes:
    return _page(
        f"""{notice}
<form method="post" action="{action}" novalidate>
  {extra}
  <input id="email" name="email" type="email">
  <input type="submit" id="go" value="Send">
</form>"""
    )


def _native_form() -> bytes:
    return _page(
        """
<form method="post" action="/outcome/sink">
  <input id="email" name="email" type="email">
  <input id="code" name="code" maxlength="5">
  <input type="submit" id="go" value="Send">
</form>"""
    )


def _strict_form(mail: str, code: str, invalid: set[str], messages: str) -> bytes:
    """A Drupal-style form that leaves the browser's validation on.

    The email field is required and typed, the code field has `maxlength`,
    and the server checks both again. After a send it shows the same, empty
    form with a status message, as many contact pages do.
    """

    def attrs(field: str) -> str:
        return ' class="error" aria-invalid="true"' if field in invalid else ""

    return _page(
        f"""{messages}
<form id="strict-form" method="post" action="/outcome/strict">
  <div class="form-item"><label for="mail">Email</label>
    <input id="mail" name="mail" type="email" required value="{html.escape(mail)}"{attrs("mail")}></div>
  <div class="form-item"><label for="code">Code</label>
    <input id="code" name="code" maxlength="5" value="{html.escape(code)}"{attrs("code")}></div>
  <input type="submit" id="go" value="Send">
</form>"""
    )


VENDOR_DOMAIN = "vendor.invalid"
_VENDOR_SUBMIT = f"https://forms.{VENDOR_DOMAIN}/submit"

# An embedded vendor form: it posts by fetch and shows its own error when the
# request fails, the way HubSpot and Marketo widgets do.
def _vendor_xhr_script(target: str) -> str:
    return f"""<script>
document.getElementById('vf').addEventListener('submit', (e) => {{
  e.preventDefault();
  fetch('{target}', {{ method: 'POST', body: new FormData(e.target) }})
    .then((r) => {{ if (!r.ok) throw new Error(); e.target.replaceWith('Thanks!'); }})
    .catch(() => {{
      const d = document.createElement('div');
      d.setAttribute('role', 'alert');
      d.textContent = 'Something went wrong. Please try again.';
      document.body.appendChild(d);
    }});
}});
</script>"""


def _vendor_form(action: str = "", xhr_target: str = _VENDOR_SUBMIT) -> bytes:
    attrs = f' method="post" action="{action}"' if action else ' id="vf"'
    script = "" if action else _vendor_xhr_script(xhr_target)
    return _page(
        f"""
<form{attrs} novalidate>
  <input id="email" name="email" type="email">
  <input type="submit" id="go" value="Send">
</form>""",
        script,
    )


_COMMENTS: dict[str, list[dict]] = {}
_COMMENTS_LOCK = threading.Lock()


def _comment_form(post: str, notice: str = "") -> bytes:
    """A post's comment form, shaped as WordPress renders it."""
    action = f"/outcome/comments?post={html.escape(post)}"
    return _page(
        f"""<article><h1>Hello world</h1><p>Welcome.</p></article>
{notice}
<div id="respond" class="comment-respond">
<form action="{action}" method="post" id="commentform" class="comment-form" novalidate>
  <p class="comment-form-comment"><label for="comment">Comment</label>
  <textarea id="comment" name="comment" cols="45" rows="8" maxlength="65525"></textarea></p>
  <p class="comment-form-author"><label for="author">Name</label>
  <input id="author" name="author" type="text" maxlength="245"></p>
  <p class="comment-form-email"><label for="email">Email</label>
  <input id="email" name="email" type="email" maxlength="100"></p>
  <p class="comment-form-url"><label for="url">Website</label>
  <input id="url" name="url" type="url" maxlength="200"></p>
  <p class="form-submit"><input name="submit" type="submit" id="submit" class="submit" value="Post Comment"></p>
</form>
</div>"""
    )


def _wp_die(message: str) -> bytes:
    return (
        "<!doctype html><html><head><meta charset='utf-8'><title>Comment Submission Failure</title></head>"
        f'<body id="error-page"><div class="wp-die-message"><p>{message}</p></div></body></html>'
    ).encode()


def _comment_post(post: str, form: dict) -> tuple[int, str, bytes, dict]:
    """WordPress's checks on a new comment, in its order: text, email, duplicate.

    A comment whose text, author, and email match one already on the post is
    refused with a 409, as `wp_allow_comment` does; the website field isn't
    compared.
    """
    text, author, mail = form.get("comment", ""), form.get("author", ""), form.get("email", "")
    if not text.strip():
        return 200, "text/html; charset=utf-8", _wp_die("<strong>Error:</strong> Please type your comment text."), {}
    if "@" not in mail:
        message = "<strong>Error:</strong> Please enter a valid email address."
        return 200, "text/html; charset=utf-8", _wp_die(message), {}
    with _COMMENTS_LOCK:
        seen = _COMMENTS.setdefault(post, [])
        duplicate = any(
            c["comment"] == text and c["author"] == author and c["email"] == mail for c in seen
        )
        seen.append({"comment": text, "author": author, "email": mail, "duplicate": duplicate})
        index = len(seen) - 1
    if duplicate:
        message = "Duplicate comment detected; it looks as though you&#8217;ve already said that!"
        return 409, "text/html; charset=utf-8", _wp_die(message), {}
    return 302, "text/plain", b"", {"Location": f"/outcome/comments?post={post}&unapproved={index}"}


def handle_get(path: str, query: str) -> tuple[int, str, bytes, dict] | None:
    """Answer a GET under `/outcome/`, or None when the path is not one of ours."""
    q = f"?{query}" if query else ""
    if path == "/outcome/comments":
        params = parse_qs(query)
        post = params.get("post", [""])[0]
        notice = ""
        unapproved = params.get("unapproved", [""])[0]
        if unapproved.isdigit():
            with _COMMENTS_LOCK:
                seen = _COMMENTS.get(post, [])
                comment = seen[int(unapproved)] if int(unapproved) < len(seen) else None
            if comment is not None:
                notice = (
                    '<article class="comment"><p class="comment-awaiting-moderation">'
                    "Your comment is awaiting moderation.</p>"
                    f'<div class="comment-content"><p>{html.escape(comment["comment"])}</p></div></article>'
                )
        return 200, "text/html; charset=utf-8", _comment_form(post, notice), {}
    if path == "/outcome/comments-seen":
        post = parse_qs(query).get("post", [""])[0]
        with _COMMENTS_LOCK:
            seen = list(_COMMENTS.get(post, []))
        return 200, "application/json", json.dumps(seen).encode(), {}
    if path == "/outcome/vendor-xhr":
        return 200, "text/html; charset=utf-8", _vendor_form(), {}
    if path == "/outcome/vendor-post":
        return 200, "text/html; charset=utf-8", _vendor_form(_VENDOR_SUBMIT), {}
    if path == "/outcome/vendor-sandbox":
        portal = parse_qs(query).get("portal", ["0"])[0]
        target = f"/outcome/vendor-sink/{html.escape(portal)}/form"
        return 200, "text/html; charset=utf-8", _vendor_form(xhr_target=target), {}
    if path == "/outcome/drupal":
        return 200, "text/html; charset=utf-8", _drupal_form(q, "", "", set(), ""), {}
    if path == "/outcome/choices":
        return 200, "text/html; charset=utf-8", _choices_form(q, {}, set(), ""), {}
    if path == "/outcome/front":
        body = _page(_drupal_messages("status", ["Your message has been sent."]) + "<h1>Home</h1>")
        return 200, "text/html; charset=utf-8", body, {}
    if path == "/outcome/cf7":
        return 200, "text/html; charset=utf-8", _page(_CF7_FORM, _CF7_SCRIPT), {}
    if path == "/outcome/plain":
        return 200, "text/html; charset=utf-8", _plain_form("/outcome/plain"), {}
    if path == "/outcome/captcha":
        captcha = '<div class="g-recaptcha" data-sitekey="test"></div>'
        return 200, "text/html; charset=utf-8", _plain_form("/outcome/captcha", captcha), {}
    if path == "/outcome/native":
        return 200, "text/html; charset=utf-8", _native_form(), {}
    if path == "/outcome/strict":
        sent = _drupal_messages("status", ["Your message has been sent."]) if query == "sent=1" else ""
        return 200, "text/html; charset=utf-8", _strict_form("", "", set(), sent), {}
    return None


def handle_post(path: str, query: str, body: bytes) -> tuple[int, str, bytes, dict] | None:
    """Answer a POST under `/outcome/`, or None when the path is not one of ours."""
    form = {k: v[0] for k, v in parse_qs(body.decode(), keep_blank_values=True).items()}
    params = parse_qs(query)
    q = f"?{query}" if query else ""
    if path.startswith("/outcome/vendor-sink/"):
        return 200, "text/plain; charset=utf-8", b"ok", {}
    if path == "/outcome/comments":
        return _comment_post(params.get("post", [""])[0], form)
    if path == "/outcome/drupal":
        if params.get("crash") == ["1"]:
            return 500, "text/html; charset=utf-8", _page(f"<p>{_DRUPAL_FATAL}</p>"), {}
        name, mail = form.get("name", ""), form.get("mail", "")
        errors: list[str] = []
        invalid: set[str] = set()
        if not name.strip():
            errors.append("Your name field is required.")
            invalid.add("name")
        if "@" not in mail or mail.startswith("@") or mail.endswith("@"):
            errors.append(f"The email address {mail} is not valid.")
            invalid.add("mail")
        if errors:
            page = _drupal_form(q, name, mail, invalid, _drupal_messages("error", errors))
            return 200, "text/html; charset=utf-8", page, {}
        return 303, "text/plain", b"", {"Location": "/outcome/front"}
    if path == "/outcome/choices":
        return _choices_post(q, form)
    if path == "/outcome/cf7-feedback":
        mail = form.get("your-email", "")
        if params.get("spam") == ["1"]:
            out = {"status": "spam", "message": "There was an error trying to send your message."}
        elif "@" not in mail:
            out = {
                "status": "validation_failed",
                "message": "One or more fields have an error. Please check and try again.",
                "invalid_fields": [{"field": "your-email", "message": "Please enter an email address."}],
            }
        else:
            out = {"status": "mail_sent", "message": "Thank you for your message. It has been sent."}
        return 200, "application/json", json.dumps(out).encode(), {}
    if path == "/outcome/plain":
        notice = '<p class="notice">Thanks, we got it.</p>'
        return 200, "text/html; charset=utf-8", _plain_form("/outcome/plain", notice=notice), {}
    if path == "/outcome/captcha":
        captcha = (
            '<div class="g-recaptcha" data-sitekey="test"></div>'
            '<div role="alert">Please verify that you are not a robot.</div>'
        )
        return 200, "text/html; charset=utf-8", _plain_form("/outcome/captcha", captcha), {}
    if path == "/outcome/strict":
        mail, code = form.get("mail", ""), form.get("code", "")
        errors = []
        invalid = set()
        if "@" not in mail or mail.startswith("@") or mail.endswith("@"):
            errors.append(f"The email address {mail} is not valid.")
            invalid.add("mail")
        if len(code) > 5:
            errors.append(f"Code cannot be longer than 5 characters but is currently {len(code)} characters long.")
            invalid.add("code")
        if errors:
            page = _strict_form(mail, code, invalid, _drupal_messages("error", errors))
            return 200, "text/html; charset=utf-8", page, {}
        return 303, "text/plain", b"", {"Location": "/outcome/strict?sent=1"}
    if path == "/outcome/sink":
        return 303, "text/plain", b"", {"Location": "/outcome/front"}
    return None
