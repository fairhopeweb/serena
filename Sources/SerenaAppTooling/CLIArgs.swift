public import Logging
private import SerenaCore
private import SerenaInspector
public import SerenaRender
public import SerenaUI

/// Typed validation errors emitted by `CLIArgs.parse(_:dropExecutableName:)`.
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
  package static let maxAtSeconds: Double = 86_400.0

  package var snapPath: String?
  package var treePath: String?
  package var scriptPath: String?
  internal var fixtureRequest: FixtureRequest?
  internal var fixture: FailureFixture?
  package var tracePath: String?
  package var stripPath: String?
  package var videoPath: String?
  package var atSeconds: Double?
  public var width: Int
  public var height: Int
  public var scale: Float
  public var colorScheme: ColorScheme
  package var fps: Double
  package var frames: Int?
  package var columns: Int
  package var settle: Bool
  public var scene: String?
  public var listScenes: Bool
  package var inspectorSocketPath: String?
  package var inspectorTCPHost: String?
  package var inspectorTCPPort: Int?
  package var hotTokensPath: String?
  package var forceWindow: Bool
  package var forceHeadless: Bool
  package var title: String?
  package var presentMode: SurfacePresentMode
  package var logLevel: Logger.Level?
  public var showHelp: Bool
  package var showHiddenHelp: Bool
  package var hasExplicitSize: Bool
  package var hasExplicitTheme: Bool
  package var hasExplicitPresentMode: Bool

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
    showHiddenHelp: Bool = false,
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
    self.showHiddenHelp = showHiddenHelp
    self.hasExplicitSize = hasExplicitSize
    self.hasExplicitTheme = hasExplicitTheme
    self.hasExplicitPresentMode = hasExplicitPresentMode
  }

  /// Whether any headless artifact export flag was specified.
  package var hasHeadlessOutputs: Bool {
    snapPath != nil || treePath != nil || tracePath != nil || stripPath != nil || videoPath != nil
  }

  /// Whether any headless export, script replay, or scene-listing flag was specified.
  package var hasHeadlessOutputFlags: Bool {
    hasHeadlessOutputs || scriptPath != nil || fixtureRequest != nil || listScenes
  }

  /// Whether `SERENA_HEADLESS` is set to a truthy value (`1`, `true`, `yes`) in configuration.
  package static var isSerenaHeadlessEnvSet: Bool {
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
  package func shouldRunLiveWindow(isHeadlessEnvSet: Bool) -> Bool {
    forceWindow
      || (!forceHeadless && !hasHeadlessOutputFlags && inspectorSocketPath == nil
        && inspectorTCPPort == nil && !isHeadlessEnvSet)
  }

  /// Parses `CommandLine.arguments`, dropping the leading executable name automatically.
  package static func parseCommandLine(
    _ argv: [String] = CommandLine.arguments
  ) throws(CLIArgsError) -> CLIArgs {
    try Self.parse(argv, dropExecutableName: true)
  }

  /// Parses built-in Serena CLI flags strictly, rejecting unknown flags or positional arguments.
  public static func parse(
    _ rawArguments: [String],
    dropExecutableName: Bool = false
  ) throws(CLIArgsError) -> CLIArgs {
    let (args, extras) = try Self.parseSplittingExtras(
      rawArguments,
      dropExecutableName: dropExecutableName
    )
    if args.showHelp || args.showHiddenHelp {
      return args
    }
    if let first = extras.first {
      if first.hasPrefix("-") {
        throw .unknownFlag(first)
      }
      throw .unexpectedPositionalArgument(first)
    }
    return args
  }

  /// Parses built-in Serena flags and returns any unrecognized tokens in `extraArguments` for
  /// `ToolingApp.ExtraOptions` parsing.
  package static func parseSplittingExtras(
    _ rawArguments: [String],
    dropExecutableName: Bool = false
  ) throws(CLIArgsError) -> (args: CLIArgs, extraArguments: [String]) {
    let tokens =
      dropExecutableName && !rawArguments.isEmpty
      ? Array(rawArguments.dropFirst())
      : rawArguments
    var result = CLIArgs()
    var flags: [String] = []
    var extras: [String] = []
    var index = 0

    while index < tokens.count {
      let token = tokens[index]
      if token == "--" {
        extras.append(contentsOf: tokens[(index + 1)...])
        break
      }
      if token == "-h" || token == "--help" {
        result.showHelp = true
        index += 1
        continue
      }
      if token == "--help-hidden" {
        result.showHelp = true
        result.showHiddenHelp = true
        index += 1
        continue
      }
      if let (flag, inlineValue) = Self.splitFlag(token) {
        flags.append(flag)
        if Self.boolFlags.contains(flag) {
          if inlineValue != nil {
            throw .unknownFlag("\(flag)=...")
          }
          Self.applyBoolFlag(flag, into: &result)
          index += 1
          continue
        }
        if Self.valueFlags.contains(flag) {
          let value: String
          if let inlineValue {
            guard !inlineValue.isEmpty else { throw .missingValue(flag: flag) }
            value = inlineValue
            index += 1
          } else {
            guard index + 1 < tokens.count else { throw .missingValue(flag: flag) }
            value = tokens[index + 1]
            index += 2
          }
          try Self.applyValueFlag(flag, value: value, into: &result)
          continue
        }
      }
      extras.append(token)
      index += 1
    }
    if !result.showHelp, let request = result.fixtureRequest {
      try request.validate(flags: flags, args: result, hasExtras: !extras.isEmpty)
    }
    return (result, extras)
  }

  /// Generates a formatted `--help` usage guide for `executableName`.
  package static func helpText(
    executableName: String = "serena",
    abstract: String = "",
    extraHelpLines: [String] = [],
    hiddenHelpLines: [String] = [],
    includeHidden: Bool = false
  ) -> String {
    var lines: [String] = []
    if !abstract.isEmpty {
      lines.append("OVERVIEW: \(abstract)")
      lines.append("")
    }
    lines.append("Usage: \(executableName) [options]")
    lines.append("")
    lines.append("OPTIONS:")
    if !extraHelpLines.isEmpty {
      lines.append(contentsOf: extraHelpLines)
    }
    if includeHidden && !hiddenHelpLines.isEmpty {
      lines.append(contentsOf: hiddenHelpLines)
    }
    lines.append(contentsOf: Self.builtInHelpLines)
    return lines.joined(separator: "\n")
  }
}

