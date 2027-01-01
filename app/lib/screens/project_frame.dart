import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../help/help.dart';
import '../help/help_panel.dart';
import '../state/appearance.dart';
import '../state/sidebar.dart';
import '../theme/fuzzmark_tokens.dart';
import 'project_sidebar.dart';


/// A screen in the frame, with what the frame shows around it. It appears
/// at once: the sidebar and top bar stay where they are.
class FrameRoute extends PageRouteBuilder<void> {
  /// One of the sidebar's own screens.
  FrameRoute.section(FrameSection section, {required this.help, required WidgetBuilder builder})
      : isSection = true,
        _section = (() => section),
        label = section.label,
        working = false,
        super(
          pageBuilder: (context, _, _) => builder(context),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        );

  /// A screen opened from another, named [label] in the breadcrumb.
  FrameRoute.item({
    required FrameSection Function() section,
    required this.label,
    required this.help,
    required WidgetBuilder builder,
    this.working = false,
  })  : isSection = false,
        _section = section,
        super(
          pageBuilder: (context, _, _) => builder(context),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        );

  final bool isSection;
  final String label;
  final HelpTopic help;

  /// A builder or results: the sidebar starts out shrunk.
  final bool working;
  final FrameSection Function() _section;

  /// The sidebar section the screen belongs to. Asked for each time, since
  /// whether a test is a journey is known only once the engine has said.
  FrameSection get section => _section();
}

/// Keeps a screen from being left while [reason] is set: the breadcrumb,
/// the sidebar, ⌘[, and ⌘K all say why instead.
class LeaveGuard extends StatelessWidget {
  const LeaveGuard({super.key, required this.reason, required this.child});

  final String? reason;
  final Widget child;

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: reason == null,
        onPopInvokedWithResult: (popped, _) {
          final why = reason;
          if (popped || why == null) return;
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(SnackBar(content: Text(why)));
        },
        child: child,
      );
}

/// The title and actions at the head of a screen in the frame.
class ScreenHeader extends StatelessWidget {
  const ScreenHeader({
    super.key,
    required this.title,
    this.busy = false,
    this.actions = const [],
    this.narrow = 380,
  });

  final String title;
  final bool busy;
  final List<Widget> actions;

  /// Below this width the actions go under the title.
  final double narrow;

  @override
  Widget build(BuildContext context) => actions.isEmpty
      ? _row(context, actions)
      : LayoutBuilder(
          builder: (context, box) => box.maxWidth >= narrow
              ? _row(context, actions)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _row(context, const []),
                    const SizedBox(height: FuzzSpace.sm),
                    Wrap(
                      runSpacing: FuzzSpace.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: actions,
                    ),
                  ],
                ),
        );

  Widget _row(BuildContext context, List<Widget> actions) {
    final c = context.fuzz;
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            overflow: TextOverflow.ellipsis,
            style: FuzzText.title.copyWith(color: c.textPrimary),
          ),
        ),
        if (busy)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.md),
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: c.accentFill),
            ),
          ),
        ...actions,
      ],
    );
  }
}

/// [ScreenHeader] in a strip across the top of a builder.
class ScreenHeaderBar extends StatelessWidget {
  const ScreenHeaderBar({super.key, required this.header});

  final ScreenHeader header;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.lg),
      decoration: BoxDecoration(
        color: c.surface2,
        border: Border(bottom: BorderSide(color: c.border, width: 0.5)),
      ),
      child: header,
    );
  }
}

/// The frame every screen of a project sits in: the breadcrumb, Help, and
/// appearance across the top, the sidebar on the left, and the screen.
class ProjectFrame extends ConsumerStatefulWidget {
  const ProjectFrame({
    super.key,
    required this.projectName,
    required this.home,
    required this.sectionRoute,
    required this.counts,
    required this.attention,
    required this.wentWrong,
    required this.scanBox,
    required this.onProjects,
    required this.onBack,
    required this.onJump,
  });

  final String projectName;

  /// The section the frame opens on, and the project's own screen.
  final FrameSection home;
  final FrameRoute Function(FrameSection) sectionRoute;
  final Map<FrameSection, int> counts;
  final int attention;
  final bool wentWrong;
  final Widget Function(bool shrunk) scanBox;

  /// Goes to the projects screen.
  final VoidCallback onProjects;

