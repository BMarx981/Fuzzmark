import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_verdicts.dart';
import 'file_picture.dart';

/// Expected outcomes and expect-step results for one run.
class FindingsPanel extends StatelessWidget {
  const FindingsPanel({
    super.key,
    required this.outcomes,
    required this.assertions,
    this.novalidate = false,
    this.choices = const {},
  });

  final List<RunOutcome> outcomes;
  final List<RunAssertion> assertions;
  final bool novalidate;

  /// Each variant's interact overrides by its id, so an outcome on a select,
  /// checkbox, or radio says what the variant chose.
  final Map<String, Map<String, ChoiceOverride>> choices;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final noSignal = outcomes.any((o) => o.reason == 'no-signal');
    final vendorBlocked = outcomes.any((o) => o.reason == 'vendor-blocked');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (outcomes.isNotEmpty) ...[
            Row(
              children: [
                Text(
                  'Expected outcomes',
                  style: FuzzText.heading.copyWith(color: c.textPrimary),
                ),
                if (novalidate) ...[
                  const SizedBox(width: 8),
                  Text(
                    'browser validation bypassed',
                    style: FuzzText.caption.copyWith(color: c.textMuted),
                  ),
                ],
              ],
            ),
            const SizedBox(height: FuzzSpace.sm),
            for (final o in outcomes)
              _OutcomeRow(
                outcome: o,
                change: choiceFor(o.selector, choices[o.variant ?? controlVariant] ?? const {})
                    ?.change,
              ),
            if (noSignal)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Undetermined with no signal: set a success selector or '
                  'success text on the project screen so a sent form can be '
                  'told apart.',
                  style: FuzzText.caption.copyWith(color: c.textSecondary),
                ),
              ),
            if (vendorBlocked)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Undetermined because a form vendor request was blocked '
                  'during the submit: the vendor never answered, so the '
                  "page's message is not the site's verdict.",
                  style: FuzzText.caption.copyWith(color: c.textSecondary),
                ),
              ),
          ],
          if (outcomes.isNotEmpty && assertions.isNotEmpty)
            const SizedBox(height: FuzzSpace.md),
          if (assertions.isNotEmpty) ...[
            Text(
              'Checks',
              style: FuzzText.heading.copyWith(color: c.textPrimary),
            ),
            const SizedBox(height: FuzzSpace.sm),
            for (final a in assertions) _AssertionRow(assertion: a),
          ],
        ],
      ),
    );
  }
}

const _securityKindText = {
  'script-executed': 'script ran',
  'markup-injected': 'reached the page as markup',
  'sql-error': 'database error shown',
  'clean': 'clean: no oracle fired',
};

/// A security verdict in words; one the app doesn't know reads as named.
String securityLabel(String kind) => _securityKindText[kind] ?? kind;

/// A security verdict's badge, with the engine's name for it in a tooltip.
Widget securityBadge(BuildContext context, String kind) =>
    Tooltip(message: kind, child: outcomeBadge(context, kind, text: securityLabel(kind)));

/// How many security findings a run has, in words.
String securityCountLabel(int count) =>
    count == 1 ? '1 security finding' : '$count security findings';

/// Security payloads that landed, worst kind first, and the dialogs the page
/// opened by itself. What one payload did on one page is one card.
class SecurityFindingsPanel extends StatelessWidget {
  const SecurityFindingsPanel({
    super.key,
    required this.findings,
    this.dialogs = const [],
  });

