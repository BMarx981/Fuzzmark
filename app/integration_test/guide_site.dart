// A small made-up site for the user guide's screenshots: a bakery with a
// menu, a journal of posts, a contact form, a landing page no link reaches,
// and a page only its sitemap lists. The contact form checks its fields on
// the server, and its thanks page prints the name it was sent as written,
// so the guide's screens show outcomes and a security finding. [change]
// edits the site between runs, so the results have a change to show.

import 'dart:convert';
import 'dart:io';

class GuideSite {
  GuideSite._(this._server);

  final HttpServer _server;

  /// When true, the site shows an opening-hours notice and a changed reply
  /// promise, as a site does after someone edits it.
  bool changed = false;

  String get base => 'http://127.0.0.1:${_server.port}';

  static Future<GuideSite> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final site = GuideSite._(server);
    server.listen(site._handle);
    return site;
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      if (req.method == 'POST' && path == '/contact') {
        final body = await utf8.decoder.bind(req).join();
        return await _contactPost(req, Uri.splitQueryString(body));
      }
      if (req.method == 'POST' && path == '/spring') {
        return await _redirect(req, '/spring/thanks');
      }
      final page = switch (path) {
        '/' => _home(),
        '/menu' => _menu(),
        '/journal' => _journal(),
        '/contact' => _contact(const {}, const {}),
        '/contact/thanks' => _thanks(req.uri.queryParameters['name'] ?? ''),
        '/spring' => _spring(),
        '/spring/thanks' => _page('Thanks', '<h1>You are on the list</h1>'
            '<p>We will write when the spring box opens.</p>'),
        '/wholesale' => _wholesale(),
        _ when path.startsWith('/journal/') =>
          _post(path.substring('/journal/'.length)),
        _ => null,
      };
      if (path == '/robots.txt') {
        return await _send(req, 200, 'text/plain',
            'User-agent: *\nAllow: /\nSitemap: $base/sitemap.xml\n');
      }
      if (path == '/sitemap.xml') {
        return await _send(req, 200, 'application/xml', _sitemap());
      }
      if (page == null) {
        return await _send(req, 404, 'text/html', _page('Not found', '<h1>Not found</h1>'));
      }
      return await _send(req, 200, 'text/html', page);
    } catch (e) {
      return await _send(req, 500, 'text/plain', 'error: $e');
    }
  }

  Future<void> _send(HttpRequest req, int status, String type, String body) async {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.parse('$type; charset=utf-8')
      ..write(body);
    await req.response.close();
  }

  Future<void> _redirect(HttpRequest req, String to) async {
    req.response
      ..statusCode = 303
      ..headers.set('Location', to);
    await req.response.close();
  }

  Future<void> _contactPost(HttpRequest req, Map<String, String> form) async {
    final errors = <String, String>{};
    final name = (form['name'] ?? '').trim();
    final email = (form['email'] ?? '').trim();
    final message = (form['message'] ?? '').trim();
    if (name.isEmpty) errors['name'] = 'Tell us your name.';
    if (!email.contains('@')) errors['email'] = 'Enter an email address, like you@example.com.';
    if (message.isEmpty) errors['message'] = 'Write a message.';
    if (errors.isNotEmpty) {
      return await _send(req, 200, 'text/html', _contact(form, errors));
    }
    return await _redirect(req, '/contact/thanks?name=${Uri.encodeQueryComponent(name)}');
  }

  String _sitemap() {
    final urls = ['/', '/menu', '/journal', '/contact', '/wholesale'];
    return '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n'
        '${urls.map((u) => '  <url><loc>$base$u</loc></url>\n').join()}'
        '</urlset>\n';
  }

  static const _posts = [
    ('rye-starter', 'Keeping a rye starter through winter',
        'A starter slows down in the cold. Ours lives by the oven and gets fed twice a day.'),
    ('laminating', 'Why our croissants take three days',
        'Butter, folds, and patience: the dough rests overnight between each turn.'),
    ('seasonal-fruit', 'What goes in the spring box',
        'Rhubarb first, then the early strawberries from the farm up the road.'),
  ];

  String _page(String title, String body) => '''<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<title>$title · Fernhill Bakery</title>
<style>
  * { box-sizing: border-box; }
  body { margin: 0; font-family: Georgia, 'Times New Roman', serif; color: #2b2118; background: #fbf6ef; }
  header { background: #3b2a1e; color: #fbf6ef; padding: 18px 48px; display: flex; align-items: center; gap: 32px; }
  header .brand { font-size: 22px; font-weight: bold; letter-spacing: 0.5px; }
  nav a { color: #f3dcc0; margin-right: 22px; text-decoration: none; font-family: Helvetica, Arial, sans-serif; font-size: 15px; }
  .notice { background: #e9b872; color: #3b2a1e; padding: 10px 48px; font-family: Helvetica, Arial, sans-serif; font-size: 15px; }
  main { max-width: 760px; margin: 0 auto; padding: 36px 48px 64px; }
  h1 { font-size: 34px; margin: 0 0 12px; }
  p, li { font-size: 17px; line-height: 1.55; }
  .cta { display: inline-block; background: #a4532b; color: #fff; padding: 12px 20px; border-radius: 6px; text-decoration: none; font-family: Helvetica, Arial, sans-serif; }
  label { display: block; font-family: Helvetica, Arial, sans-serif; font-size: 14px; margin: 16px 0 6px; }
  input, select, textarea { width: 100%; padding: 10px; font-size: 15px; border: 1px solid #c9b8a6; border-radius: 6px; background: #fff; }
  textarea { height: 110px; }
  button { margin-top: 20px; background: #a4532b; color: #fff; border: 0; padding: 12px 22px; border-radius: 6px; font-size: 15px; }
  .error { color: #a3261b; font-family: Helvetica, Arial, sans-serif; font-size: 14px; margin: 6px 0 0; }
  .posts li { margin-bottom: 18px; }
  .menu td { padding: 8px 24px 8px 0; font-size: 17px; }
</style></head>
<body>
<header><span class="brand">Fernhill Bakery</span>
<nav aria-label="Main"><a href="/">Home</a><a href="/menu">Menu</a><a href="/journal">Journal</a><a href="/contact">Contact</a></nav></header>
${changed ? '<div class="notice">Closed on Mondays from April. Pre-orders still open online.</div>' : ''}
<main>$body</main>
</body></html>''';

  String _home() => _page('Home', '''
<h1>Bread worth getting up for</h1>
<p>Sourdough, rye, and laminated pastry, baked every morning on Fernhill Road.</p>
<p><a class="cta" href="/menu" id="see-menu">See this week's menu</a></p>
<p>Read about how we bake in <a href="/journal">the journal</a>, or <a href="/contact">get in touch</a> about orders.</p>''');

  String _menu() => _page('Menu', '''
<h1>This week's menu</h1>
<table class="menu">
<tr><td>Country sourdough</td><td>£5.20</td></tr>
<tr><td>Dark rye with seeds</td><td>£4.80</td></tr>
<tr><td>Butter croissant</td><td>£2.60</td></tr>
<tr><td>Cardamom bun</td><td>£3.10</td></tr>
</table>
<p><a href="/contact">Order for collection</a></p>''');

  String _journal() => _page('Journal', '''
<h1>Journal</h1>
<ul class="posts">
${_posts.map((p) => '<li><a href="/journal/${p.$1}">${p.$2}</a></li>').join('\n')}
</ul>''');

  String? _post(String slug) {
    for (final p in _posts) {
      if (p.$1 == slug) {
        return _page(p.$2, '<h1>${p.$2}</h1><p>${p.$3}</p>'
            '<p><a href="/journal">Back to the journal</a></p>');
      }
    }
    return null;
  }

  String _contact(Map<String, String> values, Map<String, String> errors) {
    String field(String name, String label, String input) {
      final error = errors[name];
      return '<label for="$name">$label</label>$input'
          '${error == null ? '' : '<p class="error" id="$name-error">$error</p>'}';
    }

    String attrs(String name) {
      final v = const HtmlEscape().convert(values[name] ?? '');
      final invalid = errors.containsKey(name)
          ? ' aria-invalid="true" aria-describedby="$name-error"'
          : '';
      return 'id="$name" name="$name" value="$v"$invalid';
    }

    final topic = values['topic'] ?? '';
    String option(String v, String label) =>
        '<option value="$v"${topic == v ? ' selected' : ''}>$label</option>';
    return _page('Contact', '''
<h1>Get in touch</h1>
<p>Orders, wholesale, or a question about an allergen: we reply within a day.</p>
<form method="post" action="/contact" id="contact" novalidate>
${field('name', 'Your name', '<input type="text" ${attrs('name')} required>')}
${field('email', 'Email', '<input type="email" ${attrs('email')} required>')}
${field('topic', 'Topic', '<select id="topic" name="topic">${option('orders', 'An order')}${option('wholesale', 'Wholesale')}${option('other', 'Something else')}</select>')}
${field('message', 'Message', '<textarea id="message" name="message" required>${const HtmlEscape().convert(values['message'] ?? '')}</textarea>')}
<button type="submit">Send message</button>
</form>''');
  }

  String _thanks(String name) => _page('Thanks', '''
<h1>Thanks, $name!</h1>
<p>${changed ? 'We will reply within two working days.' : 'We will reply within a day.'}</p>
<p><a href="/">Back to the bakery</a></p>''');

  String _spring() => _page('Spring box', '''
<h1>The spring box</h1>
<p>Rhubarb buns, a strawberry tart, and a loaf of the season's bread. Leave your email and we will write when it opens.</p>
<form method="post" action="/spring" id="spring">
<label for="spring-email">Email</label><input type="email" id="spring-email" name="email" required>
<button type="submit">Tell me</button>
</form>''');

  String _wholesale() => _page('Wholesale', '''
<h1>Wholesale</h1>
<p>We bake for six cafés in town. Ask us about daily deliveries through the contact form.</p>''');
}
