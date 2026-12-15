#if os(macOS)
  private import SerenaHost

  /// A registration on the desktop application's Quick Look responder chain.
  /// Keep the token while the app leaf supplies preview content, then call `unregister()`.
  @MainActor
  public final class DesktopPreviewPanelResponder {
    private var remove: (@MainActor @Sendable () -> Void)?

    private init(remove: @escaping @MainActor @Sendable () -> Void) {
      self.remove = remove
    }

    /// Receives the opaque system panel on Thread 0. Cast it to `QLPreviewPanel` in the app.
    /// Newest registrations are consulted first. The accepting registration owns both
    /// control callbacks, even if a different responder registers while the panel is open.
    public static func register(
      accepts: @escaping @MainActor (AnyObject) -> Bool,
      begin: @escaping @MainActor (AnyObject) -> Void,
      end: @escaping @MainActor (AnyObject) -> Void
    ) -> DesktopPreviewPanelResponder {
      DesktopPreviewPanelResponder(
        remove: DesktopApplicationSession.registerPreviewResponder(
          accepts: accepts, begin: begin, end: end))
    }

    /// Ends control before dropping the registration. Repeated calls have no effect.
    public func unregister() {
      let action = remove
      remove = nil
      action?()
    }

    isolated deinit { remove?() }
  }
#endif