  final List<RunSecurityFinding> findings;
  final List<RunDialog> dialogs;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final ranked = [...findings]..sort((a, b) =>
        _kindRank(a.kind).compareTo(_kindRank(b.kind)));
    final cards = <Object, List<RunSecurityFinding>>{};
    for (final f in ranked) {
      (cards[(f.token, f.selector, f.variant, f.stored, shortPageUrl(f.url))] ??= []).add(f);
    }
    return Column(
      key: const ValueKey('security-panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (findings.isNotEmpty) ...[
          Text('Security findings', style: FuzzText.heading.copyWith(color: c.textPrimary)),
          const SizedBox(height: FuzzSpace.sm),
          for (final e in cards.entries) _SecurityCard(key: ValueKey(e.key), findings: e.value),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'A finding means a payload Fuzzmark filled did something in '
              'its own browser. A field without one is not proven safe.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ),
        ],
        if (dialogs.isNotEmpty) _dialogs(context),
      ],
    );
  }

  Widget _dialogs(BuildContext context) {
    final c = context.fuzz;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Dialogs', style: FuzzText.heading.copyWith(color: c.textPrimary)),
          const SizedBox(height: FuzzSpace.sm),
          for (final d in dialogs)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(whereLabel(d.stepIndex, d.viewport, d.variant),
                      style: FuzzText.caption.copyWith(color: c.textMuted)),
                  outcomeBadge(context, 'dialog', text: d.type),
                  Text(d.message,
                      style: FuzzText.mono.copyWith(color: c.textPrimary, fontSize: 12)),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'The page opened these itself; no payload asked for them. '
              'Fuzzmark dismissed each one.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

int _kindRank(String kind) {
  final i = securityKinds.indexOf(kind);
  return i < 0 ? 99 : i;
}

/// One payload that landed on one page: the field, the value, what
/// happened, and the page, with the raw evidence under Details.
class _SecurityCard extends StatefulWidget {
  const _SecurityCard({super.key, required this.findings});

  /// What it did, worst kind first; never empty.
  final List<RunSecurityFinding> findings;

  @override
  State<_SecurityCard> createState() => _SecurityCardState();
}

class _SecurityCardState extends State<_SecurityCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final f = widget.findings.first;
    final body = FuzzText.body.copyWith(color: c.textPrimary);
    final muted = FuzzText.caption.copyWith(color: c.textSecondary);
    final mono = FuzzText.mono.copyWith(color: c.textPrimary, fontSize: 12);
    final from = f.payloadVariant ?? f.variant;
    return Container(
      margin: const EdgeInsets.only(bottom: FuzzSpace.sm),
      padding: const EdgeInsets.fromLTRB(FuzzSpace.lg, FuzzSpace.md, FuzzSpace.sm, FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.dangerText, width: 0.8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final kind in {for (final f in widget.findings) f.kind})
                      securityBadge(context, kind),
                    if (f.stored)
                      Tooltip(
                        message: 'It fired on a later page than the one it was filled on, '
                            'or came from an earlier run',
                        child: outcomeBadge(context, 'stored'),
                      ),
                    Tooltip(
                      key: const Key('security-url'),
                      message: _readableUrl(f.url),
                      child: Text('on ${shortPageUrl(f.url)}', style: muted),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (f.selector == null)
                  Text('A payload this run did not fill', style: body)
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(f.selector!, style: mono.copyWith(fontWeight: FontWeight.w600)),
                      Text('filled with', style: body),
                      if (f.label != null) Text(f.label!, style: body),
                      if (f.value != null)
                        Text(_clip(f.value!, 80), style: mono.copyWith(color: c.textSecondary)),
                      if (from != null && from != controlVariant) ...[
                        Text('in', style: body),
                        Text(from, style: mono),
                      ],
                    ],
                  ),
                if (_open) ...[
                  const SizedBox(height: FuzzSpace.sm),
                  for (final f in widget.findings) _evidence(context, f),
                ],
              ],
            ),
          ),
          TextButton(
            onPressed: () => setState(() => _open = !_open),
            child: Text(_open ? 'Hide details' : 'Details'),
          ),
        ],
      ),
    );
  }

  Widget _evidence(BuildContext context, RunSecurityFinding f) {
    final c = context.fuzz;
    final muted = FuzzText.caption.copyWith(color: c.textSecondary);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              f.kind,
              whereLabel(f.stepIndex, f.viewport, f.variant),
              if (f.fillStepIndex != null) 'filled at step ${f.fillStepIndex}',
              if (f.token != null) 'token ${f.token}',
            ].join(' · '),
            style: muted,
          ),
          SelectableText(_readableUrl(f.url), style: muted),
          SelectableText(
            '${f.rule != null ? '[${f.rule}] ' : ''}${f.evidence}',
            style: FuzzText.mono.copyWith(color: c.textPrimary, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

/// Requests to known form vendors that the engine's guard blocked. Neutral,
/// not an error: the guard did its job.
class BlockedRequestsPanel extends StatelessWidget {
  const BlockedRequestsPanel({super.key, required this.requests});

  final List<RunBlockedRequest> requests;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Blocked vendor requests',
            style: FuzzText.heading.copyWith(color: c.textPrimary),
          ),
          const SizedBox(height: FuzzSpace.sm),
          for (final r in requests)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    whereLabel(r.stepIndex, r.viewport, r.variant),
                    style: FuzzText.caption.copyWith(color: c.textMuted),
                  ),
                  outcomeBadge(context, 'blocked', text: r.vendor),
                  Text(
                    '${r.method} ${r.url}',
                    style: FuzzText.mono.copyWith(
                      color: c.textPrimary,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Blocked so fuzz values never reach the vendor. If one is a '
              'sandbox portal, add it under Vendor sandboxes on the project '
              'screen; to let every vendor through, run the test from the '
              'CLI with --allow-vendor-submit.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Requests to vendor portals the project names as sandboxes, which the
/// guard let through.
class SandboxRequestsPanel extends StatelessWidget {
  const SandboxRequestsPanel({super.key, required this.requests});

  final List<RunSandboxRequest> requests;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Sent to vendor sandboxes',
            style: FuzzText.heading.copyWith(color: c.textPrimary),
          ),
          const SizedBox(height: FuzzSpace.sm),
          for (final r in requests)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    whereLabel(r.stepIndex, r.viewport, r.variant),
                    style: FuzzText.caption.copyWith(color: c.textMuted),
                  ),
                  outcomeBadge(context, 'sandbox', text: r.vendor),
                  Text(
                    '${r.method} ${r.url}',
                    style: FuzzText.mono.copyWith(
                      color: c.textPrimary,
                      fontSize: 12,
                    ),
                  ),
                  Text(
                    'matched ${r.pattern}',
                    style: FuzzText.caption.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Sent because the project names these portals as sandboxes. '
              'Outcomes after them are judged as usual.',
              style: FuzzText.caption.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

const _spamOutcomeText = {
  'retrying': 'waiting, then retrying',
  'passed_on_retry': 'passed on retry',
  'rejected_again': 'rejected again after waiting',
  'over_cap': "not retried: delay over the runner's cap",
  'waiting_ahead': 'waiting out the limit first',
  'waited_ahead': 'waited out ahead of the click',
  'rate_limited': 'refused: too many messages sent',
};

const _skipReasonText = {
  'spam-limit': "Honeypot asked for longer than the runner's cap",
  'rate-limited': "the site's flood control refused more messages",
  'control-stopped': 'the control could not finish its flow',
};

/// Why a run or variant was not started, in words.
String skipReasonLabel(String reason) => _skipReasonText[reason] ?? reason;

const _stopReasonText = {
  'option-not-offered':
      'the list does not offer this option; it runs only with browser validation bypassed',
  'radio-not-in-group': "the radio is not in the same group as the flow's",
};

/// Why a variant stopped, in words; other reasons read as the runner gave them.
String stopReasonLabel(String reason) => _stopReasonText[reason] ?? reason;

/// Where a result item came from: its step, viewport, and variant.
String whereLabel(int stepIndex, String? viewport, String? variant) =>
    'step $stepIndex'
    '${viewport != null ? " · $viewport" : ""}'
    '${variant != null ? " · $variant" : ""}';

/// Spam-protection time limits the runner met (Drupal Honeypot). A check
/// still `retrying` is a wait under way.
class SpamChecksPanel extends StatelessWidget {
  const SpamChecksPanel({
    super.key,
    required this.checks,
    this.skipped = const [],
  });

  final List<RunSpamCheck> checks;

  /// Runs the engine did not start because a limit was spent.
  final List<RunSkippedRun> skipped;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final unresolved = checks.any(
        (s) => s.outcome == 'rejected_again' || s.outcome == 'over_cap');
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(FuzzSpace.md),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Spam protection',
            style: FuzzText.heading.copyWith(color: c.textPrimary),
          ),
          const SizedBox(height: FuzzSpace.sm),
          for (final s in checks)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Wrap(
                spacing: 8,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    whereLabel(s.stepIndex, s.viewport, s.variant),
                    style: FuzzText.caption.copyWith(color: c.textMuted),
                  ),
                  Text(
                    s.selector,
                    style: FuzzText.mono.copyWith(
                      color: c.textPrimary,
                      fontSize: 12,
                    ),
                  ),
                  if (s.waitSeconds > 0)
                    Text(
                      'asked to wait ${s.waitSeconds} s',
                      style: FuzzText.caption.copyWith(color: c.textSecondary),
                    ),
                  outcomeBadge(context, 'spam',
                      text: _spamOutcomeText[s.outcome] ?? s.outcome),
                ],
              ),
            ),
          for (final s in skipped)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '${_skippedWhere(s)} '
                'not run: step ${s.stepIndex}, ${skipReasonLabel(s.reason)}',
                style: FuzzText.caption.copyWith(color: c.textPrimary),
              ),
            ),
          if (skipped.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'Every further submit there would be refused or raise the '
                "limit, so the runs after it were not started. Run again once "
                "the site's limit has passed.",
                style: FuzzText.caption.copyWith(color: c.textSecondary),
              ),
            ),
          if (unresolved)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                "The site's spam protection still refused the click, so "
                "captures after it show the spam message, not the form's "
                'result. Honeypot raises its limit after each failed '
                'attempt: wait a few minutes before running again, or '
                'lengthen the wait step before the submit.',
                style: FuzzText.caption.copyWith(color: c.textSecondary),
              ),
            ),
        ],
      ),
    );
  }
}

