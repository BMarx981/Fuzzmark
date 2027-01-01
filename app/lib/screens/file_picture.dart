import 'dart:io';

import 'package:flutter/material.dart';

import '../theme/fuzzmark_tokens.dart';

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

/// The top of a capture, small, with an [outline] when it isn't a pass. It
/// is decoded at [_sharpness] times the size it shows: small, since a grid
/// can have many, but not so small that the decoder leaves it jagged.
class SmallPicture extends StatelessWidget {
  const SmallPicture({
    super.key,
    required this.path,
    required this.label,
    required this.outline,
    required this.onTap,
  });

  static const width = 56.0;
  static const _height = 36.0;
  static const _sharpness = 3;

  final String path;
  final String label;
  final Color? outline;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    const radius = BorderRadius.all(FuzzSpace.badgeRadius);
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        child: Stack(children: [
          Container(
            width: width,
            height: _height,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(color: c.surface1, borderRadius: radius),
            foregroundDecoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(color: outline ?? c.border, width: outline == null ? 0.5 : 2),
            ),
            child: Image(
              image: ResizeImage(
                TimedFileImage.now(path),
                width: (width * _sharpness * MediaQuery.devicePixelRatioOf(context)).round(),
                policy: ResizeImagePolicy.fit,
              ),
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              filterQuality: FilterQuality.medium,
              gaplessPlayback: true,
              excludeFromSemantics: true,
              errorBuilder: (_, _, _) =>
                  Icon(Icons.image_not_supported_outlined, size: 16, color: c.textMuted),
            ),
          ),
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(borderRadius: radius, onTap: onTap),
            ),
          ),
        ]),
      ),
    );
  }
}
