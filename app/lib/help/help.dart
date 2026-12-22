import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'guide_markdown.dart';

/// The guide, bundled from `docs/` so Help matches the installed app.
const guideAsset = '../docs/user-guide.md';

/// A guide image as the guide names it (relative to `docs/`), as an asset.
String guideImageAsset(String src) => '../docs/$src';

/// The section of the guide each screen's Help opens at, by its heading.
enum HelpTopic {
  start('Fuzzmark user guide'),
  projects('Projects'),
  project('A project'),
  page('A page'),
  testBuilder('The test builder'),
  journeyBuilder('The journey builder'),
  run('Running a test'),
  report('The report'),
  capture('Comparing a capture');

  const HelpTopic(this.heading);

  /// The heading text in `docs/user-guide.md`.
  final String heading;

  String get slug => slugOf(heading);
}

class HelpState {
  const HelpState({this.open = false, this.anchor, this.request = 0});

  final bool open;

  /// The heading the panel was last asked to show.
  final String? anchor;

  /// Bumped on every request, so asking for the same section again scrolls
  /// back to it.
  final int request;
}

class HelpController extends StateNotifier<HelpState> {
  HelpController() : super(const HelpState());

  void show(HelpTopic topic) => showAnchor(topic.slug);

  void showAnchor(String slug) {
    state = HelpState(open: true, anchor: slug, request: state.request + 1);
  }

  void close() {
    state = HelpState(anchor: state.anchor, request: state.request);
  }

  /// The Help button: opens at [topic], or closes the panel when it already
  /// shows that screen's section.
  void toggle(HelpTopic topic) {
    if (state.open && state.anchor == topic.slug) {
      close();
    } else {
      show(topic);
    }
  }
}

final helpProvider = StateNotifierProvider<HelpController, HelpState>(
  (ref) => HelpController(),
);

final guideSourceProvider = FutureProvider<String>(
  (ref) => rootBundle.loadString(guideAsset),
);

final guideProvider = FutureProvider<Guide>(
  (ref) async => parseGuide(await ref.watch(guideSourceProvider.future)),
);

/// Each guide image's size in pixels, read from its PNG header, so the
/// panel lays the guide out once and a section stays where Help scrolled.
final guideImageSizesProvider = FutureProvider<Map<String, Size>>((ref) async {
  final guide = await ref.watch(guideProvider.future);
  final sizes = <String, Size>{};
  for (final image in guide.images) {
    try {
      final data = await rootBundle.load(guideImageAsset(image.src));
      final size = pngSize(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      if (size != null) sizes[image.src] = size;
    } catch (_) {
      continue;
    }
  }
  return sizes;
});

/// A PNG's width and height from its header, or null if it isn't a PNG.
Size? pngSize(Uint8List bytes) {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < 24) return null;
  for (var i = 0; i < signature.length; i++) {
    if (bytes[i] != signature[i]) return null;
  }
  final view = ByteData.sublistView(bytes);
  final w = view.getUint32(16);
  final h = view.getUint32(20);
  if (w == 0 || h == 0) return null;
  return Size(w.toDouble(), h.toDouble());
}
