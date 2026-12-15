/// A single Settings window. The application menu opens it on demand with Command-comma.
/// Use `openWindow(id: "settings")` to show the same window from a view.
public struct Settings<Content: View>: PrimitiveScene, SceneLowerable {
  private let window: Window<Content>

  public init(
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    window = Window(
      "Settings", id: "settings", width: 600, height: 440, autoOpen: false, fileID: fileID,
      line: line, column: column, content: content)
  }

  @AppActor
  package func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    guard !catalog.hasSettings else { return }
    var next = context
    next.autoOpenOnLaunch = false
    next.initiallyVisible = true
    catalog.windows.append(window.descriptor(in: next, isSettings: true))
  }
}

private struct KeepAliveScene<Content: Scene>: PrimitiveScene, SceneLowerable {
  let content: Content
  let enabled: Bool

  @AppActor
  func collectScenes(into catalog: inout SceneCatalog, context: SceneEnvironmentContext) {
    if enabled { catalog.keepAliveWhenAllWindowsClosed = true }
    AppSceneCatalog.collect(content, into: &catalog, context: context)
  }
}

extension Scene {
  /// Keeps the application running with a Dock icon after the last window closes.
  /// A Dock click reopens the first launch window. Explicit daemon mode takes precedence.
  public func keepAliveWhenAllWindowsClosed(_ enabled: Bool = true) -> some Scene {
    KeepAliveScene(content: self, enabled: enabled)
  }
}

/// Dock and application-menu visibility on macOS. Changing this policy does not change
/// whether closing the last window ends the desktop session.
@frozen
public enum AppActivationPolicy: UInt8, Sendable, BitwiseCopyable, Hashable {
  case regular, accessory
}

/// Requests an application activation policy change on the native event thread.
public struct SetActivationPolicyAction: Sendable {
  private let perform: @AppActor (AppActivationPolicy) -> Void

  package init(_ perform: @escaping @AppActor (AppActivationPolicy) -> Void) {
    self.perform = perform
  }

  @AppActor
  public func callAsFunction(_ policy: AppActivationPolicy) {
    perform(policy)
  }
}

private enum ActivationPolicyKey: EnvironmentKey {
  static let defaultValue = SetActivationPolicyAction { _ in }
}

extension EnvironmentValues {
  /// Sets the macOS activation policy. Other hosts ignore this action.
  public package(set) var setActivationPolicy: SetActivationPolicyAction {
    get { self[ActivationPolicyKey.self] }
    set { self[ActivationPolicyKey.self] = newValue }
  }
}

extension SceneCatalog {
  /// Whether this app stays alive in zero-CPU windowless daemon mode when all windows close/hide.
  public var runsAsDaemon: Bool {
    isDaemonMode || (!menuBarExtras.isEmpty && !keepAliveWhenAllWindowsClosed)
  }
}