/// How many spam checks a run met, in words.
String spamLabel(int count) =>
    count == 1 ? '1 spam check' : '$count spam checks';

/// How many vendor requests the guard blocked, in words.
String blockedLabel(int count) =>
    count == 1 ? '1 vendor request blocked' : '$count vendor requests blocked';

/// How many requests went to vendor sandboxes, in words.
String sandboxLabel(int count) =>
    count == 1 ? '1 sent to sandbox' : '$count sent to sandbox';

/// What each signal that decided an outcome means, in words. The engine's
/// code stays in a tooltip.
const _ruleText = {
  '5xx': 'the server answered with an error',
  'success-selector': 'the success element appeared',
  'success-text': 'the success text appeared',
  'native-invalid': 'the browser marked the field invalid',
  'aria-invalid': 'the site marked the field invalid',
  'scripted-invalid': 'the form\'s script refused the value',
  'described-error': 'an error message appeared by the field',
  'url-changed': 'the page moved on',
  'form-gone': 'the form went away',
  'drupal-fatal': 'Drupal showed its error page',
  'wordpress-fatal': 'WordPress showed its error page',
  'php-fatal': 'a PHP error was printed in the page',
  'cf7-sent': 'Contact Form 7 said the message was sent',
};

/// A page address short enough for one line: its path, with `?…` when it
/// carries a query, and only the file name of a local file. The full
/// address goes in a tooltip.
String shortPageUrl(String url) {
  final u = Uri.tryParse(url);
  if (u == null || !u.hasScheme) return url;
  final path = u.scheme == 'file'
      ? '/${u.pathSegments.isEmpty ? '' : u.pathSegments.last}'
      : (u.path.isEmpty ? '/' : u.path);
  return u.hasQuery ? '$path?…' : path;
}

