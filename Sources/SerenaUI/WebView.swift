internal import SerenaA11y
public import SerenaCore
internal import SerenaGPU
public import SerenaHost
internal import SerenaLayout
internal import SerenaRuntime

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - WebView Environment Keys

private struct WebViewDriverKey: EnvironmentKey {
  static let defaultValue: any WebViewDriver = HeadlessWebViewDriver()
}

internal final class WebViewScriptMessageBox: @unchecked Sendable {
  let handler: @AppActor (WebViewScriptMessage) -> Void

  init(_ handler: @escaping @AppActor (WebViewScriptMessage) -> Void) {
    self.handler = handler
  }
}

private struct WebViewScriptMessageKey: EnvironmentKey {
  static let defaultValue: WebViewScriptMessageBox? = nil
}

extension EnvironmentValues {
  /// Active cross-platform or headless `WebViewDriver` backing declarative `WebView` instances.
  public var webViewDriver: any WebViewDriver {
    get { self[WebViewDriverKey.self] }
    set { self[WebViewDriverKey.self] = newValue }
  }

  internal var webViewScriptMessageHandler: WebViewScriptMessageBox? {
    get { self[WebViewScriptMessageKey.self] }
    set { self[WebViewScriptMessageKey.self] = newValue }
  }
}

extension View {
  /// Overrides the `WebViewDriver` used by descendant `WebView` views.
  public func webViewDriver(_ driver: any WebViewDriver) -> some View {
    environment(\.webViewDriver, driver)
  }

  /// Registers a callback invoked on `@AppActor` whenever a descendant `WebView` posts a
  /// JavaScript script message via a configured message handler.
  public func onScriptMessage(
    perform action: @escaping @AppActor (WebViewScriptMessage) -> Void
  ) -> some View {
    environment(\.webViewScriptMessageHandler, WebViewScriptMessageBox(action))
  }
}

// MARK: - Declarative Cross-Platform WebView

/// Cross-platform declarative web content view backed by `@Environment(\.webViewDriver)` and
/// `NativeSurfaceView`.
///
/// Automatically integrates with `SerenaLayout` sizing, `ScrollView` clip-rect synchronization,
/// overlay occlusion snapshot fallback, `SemanticRole.webArea` accessibility metadata, host
/// allowlisting (`WebViewConfiguration.allowedHosts`), and JavaScript message bridging.
public struct WebView: PrimitiveView, ViewLowerable {
  private enum Source {
    case urlBinding(Binding<URL>)
    case urlStringBinding(Binding<String>)
    case html(String, baseURL: String?)
  }

