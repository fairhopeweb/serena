public import SerenaGPU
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
  case unexpectedPositionalArgument(String)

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
    case .unexpectedPositionalArgument(let arg):
      return "Unexpected positional argument '\(arg)'"
    }
  }
}

/// Deterministic, zero-`Foundation` CLI flag configuration for Serena headless verification,
/// capture pipelines, scene selection, live inspector serving, and hot-token patching.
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
  public var hotTokensPath: String?
  public var forceWindow: Bool
  public var forceHeadless: Bool
  public var title: String?
  public var presentMode: SurfacePresentMode
  public var showHelp: Bool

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
    hotTokensPath: String? = nil,
    forceWindow: Bool = false,
    forceHeadless: Bool = false,
    title: String? = nil,
    presentMode: SurfacePresentMode = .fifo,
    showHelp: Bool = false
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
    self.hotTokensPath = hotTokensPath
    self.forceWindow = forceWindow
    self.forceHeadless = forceHeadless
    self.title = title
    self.presentMode = presentMode
    self.showHelp = showHelp
  }

  /// Whether any headless artifact export flag was specified.
  public var hasHeadlessOutputs: Bool {
    snapPath != nil || treePath != nil || tracePath != nil || stripPath != nil || videoPath != nil
  }

  /// Whether any headless export, script replay, or scene-listing flag was specified.
  public var hasHeadlessOutputFlags: Bool {
    hasHeadlessOutputs || scriptPath != nil || listScenes
  }

  /// Whether `SERENA_HEADLESS` is set to `"1"` (or `"true"`) in the current environment.
  public static var isSerenaHeadlessEnvSet: Bool {
    guard let raw = POSIXFileIO.environmentVariable("SERENA_HEADLESS")?.lowercased() else {
      return false
    }
    return raw == "1" || raw == "true"
  }

  /// Whether this CLI configuration requests a live interactive desktop window.
  public var shouldRunLiveWindow: Bool {
    shouldRunLiveWindow(isHeadlessEnvSet: Self.isSerenaHeadlessEnvSet)
  }

  /// Deterministic live-window mode check accepting an explicit `SERENA_HEADLESS` state.
  public func shouldRunLiveWindow(isHeadlessEnvSet: Bool) -> Bool {
    forceWindow
      || (!forceHeadless && !hasHeadlessOutputFlags && inspectorSocketPath == nil
        && !isHeadlessEnvSet)
  }

  /// Parses `CommandLine.arguments`, dropping the leading executable name automatically.
  public static func parseCommandLine(
    _ argv: [String] = CommandLine.arguments
  ) throws(CLIArgsError) -> CLIArgs {
    try Self.parse(argv, dropExecutableName: true)
  }

  /// Deterministically parses CLI flags supporting both `--flag value` and `--flag=value` syntax.
  public static func parse(
    _ rawArguments: [String],
    dropExecutableName: Bool = false
  ) throws(CLIArgsError) -> CLIArgs {
    let tokens =
      dropExecutableName && !rawArguments.isEmpty
      ? Array(rawArguments.dropFirst())
      : rawArguments
    var result = CLIArgs()
    var index = 0
    while index < tokens.count {
      let token = tokens[index]
      index += 1
      let (flag, inlineValue) = Self.splitFlag(token)
      try Self.applyFlag(
        flag,
        inlineValue: inlineValue,
        tokens: tokens,
        index: &index,
        into: &result
      )
    }
    return result
  }

  /// Generates a clean, formatted `--help` usage guide for all supported Serena CLI flags.
  public static func helpText(executableName: String = "serena") -> String {
    """
    Usage: \(executableName) [options]

    Headless Verification & Capture:
      --snap OUT.png         Write deterministic RGBA8 PNG snapshot
      --tree OUT.json        Write semantic + layout + #fileID:#line tree JSON
      --script FILE.json     Replay timestamped synthetic input script JSON
      --trace OUT.jsonl      Write motion-lint JSONL trace
      --strip OUT.png        Write tiled contact-sheet PNG across --frames
      --video OUT.mp4        Encode raw RGBA8 video via ffmpeg (.mp4/.mov/.webm)
      --at SECONDS           Advance virtual clock to SECONDS before capture
      --settle               Advance until springs, animations, and commits settle

    Viewport & Timing:
      --size WxH             Logical viewport dimensions (default: 800x600)
      --scale N              Backing pixel scale factor (default: 1.0)
      --theme light|dark     Semantic color scheme (default: light)
      --fps N                Frame rate for replay, trace, strip, and video (default: 60)
      --frames N             Number of frames to capture for --strip or --video
      --cols N               Column count for --strip contact sheets (default: 4)

    Windowing & Presentation:
      --window               Run interactive desktop window (combines with --inspector-sock)
      --headless             Force deterministic headless execution
      --title STRING         Override desktop window title
      --present-mode MODE    Swapchain mode: fifo, mailbox, or immediate (default: fifo)

    Scenes, Inspector & Hot Reload:
      --scene NAME           Run named scene registered with SerenaAppRunner
      --list-scenes          Print registered scenes as JSON and exit
      --inspector-sock PATH  Serve live JSON-RPC 2.0 inspector on Unix socket PATH
      --hot-tokens PATH      Load live theme/token JSON overrides from PATH
      -h, --help             Show this help message and exit
    """
  }
}

