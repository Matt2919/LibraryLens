import SwiftUI

extension View {
  /// Lets a click on the window behind a sheet close the sheet, which macOS doesn't do by itself.
  func closesOnOutsideClick() -> some View { modifier(OutsideClick()) }
}

private struct OutsideClick: ViewModifier {
  @Environment(\.dismiss) private var dismiss
  func body(content: Content) -> some View { content.background(Catcher { dismiss() }) }

  private struct Catcher: NSViewRepresentable {
    let close: () -> Void
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ v: Watcher, context: Context) { v.close = close }
  }

  private final class Watcher: NSView {
    var close: () -> Void = {}
    private var monitor: Any?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
        guard let self, let parent = self.window?.sheetParent, e.window === parent else { return e }
        self.close()
        return nil   // the click only closes the sheet, it doesn't press what is under it
      }
    }
    private func stop() { monitor.map(NSEvent.removeMonitor); monitor = nil }
    deinit { stop() }
  }
}
