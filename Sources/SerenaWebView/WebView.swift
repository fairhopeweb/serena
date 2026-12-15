internal import SerenaA11y
package import SerenaCore
public import SerenaHostSPI
internal import SerenaRuntime
public import SerenaUI

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - WebView Environment Keys

private struct WebViewDriverKey: EnvironmentKey {
  static let defaultValue: (any WebViewDriver)? = nil
}

private enum PerHostHeadlessWebViewDriverTag {}
private enum PerHostLiveWebViewDriverTag {}

internal final class WebViewScriptMessageBox: Sendable {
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
  ///
  /// Automatically selects a headless driver inside `HeadlessSession` / unit tests and the live
  /// platform driver (`MacWebViewDriver`, `LinuxWebKitGTKDriver`, `Win32WebViewDriver`) inside
  /// live desktop apps unless explicitly overridden via `.webViewDriver(_:)`.
  package var webViewDriver: any WebViewDriver {
    get {
      if let explicit = self[WebViewDriverKey.self] {
        return explicit
      }
      return isHeadlessSession
        ? WebViewDriverFactory.sharedHeadlessDriver
        : WebViewDriverFactory.sharedLiveDriver
    }
    set { self[WebViewDriverKey.self] = newValue }
  }

  internal var explicitWebViewDriver: (any WebViewDriver)? {
    self[WebViewDriverKey.self]
  }

  internal var webViewScriptMessageHandler: WebViewScriptMessageBox? {
    get { self[WebViewScriptMessageKey.self] }
    set { self[WebViewScriptMessageKey.self] = newValue }
  }
}

extension View {
  /// Overrides the `WebViewDriver` used by descendant `WebView` views.
  package func webViewDriver(_ driver: any WebViewDriver) -> some View {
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
public struct WebView: View {
  private enum Source {
    case urlBinding(Binding<URL>)
    case urlStringBinding(Binding<String>)
    case content(WebViewContent)
    case controller(WebViewController)
  }

  package let configuration: WebViewConfiguration
  package var onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)?
  package var onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)?
  package let provenance: SourceProvenance

  private let source: Source
  private var scrollPolicy: NativeSurfaceScrollPassthroughPolicy = .none

  /// Allows a containing scroll view to take gestures beginning at the page boundary.
  /// A gesture and its momentum stay with the same owner. By default the page owns both.
  public func scrollPassthroughPolicy(_ policy: NativeSurfaceScrollPassthroughPolicy) -> Self {
    var copy = self
    copy.scrollPolicy = policy
    return copy
  }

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
    readAccessDirectory: URL? = nil,
    configuration: WebViewConfiguration = .init(),
    onNavigationChange: (@AppActor (WebViewNavigationState) -> Void)? = nil,
    onScriptMessage: (@AppActor (WebViewScriptMessage) -> Void)? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.source = .content(
      .html(html, baseURL: baseURL?.absoluteString, readAccessDirectory: readAccessDirectory)
    )
    self.configuration = configuration
    self.onNavigationChange = onNavigationChange
    self.onScriptMessage = onScriptMessage
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  /// Mounts a reusable controller, preserving its live page across disappearance.
  @AppActor
  public init(
    controller: WebViewController, fileID: StaticString = #fileID,
    line: UInt = #line, column: UInt = #column
  ) {
    self.source = .controller(controller)
    self.configuration = controller.configuration
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  public init(
    content: WebViewContent, configuration: WebViewConfiguration = .init(),
    fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column
  ) {
    self.source = .content(content)
    self.configuration = configuration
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
  public var body: NativeSurfaceView {
    let desiredContent = resolveDesiredContent()
    let config = configuration
    let navHandler = onNavigationChange
    let localScriptHandler = onScriptMessage
    let urlSync = makeURLSyncHandler()
    let external: WebViewController?
    if case .controller(let controller) = source { external = controller } else { external = nil }
    return NativeSurfaceView(
      makeController: { WebViewMount() },
      syncAndDescribe: { mount, commitContext in
        let controller = mount.select(external, committing: commitContext != nil)
        if var ctx = commitContext {
          let driver = Self.resolveDriver(in: ctx)
          let combinedScriptHandler = Self.resolveCombinedScriptHandler(
            local: localScriptHandler,
            in: ctx.environment
          )
          controller.sync(
            desiredContent: desiredContent,
            configuration: config,
            driver: driver,
            parentWindow: ctx.parentWindow,
            reconciler: ctx.reconciler,
            makeWakeClosure: ctx.makeWakeClosure,
            onNavigationChange: navHandler,
            onScriptMessage: combinedScriptHandler,
            syncExternalURL: urlSync,
            postCommitCallbacks: &ctx.postCommitCallbacks
          )
          commitContext = ctx
        }
        let nav = controller.lastNavigationState
        let fallbackURL: String? =
          switch desiredContent {
          case .url(let u): u
          case .html(_, let base, _): base ?? "about:blank"
          case .localFile(let url, _): url.absoluteString
          }
        let resolvedURL = nav.currentURL ?? fallbackURL
        let semanticLabel = nav.title.isEmpty ? (resolvedURL ?? "WebView") : nav.title
        return ManagedNativeSurfaceRenderSpec(
          surfaceID: controller.surfaceID,
          scrollPolicy: scrollPolicy,
          semanticRole: .webArea,
          semanticLabel: semanticLabel,
          semanticValue: resolvedURL,
          diagnosticTitle: "WebView Unavailable",
          diagnosticLabel: "WebView Error",
          diagnosticError: controller.lastError?.description,
          resolveDriverAndHandle: { [weak controller] in
            guard let controller, let activeDriver = controller.driver, controller.handle.isValid
            else {
              return nil
            }
            return (activeDriver, controller.handle)
          },
          onPollEvents: { [weak controller] in controller?.pollEventsNow() },
          onDisappear: { [weak mount, weak controller] in mount?.disappear(controller) }
        )
      },
      provenance: provenance
    )
  }
}

extension WebView {
  @AppActor
  private static func resolveDriver(in context: ManagedNativeSurfaceCommitContext)
    -> any WebViewDriver
  {
    if let explicit = context.environment.explicitWebViewDriver {
      return explicit
    }
    if context.environment.isHeadlessSession {
      let key = ObjectIdentifier(PerHostHeadlessWebViewDriverTag.self)
      let service = context.resolveHostService(key) {
        WebViewDriverFactory.makeHeadless()
      }
      if let typed = service as? any WebViewDriver {
        return typed
      }
      return WebViewDriverFactory.sharedHeadlessDriver
    }
    let key = ObjectIdentifier(PerHostLiveWebViewDriverTag.self)
    let service = context.resolveHostService(key) {
      WebViewDriverFactory.makeLiveDefault()
    }
    if let typed = service as? any WebViewDriver {
      return typed
    }
    return WebViewDriverFactory.sharedLiveDriver
  }

  @AppActor
  private func resolveDesiredContent() -> WebViewContent {
    switch source {
    case .urlBinding(let binding):
      return .url(binding.wrappedValue.absoluteString)
    case .urlStringBinding(let binding):
      return .url(binding.wrappedValue)
    case .content(let content): return content
    case .controller(let controller): return controller.desiredContent
    }
  }

  @AppActor
  private static func resolveCombinedScriptHandler(
    local: (@AppActor (WebViewScriptMessage) -> Void)?,
    in environment: EnvironmentValues
  ) -> (@AppActor (WebViewScriptMessage) -> Void)? {
    let envHandler = environment.webViewScriptMessageHandler?.handler
    switch (local, envHandler) {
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
    case .content, .controller:
      return nil
    }
  }
}
