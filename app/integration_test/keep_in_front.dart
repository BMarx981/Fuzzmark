// Keeps an app integration test's window drawing. macOS draws no frames for
// a window that other windows cover, so a test that waits for a frame stops
// there; when frames stop for a few seconds, this brings the app to the front.

import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

/// Starts watching for frames that stop, for the rest of the test.
void keepInFront() {
  var last = DateTime.now();
  SchedulerBinding.instance.addPersistentFrameCallback((_) => last = DateTime.now());
  final timer = Timer.periodic(const Duration(seconds: 2), (_) {
    if (DateTime.now().difference(last) > const Duration(seconds: 4)) {
      Process.run('osascript',
          ['-e', 'tell application id "dev.fuzzmark.fuzzmarkApp" to activate']);
      last = DateTime.now();
    }
  });
  addTearDown(timer.cancel);
}
