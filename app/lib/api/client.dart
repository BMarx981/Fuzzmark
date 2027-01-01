import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class EngineApiException implements Exception {
  EngineApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'EngineApiException($statusCode): $message';
}

/// A test the engine saved: the updated project and the test's path as the
/// project lists it, which is what a run takes.
class SavedTest {
  const SavedTest({required this.project, required this.testPath});

  final FuzzmarkProject project;
  final String testPath;
}

/// A saved test as its builder opens it to be changed.
class SavedTestFile {
  const SavedTestFile({
    required this.path,
    required this.test,
    required this.version,
    this.journey = false,
  });

  /// Project-relative.
  final String path;

  /// All of the test, as saving writes it.
  final Map<String, dynamic> test;

  /// What its file held then: saving with it refuses a file changed since.
  final String version;
  final bool journey;

  String get name => test['name'] as String;

  /// The page it starts on.
  String get start => ((test['flow'] as List).first as Map)['url'] as String;

  factory SavedTestFile.fromJson(Map<String, dynamic> json) => SavedTestFile(
        path: json['test_path'] as String,
        test: json['test'] as Map<String, dynamic>,
        version: json['version'] as String,
        journey: json['journey'] == true,
      );
}

class FuzzmarkProject {
  FuzzmarkProject({
    required this.path,
    required this.name,
    required this.baseUrl,
    required this.raw,
  });

  final String path;
  final String name;
  final String baseUrl;
  final Map<String, dynamic> raw;

  String? get scan {
    final v = raw['scan'];
    return v is String ? v : null;
  }

  List<String> get tests {
    final v = raw['tests'];
    if (v is! List) return const [];
    return v.whereType<String>().toList(growable: false);
  }

  /// The limits the project's last scan started with, or null for a project
  /// that has always scanned with the defaults.
  CrawlBoundsRequest? get scanSettings {
    final v = raw['scan_settings'];
    return v is Map<String, dynamic> ? CrawlBoundsRequest.fromJson(v) : null;
  }

  /// Page URLs the user took out of the tree.
  List<String> get removedPages {
    final v = raw['removed_pages'];
    if (v is! List) return const [];
    return v.whereType<String>().toList(growable: false);
  }

  /// The environment the user set, or null when the host table decides.
  String? get environment => raw['environment'] as String?;

  String? get successSelector => raw['success_selector'] as String?;

  String? get successText => raw['success_text'] as String?;

  /// Vendor sandbox portals whose requests are sent instead of blocked.
  List<String> get vendorSandboxes {
    final v = raw['vendor_sandboxes'];
    if (v is! List) return const [];
    return v.whereType<String>().toList(growable: false);
  }

  /// Whether scans and tests replay a saved login.
  bool get hasLogin => raw['session'] is String;

  /// The page the user last logged in on.
  String? get loginUrl => raw['login_url'] as String?;

  /// How the engine classifies `base_url`: the environment, its host, and
  /// whether the project (`project`) or the host table (`default`) decided.
  ResolvedEnvironment? get resolvedEnvironment {
    final resolved = raw['resolved'];
    if (resolved is! Map) return null;
    final env = resolved['environment'];
    if (env is! Map) return null;
    return ResolvedEnvironment.fromJson(env.cast<String, dynamic>());
  }

  factory FuzzmarkProject.fromJson(Map<String, dynamic> json) =>
      FuzzmarkProject(
        path: json['path'] as String,
        name: json['name'] as String,
        baseUrl: json['base_url'] as String,
        raw: json,
      );
}

class ResolvedEnvironment {
  const ResolvedEnvironment({
    required this.environment,
    required this.host,
    required this.source,
  });

  final String environment;
  final String host;
  final String source;

  factory ResolvedEnvironment.fromJson(Map<String, dynamic> json) =>
      ResolvedEnvironment(
        environment: json['environment'] as String? ?? '',
        host: json['host'] as String? ?? '',
        source: json['source'] as String? ?? '',
      );
}

/// A page's picture on disk, taken by the scan. [at] is when it was written:
/// a re-scan writes the same file again, so it tells the two apart.
class PagePicture {
  const PagePicture({required this.path, required this.at});

  final String path;
  final double at;

  static PagePicture? fromJson(Object? json) => switch (json) {
        {'path': final String path, 'at': final num at} =>
          PagePicture(path: path, at: at.toDouble()),
        _ => null,
      };

  @override
  bool operator ==(Object other) =>
      other is PagePicture && other.path == path && other.at == at;

  @override
  int get hashCode => Object.hash(path, at);
}

/// A recent project as `/api/projects/summaries` describes it.
class ProjectSummary {
  ProjectSummary({
    required this.path,
    this.name,
    this.baseUrl,
    this.environment,
    this.tests = 0,
    this.missing = false,
    this.error,
    this.picture,
    this.scannedAt,
  });

  factory ProjectSummary.fromJson(Map<String, dynamic> json) => ProjectSummary(
        path: json['path'] as String? ?? '',
        name: json['name'] as String?,
        baseUrl: json['base_url'] as String?,
        environment: json['environment'] as String?,
        tests: (json['tests'] as num?)?.toInt() ?? 0,
        missing: json['missing'] == true,
        error: json['error'] as String?,
        picture: PagePicture.fromJson(json['picture']),
        scannedAt: _timeOf(json['scanned_at']),
      );

  final String path;
  final String? name;
  final String? baseUrl;
  final String? environment;
  final int tests;
  final bool missing;
  final String? error;

  /// When the saved scan was written; null while no scan has found a page.
  final DateTime? scannedAt;

  /// The home page, when a scan took its picture.
  final PagePicture? picture;
}

class CrawlBoundsRequest {
  const CrawlBoundsRequest({
    this.maxDepth = 3,
    this.maxPages = 50,
    this.ignoreRobots = false,
    this.allowCrossOrigin = false,
    this.rateLimit = 0.0,
    this.headed = false,
    this.useSitemap = true,
    this.pagePictures = true,
  });

  final int maxDepth;
  final int maxPages;
  final bool ignoreRobots;
  final bool allowCrossOrigin;
  final double rateLimit;
  final bool headed;

  /// Whether the scan reads the site's sitemaps for pages no link reaches.
  final bool useSitemap;

  /// Whether the scan keeps a small picture of each page.
  final bool pagePictures;

