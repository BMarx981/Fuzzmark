import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../state/providers.dart';
import '../theme/fuzzmark_tokens.dart';
import '../theme/fuzzmark_widgets.dart';

class TestBuilderScreen extends ConsumerStatefulWidget {
  const TestBuilderScreen({
    super.key,
    required this.project,
    required this.onClose,
    required this.onProjectUpdated,
    this.initialPageUrl,
    this.onRunTest,
    this.returnLabel = 'Back to project',
  });

  final FuzzmarkProject project;

  /// The page to start on, as if the user had picked it from the list.
  final String? initialPageUrl;
  final VoidCallback onClose;
  final ValueChanged<FuzzmarkProject> onProjectUpdated;

  /// Runs a saved test, by its project path. When set, saving offers
  /// "Run now", which closes the builder and calls this.
  final ValueChanged<String>? onRunTest;

  /// The button that closes the builder after a save, named for where it
  /// returns to.
  final String returnLabel;

  @override
  ConsumerState<TestBuilderScreen> createState() => _TestBuilderScreenState();
}

class _TestBuilderScreenState extends ConsumerState<TestBuilderScreen> {
  final _pagesScroll = ScrollController();
  List<ScannedPage>? _pages;
  ScannedPage? _selectedPage;
  bool _loadingPages = false;
  bool _extracting = false;
  bool _saving = false;
  String? _error;

  List<ExtractedField> _fields = const [];
  Map<String, List<FieldSuggestion>> _suggestions = const {};
  final Map<String, TextEditingController> _values = {};

  /// Checkboxes and radios to set, by selector: `check` or `uncheck`.
  final Map<String, String> _toggles = {};

  List<ExtractedCta> _ctas = const [];
  final Set<String> _selectedCtas = {};

  /// The one field with an expected outcome, and the value it was set for.
  /// Typing a different value clears it; the engine judges one field per
  /// submit, so setting it on another field moves it there.
  String? _expectSelector;
  String? _expectOutcome;
  String? _expectValue;

  final List<_CheckDraft> _checks = [];

  @override
  void initState() {
    super.initState();
    _loadPages();
  }

  @override
  void dispose() {
    _pagesScroll.dispose();
    for (final c in _values.values) {
      c.dispose();
    }
    for (final check in _checks) {
      check.input.dispose();
    }
    super.dispose();
  }

  void _setExpect(String selector, String? outcome) {
    if (outcome == null) {
      if (_expectSelector == selector) _expectSelector = null;
      return;
    }
    final moved = _expectSelector != null && _expectSelector != selector;
    _expectSelector = selector;
    _expectOutcome = outcome;
    _expectValue = _values[selector]?.text ?? '';
    if (moved) {
      _showSnack('Expected outcome moved to this field: one field at a time');
    }
  }

  void _onValueEdited(String selector) {
    if (_expectSelector == selector &&
        _values[selector]?.text != _expectValue) {
      _expectSelector = null;
    }
  }

