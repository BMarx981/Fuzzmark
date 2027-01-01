import 'dart:io';

import 'package:flutter/material.dart';

import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_verdicts.dart';
import 'diff_viewer.dart';
import 'file_picture.dart';
import 'findings_panel.dart';
import 'paths.dart';
import 'results_data.dart';

/// How like its baseline a capture is, and with [threshold] from where it
/// passes. Rounded down, so one just short never reads as reaching it.
String likeness(double score, [double? threshold]) {
  String percent(double v) {
    final tenths = (v * 1000 + 1e-6).floor();
    return tenths % 10 == 0 ? '${tenths ~/ 10}%' : '${tenths / 10}%';
  }

  final alike = '${percent(score)} alike';
  return threshold == null ? alike : '$alike, passes from ${percent(threshold)}';
}

/// What stands in for a picture whose file is gone.
const missingPicture = 'This picture\'s file is gone';

/// Where a capture was taken and, once compared, how like its baseline it is.
String _about(ResultCapture capture) => [
      whereLabel(capture.stepIndex, capture.viewport, capture.variant),
      if (capture.score case final score?)
        likeness(score, capture.verdict == 'pass' ? null : capture.threshold),
    ].join(' · ');

/// The captures that match their baselines, a line each: there is nothing to
/// look at, so each opens in the viewer instead of showing in full.
class PassedCaptures extends StatelessWidget {
  const PassedCaptures({super.key, required this.captures, required this.onOpen});

  final List<ResultCapture> captures;
  final ValueChanged<ResultCapture> onOpen;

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
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            captures.length == 1
                ? '1 capture matches its baseline'
                : '${captures.length} captures match their baselines',
            style: FuzzText.heading.copyWith(color: c.textPrimary),
          ),
          const SizedBox(height: FuzzSpace.sm),
          for (final capture in captures)
            InkWell(
              key: Key('passed-${capture.key.variant}-${capture.name}-${capture.viewport ?? ''}'),
              borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
              onTap: () => onOpen(capture),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  SmallPicture(
                    path: capture.path,
                    label: capture.name,
                    outline: null,
                    onTap: () => onOpen(capture),
                  ),
                  const SizedBox(width: FuzzSpace.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(capture.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FuzzText.label.copyWith(color: c.textPrimary)),
                        Text(_about(capture),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FuzzText.caption.copyWith(color: c.textMuted)),
                      ],
                    ),
                  ),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

/// One capture of a run that isn't a pass: its picture alone until it has
/// been compared, then its verdict beside its baseline and what differs.
class CaptureCard extends StatelessWidget {
  const CaptureCard({
    super.key,
    required this.capture,
    required this.onOpen,
    this.selected = false,
    this.onSelected,
  });

  final ResultCapture capture;

  /// Opens the capture in the viewer.
  final ValueChanged<DiffViewerMode> onOpen;

  /// Whether Approve takes it in, and changes that; without [onSelected]
  /// the choice is off.
  final bool selected;
  final ValueChanged<bool>? onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final compared = capture.verdict != null;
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
          Row(
            children: [
              if (capture.verdict case final verdict?) ...[
                VerdictBadge.visual(context, verdict),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(capture.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.heading.copyWith(color: c.textPrimary)),
                    Text(
                      _about(capture),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: FuzzText.caption.copyWith(color: c.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (compared) ...[
                IconButton(
                  tooltip: 'Open viewer',
                  icon: const Icon(Icons.open_in_full, size: 16),
                  onPressed: () => onOpen(DiffViewerMode.sideBySide),
                ),
                const SizedBox(width: 4),
                _IncludeBox(value: selected, onChanged: onSelected),
              ] else
                RevealPath(path: capture.path),
            ],
          ),
          const SizedBox(height: 8),
          _pictures(context),
        ],
      ),
    );
  }

  Widget _pictures(BuildContext context) {
    final c = context.fuzz;
    if (capture.verdict == null) {
      return _alone(_picture(context, capture.path, DiffViewerMode.sideBySide));
    }
    if (capture.baselinePath == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            key: const Key('first-run-note'),
            children: [
              Icon(Icons.info_outline, size: 14, color: c.textSecondary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'No baseline yet. Approving this capture makes it the baseline '
                  'later runs are compared with.',
                  style: FuzzText.caption.copyWith(color: c.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _alone(_panel(context, 'Capture', capture.path, DiffViewerMode.sideBySide)),
        ],
      );
    }
    final panels = [
      _panel(context, 'Baseline', capture.baselinePath!, DiffViewerMode.sideBySide),
      _panel(context, 'Capture', capture.path, DiffViewerMode.slider),
      if (capture.diffPath case final diff?)
        _panel(context, 'Diff', diff, DiffViewerMode.diffOnly),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, panel) in panels.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: panel),
        ],
      ],
    );
  }

  /// A picture with nothing beside it, as wide as one of three: a whole
  /// page across the whole card would fill several screens.
  Widget _alone(Widget picture) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: picture),
          const SizedBox(width: 16),
          const Spacer(flex: 2),
        ],
      );

  Widget _panel(BuildContext context, String label, String path, DiffViewerMode mode) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: FuzzText.label.copyWith(color: context.fuzz.textMuted)),
          const SizedBox(height: 4),
          _picture(context, path, mode),
        ],
      );

  /// A picture that opens the viewer in [mode].
  Widget _picture(BuildContext context, String path, DiffViewerMode mode) {
    final c = context.fuzz;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onOpen(mode),
        child: ClipRRect(
          borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
          child: File(path).existsSync()
              ? Image(image: TimedFileImage.now(path), fit: BoxFit.fitWidth)
              : Container(
                  height: 120,
                  alignment: Alignment.center,
                  color: c.surface1,
                  child: Text(missingPicture,
                      style: FuzzText.caption.copyWith(color: c.dangerText)),
                ),
        ),
      ),
    );
  }
}

/// Whether the Approve button at the top takes this capture in. It approves
/// nothing itself.
class _IncludeBox extends StatelessWidget {
  const _IncludeBox({required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final change = onChanged;
    return Tooltip(
      message: 'The Approve button at the top takes in the captures ticked here.',
      child: MergeSemantics(
        child: InkWell(
          borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
          onTap: change == null ? null : () => change(!value),
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  value: value,
                  visualDensity: VisualDensity.compact,
                  onChanged: change == null ? null : (v) => change(v ?? false),
                ),
                Text('Include in approval',
                    style: FuzzText.caption.copyWith(color: c.textSecondary)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
