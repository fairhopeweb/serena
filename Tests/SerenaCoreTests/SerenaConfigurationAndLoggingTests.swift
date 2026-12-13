import Configuration
import Logging
import Synchronization
import Testing

@testable import SerenaCore

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

private struct CapturedLogEvent: Sendable, Equatable {
  let level: Logger.Level
  let message: String
  let metadata: Logger.Metadata
  let errorDescription: String?
}

private final class LogCaptureBuffer: Sendable {
  private let storage = Mutex<[CapturedLogEvent]>([])

  func append(_ event: CapturedLogEvent) {
    storage.withLock { $0.append(event) }
  }

  var events: [CapturedLogEvent] {
    storage.withLock { $0 }
  }
}

private struct CapturingLogHandler: LogHandler {
  var logLevel: Logger.Level
  var metadata: Logger.Metadata = [:]
  var metadataProvider: Logger.MetadataProvider?
  let buffer: LogCaptureBuffer

  init(buffer: LogCaptureBuffer, logLevel: Logger.Level = .trace) {
    self.buffer = buffer
    self.logLevel = logLevel
  }

  subscript(metadataKey key: String) -> Logger.Metadata.Value? {
    get { metadata[key] }
    set { metadata[key] = newValue }
  }

  func log(event: LogEvent) {
    var merged = metadata
    if let provided = metadataProvider?.get() {
      merged.merge(provided) { _, new in new }
    }
    if let eventMetadata = event.metadata {
      merged.merge(eventMetadata) { _, new in new }
    }
    buffer.append(
      CapturedLogEvent(
        level: event.level,
        message: event.message.description,
        metadata: merged,
        errorDescription: event.error.map { "\($0)" }
      )
    )
  }
}

private enum SampleTypedError: Error, Equatable {
  case boom
}

@Suite("SerenaConfiguration", .serialized)
struct SerenaConfigurationTests {
  @Test("InMemoryProvider scoping via withValues resolves both dot and env keys")
  func inMemoryWithValuesScoping() {
    SerenaConfiguration.withValues([
      "SERENA_GPU_BACKEND": "metal",
      "serena.log.level": "debug",
      "WAYLAND_DISPLAY": "wayland-1",
      "HOME": "/tmp/serena-home",
    ]) {
      #expect(SerenaConfiguration.environmentVariable("SERENA_GPU_BACKEND") == "metal")
      #expect(SerenaConfiguration.string(forKey: "serena.gpu.backend") == "metal")
      #expect(SerenaConfiguration.string(forKey: "SERENA_GPU_BACKEND") == "metal")
      #expect(SerenaConfiguration.current.string(forKey: "serena.gpu.backend") == "metal")

      #expect(SerenaConfiguration.environmentVariable("SERENA_LOG_LEVEL") == "debug")
      #expect(SerenaConfiguration.logLevel() == .debug)

      #expect(SerenaConfiguration.environmentVariable("WAYLAND_DISPLAY") == "wayland-1")
      #expect(SerenaConfiguration.string(forKey: "wayland.display") == "wayland-1")

      #expect(SerenaConfiguration.environmentVariable("HOME") == "/tmp/serena-home")
      #expect(SerenaConfiguration.string(forKey: "home") == "/tmp/serena-home")

      // Nested scope overrides outer values and restores on exit.
      SerenaConfiguration.withValues(["SERENA_GPU_BACKEND": "wgpu"]) {
        #expect(SerenaConfiguration.string(forKey: "serena.gpu.backend") == "wgpu")
        #expect(SerenaConfiguration.environmentVariable("WAYLAND_DISPLAY") == nil)
      }

      #expect(SerenaConfiguration.string(forKey: "serena.gpu.backend") == "metal")
      #expect(SerenaConfiguration.environmentVariable("WAYLAND_DISPLAY") == "wayland-1")
    }

    // Default live reader handles unset sentinel cleanly without an active task-local override.
    #expect(SerenaConfiguration.environmentVariable("SERENA_UNSET_SENTINEL_P18_TEST") == nil)
  }

