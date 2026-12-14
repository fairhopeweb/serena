public import SerenaInspector
package import SerenaRuntime
public import SerenaUI

/// Outcome produced when parsing custom `ToolingApp.ExtraOptions` tokens.
public enum ToolingExtraParseResult<Options: Sendable>: Sendable {
  /// Parsed custom options; continue launching the application.
  case parsed(Options)
  /// Request a clean exit writing `message` to stdout (e.g., `--version`).
  case cleanExit(String)
}

/// Pure-Swift custom CLI options contract composed alongside `CLIArgs` by `ToolingApp`.
public protocol ToolingExtraOptions: Sendable {
  /// Help lines shown under `--help`.
  static var helpLines: [String] { get }

  /// Hidden diagnostic help lines shown only under `--help-hidden`.
  static var hiddenHelpLines: [String] { get }

  /// Parses unrecognized CLI tokens not consumed by `CLIArgs`.
  static func parse(
    extraArguments: [String]
  ) throws(CLIArgsError) -> ToolingExtraParseResult<Self>
}

extension ToolingExtraOptions {
  public static var helpLines: [String] { [] }
  public static var hiddenHelpLines: [String] { [] }
}

/// Default empty `ExtraOptions` type for `ToolingApp` conformers that declare no custom CLI flags.
public struct EmptyLaunchOptions: ToolingExtraOptions, Sendable, Equatable {
  public init() {}

  public static func parse(
    extraArguments: [String]
  ) throws(CLIArgsError) -> ToolingExtraParseResult<Self> {
    guard let first = extraArguments.first else {
      return .parsed(Self())
    }
    if first.hasPrefix("-") {
      throw .unknownFlag(first)
    }
    throw .unexpectedPositionalArgument(first)
  }
}

/// Resolved launch context passed to `ToolingApp.makeApp(options:context:)` before opening a window
/// or running a headless capture pipeline.
public struct ToolingLaunchContext: Sendable {
  public let args: CLIArgs
  public let isLiveWindowMode: Bool

  package init(args: CLIArgs, isLiveWindowMode: Bool) {
    self.args = args
    self.isLiveWindowMode = isLiveWindowMode
  }
}

/// Opt-in declarative application protocol layered on `SerenaUI.App` that adds built-in CLI flags,
/// multi-scene (`NamedScene`) selection, headless capture pipelines, hot-token reloading, and live
/// JSON-RPC inspector hosting with zero manual `main()` boilerplate.
@AppActor
public protocol ToolingApp: App {
  /// Optional custom CLI options composed alongside `CLIArgs`.
  associatedtype ExtraOptions: ToolingExtraOptions = EmptyLaunchOptions

  /// Executable name displayed in `--help` usage and diagnostic logs.
  nonisolated static var executableName: String { get }

  /// One-line summary displayed in `--help` output.
  nonisolated static var abstract: String { get }

  /// Optional live knob store exposed to `InspectorServer`.
  var knobs: InspectorKnobStore { get }

  /// Optional synchronous `@AppActor` initializer receiving parsed `ExtraOptions`.
  init(options: ExtraOptions)

  /// Constructs the application synchronously on `@AppActor` before resolving scenes.
  /// OS Thread 0 may be waiting. Do not block on main-actor or native event-loop work here,
  /// in scene builders, or in `formatSummary`. Start asynchronous work in a view task.
  static func makeApp(
    options: ExtraOptions,
    context: ToolingLaunchContext
  ) throws -> Self

  /// Prepares a headless capture or inspector session. Asynchronous dependencies, including
  /// `MainActor`, can run here. Help bypasses construction; listing scenes uses `makeApp`.
  static func makeHeadlessApp(
    options: ExtraOptions,
    context: ToolingLaunchContext
  ) async throws -> Self

  /// Optional completion summary printed by `main()` when `result.standardOutput` is empty.
  func formatSummary(for result: AppRunResult) -> String?
}

extension ToolingApp {
  public nonisolated static var executableName: String { String(describing: Self.self) }
  public nonisolated static var abstract: String { "" }

  public var knobs: InspectorKnobStore { InspectorKnobStore() }

  public init(options: ExtraOptions) {
    self.init()
  }

  public static func makeApp(
    options: ExtraOptions,
    context: ToolingLaunchContext
  ) throws -> Self {
    Self(options: options)
  }

  public static func makeHeadlessApp(
    options: ExtraOptions,
    context: ToolingLaunchContext
  ) async throws -> Self {
    try makeApp(options: options, context: context)
  }

  public func formatSummary(for result: AppRunResult) -> String? {
    nil
  }

  /// Synchronous OS Thread-0 entry point parsing CLI flags and launching this application.
  @available(*, noasync, message: "Use SerenaAppRunner.run for async headless execution.")
  public nonisolated static func main() throws {
    try SerenaAppRunner.launchAndExit(Self.self)
  }
}

// MARK: - AppSceneCatalog Tooling Helpers

extension AppSceneCatalog {
  /// Returns runnable tooling `SceneDescriptor` entries declared by `appType`.
  @AppActor
  package static func descriptors<A: App>(for appType: A.Type) -> [SceneDescriptor] {
    descriptors(for: appType.init())
  }

