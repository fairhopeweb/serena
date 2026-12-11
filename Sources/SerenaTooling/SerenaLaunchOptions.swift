public import ArgumentParser
private import Logging
private import SerenaCore
private import SerenaInspector
private import SerenaRender
private import SerenaUI

/// Reusable `ArgumentParser` option group declaring all Serena application launch flags.
///
/// Embed inside any `ParsableCommand` / `AsyncParsableCommand` with `@OptionGroup` and convert
/// via ``toCLIArgs()`` before calling `SerenaAppRunner.launch(appName:description:scenes:...)`.
public struct SerenaLaunchOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("snap"),
    help: ArgumentHelp("Write deterministic RGBA8 PNG snapshot.", valueName: "out.png")
  )
  public var snapPath: String?

  @Option(
    name: .customLong("tree"),
    help: ArgumentHelp("Write semantic + layout + #fileID:#line tree JSON.", valueName: "out.json")
  )
  public var treePath: String?

  @Option(
    name: .customLong("script"),
    help: ArgumentHelp("Replay timestamped synthetic input script JSON.", valueName: "file.json")
  )
  public var scriptPath: String?

  @Option(
    name: .customLong("trace"),
    help: ArgumentHelp("Write motion-lint JSONL trace.", valueName: "out.jsonl")
  )
  public var tracePath: String?

  @Option(
    name: .customLong("strip"),
    help: ArgumentHelp("Write tiled contact-sheet PNG across --frames.", valueName: "out.png")
  )
  public var stripPath: String?

  @Option(
    name: .customLong("video"),
    help: ArgumentHelp("Encode raw RGBA8 video via ffmpeg (.mp4/.mov/.webm).", valueName: "out.mp4")
  )
  public var videoPath: String?

  @Option(
    name: .customLong("at"),
    help: ArgumentHelp("Advance virtual clock to SECONDS before capture.", valueName: "seconds")
  )
  public var atSeconds: String?

  @Option(
    name: .customLong("size"),
    help: ArgumentHelp("Logical viewport dimensions (default: 800x600).", valueName: "WxH")
  )
  public var size: String?

  @Option(
    name: .customLong("scale"),
    help: ArgumentHelp("Backing pixel scale factor (default: 1.0).", valueName: "scale")
  )
  public var scale: String?

  @Option(
    name: .customLong("theme"),
    help: ArgumentHelp("Semantic color scheme: light or dark (default: light).", valueName: "theme")
  )
  public var theme: String?

  @Option(
    name: .customLong("fps"),
    help: ArgumentHelp(
      "Frame rate for replay, trace, strip, and video (default: 60).",
      valueName: "fps"
    )
  )
  public var fps: String?

  @Option(
    name: .customLong("frames"),
    help: ArgumentHelp("Number of frames to capture for --strip or --video.", valueName: "count")
  )
  public var frames: String?

  @Option(
    name: .customLong("cols"),
    help: ArgumentHelp("Column count for --strip contact sheets (default: 4).", valueName: "count")
  )
  public var columns: String?

  @Flag(
    name: .customLong("settle"),
    help: "Advance until springs, animations, and commits settle."
  )
  public var settle: Bool = false

  @Option(
    name: .customLong("scene"),
    help: ArgumentHelp("Run named scene registered with SerenaAppRunner.", valueName: "name")
  )
  public var scene: String?

  @Flag(
    name: .customLong("list-scenes"),
    help: "Print registered scenes as JSON and exit."
  )
  public var listScenes: Bool = false

  @Option(
    name: .customLong("inspector-sock"),
    help: ArgumentHelp("Serve live JSON-RPC 2.0 inspector on Unix socket PATH.", valueName: "path")
  )
  public var inspectorSocketPath: String?

  @Option(
    name: .customLong("inspector-tcp"),
    help: ArgumentHelp(
      "Serve live JSON-RPC 2.0 inspector on loopback TCP (PORT or loopback host:PORT).",
      valueName: "endpoint"
    )
  )
  public var inspectorTCPPort: String?

  @Option(
    name: .customLong("hot-tokens"),
    help: ArgumentHelp("Load live theme/token JSON overrides from PATH.", valueName: "path")
  )
  public var hotTokensPath: String?

  @Flag(
    name: .customLong("window"),
    help: "Run interactive desktop window (combines with --inspector-sock)."
  )
  public var forceWindow: Bool = false

  @Flag(
    name: .customLong("headless"),
    help: "Force deterministic headless execution."
  )
  public var forceHeadless: Bool = false

  @Option(
    name: .customLong("title"),
    help: ArgumentHelp("Override desktop window title.", valueName: "string")
  )
  public var title: String?

  @Option(
    name: .customLong("present-mode"),
    help: ArgumentHelp(
      "Swapchain mode: fifo, mailbox, or immediate (default: fifo).",
      valueName: "mode"
    )
  )
  public var presentMode: String?

  @Option(
    name: .customLong("log-level"),
    help: ArgumentHelp(
      "Log level: trace, debug, info, notice, warning, error, or critical.",
      valueName: "level"
    )
  )
  public var logLevel: String?

  public init() {}

  /// Validates every parsed flag and converts this option group into a typed `CLIArgs`.
  public func toCLIArgs() throws(CLIArgsError) -> CLIArgs {
    var result = CLIArgs()
    result.snapPath = try Self.nonEmpty(snapPath, flag: "--snap")
    result.treePath = try Self.nonEmpty(treePath, flag: "--tree")
    result.scriptPath = try Self.nonEmpty(scriptPath, flag: "--script")
    result.tracePath = try Self.nonEmpty(tracePath, flag: "--trace")
    result.stripPath = try Self.nonEmpty(stripPath, flag: "--strip")
    result.videoPath = try Self.nonEmpty(videoPath, flag: "--video")
    result.scene = try Self.nonEmpty(scene, flag: "--scene")
    result.inspectorSocketPath = try Self.nonEmpty(inspectorSocketPath, flag: "--inspector-sock")
    result.hotTokensPath = try Self.nonEmpty(hotTokensPath, flag: "--hot-tokens")
    result.title = try Self.nonEmpty(title, flag: "--title")
    result.settle = settle
    result.listScenes = listScenes
    result.forceWindow = forceWindow
    result.forceHeadless = forceHeadless

    try applyValidatedNumericAndEnumFields(into: &result)
    return result
  }
}