  Future<void> _loadPages() async {
    setState(() {
      _loadingPages = true;
      _error = null;
    });
    try {
      final pages = await ref.read(apiProvider).listScannedPages(widget.project.path);
      if (!mounted) return;
      setState(() {
        _pages = pages;
        _loadingPages = false;
      });
      _startOnInitialPage(pages);
    } on EngineApiException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError(e.toString());
    } finally {
      if (mounted) setState(() => _loadingPages = false);
    }
  }

  void _startOnInitialPage(List<ScannedPage> pages) {
    final index = pages.indexWhere((p) => p.url == widget.initialPageUrl);
    if (index < 0) return;
    _pickPage(pages[index]);
    // Rows are equally tall, so scrolling as far through the list as the page
    // is brings its row into view.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pagesScroll.hasClients || pages.length < 2) return;
      _pagesScroll.jumpTo(_pagesScroll.position.maxScrollExtent *
          index /
          (pages.length - 1));
    });
  }

  Future<void> _pickPage(ScannedPage page) async {
    setState(() {
      _selectedPage = page;
      _extracting = true;
      _fields = const [];
      _suggestions = const {};
      _ctas = const [];
      _selectedCtas.clear();
      _toggles.clear();
      _expectSelector = null;
      _error = null;
      for (final c in _values.values) {
        c.dispose();
      }
      _values.clear();
    });
    try {
      final fields = await ref.read(apiProvider).extractFields(
        projectPath: widget.project.path,
        url: page.url,
      );
      final suggestions = fields.isEmpty
          ? <String, List<FieldSuggestion>>{}
          : await ref.read(apiProvider).suggestFields(
              projectPath: widget.project.path,
              fields: fields,
            );
      final ctas = page.ctas.isNotEmpty
          ? page.ctas
          : await ref.read(apiProvider).extractCtas(
              projectPath: widget.project.path,
              url: page.url,
            );
      if (!mounted) return;
      setState(() {
        _fields = fields;
        _suggestions = suggestions;
        _ctas = ctas;
        for (final f in fields) {
          _values[f.selector] = TextEditingController();
        }
      });
    } on EngineApiException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError(e.toString());
    } finally {
      if (mounted) setState(() => _extracting = false);
    }
  }

  Future<void> _saveTest() async {
    final page = _selectedPage;
    if (page == null) return;
    final filled = _filledFields();
    if (filled.isEmpty && _toggles.isEmpty && _selectedCtas.isEmpty) {
      _showSnack('Fill a field or pick a CTA to click before saving');
      return;
    }
    if (_expectSelector != null && _selectedCtas.isEmpty) {
      _showSnack('An expected outcome is judged after a submit: '
          'pick the form\'s submit button under CTAs');
      return;
    }
    final checkSteps = <Map<String, Object>>[];
    for (final check in _checks) {
      final step = check.toStep();
      if (step == null) {
        _showSnack('Fill in every check, or remove the empty one');
        return;
      }
      checkSteps.add(step);
    }
    final draft = await showDialog<_SaveTestDraft>(
      context: context,
      builder: (_) => _SaveTestDialog(initialName: _defaultName(page)),
    );
    if (draft == null) return;
    final captureName =
        draft.captureName.isEmpty ? captureNameFor(draft.name) : draft.captureName;
    final test = {
      'name': draft.name,
      'flow': [
        {'kind': 'visit', 'url': page.url},
        for (final f in _fields)
          if (_toggles[f.selector] case final action?)
            {'kind': 'interact', 'selector': f.selector, 'action': action}
          else if (filled[f.selector] case final value?)
            {
              'kind': 'fill',
              'selector': f.selector,
              'value': value,
              if (f.selector == _expectSelector) 'expect': _expectOutcome,
            },
        if (draft.waitSeconds != null)
          {'kind': 'wait', 'seconds': draft.waitSeconds},
        for (final cta in _ctas)
          if (_selectedCtas.contains(cta.selector))
            {'kind': 'interact', 'selector': cta.selector, 'action': 'click'},
        ...checkSteps,
        {'kind': 'capture', 'name': captureName},
      ],
      if (draft.novalidate) 'novalidate': true,
    };
    setState(() => _saving = true);
    try {
      final saved = await ref.read(apiProvider).saveTest(
        projectPath: widget.project.path,
        test: test,
        filename: draft.filename.isEmpty ? null : draft.filename,
      );
      if (!mounted) return;
      widget.onProjectUpdated(saved.project);
      setState(() => _saving = false);
      final runNow = await showDialog<bool>(
        context: context,
        builder: (_) => _SavedDialog(
          name: draft.name,
          testPath: saved.testPath,
          returnLabel: widget.returnLabel,
          canRun: widget.onRunTest != null,
        ),
      );
      if (!mounted) return;
      widget.onClose();
      if (runNow == true) widget.onRunTest?.call(saved.testPath);
    } on EngineApiException catch (e) {
      _setError(e.message);
    } catch (e) {
      _setError(e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Map<String, String> _filledFields() {
    final out = <String, String>{};
    for (final f in _fields) {
      final v = _values[f.selector]?.text ?? '';
      if (v.isNotEmpty || f.selector == _expectSelector) out[f.selector] = v;
    }
    return out;
  }

  String _defaultName(ScannedPage page) {
    final uri = Uri.tryParse(page.url);
    final segments =
        uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? const <String>[];
    final slug = segments.isEmpty ? 'home' : segments.last;
    return '$slug-smoke';
  }

  void _setError(String message) {
    if (!mounted) return;
    setState(() => _error = message);
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final busy = _loadingPages || _extracting || _saving;
    return Scaffold(
      backgroundColor: c.surface0,
      appBar: AppBar(
        backgroundColor: c.surface2,
        foregroundColor: c.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: c.border, width: 0.5)),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: busy ? null : widget.onClose,
        ),
        title: Text('New test — ${widget.project.name}',
            style: FuzzText.title.copyWith(color: c.textPrimary)),
        actions: [
          if (busy)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: c.accentFill),
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: FuzzErrorBanner(
                message: _error!,
                onDismiss: () => setState(() => _error = null),
              ),
            ),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 320,
                  child: Container(
                    decoration: BoxDecoration(
                      color: c.surface2,
                      border: Border(
                        right: BorderSide(color: c.border, width: 0.5),
                      ),
                    ),
                    child: _pagesPane(context),
                  ),
                ),
                Expanded(child: _fieldsPane(context)),
              ],
            ),
          ),
          _footer(context),
        ],
      ),
    );
  }

  Widget _pagesPane(BuildContext context) {
    final c = context.fuzz;
    if (_loadingPages) {
      return Center(
        child: CircularProgressIndicator(color: c.accentFill),
      );
    }
    final pages = _pages;
    if (pages == null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(
            'Failed to load pages.',
            style: FuzzText.body.copyWith(color: c.textSecondary),
          ),
        ),
      );
    }
    if (pages.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Text(
            'No pages in the saved scan. Run a scan first.',
            style: FuzzText.body.copyWith(color: c.textSecondary),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return ListView.separated(
      controller: _pagesScroll,
      itemCount: pages.length,
      separatorBuilder: (_, _) => Divider(height: 1, color: c.border),
      itemBuilder: (_, i) {
        final p = pages[i];
        final selected = identical(_selectedPage, p) ||
            (_selectedPage != null && _selectedPage!.url == p.url);
        return Material(
          color: selected ? c.accentBg : c.surface2,
          child: ListTile(
            dense: true,
            selected: selected,
            leading: Text(
              'd${p.depth}',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            ),
            title: Text(
              p.title?.isNotEmpty == true ? p.title! : p.url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: FuzzText.body.copyWith(
                color: selected ? c.accentText : c.textPrimary,
                fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
            subtitle: Text(
              p.url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  FuzzText.mono.copyWith(color: c.textMuted, fontSize: 11),
            ),
            trailing: p.ctas.isEmpty ? null : _ctaBadge(context, p.ctas.length),
            enabled: !_extracting && !_saving,
            onTap: () => _pickPage(p),
          ),
        );
      },
    );
  }

  Widget _fieldsPane(BuildContext context) {
    final c = context.fuzz;
    if (_extracting) {
      return Center(child: CircularProgressIndicator(color: c.accentFill));
    }
    if (_selectedPage == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 360,
            child: FuzzStateCard(
              kind: FuzzStateKind.empty,
              title: 'Pick a page',
              message: 'Choose a page on the left to extract its form fields.',
            ),
          ),
        ),
      );
    }
    if (_fields.isEmpty && _ctas.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 360,
            child: FuzzStateCard(
              kind: FuzzStateKind.empty,
              title: 'Nothing actionable',
              message:
                  'No interactive form fields or CTAs found on this page.',
            ),
          ),
        ),
      );
    }
    final children = <Widget>[];
    if (_fields.isNotEmpty) {
      children.add(_sectionHeader(context, 'Fields'));
      for (final f in _fields) {
        children.add(const SizedBox(height: 12));
        children.add(_fieldCard(f));
      }
    }
    if (_ctas.isNotEmpty) {
      if (children.isNotEmpty) children.add(const SizedBox(height: 20));
      children.add(_sectionHeader(context, 'CTAs'));
      for (final c in _ctas) {
        children.add(const SizedBox(height: 8));
        children.add(_ctaCard(c));
      }
    }
    children.add(const SizedBox(height: 20));
    children.add(Row(
      children: [
        _sectionHeader(context, 'Checks after the clicks'),
        const Spacer(),
        TextButton.icon(
          onPressed: _saving
              ? null
              : () => setState(() => _checks.add(_CheckDraft())),
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add check'),
        ),
      ],
    ));
    for (final check in _checks) {
      children.add(const SizedBox(height: 8));
      children.add(_checkCard(check));
    }
    return ListView(
      padding: const EdgeInsets.all(16),
      children: children,
    );
  }

  Widget _ctaBadge(BuildContext context, int count) {
    final c = context.fuzz;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: c.accentBg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        count == 1 ? '1 CTA' : '$count CTAs',
        style: FuzzText.caption
            .copyWith(color: c.accentText, fontWeight: FontWeight.w500),
      ),
    );
  }

  Widget _sectionHeader(BuildContext context, String title) {
    final c = context.fuzz;
    return Text(
      title.toUpperCase(),
      style: FuzzText.label.copyWith(
        color: c.textMuted,
        letterSpacing: 0.8,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  Widget _ctaCard(ExtractedCta cta) {
    final c = context.fuzz;
    final selected = _selectedCtas.contains(cta.selector);
    final label = cta.label?.isNotEmpty == true ? cta.label! : cta.selector;
    final kindChip = cta.kind == 'link' ? 'link' : 'button';
    return Container(
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(
          color: selected ? c.accentFill : c.border,
          width: selected ? 1 : 0.5,
        ),
      ),
      child: InkWell(
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        onTap: cta.disabled || _saving
            ? null
            : () => setState(() {
                  if (selected) {
                    _selectedCtas.remove(cta.selector);
                  } else {
                    _selectedCtas.add(cta.selector);
                  }
                }),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Checkbox(
                value: selected,
                onChanged: cta.disabled || _saving
                    ? null
                    : (v) => setState(() {
                          if (v == true) {
                            _selectedCtas.add(cta.selector);
                          } else {
                            _selectedCtas.remove(cta.selector);
                          }
                        }),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: FuzzText.heading
                                .copyWith(color: c.textPrimary),
                          ),
                        ),
                        Text(
                          cta.disabled ? '$kindChip · disabled' : kindChip,
                          style:
                              FuzzText.caption.copyWith(color: c.textMuted),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cta.selector,
                      style:
                          FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 11),
                    ),
                    if (cta.href != null && cta.href!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        cta.href!,
                        style:
                            FuzzText.mono.copyWith(color: c.textMuted, fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fieldCard(ExtractedField field) {
    final c = context.fuzz;
    final controller = _values[field.selector]!;
    final suggestions = _suggestions[field.selector] ?? const <FieldSuggestion>[];
    final label = field.label?.isNotEmpty == true
        ? field.label!
        : field.name?.isNotEmpty == true
            ? field.name!
            : field.selector;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: FuzzText.heading.copyWith(color: c.textPrimary),
                ),
              ),
              Text(
                '${field.kind}${field.type != null ? "/${field.type}" : ""}',
                style: FuzzText.caption.copyWith(color: c.textMuted),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            field.selector,
            style: FuzzText.mono.copyWith(color: c.textSecondary, fontSize: 11),
          ),
          const SizedBox(height: 8),
          if (_isToggle(field))
            _toggleControl(field)
          else if (_isFile(field))
            Text(
              'Tests don\'t set file inputs.',
              style: FuzzText.caption.copyWith(color: c.textMuted),
            )
          else ...[
            TextField(
              controller: controller,
              enabled: !_saving,
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                hintText: field.validation.required ? 'required' : 'value',
                suffixIcon: controller.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () => setState(() => controller.clear()),
                      ),
              ),
              onChanged: (_) => setState(() => _onValueEdited(field.selector)),
            ),
            const SizedBox(height: 6),
            _expectSelectorRow(field),
            if (suggestions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: suggestions
                    .map((s) => _chip(s, controller, field))
                    .toList(growable: false),
              ),
            ],
          ],
        ],
      ),
    );
  }

  static const _toggleTypes = {'checkbox', 'radio'};

  bool _isToggle(ExtractedField f) =>
      f.kind == 'input' && _toggleTypes.contains(f.type);

  bool _isFile(ExtractedField f) => f.kind == 'input' && f.type == 'file';

  /// Leave, check, or uncheck; a radio can only be selected.
  Widget _toggleControl(ExtractedField field) {
    final radio = field.type == 'radio';
    return Align(
      alignment: Alignment.centerLeft,
      child: SegmentedButton<String>(
        segments: [
          const ButtonSegment(value: '', label: Text('leave')),
          ButtonSegment(value: 'check', label: Text(radio ? 'select' : 'check')),
          if (!radio)
            const ButtonSegment(value: 'uncheck', label: Text('uncheck')),
        ],
        selected: {_toggles[field.selector] ?? ''},
        showSelectedIcon: false,
        onSelectionChanged: _saving
            ? null
            : (s) => setState(() {
                  final action = s.first;
                  if (action.isEmpty) {
                    _toggles.remove(field.selector);
                  } else {
                    _toggles[field.selector] = action;
                  }
                }),
      ),
    );
  }

  Widget _chip(
      FieldSuggestion s, TextEditingController controller, ExtractedField field) {
    final color = _categoryColor(s.category);
    return ActionChip(
      visualDensity: VisualDensity.compact,
      tooltip: s.expect == null
          ? '${s.category}\n${s.label}'
          : '${s.category}\n${s.label}\nexpected ${s.expect}',
      backgroundColor: color.background,
      side: BorderSide(color: color.border),
      label: Text(
        s.label,
        style: FuzzText.caption.copyWith(color: color.foreground),
      ),
      onPressed: _saving
          ? null
          : () => setState(() {
                controller.text = s.value;
                controller.selection = TextSelection.collapsed(
                  offset: controller.text.length,
                );
                _setExpect(field.selector, s.expect);
              }),
    );
  }

  Widget _expectSelectorRow(ExtractedField field) {
    final c = context.fuzz;
    final current = _expectSelector == field.selector ? _expectOutcome : null;
    return Row(
      children: [
        Text('Expected outcome',
            style: FuzzText.caption.copyWith(color: c.textMuted)),
        const SizedBox(width: 8),
        DropdownButton<String?>(
          value: current,
          isDense: true,
          underline: const SizedBox.shrink(),
          style: FuzzText.caption.copyWith(color: c.textPrimary),
          items: const [
            DropdownMenuItem(value: null, child: Text('none')),
            DropdownMenuItem(value: 'accepted', child: Text('accepted')),
            DropdownMenuItem(value: 'rejected', child: Text('rejected')),
          ],
          onChanged: _saving
              ? null
              : (v) => setState(() => _setExpect(field.selector, v)),
        ),
      ],
    );
  }

  Widget _checkCard(_CheckDraft check) {
    final c = context.fuzz;
    final hint = _checkInputLabel[check.check];
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        border: Border.all(color: c.border, width: 0.5),
      ),
      child: Row(
        children: [
          DropdownButton<String>(
            value: check.check,
            isDense: true,
            items: [
              for (final kind in _checkInputLabel.keys)
                DropdownMenuItem(value: kind, child: Text(kind)),
            ],
            onChanged: _saving
                ? null
                : (v) => setState(() => check.check = v ?? check.check),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: hint == null
                ? Text('No console or page errors since the page loaded',
                    style: FuzzText.caption.copyWith(color: c.textSecondary))
                : check.check == 'field_invalid' && _fields.isNotEmpty
                    ? DropdownButton<String>(
                        value: _fields.any((f) => f.selector == check.input.text)
                            ? check.input.text
                            : null,
                        isExpanded: true,
                        isDense: true,
                        hint: const Text('Field'),
                        items: [
                          for (final f in _fields)
                            DropdownMenuItem(
                                value: f.selector, child: Text(f.selector)),
                        ],
                        onChanged: _saving
                            ? null
                            : (v) => setState(() => check.input.text = v ?? ''),
                      )
                    : TextField(
                        controller: check.input,
                        enabled: !_saving,
                        decoration: InputDecoration(
                          isDense: true,
                          border: const OutlineInputBorder(),
                          hintText: hint,
                        ),
                      ),
          ),
          IconButton(
            tooltip: 'Remove check',
            icon: const Icon(Icons.close, size: 18),
            onPressed: _saving
                ? null
                : () => setState(() {
                      _checks.remove(check);
                      check.input.dispose();
                    }),
          ),
        ],
      ),
    );
  }

  Widget _footer(BuildContext context) {
    final c = context.fuzz;
    final filledCount = _filledFields().length + _toggles.length;
    final ctaCount = _selectedCtas.length;
    final canSave = filledCount > 0 || ctaCount > 0;
    final summary = _selectedPage == null
        ? 'Pick a page to begin.'
        : _ctas.isEmpty
            ? '$filledCount of ${_fields.length} fields filled'
            : '$filledCount of ${_fields.length} fields · '
                '$ctaCount of ${_ctas.length} CTAs';
    return Container(
      decoration: BoxDecoration(
        color: c.surface2,
        border: Border(top: BorderSide(color: c.border, width: 0.5)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Text(
            summary,
            style: FuzzText.body.copyWith(color: c.textSecondary),
          ),
          const Spacer(),
          FilledButton.icon(
            onPressed: _saving || !canSave ? null : _saveTest,
            icon: const Icon(Icons.save),
            label: const Text('Save test'),
          ),
        ],
      ),
    );
  }

  _ChipColors _categoryColor(String category) {
    final c = context.fuzz;
    switch (category) {
      case 'security':
        return _ChipColors(
          background: c.dangerBg,
          foreground: c.dangerText,
          border: c.dangerFill,
        );
      case 'boundary':
        return _ChipColors(
          background: c.warningBg,
          foreground: c.warningText,
          border: c.warningText,
        );
      case 'empty':
        return _ChipColors(
          background: c.surface1,
          foreground: c.textSecondary,
          border: c.border,
        );
      case 'format-invalid':
        return _ChipColors(
          background: c.dangerBg,
          foreground: c.dangerText,
          border: c.border,
        );
      case 'format-valid':
        return _ChipColors(
          background: c.accentBg,
          foreground: c.accentText,
          border: c.accentFill,
        );
      case 'i18n':
        return _ChipColors(
          background: c.warningBg,
          foreground: c.warningText,
          border: c.border,
        );
      default:
        return _ChipColors(
          background: c.surface1,
          foreground: c.textSecondary,
          border: c.border,
        );
    }
  }
}

