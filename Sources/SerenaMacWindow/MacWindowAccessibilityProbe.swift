#if os(macOS)
  private import AppKit
  internal import SerenaCore

  /// In-process accessibility probe for hidden window integration tests. It never queries
  /// another application or changes accessibility permissions or assistive technology state.
  @MainActor
  internal enum MacWindowAccessibilityProbe {
    static func focusedButton(in window: NativeSurfaceHandle, named name: String) -> Bool {
      guard let native = MacThread0Trampoline.checkedNSWindow(from: window), !native.isVisible,
        let focused = native.accessibilityFocusedUIElement
      else { return false }
      let node = focused as AnyObject
      return node.accessibilityRole?() == .button
        && (node.accessibilityLabel?() == name || node.accessibilityTitle?() == name)
    }

    static func pressButton(in window: NativeSurfaceHandle, named name: String) -> Bool {
      guard let native = MacThread0Trampoline.checkedNSWindow(from: window), !native.isVisible,
        let view = native.contentView
      else { return false }
      var pending = view.accessibilityChildren() ?? []
      var visited = Set<ObjectIdentifier>()
      while let next = pending.popLast() {
        let node = next as AnyObject
        guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
        if node.accessibilityRole?() == .button,
          node.accessibilityLabel?() == name || node.accessibilityTitle?() == name
        {
          return node.accessibilityPerformPress?() == true
        }
        if let children = node.accessibilityChildren?() {
          pending.append(contentsOf: children)
        }
      }
      return false
    }
  }
#endif
