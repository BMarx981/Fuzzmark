import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../help/help.dart';
import '../help/help_panel.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_verdicts.dart';
import 'capture_card.dart' show missingPicture;
import 'enter_submits.dart';
import 'file_picture.dart';
import 'findings_panel.dart';
import 'paths.dart';
import 'results_data.dart';

enum DiffViewerMode { sideBySide, slider, diffOnly }

/// Approves one capture; answers with why it could not, or null.
typedef ApproveCapture = Future<String?> Function(CaptureKey key);

/// Opens the capture viewer on [captures] at [index]. The arrow keys move
/// between them, and with [onApprove] the A key approves the one shown;
/// [onUndo] takes back an approval made here, the last one first.
Future<void> showCaptureViewer(
  BuildContext context, {
  required List<ResultCapture> captures,
  int index = 0,
  DiffViewerMode initialMode = DiffViewerMode.sideBySide,
  ApproveCapture? onApprove,
  ApproveCapture? onUndo,
}) =>
    showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.65),
      builder: (_) => _CaptureViewer(
        captures: captures,
        index: index,
        initialMode: initialMode,
        onApprove: onApprove,
        onUndo: onUndo,
      ),
    );

class _CaptureViewer extends StatefulWidget {
  const _CaptureViewer({
    required this.captures,
    required this.index,
    required this.initialMode,
    required this.onApprove,
    required this.onUndo,
  });

  final List<ResultCapture> captures;
  final int index;
  final DiffViewerMode initialMode;
  final ApproveCapture? onApprove;
  final ApproveCapture? onUndo;

  @override
  State<_CaptureViewer> createState() => _CaptureViewerState();
}

class _CaptureViewerState extends State<_CaptureViewer> with EnterSubmits<_CaptureViewer> {
  late DiffViewerMode _picked = widget.initialMode;
  late int _index = widget.index;
  double _slider = 0.5;

  /// Shared by the pictures side by side, so they show the same part of the
  /// page.
  final _zoom = TransformationController();

  /// The size of each picture shown so far, once it is read.
  final _sizes = <TimedFileImage, Size>{};
  final _reading = <TimedFileImage>{};

  /// The captures approved here, the last one last.
  final _approved = <CaptureKey>{};
  bool _approving = false;
  String? _error;

  ResultCapture get _capture => widget.captures[_index];

  static bool _exists(String? path) => path != null && File(path).existsSync();

  bool get _hasBaseline => _exists(_capture.baselinePath);
  bool get _hasCapture => _exists(_capture.path);
  bool get _hasDiff => _exists(_capture.diffPath);
  bool get _canSlide => _hasBaseline && _hasCapture;

  /// The way of comparing last picked, or side by side where this capture
  /// has nothing to show that way.
  DiffViewerMode get _mode => switch (_picked) {
        DiffViewerMode.slider when !_canSlide => DiffViewerMode.sideBySide,
        DiffViewerMode.diffOnly when !_hasDiff => DiffViewerMode.sideBySide,
        final mode => mode,
      };

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  /// Shows the capture at [index], all of it to begin with.
  void _goTo(int index) {
    if (index != _index) _fit();
    _index = index;
  }

  void _fit() => _zoom.value = Matrix4.identity();

  void _move(int by) {
    final to = _index + by;
    if (to < 0 || to >= widget.captures.length) return;
    setState(() {
      _goTo(to);
      _error = null;
    });
  }

  void _pick(DiffViewerMode mode) {
    if (mode == _picked) return;
    _fit();
    setState(() => _picked = mode);
  }

  /// Moves the slider's divider by a part of the picture.
  void _slide(double by) {
    if (_mode != DiffViewerMode.slider) return;
    setState(() => _slider = (_slider + by).clamp(0.0, 1.0));
  }