class _ChipColors {
  _ChipColors({
    required this.background,
    required this.foreground,
    required this.border,
  });

  final Color background;
  final Color foreground;
  final Color border;
}

/// The input each expect-step check takes, or null when it takes none.
const _checkInputLabel = <String, String?>{
  'text_visible': 'Text that should be visible',
  'url': 'The URL contains',
  'element_visible': 'CSS selector that should be visible',
  'element_hidden': 'CSS selector that should be hidden',
  'field_invalid': 'CSS selector of the field',
  'response_status': 'Status, e.g. 200 or 4xx',
  'no_console_errors': null,
};

const _checkInputKey = {
  'text_visible': 'text',
  'url': 'value',
  'element_visible': 'selector',
  'element_hidden': 'selector',
  'field_invalid': 'selector',
  'response_status': 'status',
};

class _CheckDraft {
  String check = 'text_visible';
  final TextEditingController input = TextEditingController();

  /// The `expect` step, or null when the check's input is still empty.
  Map<String, Object>? toStep() {
    final key = _checkInputKey[check];
    if (key == null) return {'kind': 'expect', 'check': check};
    final value = input.text.trim();
    if (value.isEmpty) return null;
    return {'kind': 'expect', 'check': check, key: value};
  }
}

class _SaveTestDraft {
  _SaveTestDraft({
    required this.name,
    required this.filename,
    required this.captureName,
    required this.waitSeconds,
    required this.novalidate,
  });