  /// The limits a project saved as `scan_settings`; a key left out takes
  /// its default, as the engine reads it.
  factory CrawlBoundsRequest.fromJson(Map<String, dynamic> json) {
    const d = CrawlBoundsRequest();
    return CrawlBoundsRequest(
      maxDepth: (json['max_depth'] as num?)?.toInt() ?? d.maxDepth,
      maxPages: (json['max_pages'] as num?)?.toInt() ?? d.maxPages,
      rateLimit: (json['rate_limit'] as num?)?.toDouble() ?? d.rateLimit,
      ignoreRobots: json['ignore_robots'] as bool? ?? d.ignoreRobots,
      allowCrossOrigin: json['allow_cross_origin'] as bool? ?? d.allowCrossOrigin,
      useSitemap: json['use_sitemap'] as bool? ?? d.useSitemap,
      pagePictures: json['page_pictures'] as bool? ?? d.pagePictures,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CrawlBoundsRequest &&
      other.maxDepth == maxDepth &&
      other.maxPages == maxPages &&
      other.ignoreRobots == ignoreRobots &&
      other.allowCrossOrigin == allowCrossOrigin &&
      other.rateLimit == rateLimit &&
      other.headed == headed &&
      other.useSitemap == useSitemap &&
      other.pagePictures == pagePictures;

  @override
  int get hashCode => Object.hash(
      maxDepth, maxPages, ignoreRobots, allowCrossOrigin, rateLimit, headed, useSitemap, pagePictures);

  Map<String, dynamic> toJson() => {
        'max_depth': maxDepth,
        'max_pages': maxPages,
        'ignore_robots': ignoreRobots,
        'allow_cross_origin': allowCrossOrigin,
        'rate_limit': rateLimit,
        'headed': headed,
        'use_sitemap': useSitemap,
        'page_pictures': pagePictures,
      };
}

class ScannedPage {
  ScannedPage({
    required this.url,
    required this.depth,
    required this.title,
    required this.error,
    required this.ctas,
    this.access,
    this.parentUrl,
    this.fieldCount,
    this.linkCount,
    this.tests = const [],
    this.source,
    this.picture,
    this.status,
  });

  final String url;
  final int depth;
  final String? title;
  final String? error;
  final List<ExtractedCta> ctas;

  /// `login-required` or `access-denied` when the scan saw a login page or a
  /// refusal instead of this page; null when it saw the page.
  final String? access;

  /// The page this one was found on; null for where the scan started.
  final String? parentUrl;

  /// How many form fields the page has, or null when the scan didn't count.
  final int? fieldCount;

  /// How many links the scan followed from this page, or null when the
  /// scan did not say.
  final int? linkCount;

  /// Project-relative paths of the tests that visit this page. Only set on
  /// pages read from a saved scan.
  final List<String> tests;

  /// How the scan found a page no link led to: `added` when the user added
  /// it, `sitemap` when the site's sitemap listed it; null for a page
  /// reached by links.
  final String? source;

  /// The top of the page as the scan saw it; null when it took no picture.
  final PagePicture? picture;

  /// The HTTP status of a page the site answered with an error, such as
  /// 404; null for any other.
  final int? status;

  /// Whether the page didn't load as it should: it didn't open, or the site
  /// answered it with an error.
  bool get failed => error != null || (status != null && access == null);

  /// Whether the scan saw the page itself.
  bool get isReachable => error == null && access == null;

  /// The URL without its scheme and host.
  String get path {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final path = uri.path.isEmpty ? '/' : uri.path;
    return uri.hasQuery ? '$path?${uri.query}' : path;
  }

  /// What to call the page: its title, or its path when it has none.
  String get label => title?.isNotEmpty == true ? title! : path;

  factory ScannedPage.fromJson(Map<String, dynamic> json) => ScannedPage(
        url: json['url'] as String,
        depth: (json['depth'] as num).toInt(),
        title: json['title'] as String?,
        error: json['error'] as String?,
        access: json['access'] as String?,
        parentUrl: json['parent_url'] as String?,
        fieldCount: (json['field_count'] as num?)?.toInt(),
        linkCount: (json['link_count'] as num?)?.toInt(),
        source: json['source'] as String?,
        status: (json['status'] as num?)?.toInt(),
        picture: PagePicture.fromJson(json['picture']),
        tests: (json['tests'] as List? ?? const [])
            .whereType<String>()
            .toList(growable: false),
        ctas: (json['ctas'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ExtractedCta.fromJson)
            .toList(growable: false),
      );
}

/// What `/api/projects/pages` answers.
class SavedScan {
  SavedScan({
    required this.pages,
    this.loggedIn = false,
    this.loginExpired = false,
    this.incomplete = false,
    this.removedPages = const [],
  });

  factory SavedScan.fromJson(Map<String, dynamic> json) => SavedScan(
        pages: (json['pages'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ScannedPage.fromJson)
            .toList(growable: false),
        loggedIn: json['logged_in'] == true,
        loginExpired: json['login_expired'] == true,
        incomplete: json['incomplete'] == true,
        removedPages: (json['removed_pages'] as List? ?? const [])
            .whereType<String>()
            .toList(growable: false),
      );

  final List<ScannedPage> pages;
  final bool loggedIn;

  /// The saved login no longer worked, so the scan saw only public pages.
  final bool loginExpired;

  /// The scan stopped, failed, or is still running.
  final bool incomplete;
  final List<String> removedPages;

  int get loginRequiredCount =>
      pages.where((p) => p.access == 'login-required').length;
}

/// What adding a page did: `added` (scanning it in [scan]), `restored` (a
/// removed page put back), or `present` (the tree already had it).
class AddPageResult {
  AddPageResult({required this.status, required this.url, required this.project, this.scan});

  factory AddPageResult.fromJson(Map<String, dynamic> json) => AddPageResult(
        status: json['status'] as String,
        url: json['url'] as String,
        project: FuzzmarkProject.fromJson(json['project'] as Map<String, dynamic>),
        scan: json['job_id'] is String ? JobHandle.fromJson(json) : null,
      );

  final String status;
  final String url;
  final FuzzmarkProject project;
  final JobHandle? scan;
}

class ScannedSkip {
  ScannedSkip({required this.url, required this.reason});

  final String url;
  final String reason;

  factory ScannedSkip.fromJson(Map<String, dynamic> json) => ScannedSkip(
        url: json['url'] as String,
        reason: json['reason'] as String,
      );
}

class ScanResult {
  ScanResult({
    required this.baseUrl,
    required this.pages,
    required this.skipped,
    required this.raw,
  });

  final String baseUrl;
  final List<ScannedPage> pages;
  final List<ScannedSkip> skipped;
  final Map<String, dynamic> raw;

  /// Whether the scan replayed a saved login.
  bool get loggedIn => raw['logged_in'] == true;

  /// Whether that login no longer worked, so only public pages were seen.
  bool get loginExpired => raw['login_expired'] == true;

  int get loginRequiredCount =>
      pages.where((p) => p.access == 'login-required').length;

  factory ScanResult.fromJson(Map<String, dynamic> json) {
    final pages = (json['pages'] as List? ?? [])
        .map((p) => ScannedPage.fromJson(p as Map<String, dynamic>))
        .toList();
    final skipped = (json['skipped'] as List? ?? [])
        .map((s) => ScannedSkip.fromJson(s as Map<String, dynamic>))
        .toList();
    return ScanResult(
      baseUrl: json['base_url'] as String,
      pages: pages,
      skipped: skipped,
      raw: json,
    );
  }
}

class FieldValidation {
  FieldValidation({
    this.required = false,
    this.maxlength,
    this.minlength,
    this.min,
    this.max,
    this.step,
    this.pattern,
    this.accept,
  });

  final bool required;
  final int? maxlength;
  final int? minlength;
  final String? min;
  final String? max;
  final String? step;
  final String? pattern;
  final String? accept;

  factory FieldValidation.fromJson(Map<String, dynamic> json) => FieldValidation(
        required: json['required'] == true,
        maxlength: (json['maxlength'] as num?)?.toInt(),
        minlength: (json['minlength'] as num?)?.toInt(),
        min: json['min'] as String?,
        max: json['max'] as String?,
        step: json['step'] as String?,
        pattern: json['pattern'] as String?,
        accept: json['accept'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'required': required,
        'maxlength': maxlength,
        'minlength': minlength,
        'min': min,
        'max': max,
        'step': step,
        'pattern': pattern,
        'accept': accept,
      };
}

class FieldOption {
  FieldOption({required this.value, required this.label});

  final String value;
  final String label;

  factory FieldOption.fromJson(Map<String, dynamic> json) => FieldOption(
        value: json['value'] as String? ?? '',
        label: json['label'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {'value': value, 'label': label};
}

class ExtractedField {
  ExtractedField({
    required this.selector,
    required this.kind,
    required this.type,
    required this.name,
    required this.id,
    required this.label,
    required this.validation,
    required this.options,
    this.box,
  });

  final String selector;
  final String kind;
  final String? type;
  final String? name;
  final String? id;
  final String? label;
  final FieldValidation validation;
  final List<FieldOption> options;

  /// Where the field is on a walk's screenshot; null outside a walk or when
  /// the field is hidden.
  final ElementBox? box;

  factory ExtractedField.fromJson(Map<String, dynamic> json) => ExtractedField(
        selector: json['selector'] as String,
        kind: json['kind'] as String,
        type: json['type'] as String?,
        name: json['name'] as String?,
        id: json['id'] as String?,
        label: json['label'] as String?,
        validation:
            FieldValidation.fromJson(json['validation'] as Map<String, dynamic>? ?? {}),
        options: (json['options'] as List? ?? [])
            .map((o) => FieldOption.fromJson(o as Map<String, dynamic>))
            .toList(),
        box: ElementBox.fromJsonOrNull(json['box']),
      );

  Map<String, dynamic> toJson() => {
        'selector': selector,
        'kind': kind,
        'type': type,
        'name': name,
        'id': id,
        'label': label,
        'validation': validation.toJson(),
        'options': options.map((o) => o.toJson()).toList(),
      };
}

class ExtractedCta {
  ExtractedCta({
    required this.selector,
    required this.kind,
    required this.label,
    required this.href,
    required this.disabled,
    this.list,
    this.box,
  });

  final String selector;
  final String kind;
  final String? label;
  final String? href;
  final bool disabled;

  /// Set when the link or button is one item of a list on the page.
  final ListPosition? list;

  /// Where it is on a walk's screenshot; null outside a walk or when hidden.
  final ElementBox? box;

  factory ExtractedCta.fromJson(Map<String, dynamic> json) => ExtractedCta(
        selector: json['selector'] as String,
        kind: json['kind'] as String,
        label: json['label'] as String?,
        href: json['href'] as String?,
        disabled: json['disabled'] == true,
        list: json['list'] is Map<String, dynamic>
            ? ListPosition.fromJson(json['list'] as Map<String, dynamic>)
            : null,
        box: ElementBox.fromJsonOrNull(json['box']),
      );
}

/// A CTA's place in a list: [selector] names "item [index] of the list" on
/// any run, while the CTA's own selector names this item.
class ListPosition {
  const ListPosition({required this.selector, required this.index, required this.count});

  final String selector;

  /// 1-based.
  final int index;
  final int count;

  factory ListPosition.fromJson(Map<String, dynamic> json) => ListPosition(
        selector: json['selector'] as String,
        index: (json['index'] as num).toInt(),
        count: (json['count'] as num).toInt(),
      );
}

/// A rectangle on a walk's full-page screenshot, in its pixels.
class ElementBox {
  const ElementBox({required this.x, required this.y, required this.width, required this.height});

  final double x;
  final double y;
  final double width;
  final double height;

  static ElementBox? fromJsonOrNull(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    return ElementBox(
      x: (json['x'] as num).toDouble(),
      y: (json['y'] as num).toDouble(),
      width: (json['width'] as num).toDouble(),
      height: (json['height'] as num).toDouble(),
    );
  }
}

/// The page a walk is on: its screenshot and what can be clicked or filled.
class WalkPage {
  const WalkPage({
    required this.url,
    required this.title,
    required this.screenshot,
    required this.width,
    required this.height,
    required this.ctas,
    required this.fields,
  });

  final String url;
  final String title;

  /// Path of the full-page screenshot on this machine.
  final String screenshot;
  final double width;
  final double height;
  final List<ExtractedCta> ctas;
  final List<ExtractedField> fields;

  /// The URL without its scheme and host.
  String get path {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    final path = uri.path.isEmpty ? '/' : uri.path;
    return uri.hasQuery ? '$path?${uri.query}' : path;
  }

  factory WalkPage.fromJson(Map<String, dynamic> json) {
    final size = json['size'] as Map<String, dynamic>? ?? const {};
    return WalkPage(
      url: json['url'] as String,
      title: json['title'] as String? ?? '',
      screenshot: json['screenshot'] as String,
      width: (size['width'] as num? ?? 0).toDouble(),
      height: (size['height'] as num? ?? 0).toDouble(),
      ctas: (json['ctas'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ExtractedCta.fromJson)
          .toList(growable: false),
      fields: (json['fields'] as List? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ExtractedField.fromJson)
          .toList(growable: false),
    );
  }
}

/// A step a walk replayed: `ok`, `failed` (with [error]), `skipped` (a
/// capture or check, which change nothing in the browser), or `not-run`
/// (after a failed step).
class WalkReplayedStep {
  const WalkReplayedStep({
    required this.step,
    required this.status,
    this.error,
    this.url,
    this.page,
  });

  final Map<String, dynamic> step;
  final String status;
  final String? error;

  /// The address the step ended on, when it ran.
  final String? url;

  /// The page as the journey left it, on the last step before it did.
  final WalkPage? page;

  factory WalkReplayedStep.fromJson(Map<String, dynamic> json) => WalkReplayedStep(
        step: (json['step'] as Map).cast<String, dynamic>(),
        status: json['status'] as String,
        error: json['error'] as String?,
        url: json['url'] as String?,
        page: json['page'] is Map<String, dynamic>
            ? WalkPage.fromJson(json['page'] as Map<String, dynamic>)
            : null,
      );
}

/// A walk's answer to opening, a step, or a rebuild.
class WalkState {
  const WalkState({
    required this.walkId,
    required this.page,
    this.step,
    this.replayed = const [],
    this.failedAt,
  });

  final String? walkId;
  final WalkPage page;

  /// The step as the engine will save it, after a single step.
  final Map<String, dynamic>? step;

  /// Each step of a rebuild, in order.
  final List<WalkReplayedStep> replayed;

  /// The index of the step a rebuild stopped at.
  final int? failedAt;

  factory WalkState.fromJson(Map<String, dynamic> json) => WalkState(
        walkId: json['walk_id'] as String?,
        page: WalkPage.fromJson(json['page'] as Map<String, dynamic>),
        step: (json['step'] as Map?)?.cast<String, dynamic>(),
        replayed: (json['steps'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .where((s) => s.containsKey('status'))
            .map(WalkReplayedStep.fromJson)
            .toList(growable: false),
        failedAt: (json['failed_at'] as num?)?.toInt(),
      );
}

/// One form on a page, offered when a page has more than one.
class StarterFormChoice {
  const StarterFormChoice({
    required this.form,
    required this.fields,
    required this.submit,
  });

  /// The form's selector; null for the fields in no form.
  final String? form;

  /// The names of the fields a starter test sets.
  final List<String> fields;

  /// The label of the button that submits it, if one does.
  final String? submit;

  factory StarterFormChoice.fromJson(Map<String, dynamic> json) => StarterFormChoice(
        form: json['form'] as String?,
        fields: (json['fields'] as List? ?? const []).map((e) => '$e').toList(growable: false),
        submit: json['submit'] as String?,
      );
}

/// A starter test for a form: a draft the engine made, never saved or run.
class StarterTest {
  const StarterTest({
    required this.form,
    required this.name,
    required this.capture,
    required this.test,
    required this.submitSelector,
    required this.submitLabel,
    required this.submits,
    this.leftOutNeedsNovalidate = 0,
    this.leftOutOverCap = 0,
    this.note,
  });

  final String? form;
  final String name;
  final String capture;

  /// The test as the engine would save it: `name`, `flow`, and `variants`.
  final Map<String, dynamic> test;
  final String? submitSelector;
  final String? submitLabel;

  /// How many submits a run makes: the control and each variant.
  final int submits;

  /// Variants left off: those that need "Bypass browser validation", and
  /// those past the 100-variant cap.
  final int leftOutNeedsNovalidate;
  final int leftOutOverCap;

  /// Set when no button on the page submits the form.
  final String? note;

  List<Map<String, dynamic>> get flow =>
      (test['flow'] as List).whereType<Map<String, dynamic>>().toList(growable: false);

  List<Map<String, dynamic>> get variants =>
      (test['variants'] as List? ?? const []).whereType<Map<String, dynamic>>().toList(growable: false);

  /// As [StarterTest.fromJson] reads it.
  Map<String, dynamic> toJson() => {
        'form': form,
        'name': name,
        'capture': capture,
        'test': test,
        'submit': {'selector': submitSelector, 'label': submitLabel},
        'submits': submits,
        'left_out': {'needs_novalidate': leftOutNeedsNovalidate, 'over_cap': leftOutOverCap},
        'note': note,
      };

  factory StarterTest.fromJson(Map<String, dynamic> json) {
    final submit = json['submit'] as Map<String, dynamic>?;
    final leftOut = json['left_out'] as Map<String, dynamic>? ?? const {};
    return StarterTest(
      form: json['form'] as String?,
      name: json['name'] as String,
      capture: json['capture'] as String,
      test: (json['test'] as Map).cast<String, dynamic>(),
      submitSelector: submit?['selector'] as String?,
      submitLabel: submit?['label'] as String?,
      submits: (json['submits'] as num).toInt(),
      leftOutNeedsNovalidate: (leftOut['needs_novalidate'] as num?)?.toInt() ?? 0,
      leftOutOverCap: (leftOut['over_cap'] as num?)?.toInt() ?? 0,
      note: json['note'] as String?,
    );
  }
}

/// The engine's answer to a starter test request: a draft, or the page's
/// forms to choose from.
class StarterAnswer {
  const StarterAnswer({this.draft, this.forms = const []});

  final StarterTest? draft;
  final List<StarterFormChoice> forms;

  factory StarterAnswer.fromJson(Map<String, dynamic> json) => json['forms'] is List
      ? StarterAnswer(
          forms: (json['forms'] as List)
              .whereType<Map<String, dynamic>>()
              .map(StarterFormChoice.fromJson)
              .toList(growable: false),
        )
      : StarterAnswer(draft: StarterTest.fromJson(json));
}

/// One step of a journey idea, with what the builder shows for it.
class JourneyIdeaStep {
  const JourneyIdeaStep({
    required this.step,
    required this.url,
    this.target,
    this.list,
    this.itemSelector,
  });

  final Map<String, dynamic> step;

  /// The page the step leads to.
  final String url;

  /// The link's text, for a click.
  final String? target;
  final ListPosition? list;
  final String? itemSelector;

  factory JourneyIdeaStep.fromJson(Map<String, dynamic> json) => JourneyIdeaStep(
        step: (json['step'] as Map).cast<String, dynamic>(),
        url: json['url'] as String,
        target: json['target'] as String?,
        list: json['list'] is Map
            ? ListPosition.fromJson((json['list'] as Map).cast<String, dynamic>())
            : null,
        itemSelector: json['item_selector'] as String?,
      );
}

/// A journey the saved scan suggests: to a list page and its first item, or
/// to a form page, ending in "Test this form".
/// One thing to do next in a project, from `/api/projects/next`.
class NextUpItem {
  const NextUpItem({
    required this.kind,
    required this.title,
    required this.action,
    this.test,
    this.page,
    this.form,
    this.count = 0,
    this.unchecked = 0,
    this.expired = false,
    this.pageCount = 0,
    this.pageUrls = const [],
  });

  /// `findings`, `review`, `untested-form`, `login`, or `never-run`.
  final String kind;
  final String title;

  /// `open-report`, `test-form`, `log-in`, or `run`.
  final String action;

  /// The project-relative test a findings, review, or never-run item is about.
  final String? test;

  /// The page an untested form's starter test opens on.
  final String? page;

  /// The selector of that form, or null for fields in no form.
  final String? form;
  final int count;

  /// Captures not compared yet, for a review item.
  final int unchecked;

  /// For a login item: the saved login no longer works.
  final bool expired;

  /// For an untested form: how many pages have it.
  final int pageCount;

  /// For a login item: the pages that need one.
  final List<String> pageUrls;

  factory NextUpItem.fromJson(Map<String, dynamic> json) {
    final pages = json['pages'];
    return NextUpItem(
      kind: json['kind'] as String,
      title: json['title'] as String,
      action: json['action'] as String,
      test: json['test'] as String?,
      page: json['page'] as String?,
      form: json['form'] as String?,
      count: (json['count'] as num?)?.toInt() ?? 0,
      unchecked: (json['unchecked'] as num?)?.toInt() ?? 0,
      expired: json['expired'] == true,
      pageCount: pages is num ? pages.toInt() : 0,
      pageUrls: pages is List ? pages.whereType<String>().toList(growable: false) : const [],
    );
  }
}

/// What `/api/projects/next` answers: up to 5 things to do, how many more
/// there are, and the marks on the scanned pages they are about.
/// A test as the sidebar counts it.
class ProjectTestFacts {
  const ProjectTestFacts({
    required this.path,
    required this.name,
    this.kind = 'page',
    this.journey = false,
    this.variants = 0,
    this.captures = 0,
    this.pages = const [],
    this.ranAt,
    this.edited = false,
    this.attention = false,
    this.result,
  });

  /// Project-relative.
  final String path;
  final String name;

  /// `journey`, `form`, or `page`.
  final String kind;

  /// Whether the test moves through several pages.
  final bool journey;

  /// How many variants it has, and how many captures its flow takes.
  final int variants;
  final int captures;

  /// The pages it goes through, in order, by the scan's URL where the scan
  /// has the page.
  final List<String> pages;

  /// When its latest run finished; null when it has never run.
  final DateTime? ranAt;

  /// Whether the test has changed since that run.
  final bool edited;

  /// Whether that run went wrong, or has captures to review.
  final bool attention;

  /// That run in counts; null when it has never run.
  final TestRunSummary? result;

  factory ProjectTestFacts.fromJson(Map<String, dynamic> json) => ProjectTestFacts(
        path: json['path'] as String,
        name: json['name'] as String,
        kind: json['kind'] as String? ?? (json['journey'] == true ? 'journey' : 'page'),
        journey: json['journey'] == true,
        variants: (json['variants'] as num?)?.toInt() ?? 0,
        captures: (json['captures'] as num?)?.toInt() ?? 0,
        pages: (json['pages'] as List? ?? const []).whereType<String>().toList(growable: false),
        ranAt: _timeOf(json['ran_at']),
        edited: json['edited'] == true,
        attention: json['attention'] == true,
        result: switch (json['result']) {
          final Map<String, dynamic> r => TestRunSummary.fromJson(r),
          _ => null,
        },
      );
}

/// A test's latest run in counts.
class TestRunSummary {
  const TestRunSummary({
    this.security = 0,
    this.findings = 0,
    this.failedChecks = 0,
    this.stopped = 0,
    this.review = 0,
    this.unchecked = 0,
    this.skipped = 0,
  });

  final int security;

  /// Outcomes that broke their expectation.
  final int findings;
  final int failedChecks;

  /// Runs of the flow that stopped at a step that could not run.
  final int stopped;

  /// Captures whose comparison is anything but a pass.
  final int review;

  /// Captures not compared yet.
  final int unchecked;

  /// Runs of the flow that never started.
  final int skipped;

  /// Whether the run went wrong, apart from how its captures compare.
  bool get wentWrong => security + findings + failedChecks + stopped > 0;

  factory TestRunSummary.fromJson(Map<String, dynamic> json) {
    int n(String key) => (json[key] as num?)?.toInt() ?? 0;
    return TestRunSummary(
      security: n('security'),
      findings: n('findings'),
      failedChecks: n('failed_checks'),
      stopped: n('stopped'),
      review: n('review'),
      unchecked: n('unchecked'),
      skipped: n('skipped'),
    );
  }
}

/// A time the engine gives in seconds since the epoch.
DateTime? _timeOf(Object? seconds) => seconds is num
    ? DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round())
    : null;

class NextUp {
  const NextUp({
    this.items = const [],
    this.more = 0,
    this.marks = const {},
    this.tests = const [],
    this.scannedAt,
  });

  final List<NextUpItem> items;
  final int more;

  /// Marks by page URL: `finding`, `review`, `untested-form`, `login`.
  final Map<String, List<String>> marks;

  /// Every test of the project that loads.
  final List<ProjectTestFacts> tests;

  /// When the scan was last saved; null without one.
  final DateTime? scannedAt;

  factory NextUp.fromJson(Map<String, dynamic> json) => NextUp(
        items: (json['items'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(NextUpItem.fromJson)
            .toList(growable: false),
        more: (json['more'] as num?)?.toInt() ?? 0,
        marks: {
          for (final e in (json['marks'] as Map<String, dynamic>? ?? const {}).entries)
            if (e.value is List) e.key: (e.value as List).whereType<String>().toList(growable: false),
        },
        tests: (json['tests'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ProjectTestFacts.fromJson)
            .toList(growable: false),
        scannedAt: _timeOf(json['scanned_at']),
      );
}

class JourneyIdea {
  const JourneyIdea({
    required this.kind,
    required this.title,
    required this.name,
    required this.page,
    required this.steps,
    this.then,
  });

  /// `list` or `form`.
  final String kind;
  final String title;

  /// The name the journey starts with.
  final String name;

  /// The list or form page the idea is for.
  final String page;
  final List<JourneyIdeaStep> steps;

  /// `test-form` when the idea ends by testing the form on its last page.
  final String? then;

  bool get testsForm => then == 'test-form';

  factory JourneyIdea.fromJson(Map<String, dynamic> json) => JourneyIdea(
        kind: json['kind'] as String,
        title: json['title'] as String,
        name: json['name'] as String,
        page: json['page'] as String,
        steps: (json['steps'] as List)
            .whereType<Map<String, dynamic>>()
            .map(JourneyIdeaStep.fromJson)
            .toList(growable: false),
        then: json['then'] as String?,
      );
}

class FieldSuggestion {
  FieldSuggestion({
    required this.category,
    required this.value,
    required this.label,
    this.expect,
    this.interact,
    this.needsNovalidate = false,
  });

  final String category;
  final String value;
  final String label;

  /// `accepted` or `rejected` when the field's type or validation makes the
  /// answer certain; null otherwise.
  final String? expect;

  /// For a select, checkbox, or radio: the interact override a variant
  /// applies, one of `value`, `action`, or `select` and its value.
  final ({String key, String value})? interact;

  /// A select value the list does not offer, which runs only on a test with
  /// `novalidate`.
  final bool needsNovalidate;

  factory FieldSuggestion.fromJson(Map<String, dynamic> json) => FieldSuggestion(
        category: json['category'] as String,
        value: json['value'] as String? ?? '',
        label: json['label'] as String? ?? '',
        expect: json['expect'] as String?,
        interact: switch (json['interact']) {
          {'value': final String v} => (key: 'value', value: v),
          {'action': final String v} => (key: 'action', value: v),
          {'select': final String v} => (key: 'select', value: v),
          _ => null,
        },
        needsNovalidate: json['needs_novalidate'] == true,
      );
}

/// A variant's override of an interact step: a select's [value], a
/// checkbox's [action] (`check`, `uncheck`, or `skip`), or a radio's
/// [select] (another radio's selector, or `skip` for none chosen).
class ChoiceOverride {
  const ChoiceOverride({this.value, this.action, this.select, this.expect});

  final String? value;
  final String? action;
  final String? select;
  final String? expect;

  factory ChoiceOverride.fromJson(Map<String, dynamic> json) => ChoiceOverride(
        value: json['value'] as String?,
        action: json['action'] as String?,
        select: json['select'] as String?,
        expect: json['expect'] as String?,
      );

  /// What it does to a checkbox or radio, or `(empty option)` for a select's
  /// empty value; null for any other select value, which reads as a value.
  String? get change => choiceText(action: action, select: select, value: value);
}

/// How an interact override reads in a row, as the engine's grid words it.
String? choiceText({String? action, String? select, String? value}) {
  if (action == 'check') return 'checked';
  if (action == 'uncheck') return 'unchecked';
  if (action == 'skip') return 'left as the page set it';
  if (select == 'skip') return 'no radio chosen';
  if (select != null) return '$select chosen';
  if (value == '') return '(empty option)';
  return null;
}

/// The override in [interact] that acts on [selector], found by the radio
/// chosen for a radio's; null without one.
ChoiceOverride? choiceFor(String selector, Map<String, ChoiceOverride> interact) =>
    interact[selector] ??
    interact.values.where((o) => o.select == selector).firstOrNull;

Map<String, ChoiceOverride> _interact(Object? raw) => {
      for (final e in (raw as Map? ?? const {}).entries)
        if (e.value is Map)
          e.key as String: ChoiceOverride.fromJson((e.value as Map).cast<String, dynamic>()),
    };

/// Outcome verdicts that are findings: a bug whatever the visual verdict.
const findingVerdicts = {'accepted-invalid', 'rejected-valid', 'error'};

/// What the site did with one fill's expected outcome after its submit.
class RunOutcome {
  const RunOutcome({
    required this.stepIndex,
    required this.selector,
    required this.expected,
    required this.outcome,
    required this.verdict,
    this.value,
    this.rule,
    this.evidence,
    this.reason,
    this.screenshotPath,
    this.viewport,
    this.variant,
    this.submitIndex,
  });

  final int stepIndex;

  /// The step that submitted the field; null when no submit ran.
  final int? submitIndex;
  final String selector;
  final String expected;

  /// `accepted`, `rejected`, `undetermined`, or `error`.
  final String outcome;

  /// `pass`, `accepted-invalid`, `rejected-valid`, `undetermined`, or `error`.
  final String verdict;
  final String? value;
  final String? rule;
  final String? evidence;
  final String? reason;
  final String? screenshotPath;
  final String? viewport;

  /// The variant it came from; null for the control or a test without any.
  final String? variant;

  bool get isFinding => findingVerdicts.contains(verdict);

  factory RunOutcome.fromJson(Map<String, dynamic> json) => RunOutcome(
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        selector: json['selector'] as String? ?? '',
        expected: json['expected'] as String? ?? '',
        outcome: json['outcome'] as String? ?? '',
        verdict: json['verdict'] as String? ?? '',
        submitIndex: (json['submit_index'] as num?)?.toInt(),
        value: json['value'] as String?,
        rule: json['rule'] as String?,
        evidence: json['evidence'] as String?,
        reason: json['reason'] as String?,
        screenshotPath: json['screenshot_path'] as String?,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

/// The result of one `expect` step.
class RunAssertion {
  const RunAssertion({
    required this.stepIndex,
    required this.check,
    required this.verdict,
    required this.message,
    this.viewport,
  });

  final int stepIndex;
  final String check;

  /// `pass` or `assertion-failed`.
  final String verdict;
  final String message;
  final String? viewport;

  bool get passed => verdict == 'pass';

  factory RunAssertion.fromJson(Map<String, dynamic> json) => RunAssertion(
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        check: json['check'] as String? ?? '',
        verdict: json['verdict'] as String? ?? '',
        message: json['message'] as String? ?? '',
        viewport: json['viewport'] as String?,
      );
}

/// The placeholder a security payload carries; the runner swaps it for a
/// token just before filling.
const payloadPlaceholder = '{fzm}';

/// What the placeholder means, for tooltips.
const payloadTokenHelp =
    '$payloadPlaceholder becomes a token naming this test, variant, and field '
    'when the test runs, so a security finding can say which payload landed. '
    "The payload calls a function only Fuzzmark's browser defines: it opens "
    'no dialog and reaches no other host. Edit it and it may no longer be '
    'judged or guarded.';

/// Security finding kinds, worst first.
const securityKinds = ['script-executed', 'markup-injected', 'sql-error'];

/// A security payload that landed, seen by one of the engine's oracles.
///
/// [kind] is `script-executed`, `markup-injected`, or `sql-error`. The
/// payload is named by [token] and, when the run filled it, by [selector],
/// [fillStepIndex], [payloadVariant], [label], and [value]. [stored] says it
/// fired on a later page than its fill, or came from an earlier run.
class RunSecurityFinding {
  const RunSecurityFinding({
    required this.kind,
    required this.stepIndex,
    required this.url,
    required this.evidence,
    this.stored = false,
    this.token,
    this.selector,
    this.fillStepIndex,
    this.payloadVariant,
    this.label,
    this.value,
    this.rule,
    this.viewport,
    this.variant,
  });

  final String kind;
  final int stepIndex;
  final String url;
  final String evidence;
  final bool stored;
  final String? token;
  final String? selector;
  final int? fillStepIndex;
  final String? payloadVariant;
  final String? label;
  final String? value;
  final String? rule;
  final String? viewport;

  /// The variant running when it fired; null for the control.
  final String? variant;

  factory RunSecurityFinding.fromJson(Map<String, dynamic> json) =>
      RunSecurityFinding(
        kind: json['kind'] as String? ?? '',
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        url: json['url'] as String? ?? '',
        evidence: json['evidence'] as String? ?? '',
        stored: json['stored'] == true,
        token: json['token'] as String?,
        selector: json['selector'] as String?,
        fillStepIndex: (json['fill_step_index'] as num?)?.toInt(),
        payloadVariant: json['payload_variant'] as String?,
        label: json['label'] as String?,
        value: json['value'] as String?,
        rule: json['rule'] as String?,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

/// A dialog the page opened by itself; the engine dismissed it.
class RunDialog {
  const RunDialog({
    required this.stepIndex,
    required this.type,
    required this.message,
    this.url,
    this.viewport,
    this.variant,
  });

  final int stepIndex;
  final String type;
  final String message;
  final String? url;
  final String? viewport;
  final String? variant;

  factory RunDialog.fromJson(Map<String, dynamic> json) => RunDialog(
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        type: json['type'] as String? ?? '',
        message: json['message'] as String? ?? '',
        url: json['url'] as String?,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

List<RunSecurityFinding> _securityFindings(Object? raw) =>
    (raw as List? ?? const [])
        .whereType<Map>()
        .map((f) => RunSecurityFinding.fromJson(f.cast<String, dynamic>()))
        .toList(growable: false);

List<RunDialog> _dialogs(Object? raw) => (raw as List? ?? const [])
    .whereType<Map>()
    .map((d) => RunDialog.fromJson(d.cast<String, dynamic>()))
    .toList(growable: false);

List<RunOutcome> _outcomes(Object? raw) => (raw as List? ?? const [])
    .whereType<Map>()
    .map((o) => RunOutcome.fromJson(o.cast<String, dynamic>()))
    .toList(growable: false);

List<RunAssertion> _assertions(Object? raw) => (raw as List? ?? const [])
    .whereType<Map>()
    .map((a) => RunAssertion.fromJson(a.cast<String, dynamic>()))
    .toList(growable: false);

class RunCapture {
  RunCapture({
    required this.name,
    required this.stepIndex,
    required this.screenshotPath,
    required this.viewport,
    this.variant,
    this.url,
  });

  final String name;
  final int stepIndex;
  final String screenshotPath;
  final String? viewport;
  final String? variant;

  /// The page the capture shows; the engine sends it only for a run that
  /// crossed pages or stopped.
  final String? url;

  factory RunCapture.fromJson(Map<String, dynamic> json) => RunCapture(
        name: json['name'] as String,
        stepIndex: (json['step_index'] as num).toInt(),
        screenshotPath: json['screenshot_path'] as String,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
        url: json['url'] as String?,
      );
}

/// Where a run of the flow stopped: a step that could not run, and a picture
/// of the page it stopped on, which is never compared or approved.
class RunStop {
  const RunStop({
    required this.stepIndex,
    required this.reason,
    required this.url,
    this.screenshotPath,
    this.viewport,
    this.variant,
  });

  final int stepIndex;
  final String reason;
  final String url;
  final String? screenshotPath;
  final String? viewport;
  final String? variant;

  factory RunStop.fromJson(Map<String, dynamic> json) => RunStop(
        stepIndex: (json['step_index'] as num).toInt(),
        reason: json['reason'] as String? ?? '',
        url: json['url'] as String? ?? '',
        screenshotPath: json['screenshot_path'] as String?,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

List<RunStop> _stops(Object? raw) => (raw as List? ?? const [])
    .whereType<Map>()
    .map((s) => RunStop.fromJson(s.cast<String, dynamic>()))
    .toList(growable: false);

/// One picture in a page strip: a capture with its verdict (null before the
/// report compares it), or the stop with the page it stopped on.
class PageStripItem {
  const PageStripItem({
    required this.isStop,
    required this.stepIndex,
    required this.url,
    this.name,
    this.verdict,
    this.imagePath,
    this.reason,
  });

  final bool isStop;
  final int stepIndex;
  final String? url;
  final String? name;
  final String? verdict;
  final String? imagePath;
  final String? reason;

  factory PageStripItem.fromJson(Map<String, dynamic> json) {
    final stop = json['kind'] == 'stop';
    return PageStripItem(
      isStop: stop,
      stepIndex: (json['step_index'] as num).toInt(),
      url: json['url'] as String?,
      name: json['name'] as String?,
      verdict: json['verdict'] as String?,
      imagePath: (stop ? json['screenshot_path'] : json['capture_path']) as String?,
      reason: json['reason'] as String?,
    );
  }
}

/// The control's captures in step order at one viewport, for a flow that
/// crossed pages or stopped.
class PageStrip {
  const PageStrip({required this.viewport, required this.items});

  final String? viewport;
  final List<PageStripItem> items;

  factory PageStrip.fromJson(Map<String, dynamic> json) => PageStrip(
        viewport: json['viewport'] as String?,
        items: (json['items'] as List? ?? const [])
            .whereType<Map>()
            .map((i) => PageStripItem.fromJson(i.cast<String, dynamic>()))
            .toList(growable: false),
      );

  /// The strips a run's result shows before its report: the control's
  /// captures without verdicts, as the engine builds them for the report.
  static List<PageStrip> fromRun(List<RunCapture> captures, List<RunStop> stops) {
    String page(String url) => url.split('#').first;
    final mine = captures.where((c) => c.variant == null).toList();
    final ends = stops.where((s) => s.variant == null).toList();
    final viewports = <String?>{...mine.map((c) => c.viewport), ...ends.map((s) => s.viewport)};
    return [
      for (final vp in viewports)
        if (_strip(mine.where((c) => c.viewport == vp).toList(),
                ends.where((s) => s.viewport == vp).firstOrNull, page)
            case final strip?)
          PageStrip(viewport: vp, items: strip),
    ];
  }

  static List<PageStripItem>? _strip(
      List<RunCapture> captures, RunStop? stop, String Function(String) page) {
    final pages = {for (final c in captures) if (c.url != null) page(c.url!)};
    if (pages.length < 2 && stop == null) return null;
    captures.sort((a, b) => a.stepIndex.compareTo(b.stepIndex));
    return [
      for (final c in captures)
        PageStripItem(
          isStop: false,
          stepIndex: c.stepIndex,
          url: c.url,
          name: c.name,
          imagePath: c.screenshotPath,
        ),
      if (stop != null)
        PageStripItem(
          isStop: true,
          stepIndex: stop.stepIndex,
          url: stop.url,
          imagePath: stop.screenshotPath,
          reason: stop.reason,
        ),
    ];
  }
}

class RunConsoleMessage {
  RunConsoleMessage({required this.level, required this.text, this.variant});

  final String level;
  final String text;
  final String? variant;

  factory RunConsoleMessage.fromJson(Map<String, dynamic> json) =>
      RunConsoleMessage(
        level: json['level'] as String,
        text: json['text'] as String,
        variant: json['variant'] as String?,
      );
}

class RunFailedRequest {
  RunFailedRequest({
    required this.url,
    required this.method,
    required this.failure,
    required this.status,
    this.variant,
  });

  final String url;
  final String method;
  final String? failure;
  final int? status;
  final String? variant;

  factory RunFailedRequest.fromJson(Map<String, dynamic> json) =>
      RunFailedRequest(
        url: json['url'] as String,
        method: json['method'] as String,
        failure: json['failure'] as String?,
        status: (json['status'] as num?)?.toInt(),
        variant: json['variant'] as String?,
      );
}

/// A request to a known form vendor that the engine's guard stopped before
/// it left the browser. Not a site error: the guard keeps fuzz values out
/// of the vendor's CRM unless the run allows vendor submits.
class RunBlockedRequest {
  const RunBlockedRequest({
    required this.stepIndex,
    required this.vendor,
    required this.method,
    required this.url,
    this.rule,
    this.viewport,
    this.variant,
  });

  final int stepIndex;
  final String vendor;
  final String method;
  final String url;
  final String? rule;
  final String? viewport;

  /// The variant it came from; null for the control or a test without any.
  final String? variant;

  factory RunBlockedRequest.fromJson(Map<String, dynamic> json) =>
      RunBlockedRequest(
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        vendor: json['vendor'] as String? ?? '',
        method: json['method'] as String? ?? '',
        url: json['url'] as String? ?? '',
        rule: json['rule'] as String?,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

/// A request to a known form vendor that went through because the project
/// names that portal as a sandbox; [pattern] is the `vendor_sandboxes`
/// entry that matched.
class RunSandboxRequest {
  const RunSandboxRequest({
    required this.stepIndex,
    required this.vendor,
    required this.pattern,
    required this.method,
    required this.url,
    this.rule,
    this.viewport,
    this.variant,
  });

  final int stepIndex;
  final String vendor;
  final String pattern;
  final String method;
  final String url;
  final String? rule;
  final String? viewport;

  /// The variant it came from; null for the control or a test without any.
  final String? variant;

  factory RunSandboxRequest.fromJson(Map<String, dynamic> json) =>
      RunSandboxRequest(
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        vendor: json['vendor'] as String? ?? '',
        pattern: json['pattern'] as String? ?? '',
        method: json['method'] as String? ?? '',
        url: json['url'] as String? ?? '',
        rule: json['rule'] as String?,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

/// A spam-protection rejection the runner met after a click (a Drupal
/// Honeypot time limit), and what it did: `retrying` while it waits the
/// stated delay, then `passed_on_retry`, `rejected_again`, or `over_cap`.
class RunSpamCheck {
  const RunSpamCheck({
    required this.stepIndex,
    required this.selector,
    required this.waitSeconds,
    required this.outcome,
    this.source,
    this.viewport,
    this.variant,
  });

  final int stepIndex;
  final String selector;
  final int waitSeconds;
  final String outcome;
  final String? source;
  final String? viewport;

  /// The variant it came from; null for the control or a test without any.
  final String? variant;

  /// True while the wait is under way: a retry, or a limit an earlier
  /// context met being waited out before the click.
  bool get isRetrying => outcome == 'retrying' || outcome == 'waiting_ahead';

  factory RunSpamCheck.fromJson(Map<String, dynamic> json) => RunSpamCheck(
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        selector: json['selector'] as String? ?? '',
        waitSeconds: (json['wait_seconds'] as num?)?.toInt() ?? 0,
        outcome: json['outcome'] as String? ?? '',
        source: json['source'] as String?,
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

List<RunSpamCheck> _spamChecks(Object? raw) => (raw as List? ?? const [])
    .whereType<Map>()
    .map((c) => RunSpamCheck.fromJson(c.cast<String, dynamic>()))
    .toList(growable: false);

/// A run of the flow in one context the engine did not start, because an
/// earlier context spent a rate limit at [stepIndex]: `spam-limit` or
/// `rate-limited`.
class RunSkippedRun {
  const RunSkippedRun({
    required this.stepIndex,
    required this.reason,
    this.viewport,
    this.variant,
  });

  final int stepIndex;
  final String reason;
  final String? viewport;

  /// The variant it came from; null for the control or a test without any.
  final String? variant;

  factory RunSkippedRun.fromJson(Map<String, dynamic> json) => RunSkippedRun(
        stepIndex: ((json['step_index'] ?? json['index'] ?? 0) as num).toInt(),
        reason: json['reason'] as String? ?? '',
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

List<RunSkippedRun> _skippedRuns(Object? raw) => (raw as List? ?? const [])
    .whereType<Map>()
    .map((s) => RunSkippedRun.fromJson(s.cast<String, dynamic>()))
    .toList(growable: false);

List<RunBlockedRequest> _blockedRequests(Object? raw) =>
    (raw as List? ?? const [])
        .whereType<Map>()
        .map((r) => RunBlockedRequest.fromJson(r.cast<String, dynamic>()))
        .toList(growable: false);

List<RunSandboxRequest> _sandboxRequests(Object? raw) =>
    (raw as List? ?? const [])
        .whereType<Map>()
        .map((r) => RunSandboxRequest.fromJson(r.cast<String, dynamic>()))
        .toList(growable: false);

/// The id that names the flow as written: the control of a test with variants.
const controlVariant = 'default';

/// How one variant's run went, as a run result lists it. The control's id is
/// `default` and it has no `fill`. [fill] maps each selector to its
/// override's `value` and `expect`; [interact] each interact step's
/// selector to its override.
class RunVariant {
  const RunVariant({
    required this.id,
    required this.fill,
    this.interact = const {},
    required this.status,
    this.stepIndex,
    this.reason,
    this.consoleErrors = 0,
    this.pageErrors = 0,
    this.failedRequests = 0,
    this.security = const [],
    this.screenshot,
  });

  final String id;
  final Map<String, ({String value, String? expect})> fill;
  final Map<String, ChoiceOverride> interact;

  /// The page a stopped run stopped on.
  final String? screenshot;

  /// The selectors this run filled with a security payload.
  final List<String> security;

  /// `ran`, `stopped`, or `skipped`.
  final String status;
  final int? stepIndex;
  final String? reason;
  final int consoleErrors;
  final int pageErrors;
  final int failedRequests;

  bool get isControl => id == controlVariant;

  int get errorCount => consoleErrors + pageErrors + failedRequests;

  factory RunVariant.fromJson(Map<String, dynamic> json) => RunVariant(
        id: json['id'] as String? ?? controlVariant,
        fill: {
          for (final e in (json['fill'] as Map? ?? const {}).entries)
            if (e.value is Map)
              e.key as String: (
                value: (e.value as Map)['value'] as String? ?? '',
                expect: (e.value as Map)['expect'] as String?,
              ),
        },
        interact: _interact(json['interact']),
        status: json['status'] as String? ?? 'ran',
        stepIndex: (json['step_index'] as num?)?.toInt(),
        reason: json['reason'] as String?,
        consoleErrors: (json['console_errors'] as num?)?.toInt() ?? 0,
        pageErrors: (json['page_errors'] as num?)?.toInt() ?? 0,
        failedRequests: (json['failed_requests'] as num?)?.toInt() ?? 0,
        security: (json['security'] as List? ?? const [])
            .whereType<String>()
            .toList(growable: false),
        screenshot: json['screenshot'] as String?,
      );
}

List<RunVariant> _runVariants(Object? raw) => (raw as List? ?? const [])
    .whereType<Map>()
    .map((v) => RunVariant.fromJson(v.cast<String, dynamic>()))
    .toList(growable: false);

/// What one grid row did at one viewport (or, as [VariantGridRow.worst], at
/// its worst over all of them).
class VariantCell {
  const VariantCell({
    this.viewport,
    this.verdict,
    this.outcome,
    this.outcomeField,
    this.rule,
    this.reason,
    this.visual,
    this.skipped,
    this.security,
  });

  final String? viewport;

  /// The worst security finding's kind; null without one.
  final String? security;

  /// The outcome verdict: `pass`, a finding, or `undetermined`; null when
  /// nothing was judged.
  final String? verdict;
  final String? outcome;
  final String? outcomeField;
  final String? rule;
  final String? reason;

  /// The worst capture verdict; null without captures.
  final String? visual;

  /// Why the viewport was not run.
  final String? skipped;

  factory VariantCell.fromJson(Map<String, dynamic> json) => VariantCell(
        viewport: json['viewport'] as String?,
        verdict: json['verdict'] as String?,
        outcome: json['outcome'] as String?,
        outcomeField: json['outcome_field'] as String?,
        rule: json['rule'] as String?,
        reason: json['reason'] as String?,
        visual: json['visual'] as String?,
        skipped: json['skipped'] as String?,
        security: json['security'] as String?,
      );
}

/// One row of a report's variant grid: the control first, then variants
/// grouped by the field that carries the expectation.
class VariantGridRow {
  const VariantGridRow({
    required this.id,
    required this.control,
    required this.worst,
    required this.status,
    this.field,
    this.value,
    this.expected,
    this.viewports = const [],
    this.statusStep,
    this.statusReason,
    this.consoleErrors = 0,
    this.pageErrors = 0,
    this.failedRequests = 0,
    this.security,
    this.change,
    this.interact = const {},
    this.stopScreenshot,
  });

  final String id;
  final bool control;

  /// The page a stopped row stopped on.
  final String? stopScreenshot;

  /// What the row's interact override did to a checkbox or radio, or
  /// `(empty option)`; null for a fill override or a select's other values.
  final String? change;

  /// The row's interact overrides by the flow step's selector.
  final Map<String, ChoiceOverride> interact;

  /// The row's security verdict: the worst finding's kind, or `clean` when
  /// it filled a security payload and no oracle fired, which is not proof
  /// the field is safe. Null for a row without either.
  final String? security;
  final String? field;
  final String? value;
  final String? expected;
  final VariantCell worst;
  final List<VariantCell> viewports;
  final String status;
  final int? statusStep;
  final String? statusReason;
  final int consoleErrors;
  final int pageErrors;
  final int failedRequests;

  int get errorCount => consoleErrors + pageErrors + failedRequests;

  factory VariantGridRow.fromJson(Map<String, dynamic> json) => VariantGridRow(
        id: json['id'] as String? ?? controlVariant,
        control: json['control'] == true,
        field: json['field'] as String?,
        value: json['value'] as String?,
        expected: json['expected'] as String?,
        worst: VariantCell.fromJson(json),
        viewports: (json['viewports'] as List? ?? const [])
            .whereType<Map>()
            .map((c) => VariantCell.fromJson(c.cast<String, dynamic>()))
            .toList(growable: false),
        status: json['status'] as String? ?? 'ran',
        statusStep: (json['status_step'] as num?)?.toInt(),
        statusReason: json['status_reason'] as String?,
        consoleErrors: (json['console_errors'] as num?)?.toInt() ?? 0,
        pageErrors: (json['page_errors'] as num?)?.toInt() ?? 0,
        failedRequests: (json['failed_requests'] as num?)?.toInt() ?? 0,
        security: json['security'] as String?,
        change: json['change'] as String?,
        interact: _interact(json['interact']),
        stopScreenshot: json['stop_screenshot'] as String?,
      );
}

class RunResult {
  RunResult({
    required this.testName,
    required this.captures,
    required this.consoleErrors,
    required this.pageErrors,
    required this.failedRequests,
    required this.runDir,
    required this.resultPath,
    required this.raw,
    this.outcomes = const [],
    this.assertions = const [],
    this.blockedRequests = const [],
    this.sandboxRequests = const [],
    this.spamChecks = const [],
    this.skippedRuns = const [],
    this.novalidate = false,
    this.variants = const [],
    this.securityFindings = const [],
    this.dialogs = const [],
    this.stops = const [],
  });

  final String testName;

  /// Where a run of the flow stopped, the control's included.
  final List<RunStop> stops;

  /// Whether the flow as written could not finish, which fails the run.
  bool get controlStopped => stops.any((s) => s.variant == null);

  /// One row per variant, the control first; empty for a test without any.
  final List<RunVariant> variants;
  final List<RunSecurityFinding> securityFindings;
  final List<RunDialog> dialogs;
  final List<RunCapture> captures;
  final List<RunConsoleMessage> consoleErrors;
  final List<String> pageErrors;
  final List<RunFailedRequest> failedRequests;
  final List<RunBlockedRequest> blockedRequests;
  final List<RunSandboxRequest> sandboxRequests;
  final List<RunSpamCheck> spamChecks;
  final List<RunSkippedRun> skippedRuns;
  final List<RunOutcome> outcomes;
  final List<RunAssertion> assertions;
  final bool novalidate;
  final String runDir;
  final String resultPath;
  final Map<String, dynamic> raw;

  bool get hasErrors =>
      consoleErrors.isNotEmpty ||
      pageErrors.isNotEmpty ||
      failedRequests.isNotEmpty;

  factory RunResult.fromJson(Map<String, dynamic> json) {
    final result = json['result'] as Map<String, dynamic>;
    return RunResult(
      testName: result['test_name'] as String,
      captures: (result['captures'] as List? ?? [])
          .map((c) => RunCapture.fromJson(c as Map<String, dynamic>))
          .toList(),
      consoleErrors: (result['console_errors'] as List? ?? [])
          .map((c) => RunConsoleMessage.fromJson(c as Map<String, dynamic>))
          .toList(),
      pageErrors: (result['page_errors'] as List? ?? [])
          .whereType<String>()
          .toList(),
      failedRequests: (result['failed_requests'] as List? ?? [])
          .map((r) => RunFailedRequest.fromJson(r as Map<String, dynamic>))
          .toList(),
      outcomes: _outcomes(result['outcomes']),
      assertions: _assertions(result['assertions']),
      blockedRequests: _blockedRequests(result['blocked_requests']),
      sandboxRequests: _sandboxRequests(result['sandbox_requests']),
      spamChecks: _spamChecks(result['spam_checks']),
      skippedRuns: _skippedRuns(result['skipped_runs']),
      novalidate: result['novalidate'] == true,
      variants: _runVariants(result['variants']),
      securityFindings: _securityFindings(result['security_findings']),
      dialogs: _dialogs(result['dialogs']),
      stops: _stops(result['stops']),
      runDir: json['run_dir'] as String,
      resultPath: json['result_path'] as String,
      raw: result,
    );
  }
}

class ReportEntry {
  ReportEntry({
    required this.name,
    required this.stepIndex,
    required this.capturePath,
    required this.verdict,
    required this.baselinePath,
    required this.diffPath,
    required this.score,
    required this.threshold,
    required this.viewport,
    this.variant,
  });

  final String name;
  final int stepIndex;
  final String capturePath;
  final String? variant;
  final String verdict;
  final String? baselinePath;
  final String? diffPath;
  final double? score;
  final double? threshold;
  final String? viewport;

  factory ReportEntry.fromJson(Map<String, dynamic> json) => ReportEntry(
        name: json['name'] as String,
        stepIndex: (json['step_index'] as num).toInt(),
        capturePath: json['capture_path'] as String,
        verdict: json['verdict'] as String,
        baselinePath: json['baseline_path'] as String?,
        diffPath: json['diff_path'] as String?,
        score: (json['score'] as num?)?.toDouble(),
        threshold: (json['threshold'] as num?)?.toDouble(),
        viewport: json['viewport'] as String?,
        variant: json['variant'] as String?,
      );
}

class RunReport {
  RunReport({
    required this.testName,
    required this.entries,
    required this.verdictCounts,
    required this.consoleErrors,
    required this.pageErrors,
    required this.failedRequests,
    required this.reportDir,
    required this.indexPath,
    required this.baselinesDir,
    this.outcomes = const [],
    this.assertions = const [],
    this.novalidate = false,
    this.environment,
    this.blockedRequests = const [],
    this.sandboxRequests = const [],
    this.spamChecks = const [],
    this.skippedRuns = const [],
    this.variants = const [],
    this.variantCounts = const {},
    this.securityFindings = const [],
    this.dialogs = const [],
    this.stops = const [],
    this.strips = const [],
  });

  final List<RunSecurityFinding> securityFindings;

  /// Where a run of the flow stopped, each with the page it stopped on.
  final List<RunStop> stops;

  /// The control's captures in step order, for a flow that crossed pages or
  /// stopped; empty for any other.
  final List<PageStrip> strips;

  /// Dialogs the page opened by itself; never findings.
  final List<RunDialog> dialogs;

  final String testName;

  /// The variant grid; empty for a test without variants.
  final List<VariantGridRow> variants;

  /// Grid rows by security finding kind, outcome verdict, `clean`, or why a
  /// row has none (`stopped`, `skipped`, `not-judged`).
  final Map<String, int> variantCounts;
  final List<ReportEntry> entries;
  final Map<String, int> verdictCounts;
  final List<RunConsoleMessage> consoleErrors;
  final List<String> pageErrors;
  final List<RunFailedRequest> failedRequests;
  final List<RunBlockedRequest> blockedRequests;
  final List<RunSandboxRequest> sandboxRequests;
  final List<RunSpamCheck> spamChecks;
  final List<RunSkippedRun> skippedRuns;
  final List<RunOutcome> outcomes;
  final List<RunAssertion> assertions;
  final bool novalidate;
  final ResolvedEnvironment? environment;

  List<RunOutcome> get findings =>
      outcomes.where((o) => o.isFinding).toList(growable: false);

  List<RunAssertion> get failedAssertions =>
      assertions.where((a) => !a.passed).toList(growable: false);
  final String reportDir;
  final String indexPath;
  final String? baselinesDir;

  bool get hasErrors =>
      consoleErrors.isNotEmpty ||
      pageErrors.isNotEmpty ||
      failedRequests.isNotEmpty;

  factory RunReport.fromJson(Map<String, dynamic> json) {
    final report = json['report'] as Map<String, dynamic>;
    return RunReport(
      testName: report['test_name'] as String? ?? '',
      entries: (report['entries'] as List? ?? [])
          .map((e) => ReportEntry.fromJson(e as Map<String, dynamic>))
          .toList(),
      verdictCounts: (report['verdict_counts'] as Map? ?? {})
          .map((k, v) => MapEntry(k as String, (v as num).toInt())),
      consoleErrors: (report['console_errors'] as List? ?? [])
          .map((c) => RunConsoleMessage.fromJson(c as Map<String, dynamic>))
          .toList(),
      pageErrors: (report['page_errors'] as List? ?? [])
          .whereType<String>()
          .toList(),
      failedRequests: (report['failed_requests'] as List? ?? [])
          .map((r) => RunFailedRequest.fromJson(r as Map<String, dynamic>))
          .toList(),
      outcomes: _outcomes(report['outcomes']),
      assertions: _assertions(report['assertions']),
      blockedRequests: _blockedRequests(report['blocked_requests']),
      sandboxRequests: _sandboxRequests(report['sandbox_requests']),
      spamChecks: _spamChecks(report['spam_checks']),
      skippedRuns: _skippedRuns(report['skipped_runs']),
      variants: (report['variants'] as List? ?? const [])
          .whereType<Map>()
          .map((r) => VariantGridRow.fromJson(r.cast<String, dynamic>()))
          .toList(growable: false),
      securityFindings: _securityFindings(report['security_findings']),
      dialogs: _dialogs(report['dialogs']),
      stops: _stops(report['stops']),
      strips: (report['strips'] as List? ?? const [])
          .whereType<Map>()
          .map((s) => PageStrip.fromJson(s.cast<String, dynamic>()))
          .toList(growable: false),
      variantCounts: (report['variant_counts'] as Map? ?? const {})
          .map((k, v) => MapEntry(k as String, (v as num).toInt())),
      novalidate: report['novalidate'] == true,
      environment: report['environment'] is Map
          ? ResolvedEnvironment.fromJson(
              (report['environment'] as Map).cast<String, dynamic>())
          : null,
      reportDir: json['report_dir'] as String,
      indexPath: json['index_path'] as String? ?? '',
      baselinesDir: json['baselines_dir'] as String?,
    );
  }
}

class ApprovalItem {
  ApprovalItem({
    required this.captureName,
    required this.sourcePath,
    required this.targetPath,
    required this.action,
    this.variant,
  });

  final String captureName;
  final String sourcePath;
  final String targetPath;
  final String action;
  final String? variant;

  factory ApprovalItem.fromJson(Map<String, dynamic> json) => ApprovalItem(
        captureName: json['capture_name'] as String,
        sourcePath: json['source_path'] as String,
        targetPath: json['target_path'] as String,
        action: json['action'] as String,
        variant: json['variant'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'capture_name': captureName,
        'target_path': targetPath,
        'variant': ?variant,
      };
}

class ApprovalSkipped {
  ApprovalSkipped({required this.captureName, required this.reason});

  final String captureName;
  final String reason;

  factory ApprovalSkipped.fromJson(Map<String, dynamic> json) =>
      ApprovalSkipped(
        captureName: json['capture_name'] as String,
        reason: json['reason'] as String,
      );
}

class ApprovalResult {
  ApprovalResult({
    required this.testName,
    required this.baselinesDir,
    required this.dryRun,
    required this.written,
    required this.skipped,
    this.baselinesDirSet,
  });

  final String testName;
  final String baselinesDir;
  final bool dryRun;
  final List<ApprovalItem> written;
  final List<ApprovalSkipped> skipped;

  /// The folder the approval gave a project that named none, as written in
  /// the project file; null when the project already had one.
  final String? baselinesDirSet;

  factory ApprovalResult.fromJson(Map<String, dynamic> json) => ApprovalResult(
        testName: json['test_name'] as String? ?? '',
        baselinesDir: json['baselines_dir'] as String? ?? '',
        dryRun: json['dry_run'] == true,
        written: (json['written'] as List? ?? [])
            .map((a) => ApprovalItem.fromJson(a as Map<String, dynamic>))
            .toList(),
        skipped: (json['skipped'] as List? ?? [])
            .map((s) => ApprovalSkipped.fromJson(s as Map<String, dynamic>))
            .toList(),
        baselinesDirSet: json['baselines_dir_set'] as String?,
      );
}

class JobHandle {
  const JobHandle({required this.jobId, required this.kind});

  final String jobId;
  final String kind;

  factory JobHandle.fromJson(Map<String, dynamic> json) => JobHandle(
        jobId: json['job_id'] as String,
        kind: json['kind'] as String,
      );

  @override
  String toString() => 'JobHandle($kind:$jobId)';
}

class JobSnapshot {
  const JobSnapshot({
    required this.jobId,
    required this.kind,
    required this.state,
    required this.startedAt,
    required this.result,
    required this.error,
    this.origin = 'app',
    this.project,
    this.label,
    this.test,
  });

  final String jobId;
  final String kind;
  final String state;
  final double startedAt;
  final Map<String, dynamic>? result;
  final String? error;

  /// Which client started the job: `app` or `agent` (Claude).
  final String origin;

  /// Absolute path of the job's project file.
  final String? project;

  /// Short description: the test name for runs, the URL for scans.
  final String? label;

  /// Project-relative test path, for run jobs.
  final String? test;

  bool get isAgent => origin == 'agent';

  bool get isTerminal =>
      state == 'finished' || state == 'cancelled' || state == 'error';

  factory JobSnapshot.fromJson(Map<String, dynamic> json) => JobSnapshot(
        jobId: json['job_id'] as String,
        kind: json['kind'] as String,
        state: json['state'] as String,
        startedAt: (json['started_at'] as num?)?.toDouble() ?? 0.0,
        result: json['result'] as Map<String, dynamic>?,
        error: json['error'] as String?,
        origin: json['origin'] as String? ?? 'app',
        project: json['project'] as String?,
        label: json['label'] as String?,
        test: json['test'] as String?,
      );
}

sealed class RunEvent {
  const RunEvent();
}

class RunJobStarted extends RunEvent {
  const RunJobStarted();
}

class RunStarted extends RunEvent {
  const RunStarted({
    required this.testName,
    required this.totalSteps,
    required this.viewports,
    this.variants = const [],
  });

  final String testName;
  final int totalSteps;
  final List<String> viewports;

  /// The control (`default`) and each variant's id, in run order; empty for
  /// a test without variants.
  final List<String> variants;
}

class RunVariantStarted extends RunEvent {
  const RunVariantStarted(this.variant);

  final String variant;
}

/// A variant finished: `ran`, or `stopped` at [stepIndex] for [reason]; or,
/// when [skipped], it never started because a rate limit was spent.
class RunVariantFinished extends RunEvent {
  const RunVariantFinished({
    required this.variant,
    required this.status,
    this.stepIndex,
    this.reason,
  });

  final String variant;
  final String status;
  final int? stepIndex;
  final String? reason;
}

class RunStepStarted extends RunEvent {
  const RunStepStarted({
    required this.index,
    required this.kind,
    required this.viewport,
  });

  final int index;
  final String kind;
  final String? viewport;
}

class RunStepFinished extends RunEvent {
  const RunStepFinished({
    required this.index,
    required this.kind,
    required this.viewport,
  });

  final int index;
  final String kind;
  final String? viewport;
}

class RunCaptureEvent extends RunEvent {
  const RunCaptureEvent(this.capture);

  final RunCapture capture;
}

class RunConsoleErrorEvent extends RunEvent {
  const RunConsoleErrorEvent(
      {required this.message, required this.viewport, this.variant});

  final RunConsoleMessage message;
  final String? viewport;
  final String? variant;
}

class RunPageErrorEvent extends RunEvent {
  const RunPageErrorEvent(
      {required this.message, required this.viewport, this.variant});

  final String message;
  final String? viewport;
  final String? variant;
}

class RunFailedRequestEvent extends RunEvent {
  const RunFailedRequestEvent(
      {required this.request, required this.viewport, this.variant});

  final RunFailedRequest request;
  final String? viewport;
  final String? variant;
}

class RunBlockedRequestEvent extends RunEvent {
  const RunBlockedRequestEvent(this.request);

  final RunBlockedRequest request;
}

class RunSandboxRequestEvent extends RunEvent {
  const RunSandboxRequestEvent(this.request);

  final RunSandboxRequest request;
}

class RunSpamCheckEvent extends RunEvent {
  const RunSpamCheckEvent(this.check);

  final RunSpamCheck check;
}

class RunOutcomeEvent extends RunEvent {
  const RunOutcomeEvent(this.outcome);

  final RunOutcome outcome;
}

class RunSecurityFindingEvent extends RunEvent {
  const RunSecurityFindingEvent(this.finding);

  final RunSecurityFinding finding;
}

class RunDialogEvent extends RunEvent {
  const RunDialogEvent(this.dialog);

  final RunDialog dialog;
}

class RunAssertionEvent extends RunEvent {
  const RunAssertionEvent(this.assertion);

  final RunAssertion assertion;
}

class RunFinished extends RunEvent {
  const RunFinished(this.result);

  final RunResult result;
}

class RunCancelled extends RunEvent {
  const RunCancelled();
}

class RunErrored extends RunEvent {
  const RunErrored(this.message);

  final String message;
}

class RunUnknownEvent extends RunEvent {
  const RunUnknownEvent(this.kind, this.raw);

  final String kind;
  final Map<String, dynamic> raw;
}

sealed class ScanEvent {
  const ScanEvent();
}

class ScanJobStarted extends ScanEvent {
  const ScanJobStarted();
}

class ScanStarted extends ScanEvent {
  const ScanStarted({
    required this.baseUrl,
    required this.maxDepth,
    required this.maxPages,
  });

  final String baseUrl;
  final int maxDepth;
  final int maxPages;
}

class ScanPageFound extends ScanEvent {
  const ScanPageFound({
    required this.url,
    required this.depth,
    required this.title,
    required this.error,
    required this.ctaCount,
    this.access,
  });

  final String url;
  final int depth;
  final String? title;
  final String? error;
  final int ctaCount;
  final String? access;
}

class ScanPageSkipped extends ScanEvent {
  const ScanPageSkipped({required this.url, required this.reason});

  final String url;
  final String reason;
}

class ScanFinished extends ScanEvent {
  const ScanFinished(this.result);

  final ScanResult result;
}

class ScanCancelled extends ScanEvent {
  const ScanCancelled();
}

class ScanErrored extends ScanEvent {
  const ScanErrored(this.message);

  final String message;
}

class ScanUnknownEvent extends ScanEvent {
  const ScanUnknownEvent(this.kind, this.raw);

  final String kind;
  final Map<String, dynamic> raw;
}

sealed class LoginEvent {
  const LoginEvent();
}

/// The browser window is open and waiting for the user.
class LoginWindowOpened extends LoginEvent {
  const LoginWindowOpened();
}

class LoginSaved extends LoginEvent {
  const LoginSaved(this.project);

  final FuzzmarkProject project;
}

class LoginFailed extends LoginEvent {
  const LoginFailed(this.message);

  final String message;
}

class LoginProgress extends LoginEvent {
  const LoginProgress(this.kind);

  final String kind;
}

/// What a recording job says while the user browses in its window.
sealed class RecordEvent {
  const RecordEvent();
}

/// The window is opening and replaying [replaying] steps of the journey so far.
class RecordOpening extends RecordEvent {
  const RecordOpening({required this.url, required this.replaying});

  final String url;
  final int replaying;
}

/// Recording has begun on [url]. [failedAt] is the journey step the replay
/// stopped at in the window, if it did not get through.
class RecordStarted extends RecordEvent {
  const RecordStarted({required this.url, this.failedAt});

  final String url;
  final int? failedAt;
}

/// A step the user's browsing wrote. [replaces] is the [index] of an
/// earlier recorded step it takes the place of: the same field filled again.
class RecordedStep extends RecordEvent {
  const RecordedStep({
    required this.index,
    required this.step,
    this.target,
    this.list,
    this.itemSelector,
    this.replaces,
  });

  final int index;
  final Map<String, dynamic> step;
  final String? target;
  final ListPosition? list;
  final String? itemSelector;
  final int? replaces;
}

/// Something the user did that records nothing, and why.
class RecordNote extends RecordEvent {
  const RecordNote({required this.reason, required this.message});

  final String reason;
  final String message;
}

/// The window's page is now [url].
class RecordPageChanged extends RecordEvent {
  const RecordPageChanged(this.url);

  final String url;
}

/// The recording ended with its steps: [stopped] is `done`, `closed` (the
/// window), or `timeout`.
class RecordFinished extends RecordEvent {
  const RecordFinished({required this.stopped});

  final String stopped;
}

class RecordCancelled extends RecordEvent {
  const RecordCancelled();
}

class RecordFailed extends RecordEvent {
  const RecordFailed(this.message);

  final String message;
}

class RecordProgress extends RecordEvent {
  const RecordProgress(this.kind);

  final String kind;
}

class FuzzmarkApi {
  FuzzmarkApi({Uri? baseUri, this.token, http.Client? client})
      : baseUri = baseUri ?? Uri.parse('http://127.0.0.1:8765'),
        _client = client ?? http.Client();

  final Uri baseUri;

  /// Bearer token sent on every request; the engine rejects routes other
  /// than `/api/health` without it.
  final String? token;
  final http.Client _client;

  Map<String, String> get _authHeaders =>
      token == null ? const {} : {'Authorization': 'Bearer $token'};

  void close() => _client.close();

  Future<Map<String, dynamic>> health() async {
    final res = await _get('/api/health');
    return res;
  }

  Future<FuzzmarkProject> loadProject(String path) async {
    final res = await _post('/api/projects/load', {'path': path});
    return FuzzmarkProject.fromJson(res);
  }

  Future<JobHandle> startScan({
    required String projectPath,
    CrawlBoundsRequest bounds = const CrawlBoundsRequest(),
  }) async {
    final res = await _post('/api/jobs/scan', {
      'path': projectPath,
      ...bounds.toJson(),
    });
    return JobHandle.fromJson(res);
  }

  Stream<ScanEvent> streamScanEvents(JobHandle handle) async* {
    await for (final raw in _streamJobEvents(handle.jobId)) {
      yield _parseScanEvent(raw);
    }
  }

  Future<ScanResult> fetchScanResult(JobHandle handle) async {
    final snapshot = await fetchJob(handle.jobId);
    return _scanResultFromSnapshot(snapshot);
  }

  /// Open a browser window on [loginUrl] for the user to log in. The job waits
  /// for [finishLogin], checks the login, and saves it to the project.
  Future<JobHandle> startLogin({
    required String projectPath,
    required String loginUrl,
  }) =>
      _startJob('login', {'path': projectPath, 'login_url': loginUrl});

  Stream<LoginEvent> streamLoginEvents(JobHandle handle) async* {
    await for (final raw in _streamJobEvents(handle.jobId)) {
      yield _parseLoginEvent(raw);
    }
  }

  /// Tell a login job that the user has logged in.
  Future<void> finishLogin(String jobId) async {
    await _post('/api/jobs/$jobId/done', const {});
  }

  /// Open a browser window that replays [steps], the journey so far, then
  /// records what the user does there as more steps. The job streams each
  /// step as it is recorded and ends on [finishRecording] or when the user
  /// closes the window; cancelling it discards the steps.
  Future<JobHandle> startRecording({
    required String projectPath,
    required List<Map<String, dynamic>> steps,
  }) =>
      _startJob('record', {'path': projectPath, 'steps': steps});

  Stream<RecordEvent> streamRecordEvents(JobHandle handle) async* {
    await for (final raw in _streamJobEvents(handle.jobId)) {
      yield _parseRecordEvent(raw);
    }
  }

  /// Tell a recording job that the user is done: it closes the window.
  Future<void> finishRecording(String jobId) async {
    await _post('/api/jobs/$jobId/done', const {});
  }

  /// Forget the project's saved login.
  Future<FuzzmarkProject> clearLogin(String projectPath) async {
    final res = await _post('/api/projects/login/clear', {'path': projectPath});
    return FuzzmarkProject.fromJson(res);
  }

  Future<JobHandle> startRun({
    required String projectPath,
    required String testRelativePath,
    bool headed = false,
    int? slowMoMs,
  }) async {
    final res = await _post('/api/jobs/run', {
      'path': projectPath,
      'test': testRelativePath,
      if (headed) 'headed': true,
      'slow_mo_ms': ?slowMoMs,
    });
    return JobHandle.fromJson(res);
  }

  Stream<RunEvent> streamRunEvents(JobHandle handle) async* {
    await for (final raw in _streamJobEvents(handle.jobId)) {
      yield _parseRunEvent(raw);
    }
  }

  Future<RunResult> fetchRunResult(JobHandle handle) async {
    final snapshot = await fetchJob(handle.jobId);
    return _runResultFromSnapshot(snapshot);
  }

  Future<JobSnapshot> fetchJob(String jobId) async {
    final res = await _get('/api/jobs/$jobId');
    return JobSnapshot.fromJson(res);
  }

  /// Jobs newest first, without result payloads. Filters match the engine's
  /// `GET /api/jobs` query: project file path, origin (`app` | `agent`), and
  /// unfinished jobs only.
  Future<List<JobSnapshot>> listJobs({
    String? project,
    String? origin,
    bool activeOnly = false,
  }) async {
    final res = await _get('/api/jobs', {
      'project': ?project,
      'origin': ?origin,
      if (activeOnly) 'active': 'true',
    });
    return (res['jobs'] as List? ?? const [])
        .map((j) => JobSnapshot.fromJson(j as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Tell the engine what the results screen is showing, so the agent can read
  /// it with `get_review_state`. Pass `open: false` when the screen closes.
  Future<void> pushReviewState({
    required String projectPath,
    required bool open,
    String? testPath,
    String? testName,
    List<String> selected = const [],
    List<String> verdictFilter = const [],
    List<String> selectedVariants = const [],
  }) async {
    await _post('/api/review/state', {
      'path': projectPath,
      'open': open,
      'screen': 'report',
      'test': ?testPath,
      'test_name': ?testName,
      'selected': selected,
      'verdict_filter': verdictFilter,
      if (selectedVariants.isNotEmpty) 'selected_variants': selectedVariants,
    });
  }

  Future<void> cancelJob(String jobId) async {
    await _post('/api/jobs/$jobId/cancel', const {});
  }

  /// Start a background job, drain its SSE stream, and return the worker's
  /// terminal `result` dict. Throws on `cancelled` / `error` terminal events.
  /// Used for the cheap one-shot endpoints whose call sites don't need
  /// progress events.
  Future<Map<String, dynamic>> runJobToCompletion(
    String kind,
    Map<String, dynamic> body,
  ) async {
    final handle = await _startJob(kind, body);
    await for (final raw in _streamJobEvents(handle.jobId)) {
      final eventKind = raw['event'] as String?;
      if (eventKind == 'finished') {
        return (raw['result'] as Map<String, dynamic>?) ?? <String, dynamic>{};
      }
      if (eventKind == 'cancelled') {
        throw EngineApiException(0, '$kind job cancelled');
      }
      if (eventKind == 'error') {
        throw EngineApiException(
          500,
          (raw['message'] as String?) ?? '$kind failed',
        );
      }
    }
    throw EngineApiException(
      0,
      '$kind job stream ended without a terminal event',
    );
  }

  Future<FuzzmarkProject> saveScan({
    required String projectPath,
    required Map<String, dynamic> siteMap,
    String? filename,
  }) async {
    final res = await _post('/api/projects/scan/save', {
      'path': projectPath,
      'site_map': siteMap,
      'filename': ?filename,
    });
    return FuzzmarkProject.fromJson(res);
  }

  Future<List<ScannedPage>> listScannedPages(String projectPath) async =>
      (await savedScan(projectPath)).pages;

  /// The project's saved scan: its pages without the removed ones, whether
  /// it ran logged in, and whether it finished.
  Future<SavedScan> savedScan(String projectPath) async {
    final res = await _post('/api/projects/pages', {'path': projectPath});
    return SavedScan.fromJson(res);
  }

  /// Takes [urls] out of the tree; later scans skip them.
  Future<FuzzmarkProject> removePages(String projectPath, List<String> urls) async {
    final res = await _post('/api/projects/pages/remove', {'path': projectPath, 'urls': urls});
    return FuzzmarkProject.fromJson(res);
  }

  /// Adds the page at [url] to the project and, unless the saved scan
  /// already has it, starts a scan of that page alone. A refused address
  /// throws an [EngineApiException] whose message says why.
  Future<AddPageResult> addPage(String projectPath, String url) async {
    final res = await _post('/api/projects/pages/add', {'path': projectPath, 'url': url});
    return AddPageResult.fromJson(res);
  }

  /// Puts removed [urls] back.
  Future<FuzzmarkProject> restorePages(String projectPath, List<String> urls) async {
    final res = await _post('/api/projects/pages/restore', {'path': projectPath, 'urls': urls});
    return FuzzmarkProject.fromJson(res);
  }

  Future<List<ExtractedField>> extractFields({
    required String projectPath,
    required String url,
  }) async {
    final res = await runJobToCompletion('extract', {
      'path': projectPath,
      'url': url,
    });
    return (res['fields'] as List? ?? [])
        .map((f) => ExtractedField.fromJson(f as Map<String, dynamic>))
        .toList();
  }

  Future<List<ExtractedCta>> extractCtas({
    required String projectPath,
    required String url,
  }) async {
    final res = await runJobToCompletion('ctas', {
      'path': projectPath,
      'url': url,
    });
    return (res['ctas'] as List? ?? [])
        .map((c) => ExtractedCta.fromJson(c as Map<String, dynamic>))
        .toList();
  }

  Future<Map<String, List<FieldSuggestion>>> suggestFields({
    required String projectPath,
    required List<ExtractedField> fields,
  }) async {
    final res = await runJobToCompletion('suggest', {
      'path': projectPath,
      'fields': fields.map((f) => f.toJson()).toList(),
    });
    final raw = res['suggestions'] as Map<String, dynamic>? ?? {};
    return raw.map((selector, items) => MapEntry(
          selector,
          (items as List)
              .map((s) => FieldSuggestion.fromJson(s as Map<String, dynamic>))
              .toList(),
        ));
  }

  /// The saved test at [test], a project-relative path, to be changed.
  Future<SavedTestFile> loadTest({required String projectPath, required String test}) async =>
      SavedTestFile.fromJson(
          await _post('/api/projects/tests/load', {'path': projectPath, 'test': test}));

  /// Saves [test]. With [force] it replaces the file it names, and with
  /// [version] only while that file is as it was then: a 412 says it isn't.
  Future<SavedTest> saveTest({
    required String projectPath,
    required Map<String, dynamic> test,
    String? filename,
    bool force = false,
    String? version,
  }) async {
    final res = await _post('/api/projects/tests/save', {
      'path': projectPath,
      'test': test,
      'filename': ?filename,
      if (force) 'force': true,
      'version': ?version,
    });
    return SavedTest(
      project: FuzzmarkProject.fromJson(res),
      testPath: res['test'] as String,
    );
  }

  Future<RunReport> reportTest({
    required String projectPath,
    required Map<String, dynamic> result,
    double? threshold,
  }) async {
    final res = await _post('/api/projects/tests/report', {
      'path': projectPath,
      'result': result,
      'threshold': ?threshold,
    });
    return RunReport.fromJson(res);
  }

  Future<ApprovalResult> approveBaselines({
    required String projectPath,
    required Map<String, dynamic> result,
    List<String>? captureNames,
    List<String>? variants,
    bool dryRun = false,
  }) async {
    final res = await _post('/api/projects/baselines/approve', {
      'path': projectPath,
      'result': result,
      'captures': ?captureNames,
      'variants': ?variants,
      if (dryRun) 'dry_run': true,
    });
    return ApprovalResult.fromJson(res);
  }

  /// Takes back [approvals], as [approveBaselines] answered them: each
  /// baseline goes back to the one it had before. Answers the target paths
  /// put back; one changed since by something else is left alone.
  Future<Set<String>> undoApprovals({
    required String projectPath,
    required String testName,
    required List<ApprovalItem> approvals,
  }) async {
    final res = await _post('/api/projects/baselines/undo', {
      'path': projectPath,
      'test_name': testName,
      'approvals': [for (final a in approvals) a.toJson()],
    });
    return {
      for (final u in (res['undone'] as List).cast<Map<String, dynamic>>()) u['target_path'] as String,
    };
  }

  /// A starter test for a form on the page at [url], or on the page the
  /// walk [walkId] is on. With [pickForm], [form] chooses the form (null
  /// for the fields in no form); without it, a page with several forms
  /// answers with them to choose from.
  Future<StarterAnswer> starterTest({
    required String projectPath,
    String? url,
    String? walkId,
    bool pickForm = false,
    String? form,
  }) async {
    final res = await _post('/api/starter-test', {
      'path': projectPath,
      'url': ?url,
      'walk_id': ?walkId,
      if (pickForm) 'form': form,
    });
    return StarterAnswer.fromJson(res);
  }

  /// Up to 5 things to do next in the project, read from its files.
  Future<NextUp> nextUp(String projectPath) async =>
      NextUp.fromJson(await _get('/api/projects/next', {'path': projectPath, 'limit': '200'}));

  /// The saved result of [test]'s latest run, to open its report.
  Future<RunResult> lastRun({required String projectPath, required String test}) async {
    final res = await _post('/api/projects/tests/last-run', {'path': projectPath, 'test': test});
    return RunResult.fromJson(res);
  }

  /// Up to 5 journeys the project's saved scan suggests.
  Future<List<JourneyIdea>> journeyIdeas(String projectPath) async {
    final res = await _post('/api/projects/journey-ideas', {'path': projectPath});
    return (res['ideas'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(JourneyIdea.fromJson)
        .toList(growable: false);
  }

  /// Opens a walk on [url], a page of the project's site.
  Future<WalkState> openWalk({required String projectPath, required String url}) async {
    final res = await _post('/api/walks', {'path': projectPath, 'url': url});
    return WalkState.fromJson(res);
  }

  /// Runs one fill, interact, submit, scroll, or wait step in the walk.
  Future<WalkState> walkStep(String walkId, Map<String, dynamic> step) async {
    final res = await _post('/api/walks/$walkId/steps', {'step': step});
    return WalkState.fromJson(res);
  }

  /// Replays [steps], starting with a visit, in a fresh browser.
  Future<WalkState> rebuildWalk(String walkId, List<Map<String, dynamic>> steps) async {
    final res = await _post('/api/walks/$walkId/rebuild', {'steps': steps});
    return WalkState.fromJson(res);
  }

  Future<void> closeWalk(String walkId) async {
    await _post('/api/walks/$walkId/close', const {});
  }

  Future<FuzzmarkProject> initProject({
    required String path,
    required String name,
    required String baseUrl,
    List<Map<String, dynamic>> viewports = const [],
    bool force = false,
  }) async {
    final res = await _post('/api/projects/init', {
      'path': path,
      'name': name,
      'base_url': baseUrl,
      if (viewports.isNotEmpty) 'viewports': viewports,
      if (force) 'force': true,
    });
    return FuzzmarkProject.fromJson(res);
  }

  /// Opens the project that already tests the site at [url], searching
  /// [recent] project files first, or makes one named after the host in
  /// `~/Fuzzmark/<host>` ([root] when given). `created` says whether the
  /// project is new, and `scanned` whether a scan has found a page of it.
  Future<({FuzzmarkProject project, bool created, bool scanned})> startProject({
    required String url,
    List<String> recent = const [],
    String? root,
  }) async {
    final res = await _post('/api/projects/start', {
      'url': url,
      'recent': recent,
      if (root != null && root.isNotEmpty) 'root': root,
    });
    final created = res['created'] == true;
    return (
      project: FuzzmarkProject.fromJson(res),
      created: created,
      scanned: res['scanned'] as bool? ?? !created,
    );
  }

  /// A row for each project file in [paths]: name, base URL, environment,
  /// and test count, or that the file is missing or does not load.
  Future<List<ProjectSummary>> projectSummaries(List<String> paths) async {
    final res = await _post('/api/projects/summaries', {'paths': paths});
    final list = res['projects'];
    if (list is! List) return const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ProjectSummary.fromJson)
        .toList(growable: false);
  }

  /// Set or clear `environment`, `success_selector`, `success_text`, and
  /// `vendor_sandboxes` (a list; an empty one removes it). Only the keys in
  /// [changes] change; a null value removes the key.
  Future<FuzzmarkProject> updateProjectSettings({
    required String projectPath,
    required Map<String, Object?> changes,
  }) async {
    final res = await _post('/api/projects/settings', {
      'path': projectPath,
      ...changes,
    });
    return FuzzmarkProject.fromJson(res);
  }

  Future<FuzzmarkProject> setBaseUrl({
    required String projectPath,
    required String baseUrl,
  }) async {
    final res = await _post('/api/projects/base_url', {
      'path': projectPath,
      'base_url': baseUrl,
    });
    return FuzzmarkProject.fromJson(res);
  }

  Future<JobHandle> _startJob(String kind, Map<String, dynamic> body) async {
    final res = await _post('/api/jobs/$kind', body);
    return JobHandle.fromJson(res);
  }

  /// Stream the raw JSON event objects from a job's SSE endpoint until the
  /// terminal event is consumed and the engine closes the connection. SSE
  /// keepalive comments (`: …`) are silently dropped.
  Stream<Map<String, dynamic>> _streamJobEvents(String jobId) async* {
    final uri = baseUri.replace(path: '/api/jobs/$jobId/events');
    final request = http.Request('GET', uri)
      ..headers['Accept'] = 'text/event-stream'
      ..headers.addAll(_authHeaders);
    final response = await _client.send(request);
    if (response.statusCode >= 400) {
      final body = await response.stream.bytesToString();
      Map<String, dynamic> decoded = const {};
      if (body.isNotEmpty) {
        try {
          decoded = jsonDecode(body) as Map<String, dynamic>;
        } catch (_) {
          // fall through to body-as-message
        }
      }
      final msg = decoded['error']?.toString() ?? (body.isEmpty ? 'request failed' : body);
      throw EngineApiException(response.statusCode, msg);
    }

    final lines = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    final dataBuffer = StringBuffer();
    await for (final line in lines) {
      if (line.isEmpty) {
        if (dataBuffer.isEmpty) continue;
        final payload = dataBuffer.toString();
        dataBuffer.clear();
        final decoded = jsonDecode(payload) as Map<String, dynamic>;
        yield decoded;
      } else if (line.startsWith('data: ')) {
        if (dataBuffer.isNotEmpty) dataBuffer.write('\n');
        dataBuffer.write(line.substring(6));
      } else if (line.startsWith('data:')) {
        if (dataBuffer.isNotEmpty) dataBuffer.write('\n');
        dataBuffer.write(line.substring(5));
      }
      // `:`-prefixed comment lines are SSE keepalives — ignore.
    }
  }

  RunEvent _parseRunEvent(Map<String, dynamic> e) {
    final kind = e['event'] as String? ?? '';
    switch (kind) {
      case 'job_started':
        return const RunJobStarted();
      case 'started':
        return RunStarted(
          testName: e['test_name'] as String? ?? '',
          totalSteps: (e['total_steps'] as num?)?.toInt() ?? 0,
          viewports: (e['viewports'] as List? ?? const [])
              .whereType<String>()
              .toList(growable: false),
          variants: (e['variants'] as List? ?? const [])
              .whereType<String>()
              .toList(growable: false),
        );
      case 'variant_started':
        return RunVariantStarted(e['variant'] as String? ?? controlVariant);
      case 'variant_finished':
      case 'variant_skipped':
        return RunVariantFinished(
          variant: e['variant'] as String? ?? controlVariant,
          status: kind == 'variant_skipped'
              ? 'skipped'
              : e['status'] as String? ?? 'ran',
          stepIndex: (e['index'] as num?)?.toInt(),
          reason: e['reason'] as String?,
        );
      case 'step_started':
        return RunStepStarted(
          index: (e['index'] as num).toInt(),
          kind: e['kind'] as String? ?? '',
          viewport: e['viewport'] as String?,
        );
      case 'step_finished':
        return RunStepFinished(
          index: (e['index'] as num).toInt(),
          kind: e['kind'] as String? ?? '',
          viewport: e['viewport'] as String?,
        );
      case 'capture':
        return RunCaptureEvent(RunCapture(
          name: e['name'] as String,
          stepIndex: (e['index'] as num).toInt(),
          screenshotPath: e['screenshot_path'] as String,
          viewport: e['viewport'] as String?,
          variant: e['variant'] as String?,
        ));
      case 'console_error':
        return RunConsoleErrorEvent(
          message: RunConsoleMessage(
            level: e['level'] as String? ?? 'log',
            text: e['text'] as String? ?? '',
            variant: e['variant'] as String?,
          ),
          viewport: e['viewport'] as String?,
          variant: e['variant'] as String?,
        );
      case 'page_error':
        return RunPageErrorEvent(
          message: e['message'] as String? ?? '',
          viewport: e['viewport'] as String?,
          variant: e['variant'] as String?,
        );
      case 'failed_request':
        return RunFailedRequestEvent(
          request: RunFailedRequest(
            url: e['url'] as String,
            method: e['method'] as String? ?? 'GET',
            failure: e['failure'] as String?,
            status: (e['status'] as num?)?.toInt(),
            variant: e['variant'] as String?,
          ),
          viewport: e['viewport'] as String?,
          variant: e['variant'] as String?,
        );
      case 'blocked_request':
        return RunBlockedRequestEvent(RunBlockedRequest.fromJson(e));
      case 'sandbox_request':
        return RunSandboxRequestEvent(RunSandboxRequest.fromJson(e));
      case 'spam_check':
        return RunSpamCheckEvent(RunSpamCheck.fromJson(e));
      case 'outcome':
        return RunOutcomeEvent(RunOutcome.fromJson(e));
      case 'assertion':
        return RunAssertionEvent(RunAssertion.fromJson(e));
      case 'security_finding':
        return RunSecurityFindingEvent(RunSecurityFinding.fromJson(e));
      case 'dialog':
        return RunDialogEvent(RunDialog.fromJson(e));
      case 'finished':
        return RunFinished(
          RunResult.fromJson(e['result'] as Map<String, dynamic>),
        );
      case 'cancelled':
        return const RunCancelled();
      case 'error':
        return RunErrored(e['message'] as String? ?? 'run job failed');
      default:
        return RunUnknownEvent(kind, e);
    }
  }

  ScanEvent _parseScanEvent(Map<String, dynamic> e) {
    final kind = e['event'] as String? ?? '';
    switch (kind) {
      case 'job_started':
        return const ScanJobStarted();
      case 'started':
        return ScanStarted(
          baseUrl: e['base_url'] as String? ?? '',
          maxDepth: (e['max_depth'] as num?)?.toInt() ?? 0,
          maxPages: (e['max_pages'] as num?)?.toInt() ?? 0,
        );
      case 'page_found':
        return ScanPageFound(
          url: e['url'] as String,
          depth: (e['depth'] as num?)?.toInt() ?? 0,
          title: e['title'] as String?,
          error: e['error'] as String?,
          ctaCount: (e['cta_count'] as num?)?.toInt() ?? 0,
          access: e['access'] as String?,
        );
      case 'page_skipped':
        return ScanPageSkipped(
          url: e['url'] as String,
          reason: e['reason'] as String? ?? '',
        );
      case 'finished':
        final result = e['result'] as Map<String, dynamic>;
        final siteMap = result['site_map'] as Map<String, dynamic>;
        return ScanFinished(ScanResult.fromJson(siteMap));
      case 'cancelled':
        return const ScanCancelled();
      case 'error':
        return ScanErrored(e['message'] as String? ?? 'scan job failed');
      default:
        return ScanUnknownEvent(kind, e);
    }
  }

  RecordEvent _parseRecordEvent(Map<String, dynamic> e) {
    final kind = e['event'] as String? ?? '';
    switch (kind) {
      case 'recording_opening':
        return RecordOpening(
          url: e['url'] as String? ?? '',
          replaying: (e['replaying'] as num?)?.toInt() ?? 0,
        );
      case 'recording_started':
        return RecordStarted(
          url: e['url'] as String? ?? '',
          failedAt: (e['failed_at'] as num?)?.toInt(),
        );
      case 'step_recorded':
        final list = e['list'];
        return RecordedStep(
          index: (e['index'] as num).toInt(),
          step: (e['step'] as Map).cast<String, dynamic>(),
          target: e['target'] as String?,
          list: list is Map ? ListPosition.fromJson(list.cast<String, dynamic>()) : null,
          itemSelector: e['item_selector'] as String?,
          replaces: (e['replaces'] as num?)?.toInt(),
        );
      case 'recording_note':
        return RecordNote(
          reason: e['reason'] as String? ?? '',
          message: e['message'] as String? ?? '',
        );
      case 'page_changed':
        return RecordPageChanged(e['url'] as String? ?? '');
      case 'finished':
        final result = (e['result'] as Map?)?.cast<String, dynamic>() ?? const {};
        return RecordFinished(stopped: result['stopped'] as String? ?? 'done');
      case 'cancelled':
        return const RecordCancelled();
      case 'error':
        return RecordFailed(e['message'] as String? ?? 'The recording failed.');
      default:
        return RecordProgress(kind);
    }
  }

  LoginEvent _parseLoginEvent(Map<String, dynamic> e) {
    final kind = e['event'] as String? ?? '';
    switch (kind) {
      case 'login_window_opened':
        return const LoginWindowOpened();
      case 'finished':
        final result = e['result'] as Map<String, dynamic>;
        return LoginSaved(
            FuzzmarkProject.fromJson(result['project'] as Map<String, dynamic>));
      case 'cancelled':
        return const LoginFailed('The login was cancelled.');
      case 'error':
        return LoginFailed(e['message'] as String? ?? 'The login failed.');
      default:
        return LoginProgress(kind);
    }
  }

  RunResult _runResultFromSnapshot(JobSnapshot snapshot) {
    switch (snapshot.state) {
      case 'finished':
        final result = snapshot.result;
        if (result == null) {
          throw EngineApiException(0, 'run job finished without a result');
        }
        return RunResult.fromJson(result);
      case 'cancelled':
        throw EngineApiException(0, 'run job cancelled');
      case 'error':
        throw EngineApiException(500, snapshot.error ?? 'run job failed');
      default:
        throw EngineApiException(0, 'run job not finished (state=${snapshot.state})');
    }
  }

  ScanResult _scanResultFromSnapshot(JobSnapshot snapshot) {
    switch (snapshot.state) {
      case 'finished':
        final result = snapshot.result;
        if (result == null) {
          throw EngineApiException(0, 'scan job finished without a result');
        }
        final siteMap = result['site_map'] as Map<String, dynamic>;
        return ScanResult.fromJson(siteMap);
      case 'cancelled':
        throw EngineApiException(0, 'scan job cancelled');
      case 'error':
        throw EngineApiException(500, snapshot.error ?? 'scan job failed');
      default:
        throw EngineApiException(0, 'scan job not finished (state=${snapshot.state})');
    }
  }

  Future<Map<String, dynamic>> _get(String path, [Map<String, String>? query]) async {
    final uri = baseUri.replace(
      path: path,
      queryParameters: query == null || query.isEmpty ? null : query,
    );
    final res = await _client.get(uri, headers: _authHeaders);
    return _decode(res);
  }

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic> body) async {
    final res = await _client.post(
      baseUri.replace(path: path),
      headers: {'Content-Type': 'application/json', ..._authHeaders},
      body: jsonEncode(body),
    );
    return _decode(res);
  }

  Map<String, dynamic> _decode(http.Response res) {
    final decoded = res.body.isEmpty
        ? <String, dynamic>{}
        : jsonDecode(res.body) as Map<String, dynamic>;
    if (res.statusCode >= 400) {
      final msg = decoded['error']?.toString() ?? 'request failed';
      throw EngineApiException(res.statusCode, msg);
    }
    return decoded;
  }
}
