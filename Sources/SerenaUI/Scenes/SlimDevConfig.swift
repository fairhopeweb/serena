private import SerenaCore

/// Validated window dimensions resolved by `SlimAppDevOverrides`.
public struct SlimAppWindowSize: Sendable, Equatable, Hashable {
  public let width: Int
  public let height: Int

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }
}

/// Optional dev-mode overrides resolved from `CommandLine.arguments` and
/// `SerenaConfiguration.current` for slim `Serena`-only `@main App` executables.
///
/// Supported overrides (CLI flags take precedence over environment/configuration values):
/// - `SERENA_DEV_TITLE` / `--title <title>`
/// - `SERENA_DEV_THEME` / `--theme light|dark`
/// - `SERENA_DEV_SIZE` / `--size <WxH>` (positive dimensions clamped to `120...8192`)
public struct SlimAppDevOverrides: Sendable, Equatable, Hashable {
  /// Minimum clamped width/height for `--size` / `SERENA_DEV_SIZE`.
  public static let minDimension: Int = 120
  /// Maximum clamped width/height for `--size` / `SERENA_DEV_SIZE`.
  public static let maxDimension: Int = 8_192

  /// Empty override set leaving all scene-declared values unchanged.
  public static let empty = SlimAppDevOverrides()

  public var title: String?
  public var colorScheme: ColorScheme?
  public var size: SlimAppWindowSize?

  public init(
    title: String? = nil,
    colorScheme: ColorScheme? = nil,
    size: SlimAppWindowSize? = nil
  ) {
    self.title = title
    self.colorScheme = colorScheme
    self.size = size
  }

  /// Overridden window width in logical points, if specified.
  public var width: Int? { size?.width }

  /// Overridden window height in logical points, if specified.
  public var height: Int? { size?.height }

  /// `true` when no dev-mode override fields are set.
  public var isEmpty: Bool {
    title == nil && colorScheme == nil && size == nil
  }

  /// Resolves dev-mode overrides from `arguments` (defaulting to process CLI arguments excluding
  /// argv[0]) and `config` (defaulting to `SerenaConfiguration.current` via
  /// `SerenaConfiguration.environmentVariable(_:)`), with CLI flags taking precedence over
  /// environment/configuration values.
  public static func resolve(
    arguments: [String] = Array(CommandLine.arguments.dropFirst()),
    config: (@Sendable (String) -> String?)? = nil
  ) -> SlimAppDevOverrides {
    let lookup: @Sendable (String) -> String? =
      config ?? { key in SerenaConfiguration.environmentVariable(key) }
    let env = Self.parseConfig(lookup)
    let cli = Self.parseArguments(arguments)
    return SlimAppDevOverrides(
      title: cli.title ?? env.title,
      colorScheme: cli.colorScheme ?? env.colorScheme,
      size: cli.size ?? env.size
    )
  }

  /// Resolves dev-mode overrides from `arguments` and an explicit environment/config dictionary,
  /// with CLI flags taking precedence over dictionary entries.
  public static func resolve(
    arguments: [String] = Array(CommandLine.arguments.dropFirst()),
    config: [String: String]
  ) -> SlimAppDevOverrides {
    Self.resolve(arguments: arguments, config: { key in config[key] })
  }

