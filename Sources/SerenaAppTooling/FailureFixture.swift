private import SerenaCore
internal import SerenaTesting
internal import SerenaUI

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

internal enum FixtureRequest: Sendable, Equatable {
  case capture(String)
  case replay(String)

  func validate(flags: [String], args: CLIArgs, hasExtras: Bool) throws(CLIArgsError) {
    var allowed: Set<String> = ["--tree", "--snap", "--trace", "--headless"]
    let path: String
    switch self {
    case .capture(let output):
      path = output
      allowed.formUnion([
        "--capture-fixture", "--scene", "--script", "--size", "--scale", "--theme", "--fps",
        "--at", "--settle",
      ])
      guard args.scene != nil, args.scriptPath != nil else {
        throw .invalidArgument(
          "--capture-fixture requires a public --scene and synthetic --script.")
      }
    case .replay(let input):
      path = input
      allowed.insert("--replay-fixture")
    }
    guard !hasExtras, flags.allSatisfy(allowed.contains), Set(flags).count == flags.count else {
      throw .invalidArgument(
        "Fixture flags cannot be repeated or combined with app options. Allowed: "
          + allowed.sorted().joined(separator: ", ")
      )
    }
    let paths = [path, args.scriptPath, args.snapPath, args.treePath, args.tracePath]
      .compactMap { $0 }.map {
        // Outputs may not exist yet. Resolve the parent, then compare conservatively even on
        // case-insensitive volumes so an explicit raw artifact cannot overwrite the fixture.
        let url = URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath()
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        return parent.appendingPathComponent(url.lastPathComponent).path.lowercased()
      }
    guard Set(paths).count == paths.count else {
      throw .invalidArgument("Fixture, script and artifact paths must be distinct.")
    }
  }
}

/// A fixture is an input to a trusted synthetic scene, not a recording of a live session.
/// The app never takes output paths, app-specific arguments or private state from the file.
internal struct FailureFixture: Sendable, Equatable {
  private static let version = 1
  private static let byteLimit = 1_048_576

  private struct Manifest: Codable, Sendable, Equatable {
    let version: Int
    let scene: String
    let width: Int
    let height: Int
    let scale: Float
    let theme: String
    let explicitSize: Bool
    let explicitTheme: Bool
    let fps: Double
    let at: Double?
    let settle: Bool
    let traced: Bool
  }

  private struct Header: Decodable {
    let manifest: Manifest
  }

  private struct Capture: Encodable {
    let manifest: Manifest
    let events: [FixtureInput]
  }

  private let expected: Manifest?
  private let output: String?
  let events: [ScriptEvent]

  private static func invalid(_ message: String) -> AppRunnerError {
    .invalidCLIArgs(.invalidArgument(message))
  }

  /// Resolve before makeHeadlessApp so the app receives the original launch context. Read once:
  /// the exact events validated and written to the manifest are the ones dispatched to the host.
  static func load(_ request: FixtureRequest, args: inout CLIArgs) throws -> FailureFixture {
    let path: String
    let output: String?
    switch request {
    case .capture(let destination):
      guard let script = args.scriptPath else { throw invalid("Missing fixture --script.") }
      path = script
      output = destination
    case .replay(let source):
      path = source
      output = nil
    }
    let bytes: [UInt8]
    do {
      bytes = try BoundedFileIO.readAll(at: path, maxBytes: byteLimit, noFollow: true)
    } catch {
      let flag = output == nil ? "--replay-fixture" : "--script"
      throw invalid("Cannot read \(flag) input: \(error). Use a regular file of at most 1 MiB.")
    }
    guard let json = String(validating: bytes, as: UTF8.self) else {
      throw invalid("Fixture inputs must be UTF-8 JSON.")
    }
    var expected: Manifest?
    if output == nil {
      guard let header = try? JSONDecoder().decode(Header.self, from: Data(bytes)) else {
        throw invalid("Malformed fixture manifest. Recapture it with --capture-fixture.")
      }
      let manifest = header.manifest
      guard manifest.version == version else {
        throw invalid("Unsupported fixture version; expected \(version). Recapture this fixture.")
      }
      guard let theme = try? CLIArgs.parseTheme(manifest.theme),
        manifest.traced == (args.tracePath != nil)
      else { throw invalid("Use a valid fixture theme and the same --trace mode as capture.") }
      args.scene = manifest.scene
      args.hasExplicitSize = manifest.explicitSize
      args.hasExplicitTheme = manifest.explicitTheme
      if manifest.explicitSize {
        args.width = manifest.width
        args.height = manifest.height
      }
      if manifest.explicitTheme { args.colorScheme = theme }
      args.scale = manifest.scale
      args.fps = manifest.fps
      args.atSeconds = manifest.at
      args.settle = manifest.settle
      expected = manifest
    }
    guard let scene = args.scene, (1...128).contains(scene.utf8.count),
      scene.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else { throw invalid("Use a public fixture scene name (ASCII letters, digits, '-' or '_').") }
    guard let events = try? ScriptReplay.parse(json) else {
      throw invalid("Invalid fixture input. Check the --script actions and timestamps.")
    }
    let fixture = FailureFixture(expected: expected, output: output, events: events)
    try fixture.validate(args: args)
    return fixture
  }

