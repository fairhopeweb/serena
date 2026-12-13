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
#elseif canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Live process configuration with task-scoped `swift-configuration` overrides.
package enum SerenaConfiguration: Sendable {
  @TaskLocal
  private static var overrideReader: ConfigReader?

  private static let liveProcessReader = ConfigReader(provider: LiveProcessEnvironmentProvider())

  /// The current task's reader, or the shared reader backed by live environment lookups.
  package static var current: ConfigReader {
    overrideReader ?? liveProcessReader
  }

  /// Binds the reader for the duration of `operation`, preserving its typed error.
  package static func withReader<T, E: Error>(
    _ reader: ConfigReader,
    operation: () throws(E) -> T
  ) throws(E) -> T {
    try $overrideReader.withValue(reader) { Result(catching: operation) }.get()
  }

  /// Binds the reader for `operation` and its child tasks without changing isolation.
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

  /// Isolates `operation` from the process environment. Accepts dot keys and variable names.
  package static func withValues<T, E: Error>(
    _ values: [String: String],
    operation: () throws(E) -> T
  ) throws(E) -> T {
    try withReader(makeInMemoryReader(values), operation: operation)
  }

  /// Isolates `operation` and its child tasks from the process environment.
  package static nonisolated(nonsending) func withValues<T, E: Error>(
    _ values: [String: String],
    operation: nonisolated(nonsending) () async throws(E) -> T
  ) async throws(E) -> T {
    try await withReader(makeInMemoryReader(values), operation: operation)
  }

  /// Checks the exact variable name, then its unambiguous dot-key spelling.
  package static func environmentVariable(_ envName: String) -> String? {
    let reader = current
    return lookup(envName, includeEncoded: false) { reader.string(forKey: $0) }
  }

  /// Reads a dot key or environment variable name.
  package static func string(forKey key: String) -> String? {
    let reader = current
    return lookup(key) { reader.string(forKey: $0) }
  }

  /// Trims surrounding ASCII whitespace and returns `nil` for blank values.
  package static func trimmedString(forKey key: String) -> String? {
    guard let value = string(forKey: key)?.trimmingASCIIWhitespace() else { return nil }
    return value.isEmpty ? nil : value
  }

  /// Prefers native booleans across all keys, then accepts padded string values.
  package static func bool(forKey key: String, default defaultValue: Bool = false) -> Bool {
    let reader = current
    return lookup(key) { reader.bool(forKey: $0) }
      ?? lookup(key) { reader.string(forKey: $0) }.flatMap(parseBool)
      ?? defaultValue
  }

  /// Reads the configured log level, including the `warn` alias.
  package static func logLevel(forKey key: String = "serena.log.level") -> Logger.Level? {
    string(forKey: key).flatMap(SerenaLogging.parseLogLevel)
  }

  private static func lookup<Value>(
    _ name: String,
    includeEncoded: Bool = true,
    read: (ConfigKey) -> Value?
  ) -> Value? {
    guard !name.isEmpty, !name.utf8.contains(0) else { return nil }
    let key = ConfigKey(name)
    if let value = read(key) { return value }
    if let dotted = dotKey(name), dotted != key, let value = read(dotted) { return value }
    guard includeEncoded else { return nil }
    let encoded = environmentName(key.components)
    return encoded == name ? nil : read(ConfigKey(encoded))
  }

  private static func makeInMemoryReader(_ values: [String: String]) -> ConfigReader {
    let sorted = values.lazy.filter { !$0.key.isEmpty && !$0.key.utf8.contains(0) }
      .sorted { $0.key < $1.key }
    var entries: [AbsoluteConfigKey: ConfigValue] = [:]
    entries.reserveCapacity(sorted.count * 2)

    // In sorted order, encoded aliases win over plain uppercase fallbacks (SdkRoot →
    // SDK_ROOT and SDKROOT). Install exact keys last so aliases never mask explicit values.
    for (name, raw) in sorted {
      let value = ConfigValue(.string(raw), isSecret: false)
      let encoded = environmentName(ConfigKey(name).components)
      let upper = name.uppercased()
      entries[AbsoluteConfigKey([encoded])] = value
      let fallback = AbsoluteConfigKey([upper])
      if entries[fallback] == nil { entries[fallback] = value }
      if let dotted = dotKey(name) ?? dotKey(encoded) {
        entries[AbsoluteConfigKey(dotted)] = value
      }
      if let dotted = dotKey(upper), entries[AbsoluteConfigKey(dotted)] == nil {
        entries[AbsoluteConfigKey(dotted)] = value
      }
    }
    for (name, raw) in sorted {
      entries[AbsoluteConfigKey(ConfigKey(name))] = ConfigValue(.string(raw), isSecret: false)
    }
    return ConfigReader(provider: InMemoryProvider(values: entries))
  }

  /// Only synthesize paths for nonempty alphanumeric segments that round-trip without
  /// adding camel-case boundaries or collapsing underscores.
  private static func dotKey(_ name: String) -> ConfigKey? {
    guard !name.isEmpty, !name.contains(".") else { return nil }
    let segments = name.split(separator: "_", omittingEmptySubsequences: false)
    for segment in segments {
      guard !segment.isEmpty else { return nil }
      var previousWasLowercase = false
      for char in segment {
        guard char.isLetter || char.isNumber, !(previousWasLowercase && char.isUppercase)
        else { return nil }
        previousWasLowercase = char.isLowercase
      }
    }
    let key = ConfigKey(segments.map { $0.lowercased() })
    return environmentName(key.components) == name.uppercased() ? key : nil
  }
}