extension SerenaLaunchOptions {
  private func applyValidatedNumericAndEnumFields(
    into result: inout CLIArgs
  ) throws(CLIArgsError) {
    if let rawAt = try Self.nonEmpty(atSeconds, flag: "--at") {
      guard let seconds = Double(rawAt),
        seconds.isFinite && seconds >= 0.0 && seconds <= CLIArgs.maxAtSeconds
      else {
        throw .invalidNumber(flag: "--at", value: rawAt)
      }
      result.atSeconds = seconds
    }
    if let rawSize = try Self.nonEmpty(size, flag: "--size") {
      let (w, h) = try Self.parseSize(rawSize)
      result.width = w
      result.height = h
      result.hasExplicitSize = true
    }
    if let rawScale = try Self.nonEmpty(scale, flag: "--scale") {
      guard let parsed = Float(rawScale), parsed.isFinite && parsed > 0.0 && parsed <= 16.0 else {
        throw .invalidNumber(flag: "--scale", value: rawScale)
      }
      result.scale = parsed
    }
    if let rawTheme = try Self.nonEmpty(theme, flag: "--theme") {
      result.colorScheme = try Self.parseTheme(rawTheme)
      result.hasExplicitTheme = true
    }
    if let rawFPS = try Self.nonEmpty(fps, flag: "--fps") {
      guard let parsed = Double(rawFPS), parsed.isFinite && parsed > 0.0 && parsed <= 1_000.0 else {
        throw .invalidNumber(flag: "--fps", value: rawFPS)
      }
      result.fps = parsed
    }
    if let rawFrames = try Self.nonEmpty(frames, flag: "--frames") {
      guard let parsed = Int(rawFrames), parsed >= 1 && parsed <= 100_000 else {
        throw .invalidNumber(flag: "--frames", value: rawFrames)
      }
      result.frames = parsed
    }
    if let rawCols = try Self.nonEmpty(columns, flag: "--cols") {
      guard let parsed = Int(rawCols), parsed >= 1 && parsed <= 1_024 else {
        throw .invalidNumber(flag: "--cols", value: rawCols)
      }
      result.columns = parsed
    }
    if let rawMode = try Self.nonEmpty(presentMode, flag: "--present-mode") {
      result.presentMode = try Self.parsePresentMode(rawMode)
      result.hasExplicitPresentMode = true
    }
    if let rawTCP = try Self.nonEmpty(inspectorTCPPort, flag: "--inspector-tcp") {
      do {
        let (host, port) = try InspectorTransport.parseLoopbackTCP(rawTCP, allowZeroPort: true)
        result.inspectorTCPHost = host
        result.inspectorTCPPort = port
      } catch {
        throw .invalidArgument("Invalid --inspector-tcp '\(rawTCP)': \(error)")
      }
    }
    if let rawLogLevel = try Self.nonEmpty(logLevel, flag: "--log-level") {
      guard let parsed = SerenaLogging.parseLogLevel(rawLogLevel) else {
        throw .invalidLogLevel(rawLogLevel)
      }
      result.logLevel = parsed
    }
  }

  private static func nonEmpty(
    _ value: String?,
    flag: String
  ) throws(CLIArgsError) -> String? {
    guard let value else { return nil }
    guard !value.isEmpty else {
      throw .emptyValue(flag: flag)
    }
    return value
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