  /// How large [picture] is; null until it is read.
  Size? _sizeOf(TimedFileImage picture) {
    if (_sizes[picture] case final size?) return size;
    if (!_reading.add(picture)) return null;
    final stream = picture.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        final size = Size(info.image.width.toDouble(), info.image.height.toDouble());
        info.dispose();
        stream.removeListener(listener);
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() => _sizes[picture] = size);
        });
        WidgetsBinding.instance.ensureVisualUpdate();
      },
      onError: (_, _) => stream.removeListener(listener),
    );
    stream.addListener(listener);
    return null;
  }

  /// The size that holds each of the capture's pictures at one scale, or
  /// null until they are read. A page that grew would otherwise be drawn
  /// smaller than its baseline, and nothing would line up.
  Size? get _frame {
    var frame = Size.zero;
    for (final path in [
      if (_hasBaseline) _capture.baselinePath!,
      if (_hasCapture) _capture.path,
      if (_hasDiff) _capture.diffPath!,
    ]) {
      final size = _sizeOf(TimedFileImage.now(path));
      if (size == null) return null;
      frame = Size(math.max(frame.width, size.width), math.max(frame.height, size.height));
    }
    return frame.isEmpty ? null : frame;
  }

  /// The picture at [path] in [room], at the scale all of the capture's
  /// pictures share.
  Widget _picture(String path, Size room) {
    final image = TimedFileImage.now(path);
    final frame = _frame;
    final size = _sizes[image];
    if (frame == null || size == null) {
      return Image(image: image, fit: BoxFit.contain, alignment: Alignment.topCenter);
    }
    final scale = math.min(room.width / frame.width, room.height / frame.height);
    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox(
        width: frame.width * scale,
        child: Align(
          alignment: Alignment.topLeft,
          child: Image(
            image: image,
            width: size.width * scale,
            height: size.height * scale,
            fit: BoxFit.fill,
          ),
        ),
      ),
    );
  }

  Future<void> _approve() async {
    final approve = widget.onApprove;
    final key = _capture.key;
    if (approve == null || _approving || _approved.contains(key)) return;
    setState(() {
      _approving = true;
      _error = null;
    });
    final error = await approve(key);
    if (!mounted) return;
    setState(() {
      _approving = false;
      if (error != null) {
        _error = error;
        return;
      }
      _approved.add(key);
      if (_capture.key == key) _goTo(_nextToApprove() ?? _index);
    });
  }

  /// Takes back the last approval and shows its capture again.
  Future<void> _undo() async {
    final undo = widget.onUndo;
    final key = _approved.lastOrNull;
    if (undo == null || key == null || _approving) return;
    setState(() {
      _approving = true;
      _error = null;
    });
    final error = await undo(key);
    if (!mounted) return;
    setState(() {
      _approving = false;
      _error = error;
      if (error != null) return;
      _approved.remove(key);
      _goTo(widget.captures.indexWhere((c) => c.key == key));
    });
  }

  bool get _allApproved => widget.captures.every((c) => _approved.contains(c.key));

  /// The next capture not approved yet, looking on from the one shown and
  /// then from the start.
  int? _nextToApprove() {
    final n = widget.captures.length;
    for (var i = 1; i < n; i++) {
      final at = (_index + i) % n;
      if (!_approved.contains(widget.captures[at].key)) return at;
    }
    return null;
  }

  @override
  VoidCallback? get onSubmit =>
      widget.onApprove != null && _allApproved ? () => Navigator.of(context).pop() : null;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Dialog(
      backgroundColor: c.surface0,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        side: BorderSide(color: c.border, width: 0.5),
      ),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
          const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true): () => _slide(-0.05),
          const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true): () => _slide(0.05),
          const SingleActivator(LogicalKeyboardKey.digit1): () => _pick(DiffViewerMode.sideBySide),
          if (_canSlide)
            const SingleActivator(LogicalKeyboardKey.digit2): () => _pick(DiffViewerMode.slider),
          if (_hasDiff)
            const SingleActivator(LogicalKeyboardKey.digit3): () => _pick(DiffViewerMode.diffOnly),
          const SingleActivator(LogicalKeyboardKey.digit0): _fit,
          const SingleActivator(LogicalKeyboardKey.keyA, includeRepeats: false): _approve,
          const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, includeRepeats: false): _undo,
        },
        child: FocusScope(
          autofocus: true,
          child: Focus(
            autofocus: true,
            child: Column(
              mainAxisSize: MainAxisSize.max,
              children: [
                _header(context),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: _body(context),
                  ),
                ),
                if (widget.captures.length > 1 || widget.onApprove != null) _footer(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Below this the ways of comparing go under the title.
  static const _narrow = 860.0;

  Widget _header(BuildContext context) {
    final c = context.fuzz;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.border, width: 0.5)),
      ),
      child: LayoutBuilder(builder: (context, box) {
        final wide = box.maxWidth >= _narrow;
        final title = Row(
          children: [
            Expanded(child: _title(context)),
            const SizedBox(width: 12),
            if (wide) ...[_modes(), const SizedBox(width: 4)],
            if (_mode != DiffViewerMode.slider)
              ValueListenableBuilder(
                valueListenable: _zoom,
                builder: (_, zoom, _) => IconButton(
                  key: const Key('viewer-fit'),
                  tooltip: 'Show the whole page (0)',
                  icon: const Icon(Icons.fit_screen_outlined, size: 18),
                  onPressed: zoom.isIdentity() ? null : _fit,
                ),
              ),
            const HelpButton(HelpTopic.capture),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
        return wide
            ? title
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  title,
                  const SizedBox(height: 8),
                  SingleChildScrollView(scrollDirection: Axis.horizontal, child: _modes()),
                ],
              );
      }),
    );
  }

  Widget _title(BuildContext context) {
    final c = context.fuzz;
    final capture = _capture;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          capture.name,
          key: const Key('viewer-title'),
          style: FuzzText.title.copyWith(color: c.textPrimary),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            if (capture.verdict case final verdict?) ...[
              VerdictBadge.visual(context, verdict),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                whereLabel(capture.stepIndex, capture.viewport, capture.variant),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: FuzzText.caption.copyWith(color: c.textSecondary),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _modes() => SegmentedButton<DiffViewerMode>(
        segments: [
          const ButtonSegment(
            value: DiffViewerMode.sideBySide,
            tooltip: '1',
            label: Text('Side-by-side'),
            icon: Icon(Icons.view_column_outlined, size: 16),
          ),
          ButtonSegment(
            value: DiffViewerMode.slider,
            tooltip: _canSlide ? '2' : 'There is no baseline to slide over',
            label: const Text('Slider'),
            icon: const Icon(Icons.compare_outlined, size: 16),
            enabled: _canSlide,
          ),
          ButtonSegment(
            value: DiffViewerMode.diffOnly,
            tooltip: _hasDiff ? '3' : 'There is nothing to compare it with',
            label: const Text('Diff'),
            icon: const Icon(Icons.gradient_outlined, size: 16),
            enabled: _hasDiff,
          ),
        ],
        selected: {_mode},
        showSelectedIcon: false,
        onSelectionChanged: (s) => _pick(s.first),
      );

  /// Where the viewer is among the captures, and the button that approves
  /// the one shown.
  Widget _footer(BuildContext context) {
    final c = context.fuzz;
    final n = widget.captures.length;
    final key = _capture.key;
    final approved = _approved.contains(key);
    final viewports = widget.captures.where((x) => x.key == key).length;
    final muted = FuzzText.caption.copyWith(color: c.textMuted);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.border, width: 0.5)),
      ),
      child: Row(
        children: [
          if (n > 1) ...[
            IconButton(
              tooltip: 'Previous (←)',
              icon: const Icon(Icons.arrow_back, size: 18),
              onPressed: _index == 0 ? null : () => _move(-1),
            ),
            Text('${_index + 1} of $n',
                key: const Key('viewer-place'),
                style: FuzzText.label.copyWith(color: c.textPrimary)),
            IconButton(
              tooltip: 'Next (→)',
              icon: const Icon(Icons.arrow_forward, size: 18),
              onPressed: _index == n - 1 ? null : () => _move(1),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: _error != null
                ? Text(_error!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: FuzzText.caption.copyWith(color: c.dangerText))
                : Text(
                    [
                      if (n > 1) '← and → move between captures',
                      if (widget.onApprove != null && !_allApproved) 'A approves the one shown',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: muted,
                  ),
          ),
          if (widget.onApprove != null) ...[
            const SizedBox(width: 12),
            if (_approved.isNotEmpty) ...[
              Text(
                _allApproved && n > 1 ? 'All approved' : '${_approved.length} approved',
                style: _allApproved ? FuzzText.label.copyWith(color: c.successText) : muted,
              ),
              if (widget.onUndo != null)
                Tooltip(
                  message: 'Takes back the last approval (⌘Z)',
                  child: TextButton(
                    key: const Key('viewer-undo'),
                    onPressed: _approving ? null : _undo,
                    child: const Text('Undo'),
                  ),
                ),
              const SizedBox(width: 12),
            ],
            if (_allApproved)
              FilledButton(
                key: const Key('viewer-done'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Done'),
              )
            else
              FilledButton.icon(
                key: const Key('viewer-approve'),
                onPressed: approved || _approving ? null : _approve,
                icon: const Icon(Icons.check, size: 18),
                label: Text(approved
                    ? 'Approved'
                    : viewports > 1
                        ? 'Approve its $viewports viewports'
                        : 'Approve'),
              ),
          ],
        ],
      ),
    );
  }

  Widget _body(BuildContext context) => switch (_mode) {
        DiffViewerMode.sideBySide => _sideBySide(context),
        DiffViewerMode.slider => _sliderOverlay(context),
        DiffViewerMode.diffOnly =>
          _labeledPanel(context, 'Diff', _capture.diffPath!, _hasDiff),
      };

  Widget _sideBySide(BuildContext context) {
    final panels = <Widget>[
      if (_capture.baselinePath case final path?)
        _labeledPanel(context, 'Baseline', path, _hasBaseline),
      _labeledPanel(context, 'Capture', _capture.path, _hasCapture),
      if (_capture.diffPath case final path?) _labeledPanel(context, 'Diff', path, _hasDiff),
    ];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < panels.length; i++) ...[
          Expanded(child: panels[i]),
          if (i < panels.length - 1) const SizedBox(width: 12),
        ],
      ],
    );
  }

  Widget _sliderOverlay(BuildContext context) {
    final c = context.fuzz;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Drag the divider, or press ⇧← and ⇧→: the baseline is on its left, the capture on its right.',
            style: FuzzText.caption.copyWith(color: c.textMuted)),
        const SizedBox(height: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final room = constraints.biggest;
              final dividerX = (w * _slider).clamp(0.0, w);
              return Container(
                decoration: BoxDecoration(
                  color: c.surface1,
                  borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
                  border: Border.all(color: c.border, width: 0.5),
                ),
                clipBehavior: Clip.antiAlias,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (d) {
                    setState(() {
                      _slider = (d.localPosition.dx / w).clamp(0.0, 1.0);
                    });
                  },
                  onTapDown: (d) {
                    setState(() {
                      _slider = (d.localPosition.dx / w).clamp(0.0, 1.0);
                    });
                  },
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _picture(_capture.path, room),
                      ClipRect(
                        clipper: _LeftClipper(dividerX),
                        child: _picture(_capture.baselinePath!, room),
                      ),
                      Positioned(
                        left: dividerX - 1,
                        top: 0,
                        bottom: 0,
                        child: IgnorePointer(
                          child: Container(
                            width: 2,
                            color: c.accentFill,
                          ),
                        ),
                      ),
                      Positioned(
                        left: dividerX - 14,
                        top: 0,
                        bottom: 0,
                        child: Center(
                          child: IgnorePointer(
                            child: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: c.accentFill,
                                shape: BoxShape.circle,
                                border:
                                    Border.all(color: c.onAccent, width: 2),
                              ),
                              child: Icon(Icons.swap_horiz,
                                  size: 16, color: c.onAccent),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 8,
                        top: 8,
                        child: _cornerTag(context, 'Baseline'),
                      ),
                      Positioned(
                        right: 8,
                        top: 8,
                        child: _cornerTag(context, 'Capture'),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _cornerTag(BuildContext context, String text) {
    final c = context.fuzz;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.surface2.withValues(alpha: 0.85),
        borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Text(text,
          style: FuzzText.caption
              .copyWith(color: c.textPrimary, fontWeight: FontWeight.w500)),
    );
  }

  /// A picture with its name and file, zoomed and panned with the others
  /// beside it. The difference says how to read its colours.
  Widget _labeledPanel(
      BuildContext context, String label, String path, bool exists) {
    final c = context.fuzz;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 28,
          child: Row(
            children: [
              Text(label, style: FuzzText.label.copyWith(color: c.textMuted)),
              const SizedBox(width: 8),
              Expanded(
                child: label == 'Diff'
                    ? Tooltip(
                        message: _diffLegend,
                        child: Text(_diffLegend,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FuzzText.caption.copyWith(color: c.textMuted)),
                      )
                    : const SizedBox.shrink(),
              ),
              if (exists) RevealPath(path: path),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: c.surface1,
              borderRadius: const BorderRadius.all(FuzzSpace.badgeRadius),
              border: Border.all(color: c.border, width: 0.5),
            ),
            clipBehavior: Clip.antiAlias,
            child: !exists
                ? Center(
                    child: Text(missingPicture,
                        style: FuzzText.caption.copyWith(color: c.dangerText)))
                : LayoutBuilder(
                    builder: (context, box) => InteractiveViewer(
                      key: ValueKey(path),
                      transformationController: _zoom,
                      maxScale: _maxScale(box.biggest),
                      child: _picture(path, box.biggest),
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  static const _diffLegend = 'Black: unchanged. Bright: changed.';

  /// Far enough to read a long page, which starts out small.
  double _maxScale(Size room) {
    final frame = _frame;
    if (frame == null) return 6;
    return math.max(6, 2 / math.min(room.width / frame.width, room.height / frame.height));
  }
}

class _LeftClipper extends CustomClipper<Rect> {
  _LeftClipper(this.x);
  final double x;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, x, size.height);

  @override
  bool shouldReclip(covariant _LeftClipper old) => old.x != x;
}