extension CLIArgs {
  private static let boolFlags: Set<String> = [
    "--settle", "--list-scenes", "--window", "--headless",
  ]

  private static let valueFlags: Set<String> = [
    "--snap", "--tree", "--script", "--trace", "--strip", "--video",
    "--at", "--size", "--scale", "--theme", "--fps", "--frames", "--cols",
    "--scene", "--inspector-sock", "--inspector-tcp", "--hot-tokens",
    "--title", "--present-mode", "--log-level", "--capture-fixture", "--replay-fixture",
  ]

  private static let builtInHelpLines: [String] = [
    "  --snap <out.png>           Write deterministic RGBA8 PNG snapshot.",
    "  --tree <out.json>          Write semantic + layout + #fileID:#line tree JSON.",
    "  --script <file.json>       Replay timestamped synthetic input script JSON.",
    "  --capture-fixture <json>   Save --scene and sanitized --script for a public test scene.",
    "                             Pointer, scroll, resize, theme and settle events only.",
    "  --replay-fixture <json>    Replay a trusted fixture in this app. No automatic exports.",
    "                             --tree, --snap and --trace may expose private content.",
    "  --trace <out.jsonl>        Write motion-lint JSONL trace.",
    "  --strip <out.png>          Write tiled contact-sheet PNG across --frames.",
    "  --video <out.mp4>          Encode raw RGBA8 video via ffmpeg (.mp4/.mov/.webm).",
    "  --at <seconds>             Advance virtual clock to SECONDS before capture.",
    "  --size <WxH>               Logical viewport dimensions (default: 800x600).",
    "  --scale <scale>            Backing pixel scale factor (default: 1.0).",
    "  --theme <theme>            Semantic color scheme: light or dark (default: light).",
    "  --fps <fps>                Frame rate for replay, trace, strip, and video (default: 60).",
    "  --frames <count>           Number of frames to capture for --strip or --video.",
    "  --cols <count>             Column count for --strip contact sheets (default: 4).",
    "  --settle                   Advance until springs, animations, and commits settle.",
    "  --scene <name>             Run named scene registered with SerenaAppRunner.",
    "  --list-scenes              Print registered scenes as JSON and exit.",
    "  --inspector-sock <path>    Serve live JSON-RPC 2.0 inspector on Unix socket PATH.",
    "  --inspector-tcp <endpoint> Serve live JSON-RPC 2.0 inspector on loopback TCP.",
    "  --hot-tokens <path>        Load live theme/token JSON overrides from PATH.",
    "  --window                   Run interactive desktop window.",
    "  --headless                 Force deterministic headless execution.",
    "  --title <string>           Override desktop window title.",
    "  --present-mode <mode>      Swapchain mode: fifo, mailbox, or immediate (default: fifo).",
    "  --log-level <level>        Log level: trace|debug|info|notice|warning|error|critical.",
    "  -h, --help                 Show help information.",
  ]