/// `swift-configuration` keeps its environment key encoder internal. Build only the requested
/// name, without constructing a provider or materializing the process environment.
private func environmentName(_ components: [String]) -> String {
  var name = ""
  for (index, component) in components.enumerated() {
    if index > 0 { name.append("_") }
    var previousWasLowercase = false
    for char in component {
      if previousWasLowercase && char.isUppercase { name.append("_") }
      name += char.isLetter || char.isNumber ? char.uppercased() : "_"
      previousWasLowercase = char.isLowercase
    }
  }
  return name
}

/// In-memory strings have no native boolean type, and environment values can be padded.
private func parseBool(_ raw: String) -> Bool? {
  switch raw.trimmingASCIIWhitespace().lowercasedASCII() {
  case "true", "yes", "1": true
  case "false", "no", "0": false
  default: nil
  }
}

/// Direct lookups keep runtime changes visible without copying or sorting the environment.
private enum ProcessEnvironmentLookup {
  @safe
  static func rawValue(forName name: String) -> String? {
    guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      return name.withCString { cName in
        guard let ptr = unsafe getenv(cName) else { return nil }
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
      if let exact = env[name] { return exact }
      let target = name.lowercasedASCII()
      return env.first { $0.key.lowercasedASCII() == target }?.value
    #endif
  }
}

/// `EnvironmentVariablesProvider` snapshots its dictionary and encodes every key. Probe
/// the live process by exact spelling first, then use the encoded and case-folded aliases.
private struct LiveProcessEnvironmentProvider: ConfigProvider, ConfigSnapshot {
  let providerName = "SerenaLiveProcessEnvironmentProvider"

  func value(forKey key: AbsoluteConfigKey, type: ConfigType) throws -> LookupResult {
    let exact = key.components.count == 1 ? key.components.first : nil
    if let exact, let raw = ProcessEnvironmentLookup.rawValue(forName: exact) {
      return try result(name: exact, raw: raw, key: key, type: type)
    }
    let encoded = environmentName(key.components)
    if encoded != exact, let raw = ProcessEnvironmentLookup.rawValue(forName: encoded) {
      return try result(name: encoded, raw: raw, key: key, type: type)
    }
    let upper = exact?.uppercased()
    if let upper, upper != exact, upper != encoded,
      let raw = ProcessEnvironmentLookup.rawValue(forName: upper)
    {
      return try result(name: upper, raw: raw, key: key, type: type)
    }
    let lower = encoded.lowercasedASCII()
    if lower != exact, lower != encoded, lower != upper,
      let raw = ProcessEnvironmentLookup.rawValue(forName: lower)
    {
      return try result(name: lower, raw: raw, key: key, type: type)
    }
    return LookupResult(encodedKey: encoded, value: nil)
  }

  private func result(name: String, raw: String, key: AbsoluteConfigKey, type: ConfigType) throws
    -> LookupResult
  {
    let value: ConfigValue?
    switch type {
    case .string:
      value = ConfigValue(.string(raw), isSecret: false)
    case .bool:
      value = parseBool(raw).map { ConfigValue(.bool($0), isSecret: false) }
    default:
      let provider = EnvironmentVariablesProvider(
        environmentVariables: [environmentName(key.components): raw]
      )
      value = try provider.value(forKey: key, type: type).value
    }
    return LookupResult(encodedKey: name, value: value)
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