  @Test("environmentVariable and string preserve exact-key precedence under withValues")
  func exactKeyPrecedenceUnderWithValues() {
    SerenaConfiguration.withValues([
      "serena.gpu.backend": "metal",
      "SERENA_GPU_BACKEND": "wgpu",
      "http_proxy": "http://lower:8080",
      "HTTP_PROXY": "http://upper:8080",
    ]) {
      #expect(SerenaConfiguration.current.string(forKey: "serena.gpu.backend") == "metal")
      #expect(SerenaConfiguration.current.string(forKey: "SERENA_GPU_BACKEND") == "wgpu")
      #expect(SerenaConfiguration.string(forKey: "serena.gpu.backend") == "metal")
      #expect(SerenaConfiguration.string(forKey: "SERENA_GPU_BACKEND") == "wgpu")
      #expect(SerenaConfiguration.environmentVariable("SERENA_GPU_BACKEND") == "wgpu")
      #expect(SerenaConfiguration.environmentVariable("http_proxy") == "http://lower:8080")
      #expect(SerenaConfiguration.environmentVariable("HTTP_PROXY") == "http://upper:8080")
      // A shared synthesized alias takes the last spelling in sorted order.
      #expect(SerenaConfiguration.current.string(forKey: "http.proxy") == "http://lower:8080")
    }
  }

