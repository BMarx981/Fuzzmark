import 'dart:io';

import 'package:flutter/painting.dart';

/// A picture file as it was at one time. Scans, runs, and approvals write
/// over the files of the ones before, and Flutter keeps pictures by path
/// alone, so without the time the old picture would show.
class TimedFileImage extends FileImage {
  const TimedFileImage(super.file, this.at);

  /// The file at [path] as it is now.
  factory TimedFileImage.now(String path) {
    final file = File(path);
    return TimedFileImage(file, file.statSync().modified.microsecondsSinceEpoch);
  }

  final num at;

  @override
  bool operator ==(Object other) =>
      other is TimedFileImage &&
      other.file.path == file.path &&
      other.at == at &&
      other.scale == scale;

  @override
  int get hashCode => Object.hash(file.path, at, scale);
}