  final String name;
  final String filename;
  final String captureName;
  final num? waitSeconds;
  final bool novalidate;
}

/// The default capture name for a test: its name made filename-safe, the way
/// the engine names its files, so two tests built here never share a baseline.
String captureNameFor(String testName) {
  final cleaned = testName
      .replaceAll(RegExp(r'[^\p{L}\p{N}_.-]', unicode: true), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? 'test' : cleaned;
}

class _SavedDialog extends StatelessWidget {
  const _SavedDialog({
    required this.name,
    required this.testPath,
    required this.returnLabel,
    required this.canRun,
  });

  final String name;
  final String testPath;
  final String returnLabel;
  final bool canRun;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    return AlertDialog(
      title: Text('Saved "$name"'),
      content: Text(testPath, style: FuzzText.mono.copyWith(color: c.textSecondary)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(returnLabel),
        ),
        if (canRun)
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Run now'),
          ),
      ],
    );
  }
}

class _SaveTestDialog extends StatefulWidget {
  const _SaveTestDialog({required this.initialName});

  final String initialName;

  @override
  State<_SaveTestDialog> createState() => _SaveTestDialogState();
}

class _SaveTestDialogState extends State<_SaveTestDialog> {
  late final TextEditingController _name =
      TextEditingController(text: widget.initialName);
  late final TextEditingController _capture =
      TextEditingController(text: captureNameFor(widget.initialName));
  bool _captureEdited = false;
  final TextEditingController _filename = TextEditingController();
  final TextEditingController _wait = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _novalidate = false;

