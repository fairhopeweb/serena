public import Configuration
public import Logging

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Process-wide and task-scoped configuration access backed by `swift-configuration`.
///
/// Reads from the live process environment by default (preserving exact-case lookups while
/// supporting case-insensitive uppercase fallbacks for mixed-case Windows and lowercase POSIX
/// environment variables), and supports task-local overrides via `withReader(_:operation:)` and
/// `withValues(_:operation:)`.
public enum SerenaConfiguration: Sendable {
  @TaskLocal
  private static var overrideReader: ConfigReader?

  /// The active `ConfigReader` for the current task.
  ///
  /// When no task-local override is active, creates a fresh reader from the live process
  /// environment so runtime environment changes are observed immediately.
  public static var current: ConfigReader {
    overrideReader ?? makeEnvironmentReader(environment: ProcessInfo.processInfo.environment)
  }

  /// Executes `operation` with `reader` bound as `SerenaConfiguration.current`.
  public static func withReader<T, E: Error>(
    _ reader: ConfigReader,
    operation: () throws(E) -> T
  ) throws(E) -> T {
    let result: Result<T, E> = $overrideReader.withValue(reader) {
      do throws(E) {
        return .success(try operation())
      } catch {
        return .failure(error)
      }
    }
    return try result.get()
  }

  /// Executes an asynchronous `operation` with `reader` bound as `SerenaConfiguration.current`.
  public static nonisolated(nonsending) func withReader<T, E: Error>(
    _ reader: ConfigReader,
    operation: nonisolated(nonsending) () async throws(E) -> T
  ) async throws(E) -> T {
    let result: Result<T, E> = await $overrideReader.withValue(reader) {
      do throws(E) {
        return .success(try await operation())
      } catch {
        return .failure(error)
      }
    }
    return try result.get()
  }

  /// Executes `operation` with an isolated `InMemoryProvider`-backed configuration populated from
  /// `values`.
  ///
  /// Accepts both dot-separated keys (such as `"serena.gpu.backend"`) and environment variable
  /// names (such as `"SERENA_GPU_BACKEND"`, `"Temp"`, `"http_proxy"`, or `"HOME"`).
  public static func withValues<T, E: Error>(
    _ values: [String: String],
    operation: () throws(E) -> T
  ) throws(E) -> T {
    let reader = makeInMemoryReader(values: values)
    return try withReader(reader, operation: operation)
  }

  /// Executes an asynchronous `operation` with an isolated `InMemoryProvider`-backed configuration
  /// populated from `values`.
  public static nonisolated(nonsending) func withValues<T, E: Error>(
    _ values: [String: String],
    operation: nonisolated(nonsending) () async throws(E) -> T
  ) async throws(E) -> T {
    let reader = makeInMemoryReader(values: values)
    return try await withReader(reader, operation: operation)
  }

  /// Reads an environment-variable-style configuration value (for example `"SERENA_GPU_BACKEND"`,
  /// `"WAYLAND_DISPLAY"`, `"HOME"`, `"Temp"`, or `"http_proxy"`).
  ///
  /// Queries the exact `envName` key first so caller-provided exact keys take precedence, then
  /// falls back to the normalized dot-separated configuration key when distinct.
  public static func environmentVariable(_ envName: String) -> String? {
    guard !envName.isEmpty && !envName.utf8.contains(0) else { return nil }
    let reader = current
    if let value = reader.string(forKey: ConfigKey(envName)) {
      return value
    }
    if let dotKey = dotKeyFromEnvironmentName(envName), dotKey != envName {
      return reader.string(forKey: ConfigKey(dotKey))
    }
    return nil
  }

  /// Reads a string configuration value for `key` (dot-key or environment-variable name).
  public static func string(forKey key: String) -> String? {
    guard !key.isEmpty && !key.utf8.contains(0) else { return nil }
    return lookupString(forKey: key, in: current)
  }

