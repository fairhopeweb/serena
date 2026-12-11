public import ArgumentParser
public import Logging
internal import SerenaAppTooling
private import SerenaCore
internal import ServiceLifecycle
internal import UnixSignals

/// Shared metadata for the `serena` CLI executable.
public enum SerenaCLIInfo: Sendable {
  public static let version: String = "serena 0.2.0 (Swift 6.4+)"
}

/// Global CLI options accepted by `serena` and its subcommands.
public struct SerenaGlobalOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("log-level"),
    help: ArgumentHelp(
      "Log level: trace, debug, info, notice, warning, error, or critical.",
      valueName: "level"
    )
  )
  public var logLevelRaw: String?

  public init() {}

  public func validate() throws {
    _ = try resolveLogLevel()
  }

  /// Resolves `--log-level` into a `Logger.Level`, throwing `ValidationError` on invalid input.
  public func resolveLogLevel() throws -> Logger.Level? {
    guard let raw = logLevelRaw else { return nil }
    guard let parsed = SerenaLogging.parseLogLevel(raw) else {
      throw ValidationError(
        "Invalid --log-level '\(raw)'; expected trace, debug, info, notice, warning, error, "
          + "or critical"
      )
    }
    return parsed
  }
}

/// Cross-platform graceful shutdown signal defaults for `ServiceGroup`.
internal enum LifecycleSignals {
  internal static var gracefulShutdown: [UnixSignal] {
    #if os(Windows)
      []
    #else
      [.sigint, .sigterm]
    #endif
  }
}

/// Maps `ArgumentParser` diagnostic errors into typed Serena tooling errors.
internal enum ArgumentParserErrorMapper {
  internal static func packageError(
    from error: any Error,
    type: any ParsableArguments.Type
  ) -> PackageError {
    if let existing = error as? PackageError {
      return existing
    }
    let message = type.message(for: error)
    if let flag = Self.extractQuoted(after: "Unknown option '", in: message) {
      return .unknownFlag(flag)
    }
    if let flagSpec = Self.extractQuoted(after: "Missing value for '", in: message) {
      let flag = Self.firstToken(of: flagSpec)
      return .missingValue(flag: flag)
    }
    if let flag = Self.extractQuoted(after: "The option '", in: message),
      message.contains("does not take any value")
    {
      return .unknownFlag("\(flag)=...")
    }
    if let arg = Self.extractQuoted(after: "Unexpected argument '", in: message) {
      return .unexpectedArgument(arg)
    }
    return .invalidConfiguration(message)
  }

  internal static func cliArgsError(
    from error: any Error,
    type: any ParsableArguments.Type
  ) -> CLIArgsError {
    if let existing = error as? CLIArgsError {
      return existing
    }
    let message = type.message(for: error)
    if let flag = Self.extractQuoted(after: "Unknown option '", in: message) {
      return .unknownFlag(flag)
    }
    if let flagSpec = Self.extractQuoted(after: "Missing value for '", in: message) {
      let flag = Self.firstToken(of: flagSpec)
      return .missingValue(flag: flag)
    }
    if let flag = Self.extractQuoted(after: "The option '", in: message),
      message.contains("does not take any value")
    {
      return .unknownFlag("\(flag)=...")
    }
    if let arg = Self.extractQuoted(after: "Unexpected argument '", in: message) {
      return .unexpectedPositionalArgument(arg)
    }
    return .invalidArgument(message)
  }

  private static func extractQuoted(after prefix: String, in message: String) -> String? {
    let hay = Array(message.utf8)
    let needle = Array(prefix.utf8)
    guard !needle.isEmpty, hay.count >= needle.count else { return nil }
    var matchEnd: Int?
    for start in 0...(hay.count - needle.count) {
      var matched = true
      for offset in 0..<needle.count where hay[start + offset] != needle[offset] {
        matched = false
        break
      }
      if matched {
        matchEnd = start + needle.count
        break
      }
    }
    guard let valueStart = matchEnd else { return nil }
    var cursor = valueStart
    while cursor < hay.count && hay[cursor] != 0x27 {
      cursor += 1
    }
    guard cursor < hay.count else { return nil }
    return String(decoding: hay[valueStart..<cursor], as: UTF8.self)
  }

  private static func firstToken(of text: String) -> String {
    if let space = text.firstIndex(of: " ") {
      return String(text[..<space])
    }
    return text
  }
}