String _readableUrl(String url) {
  try {
    return Uri.decodeFull(url);
  } on ArgumentError {
    return url;
  }
}

/// What each kind of check after the clicks looks for, in words.
const checkLabels = {
  'text_visible': 'Text is visible',
  'url': 'URL contains',
  'element_visible': 'Element is visible',
  'element_hidden': 'Element is hidden',
  'field_invalid': 'Field is marked invalid',
  'response_status': 'Response status is',
  'no_console_errors': 'No console errors',
};

/// A check kind in words; one the app doesn't know is shown as named.
String checkLabel(String check) => checkLabels[check] ?? check;

/// A signal in words; one the app doesn't know is shown as the engine
/// named it.
String ruleLabel(String rule) => _ruleText[rule] ?? rule;

/// The line under an outcome: the engine's own reason when it gave one,
/// else the signal in words and what it saw.
String outcomeDetail({String? rule, String? reason, String? evidence}) {
  if (reason != null) return evidence == null ? reason : '$reason: $evidence';
  return [
    if (rule != null) ruleLabel(rule),
    ?evidence,
  ].join(': ');
}

const _verdictText = {
  'pass': 'as expected',
  'accepted-invalid': 'accepted invalid input',
  'rejected-valid': 'rejected valid input',
  'undetermined': 'undetermined',
  'error': 'error',
};