  /// Goes back from the frame's first screen.
  final VoidCallback onBack;

  /// Opens the search over the project.
  final VoidCallback onJump;

  @override
  ConsumerState<ProjectFrame> createState() => ProjectFrameState();
}

class ProjectFrameState extends ConsumerState<ProjectFrame> {
  final _navigator = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  late final _observer = _StackObserver(_stackChanged);

  List<FrameRoute> get _stack => _observer.stack;

  NavigatorState get _nav => _navigator.currentState!;

  /// Shows messages over the screen on view, clear of the sidebar and its
  /// scan box.
  ScaffoldMessengerState get messenger => _messenger.currentState!;

  /// The screen on view.
  FrameRoute? get top => _stack.lastOrNull;

  /// The section screen at or under the one on view.
  FrameSection? get root => _stack.where((r) => r.isSection).lastOrNull?.section;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  void _stackChanged() {
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else if (mounted) {
      setState(() {});
    }
  }

  /// ⌘[ goes back and ⌘K opens Jump to wherever the focus is, unless a
  /// dialog is open.
  bool _onKey(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    final action = switch (event.logicalKey) {
      LogicalKeyboardKey.bracketLeft => back,
      LogicalKeyboardKey.keyK => widget.onJump,
      _ => null,
    };
    if (event is! KeyDownEvent ||
        action == null ||
        !keys.isMetaPressed ||
        keys.isShiftPressed ||
        keys.isControlPressed ||
        !(ModalRoute.isCurrentOf(context) ?? true)) {
      return false;
    }
    action();
    return true;
  }

  Future<void> push(FrameRoute route) => _nav.push(route);

  /// Closes the screen on view, for a screen that is done.
  void close() => _nav.pop();

  /// Goes back one screen; from the first, out of the project.
  void back() {
    final route = top;
    if (route == null || !_mayLeave([route])) return;
    if (_stack.length > 1) {
      _nav.pop();
    } else {
      widget.onBack();
    }
  }

  void _toProjects() {
    if (_mayLeave(_stack)) widget.onProjects();
  }

  /// Leaves what is open and shows [section]. Going to a section already
  /// passed through returns to it, so the way back never grows.
  /// False when what is open can't be left; it has then said why.
  bool goTo(FrameSection section) {
    final items = _stack.reversed.takeWhile((r) => !r.isSection).toList();
    if (!_mayLeave(items)) return false;
    _nav.popUntil((r) => r is FrameRoute && r.isSection);
    if (top?.section == section) return true;
    if (_stack.any((r) => r.isSection && r.section == section)) {
      _nav.popUntil((r) => r is FrameRoute && r.isSection && r.section == section);
    } else {
      _nav.push(widget.sectionRoute(section));
    }
    return true;
  }

  void _backTo(FrameRoute route) {
    final above = _stack.reversed.takeWhile((r) => r != route).toList();
    if (_mayLeave(above)) _nav.popUntil((r) => r == route);
  }


  /// Whether every one of [routes], the top one first, can be left; one
  /// that can't says why.
  bool _mayLeave(Iterable<FrameRoute> routes) {
    for (final r in routes) {
      if (r.popDisposition == RoutePopDisposition.doNotPop) {
        r.onPopInvokedWithResult(false, null);
        return false;
      }
    }
    return true;
  }