  private func validate(args: CLIArgs) throws {
    guard (1...240).contains(args.fps), (0.25...4).contains(args.scale),
      (1...1_024).contains(events.count), (0...60).contains(args.atSeconds ?? 0),
      events.allSatisfy({ $0.at <= 60 })
    else {
      throw Self.invalid("Fixtures need 1–1024 events, ≤60s, 1–240 fps and scale 0.25–4.")
    }
    if let expected {
      try Self.validateSize(Float(expected.width), Float(expected.height), scale: args.scale)
    }
    var settleFrames = 0
    for event in events {
      switch event.action {
      case .resize(let width, let height):
        try Self.validateSize(width, height, scale: args.scale)
      case .settle(let frames):
        settleFrames += frames
        guard settleFrames <= 2_400 else {
          throw Self.invalid("Fixture exceeds 2400 settle frames.")
        }
      case .press, .focus, .type, .key:
        throw Self.invalid(
          "Fixtures reject text, keyboard and identifier input. Use synthetic pointer events."
        )
      case .move(let x, let y, _, _), .click(let x, let y, _, _, _):
        try Self.validatePointer(x, y)
      case .scroll(let x, let y, let dx, let dy, _, _):
        try Self.validatePointer(x, y)
        try Self.validatePointer(dx, dy)
      case .theme:
        break
      }
    }
  }

  private static func validatePointer(_ x: Float, _ y: Float) throws {
    guard abs(x) <= 16_384, abs(y) <= 16_384 else {
      throw invalid("Fixture pointer coordinates and deltas must be within ±16384 points.")
    }
  }

  private static func validateSize(_ width: Float, _ height: Float, scale: Float) throws {
    guard (1...4_096).contains(width), (1...4_096).contains(height),
      width * scale <= 4_096, height * scale <= 4_096
    else { throw invalid("Fixture viewport must fit within 4096×4096 points and pixels.") }
  }

  /// Write before mounting or dispatch, so a failing render still leaves a reproducible input.
  func prepare<Root: View>(for plan: SerenaAppRunner.PreparedLaunch<Root>) throws -> [String] {
    let args = plan.args
    try Self.validateSize(
      Float(plan.effectiveWidth), Float(plan.effectiveHeight), scale: args.scale)
    guard plan.effectiveTheme == .preset(for: plan.effectiveTheme.colorScheme) else {
      throw Self.invalid("Custom themes are not recorded. Specify --theme light or --theme dark.")
    }
    let manifest = Manifest(
      version: Self.version, scene: plan.selected.name,
      width: plan.effectiveWidth, height: plan.effectiveHeight, scale: args.scale,
      theme: plan.effectiveTheme.colorScheme == .dark ? "dark" : "light",
      explicitSize: args.hasExplicitSize, explicitTheme: args.hasExplicitTheme,
      fps: args.fps, at: args.atSeconds, settle: args.settle, traced: args.tracePath != nil
    )
    if let expected, expected != manifest {
      throw Self.invalid("Fixture scene defaults changed. Check the app build or recapture.")
    }
    guard let output else { return [] }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let capture = Capture(manifest: manifest, events: events.map(FixtureInput.init))
    let data = try encoder.encode(capture)
    guard data.count <= Self.byteLimit else { throw Self.invalid("Fixture exceeds 1 MiB.") }
    try POSIXFileIO.writeBytes(Array(data), to: output)
    return [output]
  }
}

extension CLIArgs {
  internal func resolvingFixture() throws -> CLIArgs {
    guard let fixtureRequest, fixture == nil, !showHelp else { return self }
    var resolved = self
    let loaded = try FailureFixture.load(fixtureRequest, args: &resolved)
    resolved.fixture = loaded
    return resolved
  }
}