  /// Returns runnable tooling `SceneDescriptor` entries declared by `app`.
  @AppActor
  package static func descriptors<A: App>(for app: A) -> [SceneDescriptor] {
    sceneEntries(for: app).map(\.descriptor)
  }

  /// Resolves `app`'s scene graph into runnable `AppSceneEntry<AnyView>` entries.
  @AppActor
  package static func sceneEntries<A: App>(for app: A) -> [AppSceneEntry<AnyView>] {
    sceneEntries(from: resolve(app))
  }

  /// Converts a `SceneCatalog` into runnable `AppSceneEntry<AnyView>` entries without duplicate
  /// scene names, omitting payload-required windows unless overridden by a `NamedScene`, and
  /// placing `"default"` first whenever declared so launches without `--scene` select it
  /// deterministically.
  package static func sceneEntries(from catalog: SceneCatalog) -> [AppSceneEntry<AnyView>] {
    var namedByName: [String: AppSceneEntry<AnyView>] = [:]
    var namedOrder: [String] = []
    for named in catalog.namedScenes {
      let resolvedName = Self.normalizedNamedSceneName(named.name)
      if namedByName[resolvedName] == nil {
        namedOrder.append(resolvedName)
      }
      namedByName[resolvedName] = Self.makeNamedEntry(from: named, resolvedName: resolvedName)
    }
    let namedNames = Set(namedOrder)

    var entries: [AppSceneEntry<AnyView>] = []
    entries.reserveCapacity(catalog.windows.count + namedOrder.count)
    var usedWindowNames: Set<String> = []
    var emittedNamed: Set<String> = []

    for window in catalog.windows {
      if window.makeRootForValue != nil || window.valueTypeID != nil {
        continue
      }
      let baseName = (window.id.isEmpty || window.id == "main") ? "default" : window.id
      if let overrideEntry = namedByName[baseName] {
        if emittedNamed.insert(baseName).inserted {
          entries.append(overrideEntry)
        }
        continue
      }
      let resolvedName = Self.allocateUniqueSceneName(
        baseName,
        used: &usedWindowNames,
        reserved: namedNames
      )
      entries.append(Self.makeWindowEntry(from: window, resolvedName: resolvedName))
    }

    for name in namedOrder where !emittedNamed.contains(name) {
      if let entry = namedByName[name] {
        entries.append(entry)
      }
    }

    if let defaultIndex = entries.firstIndex(where: { $0.name == "default" }), defaultIndex > 0 {
      let defaultEntry = entries.remove(at: defaultIndex)
      entries.insert(defaultEntry, at: 0)
    }

    return entries
  }

  /// Builds a non-registered metadata fallback from the first declared window for live daemon
  /// launches whose runnable scene list is empty.
  internal static func liveDaemonFallbackEntry(
    from catalog: SceneCatalog
  ) -> AppSceneEntry<AnyView>? {
    guard catalog.runsAsDaemon, let window = catalog.windows.first else { return nil }
    let baseName = (window.id.isEmpty || window.id == "main") ? "default" : window.id
    return Self.makeWindowEntry(from: window, resolvedName: baseName)
  }

  private static func normalizedNamedSceneName(_ raw: String) -> String {
    raw.isEmpty ? "default" : raw
  }

  private static func allocateUniqueSceneName(
    _ base: String,
    used: inout Set<String>,
    reserved: Set<String>
  ) -> String {
    if !reserved.contains(base) && used.insert(base).inserted {
      return base
    }
    var suffix = 2
    while true {
      let candidate = "\(base)#\(suffix)"
      if !reserved.contains(candidate) && used.insert(candidate).inserted {
        return candidate
      }
      suffix += 1
    }
  }

  private static func makeWindowEntry(
    from window: WindowSceneDescriptor,
    resolvedName: String
  ) -> AppSceneEntry<AnyView> {
    let hasThemePreference =
      window.themePreference != nil || window.explicitTheme != nil || window.colorScheme != nil
    let defaultTheme: Theme? = hasThemePreference ? window.resolvedTheme() : nil
    return AppSceneEntry<AnyView>(
      name: resolvedName,
      description: window.title,
      provenance: window.provenance,
      defaultTitle: window.title,
      defaultWidth: window.width,
      defaultHeight: window.height,
      defaultTheme: defaultTheme,
      presentMode: window.presentMode,
      applyEnvironment: window.applyEnvironment,
      makeRoot: window.makeRoot
    )
  }

  private static func makeNamedEntry(
    from named: NamedSceneDescriptor,
    resolvedName: String
  ) -> AppSceneEntry<AnyView> {
    let hasThemePreference =
      named.themePreference != nil || named.explicitTheme != nil || named.colorScheme != nil
    let defaultTheme: Theme? = hasThemePreference ? named.resolvedTheme() : nil
    return AppSceneEntry<AnyView>(
      name: resolvedName,
      description: named.description,
      provenance: named.provenance,
      defaultTitle: nil,
      defaultWidth: named.width,
      defaultHeight: named.height,
      defaultTheme: defaultTheme,
      presentMode: named.presentMode,
      applyEnvironment: named.applyEnvironment,
      makeRoot: named.makeRoot
    )
  }
}
