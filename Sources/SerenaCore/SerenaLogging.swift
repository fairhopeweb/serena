public import Logging
private import Synchronization

/// Structured logging bootstrap and component-scoped task-local helpers backed by `swift-log`.
public enum SerenaLogging: Sendable {
  private static let bootstrapped = Atomic<Bool>(false)

  /// Bootstraps `LoggingSystem` to emit structured logs to `stderr` via
  /// `StreamLogHandler.standardError(label:)`.
  ///
  /// Safe to call multiple times in tests and application entrypoints; only the first invocation
  /// registers the process-wide `LoggingSystem` factory.
  ///
  /// - Parameters:
  ///   - defaultLevel: Explicit log level override. When `nil`, resolves from
  ///     `SerenaConfiguration.logLevel()` and defaults to `.info`.
  ///   - labelPrefix: Optional prefix prepended to logger labels (for example `"serena"`).
  public static func bootstrapStandardError(
    defaultLevel: Logger.Level? = nil,
    labelPrefix: String? = nil
  ) {
    guard !bootstrapped.exchange(true, ordering: .acquiringAndReleasing) else { return }
    let resolvedLevel = defaultLevel ?? SerenaConfiguration.logLevel() ?? .info
    let normalizedPrefix = labelPrefix.flatMap { prefix -> String? in
      let trimmed = trimWhitespace(prefix)
      return trimmed.isEmpty ? nil : trimmed
    }
    LoggingSystem.bootstrap { label in
      let effectiveLabel = prefixedLabel(label, prefix: normalizedPrefix)
      var handler = StreamLogHandler.standardError(label: effectiveLabel)
      handler.logLevel = resolvedLevel
      return handler
    }
  }

  /// Parses a case-insensitive log level name (`trace`, `debug`, `info`, `notice`,
  /// `warning`/`warn`, `error`, `critical`), trimming surrounding whitespace.
  public static func parseLogLevel(_ raw: String) -> Logger.Level? {
    let normalized = trimWhitespace(raw).lowercased()
    switch normalized {
    case "trace":
      return .trace
    case "debug":
      return .debug
    case "info":
      return .info
    case "notice":
      return .notice
    case "warning", "warn":
      return .warning
    case "error":
      return .error
    case "critical":
      return .critical
    default:
      return nil
    }
  }

  /// Executes `operation` with a task-local logger carrying `"serena.component": component`
  /// merged onto `Logger.current`'s metadata along with any additional `metadata`.
  public static func withComponent<Result, Failure: Error>(
    _ component: String,
    metadata: Logger.Metadata = [:],
    operation: (Logger) throws(Failure) -> Result
  ) throws(Failure) -> Result {
    var merged = metadata
    merged["serena.component"] = .string(component)
    return try withLogger(mergingMetadata: merged, operation)
  }

  /// Executes an asynchronous `operation` with a task-local logger carrying
  /// `"serena.component": component` merged onto `Logger.current`'s metadata along with any
  /// additional `metadata`.
  public static nonisolated(nonsending) func withComponent<Result, Failure: Error>(
    _ component: String,
    metadata: Logger.Metadata = [:],
    operation: nonisolated(nonsending) (Logger) async throws(Failure) -> Result
  ) async throws(Failure) -> Result {
    var merged = metadata
    merged["serena.component"] = .string(component)
    return try await withLogger(mergingMetadata: merged, operation)
  }

  /// Emits a structured warning via `swift-log` tagged with `"serena.component": component`.
  public static func logWarning(
    component: String,
    _ message: String,
    metadata: [String: String] = [:]
  ) {
    var logMeta: Logger.Metadata = [:]
    logMeta.reserveCapacity(metadata.count)
    for (key, value) in metadata {
      logMeta[key] = .string(value)
    }
    Self.withComponent(component, metadata: logMeta) { logger in
      logger.warning("\(message)")
    }
  }

  private static func prefixedLabel(_ label: String, prefix: String?) -> String {
    guard let prefix else { return label }
    if label.isEmpty {
      return prefix
    }
    if label == prefix || label.hasPrefix("\(prefix).") {
      return label
    }
    return "\(prefix).\(label)"
  }

  private static func trimWhitespace(_ raw: String) -> String {
    var slice = raw[...]
    while let first = slice.first, first.isWhitespace {
      slice.removeFirst()
    }
    while let last = slice.last, last.isWhitespace {
      slice.removeLast()
    }
    return String(slice)
  }
}
