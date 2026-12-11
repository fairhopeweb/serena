private import ArgumentParser
public import Logging
private import SerenaCore
public import SerenaRender
public import SerenaUI

/// Typed validation errors emitted by `CLIArgs.parse(_:dropExecutableName:)` and
/// `SerenaLaunchOptions.toCLIArgs()`.
public enum CLIArgsError: Error, Sendable, Equatable, CustomStringConvertible {
  case unknownFlag(String)
  case missingValue(flag: String)
  case emptyValue(flag: String)
  case invalidSize(String)
  case invalidNumber(flag: String, value: String)
  case invalidTheme(String)
  case invalidPresentMode(String)
  case invalidLogLevel(String)
  case unexpectedPositionalArgument(String)
  case invalidArgument(String)

  public var description: String {
    switch self {
    case .unknownFlag(let flag):
      return "Unknown CLI flag '\(flag)'"
    case .missingValue(let flag):
      return "Flag '\(flag)' requires a value"
    case .emptyValue(let flag):
      return "Flag '\(flag)' value must not be empty"
    case .invalidSize(let raw):
      return "Invalid --size '\(raw)'; expected WxH with positive dimensions (e.g. 800x600)"
    case .invalidNumber(let flag, let value):
      return "Invalid numeric value '\(value)' for '\(flag)'"
    case .invalidTheme(let raw):
      return "Invalid --theme '\(raw)'; expected 'light' or 'dark'"
    case .invalidPresentMode(let raw):
      return "Invalid --present-mode '\(raw)'; expected 'fifo', 'mailbox', or 'immediate'"
    case .invalidLogLevel(let raw):
      return
        "Invalid --log-level '\(raw)'; expected trace, debug, info, notice, warning, error, "
        + "or critical"
    case .unexpectedPositionalArgument(let arg):
      return "Unexpected positional argument '\(arg)'"
    case .invalidArgument(let message):
      return message
    }
  }
}

/// Typed CLI flag configuration for Serena headless verification, capture pipelines, scene
/// selection, live inspector serving, hot-token patching, and log-level control.
public struct CLIArgs: Sendable, Equatable {
  /// Maximum finite timestamp supported by `--at` (24 hours in seconds).
  public static let maxAtSeconds: Double = 86_400.0

  public var snapPath: String?
  public var treePath: String?
  public var scriptPath: String?
  public var tracePath: String?
  public var stripPath: String?
  public var videoPath: String?
  public var atSeconds: Double?
  public var width: Int
  public var height: Int
  public var scale: Float
  public var colorScheme: ColorScheme
  public var fps: Double
  public var frames: Int?
  public var columns: Int
  public var settle: Bool
  public var scene: String?
  public var listScenes: Bool
  public var inspectorSocketPath: String?
  public var inspectorTCPHost: String?
  public var inspectorTCPPort: Int?
  public var hotTokensPath: String?
  public var forceWindow: Bool
  public var forceHeadless: Bool
  public var title: String?
  public var presentMode: SurfacePresentMode
  public var logLevel: Logger.Level?
  public var showHelp: Bool
  public var hasExplicitSize: Bool
  public var hasExplicitTheme: Bool
  public var hasExplicitPresentMode: Bool

  public init(
    snapPath: String? = nil,
    treePath: String? = nil,
    scriptPath: String? = nil,
    tracePath: String? = nil,
    stripPath: String? = nil,
    videoPath: String? = nil,
    atSeconds: Double? = nil,
    width: Int = 800,
    height: Int = 600,
    scale: Float = 1.0,
    colorScheme: ColorScheme = .light,
    fps: Double = 60.0,
    frames: Int? = nil,
    columns: Int = 4,
    settle: Bool = false,
    scene: String? = nil,
    listScenes: Bool = false,
    inspectorSocketPath: String? = nil,
    inspectorTCPHost: String? = nil,
    inspectorTCPPort: Int? = nil,
    hotTokensPath: String? = nil,
    forceWindow: Bool = false,
    forceHeadless: Bool = false,
    title: String? = nil,
    presentMode: SurfacePresentMode = .fifo,
    logLevel: Logger.Level? = nil,
    showHelp: Bool = false,
    hasExplicitSize: Bool = false,
    hasExplicitTheme: Bool = false,
    hasExplicitPresentMode: Bool = false
  ) {
    self.snapPath = snapPath
    self.treePath = treePath
    self.scriptPath = scriptPath
    self.tracePath = tracePath
    self.stripPath = stripPath
    self.videoPath = videoPath
    self.atSeconds = atSeconds
    self.width = width
    self.height = height
    self.scale = scale
    self.colorScheme = colorScheme
    self.fps = fps
    self.frames = frames
    self.columns = columns
    self.settle = settle
    self.scene = scene
    self.listScenes = listScenes
    self.inspectorSocketPath = inspectorSocketPath
    self.inspectorTCPHost = inspectorTCPHost
    self.inspectorTCPPort = inspectorTCPPort
    self.hotTokensPath = hotTokensPath
    self.forceWindow = forceWindow
    self.forceHeadless = forceHeadless
    self.title = title
    self.presentMode = presentMode
    self.logLevel = logLevel
    self.showHelp = showHelp
    self.hasExplicitSize = hasExplicitSize
    self.hasExplicitTheme = hasExplicitTheme
    self.hasExplicitPresentMode = hasExplicitPresentMode
  }