/// An outcome verdict's badge in words, with the engine's name for it in a
/// tooltip.
Widget verdictBadge(BuildContext context, String verdict) => Tooltip(
      message: verdict,
      child: outcomeBadge(context, verdict, text: _verdictText[verdict] ?? verdict),
    );

/// Badge colours for an outcome (`accepted`, `rejected`, `undetermined`,
/// `error`) or an outcome verdict.
({Color bg, Color fg}) outcomePalette(BuildContext context, String value) {
  final s = context.verdicts.outcome(value);
  return (bg: s.bg, fg: s.fg);
}

Widget outcomeBadge(BuildContext context, String value, {String? text}) =>
    VerdictBadge.outcome(context, value, text: text);

String _clip(String text, int max) => text.length > max
    ? '${text.substring(0, max - 1)}… (${text.length} chars)'
    : text;

class _OutcomeRow extends StatelessWidget {
  const _OutcomeRow({required this.outcome, this.change});

  final RunOutcome outcome;

  /// What a choice variant did to the control, shown in place of the value.
  final String? change;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final o = outcome;
    final detail = outcomeDetail(rule: o.rule, reason: o.reason, evidence: o.evidence);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                whereLabel(o.stepIndex, o.viewport, o.variant),
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
              Text(
                o.selector,
                style: FuzzText.mono.copyWith(
                  color: c.textPrimary,
                  fontSize: 12,
                ),
              ),
              if (change != null)
                Text(
                  change!,
                  style: FuzzText.mono.copyWith(
                    color: c.textSecondary,
                    fontSize: 12,
                  ),
                )
              else if (o.value != null)
                Text(
                  _clip(o.value!.isEmpty ? '(empty)' : '"${o.value}"', 60),
                  style: FuzzText.mono.copyWith(
                    color: c.textSecondary,
                    fontSize: 12,
                  ),
                ),
              Text(
                'expected ${o.expected}',
                style: FuzzText.caption.copyWith(color: c.textSecondary),
              ),
              outcomeBadge(context, o.outcome),
              verdictBadge(context, o.verdict),
              if (o.screenshotPath != null)
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  onPressed: () => _showScreenshot(context, o.screenshotPath!),
                  child: const Text('screenshot'),
                ),
            ],
          ),
          if (detail.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: ReasonLine(detail, rule: o.rule),
            ),
        ],
      ),
    );
  }
}

/// Why an outcome is what it is, on one line, with the whole reason and the
/// engine's name for the signal in a tooltip.
class ReasonLine extends StatelessWidget {
  const ReasonLine(this.reason, {super.key, this.rule});

  final String reason;
  final String? rule;

  @override
  Widget build(BuildContext context) {
    final line = reason.replaceAll(RegExp(r'\s+'), ' ').trim();
    return Tooltip(
      message: rule == null ? reason : '$reason\nSignal: $rule',
      child: Text(
        line,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: FuzzText.caption.copyWith(color: context.fuzz.textSecondary),
      ),
    );
  }
}

class _AssertionRow extends StatelessWidget {
  const _AssertionRow({required this.assertion});

  final RunAssertion assertion;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final a = assertion;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'step ${a.stepIndex}${a.viewport != null ? " · ${a.viewport}" : ""}',
            style: FuzzText.caption.copyWith(color: c.textMuted),
          ),
          Tooltip(
            message: a.check,
            child: Text(
              checkLabel(a.check),
              style: FuzzText.label.copyWith(color: c.textPrimary, fontWeight: FontWeight.w500),
            ),
          ),
          outcomeBadge(context, a.verdict),
          Text(
            a.message.startsWith('${a.check}: ')
                ? a.message.substring(a.check.length + 2)
                : a.message,
            style: FuzzText.caption.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

void _showScreenshot(BuildContext context, String path) {
  showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000, maxHeight: 800),
        child: InteractiveViewer(
          child: Image(
            image: TimedFileImage.now(path),
            errorBuilder: (_, _, _) => const Padding(
              padding: EdgeInsets.all(24),
              child: Text('Screenshot not available'),
            ),
          ),
        ),
      ),
    ),
  );
}

String _skippedWhere(RunSkippedRun s) {
  final where = [s.variant, s.viewport].nonNulls.join(' · ');
  return where.isEmpty ? 'This run' : where;
}