  @Test("withReader supports direct InMemoryProvider keys and native booleans")
  func directInMemoryReaderSupport() {
    let provider = InMemoryProvider(values: [
      "serena.gpu.backend": "reference",
      "WAYLAND_DISPLAY": "wayland-0",
      "HOME": "/var/empty",
      "serena.feature.enabled": true,
      "SERENA_FEATURE_ENABLED": "no",
      "serena.feature.disabled": false,
      "serena.feature.cached": "yes",
      "SERENA_FEATURE_CACHED": false,
    ])
    let reader = ConfigReader(provider: provider)

    SerenaConfiguration.withReader(reader) {
      #expect(SerenaConfiguration.environmentVariable("SERENA_GPU_BACKEND") == "reference")
      #expect(SerenaConfiguration.string(forKey: "serena.gpu.backend") == "reference")
      #expect(SerenaConfiguration.environmentVariable("WAYLAND_DISPLAY") == "wayland-0")
      #expect(SerenaConfiguration.string(forKey: "wayland.display") == "wayland-0")
      #expect(SerenaConfiguration.environmentVariable("wayland.display") == nil)
      #expect(SerenaConfiguration.environmentVariable("SERENA__GPU_BACKEND") == nil)
      #expect(SerenaConfiguration.environmentVariable("HOME") == "/var/empty")
      #expect(SerenaConfiguration.string(forKey: "home") == "/var/empty")
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.enabled", default: false) == true)
      #expect(SerenaConfiguration.string(forKey: "SERENA_FEATURE_ENABLED") == "no")
      #expect(SerenaConfiguration.bool(forKey: "SERENA_FEATURE_ENABLED"))
      #expect(SerenaConfiguration.string(forKey: "serena.feature.cached") == "yes")
      #expect(!SerenaConfiguration.bool(forKey: "serena.feature.cached", default: true))
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.disabled", default: true) == false)
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.missing", default: true) == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.missing") == false)
    }
  }

  @Test("withValues resolves mixed-case Windows and lowercase POSIX env vars")
  func mixedCaseWindowsAndLowercasePOSIXEnvironment() {
    let temp = "C:\\Users\\serena\\AppData\\Local\\Temp"
    let sdk = "C:\\Program Files\\Windows Kits\\10"
    SerenaConfiguration.withValues([
      "Temp": temp,
      "Tmp": "C:\\Temp",
      "SdkRoot": sdk,
      "http_proxy": "http://proxy.internal:8080",
      "SERENA_REQUIRE_GPU": "1",
      "MyFlag": "yes",
    ]) {
      #expect(SerenaConfiguration.environmentVariable("Temp") == temp)
      #expect(SerenaConfiguration.environmentVariable("TEMP") == temp)
      #expect(SerenaConfiguration.string(forKey: "temp") == temp)
      #expect(SerenaConfiguration.environmentVariable("Tmp") == "C:\\Temp")
      #expect(SerenaConfiguration.environmentVariable("TMP") == "C:\\Temp")

      #expect(SerenaConfiguration.environmentVariable("SdkRoot") == sdk)
      #expect(SerenaConfiguration.environmentVariable("SDKROOT") == sdk)
      #expect(SerenaConfiguration.environmentVariable("SDK_ROOT") == sdk)
      #expect(SerenaConfiguration.string(forKey: "sdk.root") == sdk)
      #expect(SerenaConfiguration.string(forKey: "sdkRoot") == sdk)

      #expect(SerenaConfiguration.environmentVariable("http_proxy") == "http://proxy.internal:8080")
      #expect(SerenaConfiguration.environmentVariable("HTTP_PROXY") == "http://proxy.internal:8080")
      #expect(SerenaConfiguration.string(forKey: "http.proxy") == "http://proxy.internal:8080")

      #expect(SerenaConfiguration.bool(forKey: "SERENA_REQUIRE_GPU") == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.require.gpu") == true)
      #expect(SerenaConfiguration.bool(forKey: "MyFlag") == true)
      #expect(SerenaConfiguration.bool(forKey: "my.flag") == true)
    }

    // A reader may layer case-sensitive names over encoded environment variables.
    let reader = ConfigReader(providers: [
      InMemoryProvider(values: ["http_proxy": "http://lower:8080", "SdkRoot": "C:\\Mixed"]),
      EnvironmentVariablesProvider(environmentVariables: [
        "HTTP_PROXY": "http://upper:8080", "SDK_ROOT": "C:\\Snake",
      ]),
    ])
    SerenaConfiguration.withReader(reader) {
      #expect(SerenaConfiguration.environmentVariable("http_proxy") == "http://lower:8080")
      #expect(SerenaConfiguration.environmentVariable("HTTP_PROXY") == "http://upper:8080")
      #expect(SerenaConfiguration.string(forKey: "http.proxy") == "http://upper:8080")
      #expect(SerenaConfiguration.environmentVariable("SdkRoot") == "C:\\Mixed")
      #expect(SerenaConfiguration.environmentVariable("SDK_ROOT") == "C:\\Snake")
      #expect(SerenaConfiguration.string(forKey: "sdk.root") == "C:\\Snake")
    }
  }

  @Test("EnvironmentVariablesProvider normalizes dot keys, single segments, and underscore names")
  func environmentVariablesProviderNormalization() {
    let envProvider = EnvironmentVariablesProvider(environmentVariables: [
      "SERENA_GPU_BACKEND": "  wgpu \t",
      "SERENA_REQUIRE_GPU": "1",
      "SERENA_DISABLE_CACHE": "0",
      "SERENA_VERBOSE": "yes",
      "SERENA_QUIET": "NO",
      "SERENA_LOG_LEVEL": "  WARN  ",
      "WAYLAND_DISPLAY": "wayland-2",
      "HOME": "/home/serena",
      "_LEADING_UNDERSCORE": "leading",
      "DOUBLE__UNDERSCORE": "double",
    ])
    let reader = ConfigReader(provider: envProvider)

    SerenaConfiguration.withReader(reader) {
      #expect(SerenaConfiguration.trimmedString(forKey: "serena.gpu.backend") == "wgpu")
      #expect(SerenaConfiguration.environmentVariable("SERENA_GPU_BACKEND") == "  wgpu \t")
      #expect(SerenaConfiguration.environmentVariable("WAYLAND_DISPLAY") == "wayland-2")
      #expect(SerenaConfiguration.environmentVariable("HOME") == "/home/serena")
      #expect(SerenaConfiguration.environmentVariable("_LEADING_UNDERSCORE") == "leading")
      #expect(SerenaConfiguration.environmentVariable("DOUBLE__UNDERSCORE") == "double")

      #expect(SerenaConfiguration.bool(forKey: "serena.require.gpu") == true)
      #expect(SerenaConfiguration.bool(forKey: "SERENA_REQUIRE_GPU") == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.disable.cache", default: true) == false)
      #expect(SerenaConfiguration.bool(forKey: "serena.verbose") == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.quiet", default: true) == false)
      #expect(SerenaConfiguration.logLevel() == .warning)
    }
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    private func withSavedVariables(_ keys: [String], _ body: () -> Void) throws {
      let snapshot = EnvironmentVariablesProvider()
      let saved = try keys.map { ($0, try snapshot.environmentValue(forName: $0)) }
      defer {
        for (key, value) in saved { setVariable(key, value) }
      }
      body()
    }

    private func setVariable(_ key: String, _ value: String?) {
      let status = key.withCString { name in
        guard let value else { return unsafe unsetenv(name) }
        return value.withCString { unsafe setenv(name, $0, 1) }
      }
      #expect(status == 0)
    }

    @Test("Live SerenaConfiguration.current observes runtime setenv and unsetenv mutations")
    func liveProcessEnvironmentRoundTrip() throws {
      let upperKey = "SERENA_LIVE_ENV_ROUNDTRIP_TEST_KEY"
      let lowerKey = upperKey.lowercased()
      let dotted = "serena.live.env.roundtrip.test.key"
      try withSavedVariables([upperKey, lowerKey]) {
        setVariable(upperKey, nil)
        setVariable(lowerKey, nil)
        #expect(SerenaConfiguration.environmentVariable(upperKey) == nil)
        #expect(SerenaConfiguration.environmentVariable(lowerKey) == nil)

        setVariable(upperKey, "initial-value")
        #expect(SerenaConfiguration.environmentVariable(upperKey) == "initial-value")
        #expect(SerenaConfiguration.string(forKey: dotted) == "initial-value")
        setVariable(upperKey, "updated-value")
        #expect(SerenaConfiguration.environmentVariable(upperKey) == "updated-value")

        setVariable(upperKey, nil)
        setVariable(lowerKey, "lower-proxy")
        #expect(SerenaConfiguration.environmentVariable(lowerKey) == "lower-proxy")
        #expect(SerenaConfiguration.string(forKey: dotted) == "lower-proxy")
        setVariable(lowerKey, nil)
        #expect(SerenaConfiguration.environmentVariable(upperKey) == nil)
        #expect(SerenaConfiguration.environmentVariable(lowerKey) == nil)
      }
    }

    @Test("Live reader checks exact case before encoded, uppercase and lowercase aliases")
    func liveAliasPrecedence() throws {
      let mixed = "SerenaLiveAliasTest"
      let encoded = "SERENA_LIVE_ALIAS_TEST"
      let upper = mixed.uppercased()
      let lower = encoded.lowercased()
      let reader = SerenaConfiguration.current
      try withSavedVariables([mixed, encoded, upper, lower]) {
        setVariable(lower, "11")
        setVariable(upper, "22")
        setVariable(encoded, "33")
        setVariable(mixed, "44")
        #expect(reader.int(forKey: ConfigKey(mixed)) == 44)
        #expect(SerenaConfiguration.environmentVariable(mixed) == "44")
        #expect(SerenaConfiguration.environmentVariable(encoded) == "33")
        #expect(SerenaConfiguration.environmentVariable(lower) == "11")
        #expect(SerenaConfiguration.string(forKey: "serena.live.alias.test") == "33")
        setVariable(mixed, nil)
        #expect(SerenaConfiguration.environmentVariable(mixed) == "33")
        setVariable(encoded, nil)
        #expect(SerenaConfiguration.environmentVariable(mixed) == "22")
        setVariable(upper, nil)
        #expect(reader.int(forKey: ConfigKey(mixed)) == 11)
      }
    }
  #endif

  @Test("trimmedString, bool, logLevel, and invalid keys handle edge cases")
  func helpersEdgeCases() {
    SerenaConfiguration.withValues([
      "serena.blank": "   \t\n  ",
      "serena.empty": "",
      "serena.padded": "\t value-1 \n",
      "serena.bool.true": "  TRUE ",
      "serena.bool.yes": "yes",
      "serena.bool.one": "1",
      "serena.bool.false": "false",
      "serena.bool.no": "No",
      "serena.bool.zero": "0",
      "serena.bool.invalid": "maybe",
      "serena.log.level": "  Notice ",
      "custom.log.level": "invalid-level",
    ]) {
      #expect(SerenaConfiguration.string(forKey: "serena.empty") == "")
      #expect(SerenaConfiguration.trimmedString(forKey: "serena.empty") == nil)
      #expect(SerenaConfiguration.trimmedString(forKey: "serena.blank") == nil)
      #expect(SerenaConfiguration.trimmedString(forKey: "serena.padded") == "value-1")
      #expect(SerenaConfiguration.trimmedString(forKey: "serena.missing") == nil)

      #expect(SerenaConfiguration.bool(forKey: "serena.bool.true") == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.bool.yes") == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.bool.one") == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.bool.false", default: true) == false)
      #expect(SerenaConfiguration.bool(forKey: "serena.bool.no", default: true) == false)
      #expect(SerenaConfiguration.bool(forKey: "serena.bool.zero", default: true) == false)
      #expect(SerenaConfiguration.bool(forKey: "serena.bool.invalid", default: true) == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.bool.invalid", default: false) == false)

      #expect(SerenaConfiguration.logLevel() == .notice)
      #expect(SerenaConfiguration.logLevel(forKey: "custom.log.level") == nil)
      #expect(SerenaConfiguration.logLevel(forKey: "missing.log.level") == nil)

      // Empty and NUL-containing keys fail safely without crashing.
      #expect(SerenaConfiguration.environmentVariable("") == nil)
      #expect(SerenaConfiguration.environmentVariable("BAD\0KEY") == nil)
      #expect(SerenaConfiguration.string(forKey: "") == nil)
      #expect(SerenaConfiguration.string(forKey: "bad\0key") == nil)
      #expect(SerenaConfiguration.bool(forKey: "", default: true) == true)
      #expect(SerenaConfiguration.bool(forKey: "bad\0key", default: true) == true)
    }
  }

  @Test("Async withValues propagates across child tasks and preserves typed throws")
  func asyncScopingAndTypedThrows() async {
    let observed = await SerenaConfiguration.withValues(["SERENA_GPU_BACKEND": "metal"]) {
      async let childValue = Task {
        SerenaConfiguration.trimmedString(forKey: "serena.gpu.backend")
      }.value
      return await childValue
    }
    #expect(observed == "metal")

    #expect(throws: SampleTypedError.boom) {
      try SerenaConfiguration.withValues(["SERENA_GPU_BACKEND": "wgpu"]) {
        () throws(SampleTypedError) -> Int in
        throw .boom
      }
    }

    await #expect(throws: SampleTypedError.boom) {
      try await SerenaConfiguration.withValues(["SERENA_GPU_BACKEND": "wgpu"]) {
        () async throws(SampleTypedError) -> Int in
        throw .boom
      }
    }
  }

  @Test("Live process lookup supports case/dot normalization and yields to withValues overrides")
  func liveLookupAndWithValuesPrecedence() throws {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let key = "SERENA_LIVE_PRECEDENCE_TEST_FLAG"
      let dotted = "serena.live.precedence.test.flag"
      try withSavedVariables([key]) {
        setVariable(key, "  true  ")
        #expect(SerenaConfiguration.trimmedString(forKey: dotted) == "true")
        #expect(SerenaConfiguration.bool(forKey: dotted))
        #expect(SerenaConfiguration.current.bool(forKey: ConfigKey(dotted)) == true)

        SerenaConfiguration.withValues([dotted: "false", "SERENA_MIXED_CASE_KEY": "override"]) {
          #expect(!SerenaConfiguration.bool(forKey: key, default: true))
          #expect(!SerenaConfiguration.bool(forKey: dotted, default: true))
          #expect(SerenaConfiguration.string(forKey: "serena.mixed.case.key") == "override")
          #expect(SerenaConfiguration.environmentVariable("SERENA_MIXED_CASE_KEY") == "override")
        }
        #expect(SerenaConfiguration.bool(forKey: dotted))
      }
    #endif
  }
}

