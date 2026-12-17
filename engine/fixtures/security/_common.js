// Shared by the security breakage fixtures. `?mode=escape` puts the input in
// safely; anything else puts it in raw. The form submits back to the same
// page with GET, so the answer is a real navigation.
function fzmParams() {
  const p = new URLSearchParams(location.search);
  return { q: p.get('q'), mode: p.get('mode') === 'escape' ? 'escape' : 'raw' };
}
function fzmEscape(s) {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}
function fzmForm(action) {
  const { mode } = fzmParams();
  document.getElementById('form').innerHTML =
    '<form action="' + action + '" method="get">' +
    '<label for="q">Message</label> <input id="q" name="q" type="text">' +
    '<input type="hidden" name="mode" value="' + mode + '">' +
    ' <button id="go" type="submit">Send</button></form>';
}
