package import Configuration
package import Logging

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(WinSDK)
  private import WinSDK
#else
  #if canImport(FoundationEssentials)
    internal import FoundationEssentials
  #else
    internal import Foundation
  #endif
#endif

/// Process-wide and task-scoped configuration access backed by `swift-configuration`.
///
/// Reads from the live process environment by default (preserving exact-case lookups while
/// supporting case-insensitive fallbacks without copying or sorting the full environment),
/// and supports task-local overrides via `withReader(_:operation:)` and `withValues(_:operation:)`.
package enum SerenaConfiguration: Sendable {
  @TaskLocal
  private static var overrideReader: ConfigReader?

  private static let liveProcessReader = ConfigReader(provider: LiveProcessEnvironmentProvider())

  /// The active `ConfigReader` for the current task.
  ///
  /// When no task-local override is active, returns a shared reader backed by direct live process
  /// environment lookups so runtime environment changes are observed immediately without copying
  /// or sorting the entire process environment.
  package static var current: ConfigReader {
    overrideReader ?? liveProcessReader
  }

  /// Executes `operation` with `reader` bound as `SerenaConfiguration.current`.
  package static func withReader<T, E: Error>(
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
  package static nonisolated(nonsending) func withReader<T, E: Error>(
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
  package static func withValues<T, E: Error>(
    _ values: [String: String],
    operation: () throws(E) -> T
  ) throws(E) -> T {
    let reader = makeInMemoryReader(values: values)
    return try withReader(reader, operation: operation)
  }

  /// Executes an asynchronous `operation` with an isolated `InMemoryProvider`-backed configuration
  /// populated from `values`.
  package static nonisolated(nonsending) func withValues<T, E: Error>(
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
  package static func environmentVariable(_ envName: String) -> String? {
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
  package static func string(forKey key: String) -> String? {
    guard !key.isEmpty && !key.utf8.contains(0) else { return nil }
    return lookupString(forKey: key, in: current)
  }

  /// Reads a string configuration value for `key`, trimming leading/trailing whitespace and
  /// returning `nil` if the trimmed result is empty.
  package static func trimmedString(forKey key: String) -> String? {
    guard let raw = string(forKey: key) else { return nil }
    let trimmed = raw.trimmingASCIIWhitespace()
    return trimmed.isEmpty ? nil : trimmed
  }

  /// Reads a boolean configuration value for `key`, returning `defaultValue` when unset or
  /// unparseable.
  ///
  /// Supports native boolean values as well as string encodings (`"true"`, `"false"`, `"1"`,
  /// `"0"`, `"yes"`, `"no"`, case-insensitive).
  package static func bool(forKey key: String, default defaultValue: Bool = false) -> Bool {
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
  package static func logLevel(forKey key: String = "serena.log.level") -> Logger.Level? {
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

  internal static func parseBool(_ raw: String) -> Bool? {
    switch raw.trimmingASCIIWhitespace().lowercasedASCII() {
    case "true", "yes", "1":
      return true
    case "false", "no", "0":
      return false
    default:
      return nil
    }
  }
}

/// Leaf `@safe` C-FFI wrapper for direct O(1)-allocation process environment lookups.
private enum ProcessEnvironmentLookup {
  @safe
  static func rawValue(forName name: String) -> String? {
    guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
    #if canImport(Darwin)
      return name.withCString { cName in
        guard let ptr = unsafe Darwin.getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    #elseif canImport(Glibc)
      return name.withCString { cName in
        guard let ptr = unsafe Glibc.getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    #elseif canImport(Musl)
      return name.withCString { cName in
        guard let ptr = unsafe Musl.getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    #elseif canImport(WinSDK)
      return name.withCString(encodedAs: UTF16.self) { namePtr in
        let required = unsafe WinSDK.GetEnvironmentVariableW(namePtr, nil, 0)
        if required == 0 {
          return WinSDK.GetLastError() == WinSDK.DWORD(WinSDK.ERROR_ENVVAR_NOT_FOUND)
            ? nil : ""
        }
        var buffer = [WinSDK.WCHAR](repeating: 0, count: Int(required))
        let written = buffer.withUnsafeMutableBufferPointer { dst in
          unsafe WinSDK.GetEnvironmentVariableW(namePtr, dst.baseAddress, required)
        }
        guard written > 0 else {
          return WinSDK.GetLastError() == WinSDK.DWORD(WinSDK.ERROR_ENVVAR_NOT_FOUND)
            ? nil : ""
        }
        let count = min(Int(written), buffer.count)
        return String(decoding: buffer[..<count], as: UTF16.self)
      }
    #else
      let env = ProcessInfo.processInfo.environment
      if let exact = env[name] {
        return exact
      }
      let target = name.lowercasedASCII()
      for (key, value) in env where key.lowercasedASCII() == target {
        return value
      }
      return nil
    #endif
  }
}

/// Live process environment provider that probes exact, uppercased, and lowercased variable names
/// directly without copying or sorting the full process environment dictionary.
private struct LiveProcessEnvironmentProvider: ConfigProvider, ConfigSnapshot {
  let providerName: String = "SerenaLiveProcessEnvironmentProvider"

  func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
    let encoded = SerenaConfiguration.encodeEnvironmentKey(ConfigKey(key.components))
    guard let (matchedKey, rawValue) = resolveRaw(forKey: key, encoded: encoded) else {
      return LookupResult(encodedKey: encoded, value: nil)
    }
    switch type {
    case .string:
      return LookupResult(
        encodedKey: matchedKey,
        value: ConfigValue(.string(rawValue), isSecret: false)
      )
    case .bool:
      let parsed = SerenaConfiguration.parseBool(rawValue).map {
        ConfigValue(.bool($0), isSecret: false)
      }
      return LookupResult(encodedKey: matchedKey, value: parsed)
    default:
      let parsed = try EnvironmentVariablesProvider(
        environmentVariables: [encoded: rawValue]
      ).value(forKey: key, type: type)
      return LookupResult(encodedKey: matchedKey, value: parsed.value)
    }
  }

  private func resolveRaw(
    forKey key: AbsoluteConfigKey,
    encoded: String
  ) -> (String, String)? {
    if key.components.count == 1, let exact = key.components.first {
      if let value = ProcessEnvironmentLookup.rawValue(forName: exact) {
        return (exact, value)
      }
      if encoded != exact, let value = ProcessEnvironmentLookup.rawValue(forName: encoded) {
        return (encoded, value)
      }
      let upper = exact.uppercased()
      if upper != exact && upper != encoded,
        let value = ProcessEnvironmentLookup.rawValue(forName: upper)
      {
        return (upper, value)
      }
      let lower = encoded.lowercasedASCII()
      if lower != exact && lower != encoded && lower != upper,
        let value = ProcessEnvironmentLookup.rawValue(forName: lower)
      {
        return (lower, value)
      }
      return nil
    }
    if let value = ProcessEnvironmentLookup.rawValue(forName: encoded) {
      return (encoded, value)
    }
    let lower = encoded.lowercasedASCII()
    if lower != encoded, let value = ProcessEnvironmentLookup.rawValue(forName: lower) {
      return (lower, value)
    }
    return nil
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
