import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api/client.dart';
import '../theme/fuzzmark_tokens.dart';
import 'project_sidebar.dart';

/// The scan's pages by URL, to find the picture of a page known by its URL.
typedef PagesByUrl = Map<String, ScannedPage>;

/// A picture file as it was at one time, so a re-scan's picture is read
/// again although its path is the same.
class PagePictureImage extends FileImage {
  PagePictureImage(this.picture) : super(File(picture.path));

  final PagePicture picture;

  @override
  bool operator ==(Object other) => other is PagePictureImage && other.picture == picture;

  @override
  int get hashCode => picture.hashCode;
}

/// The icon in place of [page]'s picture: why the scan has none, when it says.
IconData placeholderIcon(ScannedPage? page) => switch (page) {
      ScannedPage(access: 'login-required') => Icons.lock_outline,
      ScannedPage(access: _?) => Icons.block,
      ScannedPage(error: _?) => Icons.error_outline,
      _ => Icons.web_asset,
    };

/// A page's picture, 16 by 9 as the scan's window is, or a placeholder when
/// there is none or its file can't be read.
class PageThumb extends StatelessWidget {
  const PageThumb({
    super.key,
    required this.picture,
    this.icon = Icons.web_asset,
    this.width,
    this.decodeWidth = 320,
    this.radius = 5,
    this.framed = true,
  });

  final PagePicture? picture;

  /// Shown in place of a picture.
  final IconData icon;

  /// Null fills the width there is.
  final double? width;

  /// How wide to decode the picture when [width] is null.
  final double decodeWidth;
  final double radius;

  /// Whether it has a border of its own.
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final iconSize = ((width ?? 160) * 0.3).clamp(12.0, 32.0);
    final placeholder = ColoredBox(
      key: const ValueKey('page-placeholder'),
      color: c.surface1,
      child: Center(child: Icon(icon, size: iconSize, color: c.textMuted)),
    );
    final pixels = ((width ?? decodeWidth) * MediaQuery.devicePixelRatioOf(context)).round();
    return SizedBox(
      width: width,
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(borderRadius: BorderRadius.circular(radius)),
          foregroundDecoration: framed
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  border: Border.all(color: c.border, width: 0.5),
                )
              : null,
          child: switch (picture) {
            final picture? => Image(
                image: ResizeImage(PagePictureImage(picture),
                    width: pixels, policy: ResizeImagePolicy.fit),
                fit: BoxFit.cover,
                alignment: Alignment.topCenter,
                gaplessPlayback: true,
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => placeholder,
              ),
            null => placeholder,
          },
        ),
      ),
    );
  }
}

/// A small picture of the page at [url] that shows a larger one, with the
/// page's title and path, while the pointer is on it.
class PagePeek extends StatelessWidget {
  const PagePeek({super.key, required this.url, required this.page, required this.width});

  final String url;

  /// The scan's page at [url]; null when the scan has none.
  final ScannedPage? page;
  final double width;

  static const _large = 400.0;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final path = pathOf(url);
    final label = page?.label ?? path;
    final picture = page?.picture;
    return Tooltip(
      excludeFromSemantics: true,
      waitDuration: const Duration(milliseconds: 300),
      padding: const EdgeInsets.all(FuzzSpace.sm),
      decoration: BoxDecoration(
        color: c.surface2,
        borderRadius: const BorderRadius.all(FuzzSpace.controlRadius),
        border: Border.all(color: c.borderStrong, width: 0.5),
        boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 4))],
      ),
      richMessage: WidgetSpan(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _large),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (picture != null) ...[
                PageThumb(key: const ValueKey('page-peek'), picture: picture, width: _large),
                const SizedBox(height: 6),
              ],
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: FuzzText.label.copyWith(color: c.textPrimary)),
              if (label != path)
                Text(path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: FuzzText.mono.copyWith(color: c.textMuted)),
            ],
          ),
        ),
      ),
      child: Semantics(
        label: label,
        image: true,
        child: PageThumb(picture: picture, icon: placeholderIcon(page), width: width),
      ),
    );
  }
}

/// A page's picture that opens larger on a click or from the keyboard. A
/// page without a picture shows its placeholder, with nothing to open.
class PageThumbButton extends StatelessWidget {
  const PageThumbButton({super.key, required this.page, required this.width});

  final ScannedPage page;
  final double width;

  static const _radius = 8.0;

  @override
  Widget build(BuildContext context) {
    final picture = page.picture;
    final thumb = PageThumb(
      picture: picture,
      icon: placeholderIcon(page),
      width: width,
      radius: _radius,
    );
    if (picture == null) return thumb;
    return Tooltip(
      message: 'Show larger',
      child: Semantics(
        button: true,
        child: Stack(children: [
          thumb,
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const Key('page-picture-open'),
                borderRadius: BorderRadius.circular(_radius),
                onTap: () => showPagePicture(context, page, picture),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

/// Shows [picture] of [page] in a dialog, as large as fits.
Future<void> showPagePicture(BuildContext context, ScannedPage page, PagePicture picture) =>
    showDialog<void>(
      context: context,
      builder: (context) => _PagePictureDialog(page: page, picture: picture),
    );

class _PagePictureDialog extends StatelessWidget {
  const _PagePictureDialog({required this.page, required this.picture});

  final ScannedPage page;
  final PagePicture picture;

  static const _inset = 24.0;
  static const _header = 56.0;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final window = MediaQuery.sizeOf(context);
    final room = window.height - 2 * _inset - _header - FuzzSpace.md;
    final width = math.min(
      math.min(960.0, window.width - 2 * _inset - 2 * FuzzSpace.md),
      room * 16 / 9,
    );
    return Dialog(
      backgroundColor: c.surface2,
      insetPadding: const EdgeInsets.all(_inset),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.all(FuzzSpace.cardRadius),
        side: BorderSide(color: c.border, width: 0.5),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(FuzzSpace.md, 0, FuzzSpace.md, FuzzSpace.md),
        child: SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: _header,
                child: Row(children: [
                  Expanded(
                    child: Text(page.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: FuzzText.title.copyWith(color: c.textPrimary)),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    autofocus: true,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, size: 20),
                  ),
                ]),
              ),
              PageThumb(
                key: const ValueKey('page-picture-large'),
                picture: picture,
                icon: placeholderIcon(page),
                width: width,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The pages a test goes through as small pictures in order, the first
/// [_most] and how many more.
class PageTrail extends StatelessWidget {
  const PageTrail({super.key, required this.urls, required this.pages});

  final List<String> urls;
  final PagesByUrl pages;

  static const _most = 3;
  static const _width = 52.0;

  /// What a full trail takes.
  static const fullWidth = _most * _width + (_most - 1) * 18 + 30;

  @override
  Widget build(BuildContext context) {
    final c = context.fuzz;
    final more = urls.length - _most;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, url) in urls.take(_most).indexed) ...[
          if (i > 0)
            SizedBox(width: 18, child: Icon(Icons.arrow_forward, size: 12, color: c.textMuted)),
          PagePeek(url: url, page: pages[url], width: _width),
        ],
        if (more > 0)
          SizedBox(
            width: 30,
            child: Text('+$more',
                textAlign: TextAlign.right,
                style: FuzzText.caption.copyWith(color: c.textMuted)),
          ),
      ],
    );
  }
}