  /// Validates and trims a window title override, rejecting empty strings, NUL bytes, and ASCII
  /// control characters.
  public static func parseTitle(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty,
      !trimmed.utf8.contains(0),
      trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F })
    else {
      return nil
    }
    return trimmed
  }

  /// Parses `"light"` or `"dark"` (case-insensitive, trimmed) into a `ColorScheme`.
  public static func parseTheme(_ raw: String?) -> ColorScheme? {
    guard let raw else { return nil }
    switch raw.trimmingASCIIWhitespace().lowercasedASCII() {
    case "light":
      return .light
    case "dark":
      return .dark
    default:
      return nil
    }
  }

  /// Parses `<WxH>` positive integer dimensions (e.g. `"1024x640"`), rejecting malformed,
  /// non-finite, zero, negative, or overflowing inputs and clamping valid dimensions to
  /// `120...8192`.
  public static func parseSize(_ raw: String?) -> SlimAppWindowSize? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingASCIIWhitespace()
    guard !trimmed.isEmpty, !trimmed.utf8.contains(0) else { return nil }
    let parts = trimmed.split(omittingEmptySubsequences: false) { $0 == "x" || $0 == "X" }
    guard parts.count == 2 else { return nil }
    guard let rawWidth = Self.parsePositiveDimension(parts[0]),
      let rawHeight = Self.parsePositiveDimension(parts[1])
    else {
      return nil
    }
    let clampedWidth = min(max(rawWidth, Self.minDimension), Self.maxDimension)
    let clampedHeight = min(max(rawHeight, Self.minDimension), Self.maxDimension)
    return SlimAppWindowSize(width: clampedWidth, height: clampedHeight)
  }

  private static func parsePositiveDimension(_ token: Substring) -> Int? {
    guard !token.isEmpty else { return nil }
    guard token.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
    guard let value = Int(token), value > 0 else { return nil }
    return value
  }

  private static func parseConfig(
    _ lookup: @Sendable (String) -> String?
  ) -> SlimAppDevOverrides {
    SlimAppDevOverrides(
      title: Self.parseTitle(lookup("SERENA_DEV_TITLE")),
      colorScheme: Self.parseTheme(lookup("SERENA_DEV_THEME")),
      size: Self.parseSize(lookup("SERENA_DEV_SIZE"))
    )
  }

  private static func parseArguments(_ arguments: [String]) -> SlimAppDevOverrides {
    var title: String?
    var colorScheme: ColorScheme?
    var size: SlimAppWindowSize?
    var index = 0

    while index < arguments.count {
      let arg = arguments[index]
      if arg == "--" {
        break
      }
      if arg == "--title" {
        if index + 1 < arguments.count {
          if let parsed = Self.parseTitle(arguments[index + 1]) {
            title = parsed
          }
          index += 2
          continue
        }
      } else if arg.hasPrefix("--title=") {
        if let parsed = Self.parseTitle(String(arg.dropFirst("--title=".count))) {
          title = parsed
        }
      } else if arg == "--theme" {
        if index + 1 < arguments.count {
          if let parsed = Self.parseTheme(arguments[index + 1]) {
            colorScheme = parsed
          }
          index += 2
          continue
        }
      } else if arg.hasPrefix("--theme=") {
        if let parsed = Self.parseTheme(String(arg.dropFirst("--theme=".count))) {
          colorScheme = parsed
        }
      } else if arg == "--size" {
        if index + 1 < arguments.count {
          if let parsed = Self.parseSize(arguments[index + 1]) {
            size = parsed
          }
          index += 2
          continue
        }
      } else if arg.hasPrefix("--size=") {
        if let parsed = Self.parseSize(String(arg.dropFirst("--size=".count))) {
          size = parsed
        }
      }
      index += 1
    }

    return SlimAppDevOverrides(title: title, colorScheme: colorScheme, size: size)
  }
}

extension WindowSceneDescriptor {
  /// Returns a copy of this descriptor with any non-nil `SlimAppDevOverrides` applied
  /// (window title, logical size, and color scheme).
  public func applying(_ overrides: SlimAppDevOverrides) -> WindowSceneDescriptor {
    guard !overrides.isEmpty else { return self }
    let nextWidth = overrides.size?.width ?? width
    let nextHeight = overrides.size?.height ?? height
    let nextMinSize: SIMD2<Float>? =
      if let size = overrides.size, let existingMin = minSize {
        SIMD2<Float>(
          min(existingMin.x, Float(size.width)),
          min(existingMin.y, Float(size.height))
        )
      } else {
        minSize
      }
    let nextMaxSize: SIMD2<Float>? =
      if let size = overrides.size, let existingMax = maxSize {
        SIMD2<Float>(
          max(existingMax.x, Float(size.width)),
          max(existingMax.y, Float(size.height))
        )
      } else {
        maxSize
      }
    let nextThemePreference: SceneThemePreference? =
      overrides.colorScheme.map { .colorScheme($0) } ?? themePreference
    let nextColorScheme: ColorScheme? = overrides.colorScheme ?? colorScheme
    let nextExplicitTheme: Theme? = overrides.colorScheme != nil ? nil : explicitTheme
    let baseApply = applyEnvironment
    let overriddenScheme = overrides.colorScheme
    let nextApply: @Sendable (inout EnvironmentValues) -> Void =
      if let overriddenScheme {
        { env in
          baseApply(&env)
          env.theme = .preset(for: overriddenScheme)
        }
      } else {
        baseApply
      }

    return WindowSceneDescriptor(
      id: id,
      title: overrides.title ?? title,
      width: nextWidth,
      height: nextHeight,
      minSize: nextMinSize,
      maxSize: nextMaxSize,
      resizable: resizable,
      resizability: resizability,
      drawsWhileInactive: drawsWhileInactive,
      titlebarStyle: titlebarStyle,
      decorations: decorations,
      transparent: transparent,
      behindWindowMaterial: behindWindowMaterial,
      backdropMask: backdropMask,
      themeResolver: themeResolver,
      autoOpenOnLaunch: autoOpenOnLaunch,
      isGroup: isGroup,
      presentMode: presentMode,
      explicitTheme: nextExplicitTheme,
      colorScheme: nextColorScheme,
      themePreference: nextThemePreference,
      provenance: provenance,
      overlaySpec: overlaySpec,
      contentSizing: contentSizing,
      initiallyVisible: initiallyVisible,
      isOverlayPanel: isOverlayPanel,
      isSettings: isSettings,
      chrome: chrome,
      ownership: ownership,
      onResignKey: onResignKey,
      frameAutosaveName: frameAutosaveName,
      valueTypeID: valueTypeID,
      makeRoot: makeRoot,
      makeRootForValue: makeRootForValue,
      applyEnvironment: nextApply
    )
  }
}
