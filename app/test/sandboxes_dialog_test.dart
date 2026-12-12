import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fuzzmark_app/api/client.dart';
import 'package:fuzzmark_app/screens/project_screen.dart';
import 'package:fuzzmark_app/theme.dart';

FuzzmarkProject _project(List<String> sandboxes) => FuzzmarkProject.fromJson({
      'path': '/work/site/project.json',
      'name': 'site',
      'base_url': 'https://client.example.com/',
      if (sandboxes.isNotEmpty) 'vendor_sandboxes': sandboxes,
    });

Future<FuzzmarkProject?> _open(
  WidgetTester tester,
  Future<FuzzmarkProject> Function(List<String>) save, {
  List<String> initial = const [],
}) async {
  FuzzmarkProject? popped;
  await tester.pumpWidget(MaterialApp(
    theme: buildLightTheme(),
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          popped = await showDialog<FuzzmarkProject>(
            context: context,
            builder: (_) => SandboxesDialog(initial: initial, save: save),
          );
        },
        child: const Text('open'),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return popped;
}

void main() {
  test('a project reads its vendor sandboxes', () {
    expect(_project(const []).vendorSandboxes, isEmpty);
    expect(_project(const ['formspree.io/f/abc']).vendorSandboxes, ['formspree.io/f/abc']);
  });

  testWidgets('saving sends one trimmed pattern per line and closes', (tester) async {
    final sent = <List<String>>[];
    FuzzmarkProject? result;
    await _open(tester, (patterns) async {
      sent.add(patterns);
      result = _project(patterns);
      return result!;
    }, initial: const ['formspree.io/f/old']);
    expect(find.text('formspree.io/f/old'), findsOneWidget);

    await tester.enterText(
      find.byType(TextField),
      '  *.hsforms.com/submissions/*/12345678/*  \n\n123-ABC-456.mktoresp.com\n',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(sent.single, ['*.hsforms.com/submissions/*/12345678/*', '123-ABC-456.mktoresp.com']);
    expect(find.byType(SandboxesDialog), findsNothing);
    expect(result?.vendorSandboxes, hasLength(2));
  });

  testWidgets('a refused pattern keeps the dialog open with the reason', (tester) async {
    await _open(tester, (patterns) async {
      throw EngineApiException(
        400,
        "vendor_sandboxes[0]: 'api.hsforms.com' would let every HubSpot account through",
      );
    });
    await tester.enterText(find.byType(TextField), 'api.hsforms.com');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.byType(SandboxesDialog), findsOneWidget);
    expect(find.textContaining('every HubSpot account'), findsOneWidget);
    expect(find.text('api.hsforms.com'), findsOneWidget);
  });

  testWidgets('clearing every line saves an empty list', (tester) async {
    final sent = <List<String>>[];
    await _open(tester, (patterns) async {
      sent.add(patterns);
      return _project(patterns);
    }, initial: const ['formspree.io/f/abc']);
    await tester.enterText(find.byType(TextField), '   \n');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(sent.single, isEmpty);
  });
}