  /// Whether any headless artifact export flag was specified.
  public var hasHeadlessOutputs: Bool {
    snapPath != nil || treePath != nil || tracePath != nil || stripPath != nil || videoPath != nil
  }

  /// Whether any headless export, script replay, or scene-listing flag was specified.
  public var hasHeadlessOutputFlags: Bool {
    hasHeadlessOutputs || scriptPath != nil || listScenes
  }

  /// Whether `SERENA_HEADLESS` is set to a truthy value (`1`, `true`, `yes`) in configuration.
  ///
  /// Logs a structured warning via `Logger.current` when an unrecognized non-empty value is set.
  public static var isSerenaHeadlessEnvSet: Bool {
    guard let raw = SerenaConfiguration.trimmedString(forKey: "serena.headless") else {
      return false
    }
    switch raw.lowercased() {
    case "1", "true", "yes":
      return true
    case "0", "false", "no":
      return false
    default:
      Logger.current.warning(
        "Unrecognized SERENA_HEADLESS value; treating as false",
        metadata: ["serena.component": "tooling", "value": "\(raw)"]
      )
      return false
    }
  }

  /// Whether this CLI configuration requests a live interactive desktop window.
  public var shouldRunLiveWindow: Bool {
    shouldRunLiveWindow(isHeadlessEnvSet: Self.isSerenaHeadlessEnvSet)
  }

  /// Deterministic live-window mode check accepting an explicit `SERENA_HEADLESS` state.
  public func shouldRunLiveWindow(isHeadlessEnvSet: Bool) -> Bool {
    forceWindow
      || (!forceHeadless && !hasHeadlessOutputFlags && inspectorSocketPath == nil
        && inspectorTCPPort == nil && !isHeadlessEnvSet)
  }

  /// Parses `CommandLine.arguments`, dropping the leading executable name automatically.
  public static func parseCommandLine(
    _ argv: [String] = CommandLine.arguments
  ) throws(CLIArgsError) -> CLIArgs {
    try Self.parse(argv, dropExecutableName: true)
  }

  /// Parses CLI flags via `SerenaLaunchOptions` (`ArgumentParser`) with strict validation.
  public static func parse(
    _ rawArguments: [String],
    dropExecutableName: Bool = false
  ) throws(CLIArgsError) -> CLIArgs {
    let tokens =
      dropExecutableName && !rawArguments.isEmpty
      ? Array(rawArguments.dropFirst())
      : rawArguments
    let parsed: SerenaLaunchOptions
    do {
      parsed = try SerenaLaunchOptions.parse(tokens)
    } catch {
      if error is CleanExit || SerenaLaunchOptions.exitCode(for: error).isSuccess {
        return CLIArgs(showHelp: true)
      }
      throw ArgumentParserErrorMapper.cliArgsError(from: error, type: SerenaLaunchOptions.self)
    }
    return try parsed.toCLIArgs()
  }

  /// Generates a formatted `--help` usage guide from `SerenaLaunchOptions`.
  public static func helpText(executableName: String = "serena") -> String {
    let raw = SerenaLaunchOptions.helpMessage(columns: 100)
    guard raw.hasPrefix("USAGE: ") else {
      return raw
    }
    let afterUsage = raw.dropFirst("USAGE: ".count)
    guard let tokenEnd = afterUsage.firstIndex(where: { $0 == " " || $0 == "\n" }) else {
      return "Usage: \(executableName)"
    }
    return "Usage: \(executableName)" + afterUsage[tokenEnd...]
  }
}
