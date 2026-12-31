import 'journey.dart' show fileSafeName;

/// The project path the engine saves a test called [name] under.
String testFileOf(String name) => 'tests/${fileSafeName(name.trim(), empty: 'test')}.json';

/// Whether one of the project's [tests], by their paths, is saved where a
/// test called [name] would be. A Mac's disk takes `A.json` and `a.json` for
/// one file.
bool testNameTaken(String name, Iterable<String> tests) {
  final file = testFileOf(name).toLowerCase();
  return tests.any((t) => t.toLowerCase() == file);
}

/// [name], numbered when one of the project's [tests] already has it.
String freeTestName(String name, Iterable<String> tests) {
  var free = name;
  for (var n = 2; testNameTaken(free, tests); n++) {
    free = '$name-$n';
  }
  return free;
}

const nameTaken = 'The project already has a test with this name.';
