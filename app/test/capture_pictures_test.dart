// Small pictures of captures in the results grid, and pictures that are
// read again after a run writes over them (item 24, step 4).

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/capture_card.dart';
import 'package:fuzzmark_app/screens/results_data.dart';
import 'package:fuzzmark_app/screens/variant_grid.dart';
import 'package:fuzzmark_app/theme.dart';
import 'package:fuzzmark_app/theme/fuzzmark_verdicts.dart';

late Directory _dir;

Future<File> _png(String name, Color color, {int width = 640, int height = 360}) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return File('${_dir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List());
}

/// Lets pictures be read from disk, which fake time doesn't.
Future<void> _loadPictures(WidgetTester tester) async {
  for (var i = 0; i < 25; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await tester.pump();
  }
}

Future<Color> _colorOf(WidgetTester tester, Finder within) async {
  final image = tester
      .widget<RawImage>(find.descendant(of: within, matching: find.byType(RawImage)).first)
      .image!;
  final data = (await tester.runAsync(image.toByteData))!;
  return Color.fromARGB(255, data.getUint8(0), data.getUint8(1), data.getUint8(2));
}

Map<String, Object?> _entry(String name, int step, String verdict, {String? variant, String? viewport}) => {
      'name': name,
      'step_index': step,
      'capture_path': '/missing/$name.png',
      'verdict': verdict,
      'variant': ?variant,
      'viewport': ?viewport,
    };

ResultsData _data(List<Map<String, Object?>> entries, {List<Map<String, Object?>> outcomes = const []}) =>
    ResultsData.fromReport(RunReport.fromJson({
      'report_dir': '/r',
      'report': {'entries': entries, 'outcomes': outcomes},
    }));

Map<String, Object?> _submitted(int at, {String? variant}) => {
      'step_index': 1,
      'selector': '#email',
      'expected': 'accepted',
      'outcome': 'accepted',
      'verdict': 'pass',
      'submit_index': at,
      'variant': ?variant,
    };

GridRowView _row(String id, {String status = 'ran', String? stop}) => GridRowView(
    id: id, control: id == controlVariant, status: status, statusStep: 3, stopScreenshot: stop);

void main() {
  setUp(() async => _dir = await Directory.systemTemp.createTemp('fuzzmark-captures-'));
  tearDown(() => _dir.delete(recursive: true));

  testWidgets('a capture written over by a new run shows as it is now', (tester) async {
    const green = Color(0xFF00AA00), red = Color(0xFFAA0000);
    final file = (await tester.runAsync(() => _png('page', green)))!;
    Widget card() => MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: CaptureCard(
              capture: ResultCapture(name: 'page', stepIndex: 1, path: file.path),
              onOpen: (_) {},
            ),
          ),
        );
    await tester.pumpWidget(card());
    await _loadPictures(tester);
    expect(await _colorOf(tester, find.byType(CaptureCard)), green);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await _png('page', red);
      await file.setLastModified(DateTime.now().add(const Duration(seconds: 5)));
    });
    await tester.pumpWidget(card());
    await _loadPictures(tester);
    expect(await _colorOf(tester, find.byType(CaptureCard)), red);
  });

  test('a row shows the capture after its submit, or else its last', () {
    final flow = [
      for (final variant in [null, 'blank']) ...[
        _entry('filled', 2, 'layout-break', variant: variant),
        _entry('sent', 4, 'pass', variant: variant),
        _entry('later', 6, 'pass', variant: variant),
      ],
    ];
    Map<String, String> shown(ResultsData d) =>
        {for (final e in d.rowCaptures.entries) e.key: e.value.name};
    expect(shown(_data(flow, outcomes: [_submitted(3)])), {'default': 'sent', 'blank': 'sent'},
        reason: 'the flow is the same, so a row nothing judged goes by the others');
    expect(shown(_data(flow, outcomes: [_submitted(3), _submitted(5, variant: 'blank')])),
        {'default': 'sent', 'blank': 'later'});
    expect(shown(_data(flow)), {'default': 'later', 'blank': 'later'});
    expect(shown(_data(flow, outcomes: [_submitted(7)])), {'default': 'later', 'blank': 'later'});
  });

  test('of a capture\'s viewports a row shows the one that compares worst', () {
    final data = _data([
      _entry('sent', 4, 'pass', viewport: 'desktop'),
      _entry('sent', 4, 'size-shift', viewport: 'phone'),
    ]);
    expect(data.rowCaptures[controlVariant]!.viewport, 'phone');
  });

  testWidgets('each row has its picture, small, and outlined when it is not a pass', (tester) async {
    final file = (await tester.runAsync(() => _png('sent', const Color(0xFF00AA00), height: 3000)))!;
    ResultCapture capture(String? verdict) =>
        ResultCapture(name: 'sent', stepIndex: 4, path: file.path, verdict: verdict);
    final changed = capture('content-change');
    final opened = <ResultCapture>[];
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: VariantGrid(
          rows: [
            _row(controlVariant),
            _row('blank'),
            _row('live'),
            _row('halted', status: 'stopped', stop: file.path),
            _row('later', status: 'waiting'),
          ],
          captures: {
            controlVariant: capture('pass'),
            'blank': changed,
            'live': capture(null),
            'halted': capture('pass'),
          },
          onOpenCapture: opened.add,
        ),
      ),
    ));
    await _loadPictures(tester);
    Finder picture(String id) => find.byKey(ValueKey('picture-$id'));
    BorderSide outline(String id) {
      final box = tester.widget<Container>(
          find.descendant(of: picture(id), matching: find.byType(Container)).first);
      return ((box.foregroundDecoration! as BoxDecoration).border! as Border).top;
    }

    expect(tester.getSize(picture('blank')), const Size(56, 36));
    final decoded = tester
        .widget<RawImage>(find.descendant(of: picture('blank'), matching: find.byType(RawImage)))
        .image!;
    expect(decoded.width, 3 * 56, reason: 'decoded small, not at its 640');
    expect(outline('blank').color, FuzzVerdicts.light.visual('content-change').fg);
    expect(outline('blank').width, 2);
    expect(outline(controlVariant).width, 0.5);
    expect(outline('live').width, 0.5, reason: 'nothing is compared yet');
    expect(outline('halted').color, FuzzVerdicts.light.outcome('stopped').fg);
    expect(picture('later'), findsNothing);

    await tester.tap(picture('blank'));
    expect(opened, [changed]);
    await tester.tap(picture('halted'));
    await tester.pumpAndSettle();
    expect(opened, hasLength(1));
    expect(find.text('halted stopped at step 3'), findsOneWidget);
  });
}
