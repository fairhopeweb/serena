internal import SerenaRuntime

/// Requests a native popup in the window that supplied the action.
public final class ShowContextMenuAction: Sendable {
  private let request: @AppActor ([CommandMenuItem], SIMD2<Float>) -> Bool

  public init(_ request: @escaping @AppActor ([CommandMenuItem], SIMD2<Float>) -> Bool) {
    self.request = request
  }

  /// The position is measured in logical points from the content area's top left.
  /// Returns whether the host accepted the request. Selection and cancellation happen later.
  @AppActor @discardableResult
  public func callAsFunction(_ items: [CommandMenuItem], at position: SIMD2<Float>) -> Bool {
    guard position.x.isFinite, position.y.isFinite, !items.isEmpty else { return false }
    return request(items, position)
  }

  /// Builds a native context menu at the supplied window position.
  @AppActor @discardableResult
  public func callAsFunction(
    at position: SIMD2<Float>, @CommandMenuBuilder items: () -> [CommandMenuItem]
  ) -> Bool {
    self(items(), at: position)
  }
}

package final class WindowCommands: Sendable {
  package let update: @AppActor (String, [CommandMenu]) -> Void

  package init(_ update: @escaping @AppActor (String, [CommandMenu]) -> Void) {
    self.update = update
  }
}

private struct WindowCommandsKey: EnvironmentKey {
  static let defaultValue: WindowCommands? = nil
}

private struct ShowContextMenuKey: EnvironmentKey {
  static let defaultValue = ShowContextMenuAction { _, _ in false }
}

extension EnvironmentValues {
  package var windowCommands: WindowCommands? {
    get { self[WindowCommandsKey.self] }
    set { self[WindowCommandsKey.self] = newValue }
  }

  /// Presents a native menu in this window. Inert without a desktop host.
  public var showContextMenu: ShowContextMenuAction {
    get { self[ShowContextMenuKey.self] }
    set { self[ShowContextMenuKey.self] = newValue }
  }
}
