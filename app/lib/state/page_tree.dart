import '../api/client.dart';

/// A scanned page and how deep it sits in the site tree.
typedef PageNode = ({ScannedPage page, int level});

/// Orders pages so each one follows the page it was found on, keeping the
/// scan's order among siblings. A page whose parent was left out of the saved
/// scan starts at the top level.
List<PageNode> buildPageTree(List<ScannedPage> pages) {
  final urls = {for (final p in pages) p.url};
  final roots = <ScannedPage>[];
  final children = <String, List<ScannedPage>>{};
  for (final p in pages) {
    final parent = p.parentUrl;
    if (parent == null || parent == p.url || !urls.contains(parent)) {
      roots.add(p);
    } else {
      children.putIfAbsent(parent, () => []).add(p);
    }
  }
  final out = <PageNode>[];
  final placed = <ScannedPage>{};
  void place(ScannedPage page, int level) {
    if (!placed.add(page)) return;
    out.add((page: page, level: level));
    for (final child in children[page.url] ?? const <ScannedPage>[]) {
      place(child, level + 1);
    }
  }

  for (final root in roots) {
    place(root, 0);
  }
  // Pages that name each other as parent in a hand-edited scan still show.
  for (final p in pages) {
    place(p, 0);
  }
  return out;
}