  List<_Crumb> _crumbs() {
    final trail = _stack.reversed.takeWhile((r) => !r.isSection).toList().reversed.toList();
    final section = trail.isEmpty ? root ?? widget.home : trail.first.section;
    return [
      _Crumb('projects', 'Projects', _toProjects),
      _Crumb('project', widget.projectName, () => goTo(widget.home)),
      _Crumb('section', section.label, () => goTo(section)),
      for (final (i, r) in trail.indexed) _Crumb('item-$i', r.label, () => _backTo(r)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final working = top?.working ?? false;
    final shrunk = ref.watch(sidebarProvider).on(working: working);
    final trail = _stack.reversed.takeWhile((r) => !r.isSection);
    return Scaffold(
      backgroundColor: c.surface0,
      body: Column(
        children: [
          _TopBar(
            crumbs: _crumbs(),
            help: top?.help ?? HelpTopic.project,
            onJump: widget.onJump,
          ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ProjectSidebar(
                  shrunk: shrunk,
                  current: trail.isEmpty ? root ?? widget.home : trail.last.section,
                  counts: widget.counts,
                  attention: widget.attention,
                  wentWrong: widget.wentWrong,
                  onSelect: goTo,
                  onToggle: () =>
                      ref.read(sidebarProvider.notifier).set(!shrunk, working: working),
                  scanBox: widget.scanBox(shrunk),
                ),
                Expanded(
                  key: const ValueKey('frame-screen'),
                  child: ScaffoldMessenger(
                    key: _messenger,
                    child: Navigator(
                      key: _navigator,
                      observers: [_observer],
                      onGenerateRoute: (_) => widget.sectionRoute(widget.home),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Keeps the frame's screens in order, the one on view last.
class _StackObserver extends NavigatorObserver {
  _StackObserver(this.onChange);

  final VoidCallback onChange;
  final stack = <FrameRoute>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! FrameRoute) return;
    stack.add(route);
    onChange();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _gone(route);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _gone(route);

  void _gone(Route<dynamic> route) {
    if (stack.remove(route)) onChange();
  }
}

class _Crumb {
  const _Crumb(this.id, this.label, this.open);

  final String id;
  final String label;
  final VoidCallback open;
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.crumbs, required this.help, required this.onJump});

  final List<_Crumb> crumbs;
  final HelpTopic help;
  final VoidCallback onJump;

  /// Below this width the Jump to box is only its icon, to leave room for
  /// the breadcrumb.
  static const _narrow = 900.0;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.lg),
      decoration: BoxDecoration(
        color: c.surface2,
        border: Border(bottom: BorderSide(color: c.border, width: 0.5)),
      ),
      child: LayoutBuilder(
        builder: (context, box) => Row(
          children: [
            Image.asset('assets/logo.png', width: 26, height: 26, excludeFromSemantics: true),
            const SizedBox(width: FuzzSpace.sm),
            Expanded(
              child: Row(
                key: const Key('breadcrumb'),
                children: [
                  for (final (i, crumb) in crumbs.indexed) ...[
                    if (i > 0) Text('/', style: FuzzText.heading.copyWith(color: c.borderStrong)),
                    if (i < crumbs.length - 1)
                      Flexible(
                        child: TextButton(
                          key: Key('crumb-${crumb.id}'),
                          style: TextButton.styleFrom(
                            foregroundColor: c.textMuted,
                            minimumSize: Size.zero,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                            textStyle: FuzzText.heading,
                          ),
                          onPressed: crumb.open,
                          child: Text(crumb.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                      )
                    else
                      Flexible(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text(
                            crumb.label,
                            key: const Key('crumb-current'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: FuzzText.heading.copyWith(color: c.textPrimary),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: FuzzSpace.sm),
            _JumpBox(onPressed: onJump, small: box.maxWidth < _narrow),
            const SizedBox(width: FuzzSpace.sm),
            const AppearanceMenu(),
            HelpButton(help),
          ],
        ),
      ),
    );
  }
}

/// Opens the search over the project, and says which keys do.
class _JumpBox extends StatelessWidget {
  const _JumpBox({required this.onPressed, required this.small});

  final VoidCallback onPressed;
  final bool small;

  @override
  Widget build(BuildContext context) {
    const key = Key('jump-open');
    if (small) {
      return IconButton(
        key: key,
        tooltip: 'Jump to (⌘K)',
        icon: const Icon(Icons.search),
        onPressed: onPressed,
      );
    }
    final c = context.fuzz;
    return SizedBox(
      width: 260,
      height: 34,
      child: OutlinedButton(
        key: key,
        style: OutlinedButton.styleFrom(
          backgroundColor: c.surface1,
          foregroundColor: c.textMuted,
          padding: const EdgeInsets.symmetric(horizontal: FuzzSpace.md),
          textStyle: FuzzText.label,
        ),
        onPressed: onPressed,
        child: Row(
          children: [
            const Icon(Icons.search, size: 16),
            const SizedBox(width: FuzzSpace.sm),
            const Expanded(
              child: Text(
                'Jump to a page, test, or run',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: FuzzSpace.sm),
            Text('⌘K', style: FuzzText.caption.copyWith(color: c.textMuted)),
          ],
        ),
      ),
    );
  }
}
