import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  static let defaultContentSize = NSSize(width: 1280, height: 840)
  static let minimumContentSize = NSSize(width: 960, height: 640)
  /// macOS saves the window's size and place under this name as it moves,
  /// and the next launch reopens it there.
  static let frameName = "FuzzmarkMainWindow"

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.contentMinSize = MainFlutterWindow.minimumContentSize
    if !self.setFrameUsingName(MainFlutterWindow.frameName) {
      self.setFrame(openingFrame(), display: true)
    }
    self.setFrameAutosaveName(MainFlutterWindow.frameName)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  private func openingFrame() -> NSRect {
    var content = NSRect(origin: .zero, size: MainFlutterWindow.defaultContentSize)
    guard let visible = (self.screen ?? NSScreen.main)?.visibleFrame else {
      return frameRect(forContentRect: content)
    }
    let chrome = frameRect(forContentRect: content).size.height - content.size.height
    content.size.width = min(content.size.width, visible.width)
    content.size.height = min(content.size.height, visible.height - chrome)
    var frame = frameRect(forContentRect: content)
    frame.origin.x = visible.midX - frame.width / 2
    frame.origin.y = visible.midY - frame.height / 2
    return frame
  }
}
