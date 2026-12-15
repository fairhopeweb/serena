#if os(macOS)
  private import AppKit
  package import SerenaCore

  /// Captures the actual mouse-down before SDL translates it. Both the event and source remain
  /// on Thread 0, and a release or cancellation invalidates a delayed AppActor request.
  @MainActor
  package final class MacDragOrigin {
    private weak var window: NSWindow?
    private var event: NSEvent?
    private var token: EventMonitorTokenBox?
    private let source = Source()

    private final class Source: NSObject, NSDraggingSource {
      func draggingSession(
        _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
      ) -> NSDragOperation { .copy }
    }

    package init?(window handle: NativeSurfaceHandle) {
      guard let window = MacThread0Trampoline.checkedNSWindow(from: handle) else { return nil }
      self.window = window
      let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
        [weak self] event in
        MainActor.assumeIsolated {
          self?.event = event.type == .leftMouseDown && event.window === self?.window ? event : nil
        }
        return event
      }
      guard let monitor else { return nil }
      token = EventMonitorTokenBox(monitor)
    }

    package func close() {
      token?.remove()
      token = nil
      event = nil
      window = nil
    }

    package func begin(_ representations: [[String: [UInt8]]]) {
      guard let event, let view = window?.contentView, !representations.isEmpty,
        NSEvent.pressedMouseButtons & 1 != 0
      else { return }
      self.event = nil
      let point = view.convert(event.locationInWindow, from: nil)
      let items = representations.enumerated().map { index, data in
        let item = NSPasteboardItem()
        for (type, bytes) in data { item.setData(Data(bytes), forType: .init(type)) }
        let drag = NSDraggingItem(pasteboardWriter: item)
        let offset = CGFloat(min(index, 6)) * 2
        let rect = NSRect(x: point.x - 16 + offset, y: point.y - 16 + offset, width: 32, height: 32)
        let icon =
          item.string(forType: .fileURL).flatMap { URL(string: $0) }
          .map { NSWorkspace.shared.icon(forFile: $0.path) }
          ?? NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        drag.setDraggingFrame(rect, contents: icon)
        return drag
      }
      view.beginDraggingSession(with: items, event: event, source: source)
    }
  }
#endif