extension CLIArgs {
  private static func splitFlag(_ token: String) -> (flag: String, inlineValue: String?) {
    guard token.hasPrefix("--"), let eqIndex = token.firstIndex(of: "=") else {
      return (token, nil)
    }
    let flag = String(token[..<eqIndex])
    let value = String(token[token.index(after: eqIndex)...])
    return (flag, value)
  }

  private static func consumeValue(
    flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int
  ) throws(CLIArgsError) -> String {
    let raw: String
    if let inlineValue {
      raw = inlineValue
    } else {
      guard index < tokens.count else {
        throw .missingValue(flag: flag)
      }
      raw = tokens[index]
      index += 1
    }
    guard !raw.isEmpty else {
      throw .emptyValue(flag: flag)
    }
    return raw
  }

  private static func rejectInlineValue(
    flag: String,
    inlineValue: String?
  ) throws(CLIArgsError) {
    if inlineValue != nil {
      throw .unknownFlag("\(flag)=...")
    }
  }

  private static func applyFlag(
    _ flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int,
    into args: inout CLIArgs
  ) throws(CLIArgsError) {
    switch flag {
    case "--help", "-h":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      args.showHelp = true
    case "--settle":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      args.settle = true
    case "--list-scenes":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      args.listScenes = true
    case "--window":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      args.forceWindow = true
    case "--headless":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      args.forceHeadless = true
    case "--title":
      args.title = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--snap":
      args.snapPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--tree":
      args.treePath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--script":
      args.scriptPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--trace":
      args.tracePath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--strip":
      args.stripPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--video":
      args.videoPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--scene":
      args.scene = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--inspector-sock":
      args.inspectorSocketPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--hot-tokens":
      args.hotTokensPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    default:
      try Self.applyTypedFlag(
        flag, inlineValue: inlineValue, tokens: tokens, index: &index, into: &args
      )
    }
  }

  private static func applyTypedFlag(
    _ flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int,
    into args: inout CLIArgs
  ) throws(CLIArgsError) {
    switch flag {
    case "--at":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      guard let seconds = Double(raw),
        seconds.isFinite && seconds >= 0.0 && seconds <= Self.maxAtSeconds
      else {
        throw .invalidNumber(flag: flag, value: raw)
      }
      args.atSeconds = seconds
    case "--size":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      let (w, h) = try Self.parseSize(raw)
      args.width = w
      args.height = h
    case "--scale":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      guard let scale = Float(raw), scale.isFinite && scale > 0.0 && scale <= 16.0 else {
        throw .invalidNumber(flag: flag, value: raw)
      }
      args.scale = scale
    case "--theme":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      args.colorScheme = try Self.parseTheme(raw)
    case "--fps":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      guard let fps = Double(raw), fps.isFinite && fps > 0.0 && fps <= 1_000.0 else {
        throw .invalidNumber(flag: flag, value: raw)
      }
      args.fps = fps
    case "--frames":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      guard let count = Int(raw), count >= 1 && count <= 100_000 else {
        throw .invalidNumber(flag: flag, value: raw)
      }
      args.frames = count
    case "--cols":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      guard let cols = Int(raw), cols >= 1 && cols <= 1_024 else {
        throw .invalidNumber(flag: flag, value: raw)
      }
      args.columns = cols
    case "--present-mode":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      args.presentMode = try Self.parsePresentMode(raw)
    default:
      if flag.hasPrefix("-") {
        throw .unknownFlag(flag)
      }
      throw .unexpectedPositionalArgument(flag)
    }
  }

  private static func parseSize(_ raw: String) throws(CLIArgsError) -> (Int, Int) {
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

  private static func parseTheme(_ raw: String) throws(CLIArgsError) -> ColorScheme {
    switch raw.lowercased() {
    case "light":
      return .light
    case "dark":
      return .dark
    default:
      throw .invalidTheme(raw)
    }
  }

  private static func parsePresentMode(
    _ raw: String
  ) throws(CLIArgsError) -> SurfacePresentMode {
    switch raw.lowercased() {
    case "fifo":
      return .fifo
    case "mailbox":
      return .mailbox
    case "immediate":
      return .immediate
    default:
      throw .invalidPresentMode(raw)
    }
  }
}
