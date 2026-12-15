public import SerenaCore
public import SerenaHostSPI

/// Which gestures a child may delegate to a containing Serena scroll view.
public enum NativeSurfaceScrollPassthroughPolicy: BitwiseCopyable, Sendable, Equatable {
  /// Deliver the entire gesture, including its momentum, to the native child.
  case none
  /// Delegate gestures beginning at an edge on the specified axes, moving outwards.
  /// A child with no native scroll range on an axis is at both edges of that axis.
  case atEdges(axes: Axis.Set)
}

/// Window-thread capabilities scoped to one successful mount of a representable.
///
/// The parent is borrowed. Resolve its pointer only inside an enqueued operation. Commands
/// queued during creation run after a valid handle is returned. Failed creation, unmount,
/// driver changes and window close invalidate outstanding commands and callbacks.
public struct NativeSurfaceContext: Sendable {
  public let surfaceID: NativeSurfaceID
  public let parentWindow: NativeSurfaceHandle?
  public let environment: EnvironmentValues
  public let driver: any NativeSurfaceDriver
  public let scrollPassthroughPolicy: NativeSurfaceScrollPassthroughPolicy
  internal let mount: NativeSurfaceMount?

  public init(
    surfaceID: NativeSurfaceID,
    parentWindow: NativeSurfaceHandle?,
    environment: EnvironmentValues,
    driver: any NativeSurfaceDriver,
    scrollPassthroughPolicy: NativeSurfaceScrollPassthroughPolicy = .none
  ) {
    self.init(
      surfaceID: surfaceID, parentWindow: parentWindow, environment: environment,
      driver: driver, scrollPassthroughPolicy: scrollPassthroughPolicy, mount: nil
    )
  }

  internal init(
    surfaceID: NativeSurfaceID, parentWindow: NativeSurfaceHandle?,
    environment: EnvironmentValues, driver: any NativeSurfaceDriver,
    scrollPassthroughPolicy: NativeSurfaceScrollPassthroughPolicy, mount: NativeSurfaceMount?
  ) {
    self.surfaceID = surfaceID
    self.parentWindow = parentWindow
    self.environment = environment
    self.driver = driver
    self.scrollPassthroughPolicy = scrollPassthroughPolicy
    self.mount = mount
  }

  /// Schedules work on OS Thread 0. On macOS use `MainActor.assumeIsolated` inside
  /// the operation to access AppKit. Headless and detached contexts have no window queue.
  public func enqueueMainThread(_ operation: @escaping @Sendable () -> Void) {
    mount?.enqueue { _, _ in operation() }
  }

  /// Invalidates the owning subtree from a driver callback on any thread.
  public func wakeApp() { mount?.wake() }

  /// Asks the driver to make the child the window's first responder on OS Thread 0.
  public func requestFocus() {
    mount?.requestFocus(true)
  }

  /// Returns focus to the window if the child still owns it.
  public func resignFocus() {
    mount?.requestFocus(false)
  }
}

/// Does not retain the window queue, driver or controller. A view may keep its callback
/// context alive after removal without keeping a native window alive.
internal final class NativeSurfaceMount: Sendable {
  private let reconciler: @Sendable () -> NativeSurfaceReconciler?
  private let id: NativeSurfaceID
  private let attempt: Attempt
  private let invalidate: @Sendable () -> Void

  init?(
    reconciler: NativeSurfaceReconciler?, id: NativeSurfaceID, driver: any NativeSurfaceDriver,
    invalidate: @escaping @Sendable () -> Void
  ) {
    guard let reconciler,
      let attempt = reconciler.beginMount(id: id, driver: driver, wake: invalidate)
    else { return nil }
    self.reconciler = { [weak reconciler] in reconciler }
    self.id = id
    self.attempt = attempt
    self.invalidate = invalidate
  }

  func enqueue(
    _ operation: @escaping @Sendable (any NativeSurfaceDriver, EmbeddedSurfaceHandle) -> Void
  ) {
    reconciler()?.enqueue(id: id, attempt: attempt, operation)
  }

  func requestFocus(_ focused: Bool) {
    reconciler()?.requestFocus(id: id, attempt: attempt, focused: focused)
  }

  var isCurrent: Bool { reconciler()?.isCurrent(id: id, attempt: attempt) == true }

  func wake() {
    if isCurrent { invalidate() }
  }
}