@Suite("SerenaLogging")
struct SerenaLoggingTests {
  @Test("parseLogLevel parses all levels, warn alias, whitespace, and rejects unknown values")
  func parseLogLevelMatrix() {
    #expect(SerenaLogging.parseLogLevel("trace") == .trace)
    #expect(SerenaLogging.parseLogLevel("DEBUG") == .debug)
    #expect(SerenaLogging.parseLogLevel("  Info ") == .info)
    #expect(SerenaLogging.parseLogLevel("\tnotice\n") == .notice)
    #expect(SerenaLogging.parseLogLevel("warning") == .warning)
    #expect(SerenaLogging.parseLogLevel("warn") == .warning)
    #expect(SerenaLogging.parseLogLevel("  WARN  ") == .warning)
    #expect(SerenaLogging.parseLogLevel("error") == .error)
    #expect(SerenaLogging.parseLogLevel("CRITICAL") == .critical)

    #expect(SerenaLogging.parseLogLevel("") == nil)
    #expect(SerenaLogging.parseLogLevel("   ") == nil)
    #expect(SerenaLogging.parseLogLevel("verbose") == nil)
    #expect(SerenaLogging.parseLogLevel("fatal") == nil)
  }

  @Test("bootstrapStandardError is safely idempotent across repeated and concurrent calls")
  func bootstrapStandardErrorIdempotent() async {
    SerenaLogging.bootstrapStandardError(defaultLevel: .info, labelPrefix: "serena")
    SerenaLogging.bootstrapStandardError(defaultLevel: .debug, labelPrefix: "ignored")

    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<8 {
        group.addTask {
          SerenaLogging.bootstrapStandardError(defaultLevel: .warning)
        }
      }
    }