  public let configuration: WebViewConfiguration
  public var onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)?
  public var onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)?
  public let provenance: SourceProvenance

  private let source: Source

  /// Creates a `WebView` synchronized with a two-way `Binding<URL>`.
  public init(
    url: Binding<URL>,
    configuration: WebViewConfiguration = .init(),
    onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)? = nil,
    onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.source = .urlBinding(url)
    self.configuration = configuration
    self.onNavigationChange = onNavigationChange
    self.onScriptMessage = onScriptMessage
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Creates a `WebView` synchronized with a two-way `Binding<String>` URL string.
  public init(
    urlString: Binding<String>,
    configuration: WebViewConfiguration = .init(),
    onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)? = nil,
    onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.source = .urlStringBinding(urlString)
    self.configuration = configuration
    self.onNavigationChange = onNavigationChange
    self.onScriptMessage = onScriptMessage
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Creates a `WebView` rendering inline HTML markup with an optional `baseURL`.
  public init(
    html: String,
    baseURL: URL? = nil,
    configuration: WebViewConfiguration = .init(),
    onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)? = nil,
    onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.source = .html(html, baseURL: baseURL?.absoluteString)
    self.configuration = configuration
    self.onNavigationChange = onNavigationChange
    self.onScriptMessage = onScriptMessage
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Appends a script message handler invoked on `@AppActor` when page JavaScript posts a message.
  public func onScriptMessage(
    perform action: @escaping @AppActor (WebViewScriptMessage) -> Void
  ) -> WebView {
    var copy = self
    if let existing = copy.onScriptMessage {
      copy.onScriptMessage = { message in
        existing(message)
        action(message)
      }
    } else {
      copy.onScriptMessage = action
    }
    return copy
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let nodePath = session.resolvePath(path, key: overlayPatch?.id)
    let statePath = nodePath.child(tag: 0x5F, value: 0)
    let controller = NativeSurfaceLifecycleHelpers.retainStateObject(
      at: statePath, in: &session
    ) { WebViewController() }
    let driver = session.environment.webViewDriver
    let desiredContent = resolveDesiredContent()
    let combinedScriptHandler = resolveCombinedScriptHandler(in: session.environment)

    if session.isCommit {
      controller.sync(
        desiredContent: desiredContent,
        configuration: configuration,
        driver: driver,
        parentWindow: session.cache.nativeSurfaceParentWindow,
        reconciler: session.cache.nativeSurfaceReconciler,
        tracker: session.cache.tracker,
        ownerSubtreeSlot: session.activeSubtreeSlotStack.last,
        onNavigationChange: onNavigationChange,
        onScriptMessage: combinedScriptHandler,
        syncExternalURL: makeURLSyncHandler(),
        postCommitCallbacks: &session.collectedPostCommitCallbacks
      )
    }

    if let error = controller.lastError {
      return lowerDiagnosticErrorCard(
        error: error,
        controller: controller,
        nodePath: nodePath,
        overlayPatch: overlayPatch,
        in: &session
      )
    }

    let nav = controller.lastNavigationState
    let fallbackURL: String? =
      switch desiredContent {
      case .url(let u): u
      case .html(_, let base): base ?? "about:blank"
      }
    let resolvedURL = nav.currentURL ?? fallbackURL
    let semanticLabel = nav.title.isEmpty ? (resolvedURL ?? "WebView") : nav.title
    let surfaceView = NativeSurfaceView(
      managedSurfaceID: controller.surfaceID,
      cornerRadius: overlayPatch?.visual.cornerRadii.x ?? 0,
      semanticRole: .webArea,
      semanticLabel: semanticLabel,
      semanticValue: resolvedURL,
      snapshot: nil,
      resolveDriverAndHandle: { [weak controller] in
        guard let controller, let activeDriver = controller.driver, controller.handle.isValid else {
          return nil
        }
        return (activeDriver, controller.handle)
      },
      onPlacementChange: nil,
      onPollEvents: { [weak controller] in controller?.pollEventsNow() },
      onDisappear: { [weak controller] in controller?.dismantleIfNeeded() },
      provenance: provenance
    )
    return surfaceView.lower(in: &session, path: path, overlayPatch: overlayPatch)
  }
}

extension WebView {
  @AppActor
  private func lowerDiagnosticErrorCard(
    error: NativeSurfaceError,
    controller: WebViewController,
    nodePath: StructuralPath,
    overlayPatch: StylePatch?,
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    var base = ShapeLayoutHelper.basePatch(overlay: overlayPatch, depth: session.containerDepth)
    let hasW = overlayPatch?.assigned.contains(.width) == true
    let hasH = overlayPatch?.assigned.contains(.height) == true
    if session.containerDepth > 0 && !hasW && hasH && session.parentStackAxis != .horizontal {
      base.layout.width = .percent(1.0)
      base.layout.alignSelf = .stretch
    }
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    return NativeSurfaceLifecycleHelpers.lowerDiagnosticErrorCard(
      title: "WebView Unavailable",
      message: error.description,
      role: .webArea,
      semanticLabel: "WebView Error",
      nodePath: nodePath,
      mergedPatch: merged,
      provenance: provenance,
      onDisappear: { [weak controller] in controller?.dismantleIfNeeded() },
      in: &session
    )
  }
  @AppActor
  private func resolveDesiredContent() -> WebViewContent {
    switch source {
    case .urlBinding(let binding):
      return .url(binding.wrappedValue.absoluteString)
    case .urlStringBinding(let binding):
      return .url(binding.wrappedValue)
    case .html(let html, let baseURL):
      return .html(html, baseURL: baseURL)
    }
  }

  @AppActor
  private func resolveCombinedScriptHandler(
    in environment: EnvironmentValues
  ) -> (@AppActor (WebViewScriptMessage) -> Void)? {
    let envHandler = environment.webViewScriptMessageHandler?.handler
    switch (onScriptMessage, envHandler) {
    case (nil, nil):
      return nil
    case (let local?, nil):
      return local
    case (nil, let env?):
      return env
    case (let local?, let env?):
      return { message in
        local(message)
        env(message)
      }
    }
  }

  @AppActor
  private func makeURLSyncHandler() -> (@AppActor (String) -> Void)? {
    switch source {
    case .urlBinding(let binding):
      return { next in
        if let parsed = URL(string: next), binding.wrappedValue != parsed {
          binding.wrappedValue = parsed
        }
      }
    case .urlStringBinding(let binding):
      return { next in
        if binding.wrappedValue != next {
          binding.wrappedValue = next
        }
      }
    case .html:
      return nil
    }
  }
}