  private static func splitFlag(_ token: String) -> (flag: String, inlineValue: String?)? {
    guard token.hasPrefix("--"), token.count > 2 else { return nil }
    if let eq = token.firstIndex(of: "=") {
      return (String(token[..<eq]), String(token[token.index(after: eq)...]))
    }
    return (token, nil)
  }

  private static func applyBoolFlag(_ flag: String, into result: inout CLIArgs) {
    switch flag {
    case "--settle": result.settle = true
    case "--list-scenes": result.listScenes = true
    case "--window": result.forceWindow = true
    case "--headless": result.forceHeadless = true
    default: break
    }
  }

  private static func applyValueFlag(
    _ flag: String,
    value: String,
    into result: inout CLIArgs
  ) throws(CLIArgsError) {
    guard !value.isEmpty else {
      throw .emptyValue(flag: flag)
    }
    switch flag {
    case "--snap": result.snapPath = value
    case "--tree": result.treePath = value
    case "--script": result.scriptPath = value
    case "--capture-fixture": result.fixtureRequest = .capture(value)
    case "--replay-fixture": result.fixtureRequest = .replay(value)
    case "--trace": result.tracePath = value
    case "--strip": result.stripPath = value
    case "--video": result.videoPath = value
    case "--scene": result.scene = value
    case "--inspector-sock": result.inspectorSocketPath = value
    case "--hot-tokens": result.hotTokensPath = value
    case "--title": result.title = value
    case "--at":
      guard let seconds = Double(value),
        seconds.isFinite && seconds >= 0.0 && seconds <= Self.maxAtSeconds
      else { throw .invalidNumber(flag: flag, value: value) }
      result.atSeconds = seconds
    case "--size":
      let (w, h) = try Self.parseSize(value)
      result.width = w
      result.height = h
      result.hasExplicitSize = true
    case "--scale":
      guard let parsed = Float(value), parsed.isFinite && parsed > 0.0 && parsed <= 16.0 else {
        throw .invalidNumber(flag: flag, value: value)
      }
      result.scale = parsed
    case "--theme":
      result.colorScheme = try Self.parseTheme(value)
      result.hasExplicitTheme = true
    case "--fps":
      guard let parsed = Double(value), parsed.isFinite && parsed > 0.0 && parsed <= 1_000.0 else {
        throw .invalidNumber(flag: flag, value: value)
      }
      result.fps = parsed
    case "--frames":
      guard let parsed = Int(value), parsed >= 1 && parsed <= 100_000 else {
        throw .invalidNumber(flag: flag, value: value)
      }
      result.frames = parsed
    case "--cols":
      guard let parsed = Int(value), parsed >= 1 && parsed <= 1_024 else {
        throw .invalidNumber(flag: flag, value: value)
      }
      result.columns = parsed
    case "--present-mode":
      result.presentMode = try Self.parsePresentMode(value)
      result.hasExplicitPresentMode = true
    case "--inspector-tcp":
      do {
        let (host, port) = try InspectorTransport.parseLoopbackTCP(value, allowZeroPort: true)
        result.inspectorTCPHost = host
        result.inspectorTCPPort = port
      } catch {
        throw .invalidArgument("Invalid --inspector-tcp '\(value)': \(error)")
      }
    case "--log-level":
      guard let parsed = SerenaLogging.parseLogLevel(value) else {
        throw .invalidLogLevel(value)
      }
      result.logLevel = parsed
    default:
      throw .unknownFlag(flag)
    }
  }

  package static func parseSize(_ raw: String) throws(CLIArgsError) -> (Int, Int) {
    let lower = raw.lowercased()
    let parts = lower.split(separator: "x", omittingEmptySubsequences: false)
    guard parts.count == 2,
      let w = Int(parts[0]),
      let h = Int(parts[1]),
      w >= 1 && w <= 16_384 && h >= 1 && h <= 16_384
    else {
      throw .invalidSize(raw)
    }
    return (w, h)
  }

  package static func parseTheme(_ raw: String) throws(CLIArgsError) -> ColorScheme {
    switch raw.lowercased() {
    case "light": return .light
    case "dark": return .dark
    default: throw .invalidTheme(raw)
    }
  }

  package static func parsePresentMode(_ raw: String) throws(CLIArgsError) -> SurfacePresentMode {
    switch raw.lowercased() {
    case "fifo": return .fifo
    case "mailbox": return .mailbox
    case "immediate": return .immediate
    default: throw .invalidPresentMode(raw)
    }
  }
}
