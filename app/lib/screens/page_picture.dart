import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// How far down a page's screenshot its content goes, as a fraction of the
/// screenshot's height: the rows below are all the colour of the bottom
/// row. A short page in a tall window is mostly empty, and the journey
/// builder shows only the part with something on it. Null when the file
/// can't be read.
Future<double?> contentFraction(String path) async {
  try {
    final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
    final image = (await codec.getNextFrame()).image;
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final width = image.width;
    final height = image.height;
    image.dispose();
    if (data == null || height == 0) return null;
    return (lastContentRow(data.buffer.asUint8List(), width, height) + 1) / height;
  } catch (_) {
    return null;
  }
}

/// The lowest row of an RGBA image that differs from its bottom-left
/// pixel by more than [tolerance] in any channel, or 0 when none does.
int lastContentRow(Uint8List rgba, int width, int height, {int tolerance = 8}) {
  final bg = (height - 1) * width * 4;
  final r = rgba[bg], g = rgba[bg + 1], b = rgba[bg + 2];
  for (var y = height - 1; y >= 0; y--) {
    final row = y * width * 4;
    for (var x = 0; x < width; x++) {
      final i = row + x * 4;
      if ((rgba[i] - r).abs() > tolerance ||
          (rgba[i + 1] - g).abs() > tolerance ||
          (rgba[i + 2] - b).abs() > tolerance) {
        return y;
      }
    }
  }
  return 0;
}

/// The height of a page to show, in page pixels: down to its content and
/// every element on it, with a margin, at least [min], and never more than
/// the page.
double shownPageHeight({
  required double pageHeight,
  required double? fraction,
  required Iterable<double> elementBottoms,
  double margin = 32,
  double min = 240,
}) {
  if (fraction == null) return pageHeight;
  var bottom = fraction * pageHeight;
  for (final b in elementBottoms) {
    if (b > bottom) bottom = b;
  }
  final shown = bottom + margin;
  return shown.clamp(min < pageHeight ? min : pageHeight, pageHeight);
}