  @override
  void dispose() {
    _name.dispose();
    _filename.dispose();
    _capture.dispose();
    _wait.dispose();
    super.dispose();
  }

  num? _parseWait(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    return num.tryParse(text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Save test'),
      content: SizedBox(
        width: 460,
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _name,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Test name'),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Required' : null,
                onChanged: (v) {
                  if (!_captureEdited) _capture.text = captureNameFor(v.trim());
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _capture,
                decoration: const InputDecoration(
                  labelText: 'Capture name',
                  helperText:
                      'Names the approved screenshot, so no two tests in the project can share one',
                ),
                onChanged: (_) => _captureEdited = true,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _wait,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Wait after filling, in seconds (optional)',
                  helperText:
                      'For forms with time-based spam checks, e.g. Drupal Honeypot (5 s)',
                ),
                validator: (v) {
                  if ((v ?? '').trim().isEmpty) return null;
                  final n = _parseWait(v!);
                  return (n == null || n <= 0) ? 'Enter a number above 0' : null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _filename,
                decoration: const InputDecoration(
                  labelText: 'Filename (optional)',
                  hintText: 'tests/<name>.json',
                ),
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _novalidate,
                onChanged: (v) => setState(() => _novalidate = v),
                title: const Text('Bypass browser validation'),
                subtitle: const Text(
                    'Turns off the browser\'s own form checks so the value '
                    'reaches the server and its validation is tested.'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            Navigator.of(context).pop(_SaveTestDraft(
              name: _name.text.trim(),
              filename: _filename.text.trim(),
              captureName: _capture.text.trim(),
              waitSeconds: _parseWait(_wait.text),
              novalidate: _novalidate,
            ));
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