  /// Reads a string configuration value for `key`, trimming leading/trailing whitespace and
  /// returning `nil` if the trimmed result is empty.
  public static func trimmedString(forKey key: String) -> String? {
    guard let raw = string(forKey: key) else { return nil }
    let trimmed = trimWhitespace(raw)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// Reads a boolean configuration value for `key`, returning `defaultValue` when unset or
  /// unparseable.
  ///
  /// Supports native boolean values as well as string encodings (`"true"`, `"false"`, `"1"`,
  /// `"0"`, `"yes"`, `"no"`, case-insensitive).
  public static func bool(forKey key: String, default defaultValue: Bool = false) -> Bool {
    guard !key.isEmpty && !key.utf8.contains(0) else { return defaultValue }
    let reader = current
    let configKey = ConfigKey(key)
    if let value = reader.bool(forKey: configKey) {
      return value
    }
    if let dotKey = dotKeyFromEnvironmentName(key), dotKey != key,
      let value = reader.bool(forKey: ConfigKey(dotKey))
    {
      return value
    }
    let envKey = encodeEnvironmentKey(configKey)
    if envKey != key, let value = reader.bool(forKey: ConfigKey(envKey)) {
      return value
    }
    if let raw = lookupString(forKey: key, in: reader), let parsed = parseBool(raw) {
      return parsed
    }
    return defaultValue
  }

  /// Reads and parses a `Logger.Level` from `key` (defaults to `"serena.log.level"` /
  /// `SERENA_LOG_LEVEL`).
  public static func logLevel(forKey key: String = "serena.log.level") -> Logger.Level? {
    guard let raw = trimmedString(forKey: key) else { return nil }
    return SerenaLogging.parseLogLevel(raw)
  }

  internal static func makeEnvironmentReader(environment: [String: String]) -> ConfigReader {
    ConfigReader(provider: NormalizedEnvironmentProvider(environment: environment))
  }

  internal static func normalizeEnvironmentDictionary(
    _ environment: [String: String]
  ) -> [String: String] {
    var normalized: [String: String] = [:]
    normalized.reserveCapacity(environment.count * 2)
    let sortedKeys = environment.keys.sorted()

    // Pass 1: camelCase/punctuation-encoded fallbacks (e.g. "SdkRoot" -> "SDK_ROOT").
    for key in sortedKeys {
      guard let value = environment[key], !key.isEmpty, !key.utf8.contains(0) else { continue }
      let encoded = encodeEnvironmentKey(ConfigKey(key))
      if normalized[encoded] == nil {
        normalized[encoded] = value
      }
    }

    // Pass 2: direct uppercased fallbacks (e.g. "Temp" -> "TEMP", "SdkRoot" -> "SDKROOT",
    // "http_proxy" -> "HTTP_PROXY").
    for key in sortedKeys {
      guard let value = environment[key], !key.isEmpty, !key.utf8.contains(0) else { continue }
      let uppercased = key.uppercased()
      if normalized[uppercased] == nil {
        normalized[uppercased] = value
      }
    }

    // Pass 3: exact original keys always take precedence over synthesized fallbacks.
    for key in sortedKeys {
      guard let value = environment[key], !key.isEmpty, !key.utf8.contains(0) else { continue }
      normalized[key] = value
    }
    return normalized
  }

  private static func lookupString(forKey key: String, in reader: ConfigReader) -> String? {
    let configKey = ConfigKey(key)
    if let value = reader.string(forKey: configKey) {
      return value
    }
    if let dotKey = dotKeyFromEnvironmentName(key), dotKey != key,
      let value = reader.string(forKey: ConfigKey(dotKey))
    {
      return value
    }
    let envKey = encodeEnvironmentKey(configKey)
    if envKey != key {
      return reader.string(forKey: ConfigKey(envKey))
    }
    return nil
  }

  private static func makeInMemoryReader(values: [String: String]) -> ConfigReader {
    var entries: [AbsoluteConfigKey: ConfigValue] = [:]
    entries.reserveCapacity(values.count * 2)
    let sortedKeys = values.keys.sorted()

    // Pass 1: synthesized dot-key and environment-variable aliases in deterministic order.
    for rawKey in sortedKeys where !rawKey.isEmpty && !rawKey.utf8.contains(0) {
      guard let rawValue = values[rawKey] else { continue }
      let configValue = ConfigValue(ConfigContent.string(rawValue), isSecret: false)
      let rawConfigKey = ConfigKey(rawKey)
      let envKey = encodeEnvironmentKey(rawConfigKey)
      entries[AbsoluteConfigKey([envKey])] = configValue
      let upperKey = rawKey.uppercased()
      if entries[AbsoluteConfigKey([upperKey])] == nil {
        entries[AbsoluteConfigKey([upperKey])] = configValue
      }
      if let dotKey = dotKeyFromEnvironmentName(rawKey) {
        entries[AbsoluteConfigKey(ConfigKey(dotKey))] = configValue
      } else if let envDotKey = dotKeyFromEnvironmentName(envKey) {
        entries[AbsoluteConfigKey(ConfigKey(envDotKey))] = configValue
      }
      if let upperDotKey = dotKeyFromEnvironmentName(upperKey),
        entries[AbsoluteConfigKey(ConfigKey(upperDotKey))] == nil
      {
        entries[AbsoluteConfigKey(ConfigKey(upperDotKey))] = configValue
      }
    }

    // Pass 2: exact caller-provided keys always take precedence over aliases.
    for rawKey in sortedKeys where !rawKey.isEmpty && !rawKey.utf8.contains(0) {
      guard let rawValue = values[rawKey] else { continue }
      let configValue = ConfigValue(ConfigContent.string(rawValue), isSecret: false)
      entries[AbsoluteConfigKey(ConfigKey(rawKey))] = configValue
    }

    return ConfigReader(provider: InMemoryProvider(values: entries))
  }

  /// Converts an environment variable name such as `"SERENA_GPU_BACKEND"` or `"HOME"` into its
  /// canonical dot-separated key (`"serena.gpu.backend"`, `"home"`) when the conversion
  /// round-trips cleanly through `EnvironmentVariablesProvider`'s key encoder.
  internal static func dotKeyFromEnvironmentName(_ envName: String) -> String? {
    guard !envName.isEmpty,
      !envName.utf8.contains(0),
      !envName.contains("."),
      !envName.hasPrefix("_"),
      !envName.hasSuffix("_"),
      !envName.contains("__")
    else {
      return nil
    }
    let segments = envName.split(separator: "_", omittingEmptySubsequences: false)
    guard !segments.isEmpty else { return nil }
    var dotSegments: [String] = []
    dotSegments.reserveCapacity(segments.count)
    for segment in segments {
      guard !segment.isEmpty else { return nil }
      if hasCamelCaseBoundary(segment) {
        return nil
      }
      for char in segment {
        guard char.isLetter || char.isNumber else { return nil }
      }
      dotSegments.append(segment.lowercased())
    }
    let dotKey = dotSegments.joined(separator: ".")
    guard encodeEnvironmentKey(ConfigKey(dotKey)) == envName.uppercased() else {
      return nil
    }
    return dotKey
  }

  private static func hasCamelCaseBoundary(_ text: Substring) -> Bool {
    var previousWasLowercase = false
    for char in text {
      if previousWasLowercase && char.isUppercase {
        return true
      }
      previousWasLowercase = char.isLowercase
    }
    return false
  }

  internal static func encodeEnvironmentKey(_ key: ConfigKey) -> String {
    var encodedComponents: [String] = []
    encodedComponents.reserveCapacity(key.components.count)
    for component in key.components {
      var out = ""
      out.reserveCapacity(component.count + 4)
      var previousWasLowercase = false
      for char in component {
        if previousWasLowercase && char.isUppercase {
          out.append("_")
        }
        if char.isLetter || char.isNumber {
          out.append(char.uppercased())
        } else {
          out.append("_")
        }
        previousWasLowercase = char.isLowercase
      }
      encodedComponents.append(out)
    }
    return encodedComponents.joined(separator: "_")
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

  private static func parseBool(_ raw: String) -> Bool? {
    switch trimWhitespace(raw).lowercased() {
    case "true", "yes", "1":
      return true
    case "false", "no", "0":
      return false
    default:
      return nil
    }
  }
}

/// Exact-case-first environment provider delegating case-folded and hierarchical lookups to
/// `EnvironmentVariablesProvider`.
private struct NormalizedEnvironmentProvider: ConfigProvider, ConfigSnapshot {
  let providerName: String = "SerenaEnvironmentProvider"
  private let exactRaw: [String: String]
  private let fallbackProvider: EnvironmentVariablesProvider

  init(environment: [String: String]) {
    self.exactRaw = environment
    self.fallbackProvider = EnvironmentVariablesProvider(
      environmentVariables: SerenaConfiguration.normalizeEnvironmentDictionary(environment)
    )
  }

  func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
    if key.components.count == 1,
      let exactName = key.components.first,
      let exactValue = exactRaw[exactName]
    {
      if type == .string {
        return LookupResult(
          encodedKey: exactName,
          value: ConfigValue(.string(exactValue), isSecret: false)
        )
      }
      let encoded = SerenaConfiguration.encodeEnvironmentKey(ConfigKey(key.components))
      let parsed = try EnvironmentVariablesProvider(
        environmentVariables: [encoded: exactValue]
      ).value(forKey: key, type: type)
      return LookupResult(encodedKey: exactName, value: parsed.value)
    }
    return try fallbackProvider.value(forKey: key, type: type)
  }

  func fetchValue(forKey key: AbsoluteConfigKey, type: ConfigType) async throws -> LookupResult {
    try value(forKey: key, type: type)
  }

  func watchValue<Return: ~Copyable>(
    forKey key: AbsoluteConfigKey,
    type: ConfigType,
    updatesHandler: (
      _ updates: ConfigUpdatesAsyncSequence<Result<LookupResult, any Error>, Never>
    ) async throws -> Return
  ) async throws -> Return {
    try await watchValueFromValue(forKey: key, type: type, updatesHandler: updatesHandler)
  }

  func snapshot() -> any ConfigSnapshot {
    self
  }

  func watchSnapshot<Return: ~Copyable>(
    updatesHandler: (
      _ updates: ConfigUpdatesAsyncSequence<any ConfigSnapshot, Never>
    ) async throws -> Return
  ) async throws -> Return {
    try await watchSnapshotFromSnapshot(updatesHandler: updatesHandler)
  }
}
