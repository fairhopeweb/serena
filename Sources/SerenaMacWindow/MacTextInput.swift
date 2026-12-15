#if os(macOS)
  private import AppKit
  package import SerenaCore

  /// Discard the conversion session before SDL detaches its text input client. The current
  /// process-wide context can belong to a different window during a focus transition.
  package enum MacTextInput {
    @discardableResult
    package static func discardMarkedText(in window: NativeSurfaceHandle) -> Bool {
      MacThread0Trampoline.runIfMainThread {
        guard let owner = MacThread0Trampoline.checkedNSWindow(from: window),
          let view = owner.firstResponder as? NSView,
          let context = view.inputContext
        else { return false }
        context.discardMarkedText()
        return true
      } ?? false
    }
  }
#endif