    // Subsequent logger creation succeeds without trapping.
    let logger = Logger(label: "test.idempotent")
    #expect(logger.label == "test.idempotent")
  }

  @Test("withComponent propagates serena.component and merges nested metadata synchronously")
  func withComponentSyncPropagation() {
    let buffer = LogCaptureBuffer()
    let handler = CapturingLogHandler(buffer: buffer, logLevel: .trace)

    withLogger(logLevel: .trace, handler: handler) { _ in
      let result = SerenaLogging.withComponent("gpu", metadata: ["frame": "42"]) { logger in
        logger.info("outer message")
        Logger.current.debug("current message")

        SerenaLogging.withComponent("shader", metadata: ["stage": "fragment"]) { inner in
          inner.warning(
            "inner warning",
            error: SampleTypedError.boom,
            metadata: ["pass": "uber"]
          )
        }

        Logger.current.notice("after inner")
        return 7
      }
      #expect(result == 7)
    }

    let events = buffer.events
    #expect(events.count == 4)

    #expect(events[0].level == .info)
    #expect(events[0].message == "outer message")
    #expect(events[0].metadata["serena.component"] == .string("gpu"))
    #expect(events[0].metadata["frame"] == .string("42"))

    #expect(events[1].level == .debug)
    #expect(events[1].message == "current message")
    #expect(events[1].metadata["serena.component"] == .string("gpu"))
    #expect(events[1].metadata["frame"] == .string("42"))

    #expect(events[2].level == .warning)
    #expect(events[2].message == "inner warning")
    #expect(events[2].metadata["serena.component"] == .string("shader"))
    #expect(events[2].metadata["frame"] == .string("42"))
    #expect(events[2].metadata["stage"] == .string("fragment"))
    #expect(events[2].metadata["pass"] == .string("uber"))
    #expect(events[2].errorDescription == "boom")

    #expect(events[3].level == .notice)
    #expect(events[3].message == "after inner")
    #expect(events[3].metadata["serena.component"] == .string("gpu"))
    #expect(events[3].metadata["frame"] == .string("42"))
    #expect(events[3].metadata["stage"] == nil)
  }

  @Test("withComponent async propagates task-local metadata to child tasks and typed throws")
  func withComponentAsyncPropagation() async {
    let buffer = LogCaptureBuffer()
    let handler = CapturingLogHandler(buffer: buffer, logLevel: .trace)

    await withLogger(logLevel: .trace, handler: handler) { _ in
      await SerenaLogging.withComponent("host", metadata: ["window": "primary"]) { _ in
        let child = Task {
          Logger.current.info("child task log")
        }
        await child.value
      }
    }

    let events = buffer.events
    #expect(events.count == 1)
    #expect(events[0].level == .info)
    #expect(events[0].message == "child task log")
    #expect(events[0].metadata["serena.component"] == .string("host"))
    #expect(events[0].metadata["window"] == .string("primary"))

    #expect(throws: SampleTypedError.boom) {
      try SerenaLogging.withComponent("core") { (_) throws(SampleTypedError) -> Void in
        throw .boom
      }
    }

    await #expect(throws: SampleTypedError.boom) {
      try await SerenaLogging.withComponent("core") { (_) async throws(SampleTypedError) -> Void in
        throw .boom
      }
    }
  }
}
