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
    }
  }

  @Test("withReader supports direct InMemoryProvider keys and native booleans")
  func directInMemoryReaderSupport() {
    let provider = InMemoryProvider(values: [
      "serena.gpu.backend": "reference",
      "WAYLAND_DISPLAY": "wayland-0",
      "HOME": "/var/empty",
      "serena.feature.enabled": true,
      "serena.feature.disabled": false,
    ])
    let reader = ConfigReader(provider: provider)

    SerenaConfiguration.withReader(reader) {
      #expect(SerenaConfiguration.environmentVariable("SERENA_GPU_BACKEND") == "reference")
      #expect(SerenaConfiguration.string(forKey: "serena.gpu.backend") == "reference")
      #expect(SerenaConfiguration.environmentVariable("WAYLAND_DISPLAY") == "wayland-0")
      #expect(SerenaConfiguration.string(forKey: "wayland.display") == "wayland-0")
      #expect(SerenaConfiguration.environmentVariable("HOME") == "/var/empty")
      #expect(SerenaConfiguration.string(forKey: "home") == "/var/empty")
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.enabled", default: false) == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.disabled", default: true) == false)
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.missing", default: true) == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.feature.missing") == false)
    }
  }

  @Test("Default environment reader resolves mixed-case Windows and lowercase POSIX env vars")
  func mixedCaseWindowsAndLowercasePOSIXEnvironment() {
    let reader = SerenaConfiguration.makeEnvironmentReader(environment: [
      "Temp": "C:\\Users\\serena\\AppData\\Local\\Temp",
      "Tmp": "C:\\Temp",
      "SdkRoot": "C:\\Program Files\\Windows Kits\\10",
      "http_proxy": "http://proxy.internal:8080",
      "SERENA_REQUIRE_GPU": "1",
      "MyFlag": "yes",
    ])

    SerenaConfiguration.withReader(reader) {
      #expect(
        SerenaConfiguration.environmentVariable("Temp") == "C:\\Users\\serena\\AppData\\Local\\Temp"
      )
      #expect(
        SerenaConfiguration.environmentVariable("TEMP") == "C:\\Users\\serena\\AppData\\Local\\Temp"
      )
      #expect(
        SerenaConfiguration.string(forKey: "temp") == "C:\\Users\\serena\\AppData\\Local\\Temp"
      )
      #expect(SerenaConfiguration.environmentVariable("Tmp") == "C:\\Temp")
      #expect(SerenaConfiguration.environmentVariable("TMP") == "C:\\Temp")

      #expect(
        SerenaConfiguration.environmentVariable("SdkRoot") == "C:\\Program Files\\Windows Kits\\10"
      )
      #expect(
        SerenaConfiguration.environmentVariable("SDKROOT") == "C:\\Program Files\\Windows Kits\\10"
      )
      #expect(
        SerenaConfiguration.environmentVariable("SDK_ROOT") == "C:\\Program Files\\Windows Kits\\10"
      )
      #expect(
        SerenaConfiguration.string(forKey: "sdk.root") == "C:\\Program Files\\Windows Kits\\10"
      )
      #expect(
        SerenaConfiguration.string(forKey: "sdkRoot") == "C:\\Program Files\\Windows Kits\\10"
      )

      #expect(SerenaConfiguration.environmentVariable("http_proxy") == "http://proxy.internal:8080")
      #expect(SerenaConfiguration.environmentVariable("HTTP_PROXY") == "http://proxy.internal:8080")
      #expect(SerenaConfiguration.string(forKey: "http.proxy") == "http://proxy.internal:8080")

      #expect(SerenaConfiguration.bool(forKey: "SERENA_REQUIRE_GPU") == true)
      #expect(SerenaConfiguration.bool(forKey: "serena.require.gpu") == true)
      #expect(SerenaConfiguration.bool(forKey: "MyFlag") == true)
      #expect(SerenaConfiguration.bool(forKey: "my.flag") == true)
    }

    // When both lowercase and uppercase exist on POSIX, exact casing takes priority.
    let dualCaseReader = SerenaConfiguration.makeEnvironmentReader(environment: [
      "http_proxy": "http://lower:8080",
      "HTTP_PROXY": "http://upper:8080",
      "SdkRoot": "C:\\Mixed",
      "SDK_ROOT": "C:\\Snake",
    ])
    SerenaConfiguration.withReader(dualCaseReader) {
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
    @Test("Live SerenaConfiguration.current observes runtime setenv and unsetenv mutations")
    func liveProcessEnvironmentRoundTrip() {
      let upperKey = "SERENA_LIVE_ENV_ROUNDTRIP_TEST_KEY"
      let lowerKey = "serena_live_lower_roundtrip_key"
      defer {
        _ = upperKey.withCString { unsafe unsetenv($0) }
        _ = lowerKey.withCString { unsafe unsetenv($0) }
      }

      _ = upperKey.withCString { unsafe unsetenv($0) }
      _ = lowerKey.withCString { unsafe unsetenv($0) }
      #expect(SerenaConfiguration.environmentVariable(upperKey) == nil)
      #expect(SerenaConfiguration.environmentVariable(lowerKey) == nil)

      let setInitial = upperKey.withCString { cKey in
        "initial-value".withCString { cVal in
          unsafe setenv(cKey, cVal, 1)
        }
      }
      #expect(setInitial == 0)
      #expect(SerenaConfiguration.environmentVariable(upperKey) == "initial-value")
      #expect(
        SerenaConfiguration.string(forKey: "serena.live.env.roundtrip.test.key") == "initial-value"
      )

      let setUpdated = upperKey.withCString { cKey in
        "updated-value".withCString { cVal in
          unsafe setenv(cKey, cVal, 1)
        }
      }
      #expect(setUpdated == 0)
      #expect(SerenaConfiguration.environmentVariable(upperKey) == "updated-value")

      let setLower = lowerKey.withCString { cKey in
        "lower-proxy".withCString { cVal in
          unsafe setenv(cKey, cVal, 1)
        }
      }
      #expect(setLower == 0)
      #expect(SerenaConfiguration.environmentVariable(lowerKey) == "lower-proxy")
      #expect(
        SerenaConfiguration.string(forKey: "serena.live.lower.roundtrip.key") == "lower-proxy"
      )

      _ = upperKey.withCString { unsafe unsetenv($0) }
      _ = lowerKey.withCString { unsafe unsetenv($0) }
      #expect(SerenaConfiguration.environmentVariable(upperKey) == nil)
      #expect(SerenaConfiguration.environmentVariable(lowerKey) == nil)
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
  func liveLookupAndWithValuesPrecedence() {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let key = "SERENA_LIVE_PRECEDENCE_TEST_FLAG"
      defer { _ = key.withCString { unsafe unsetenv($0) } }
      _ = key.withCString { cKey in
        "  true  ".withCString { cVal in unsafe setenv(cKey, cVal, 1) }
      }
      #expect(
        SerenaConfiguration.trimmedString(forKey: "serena.live.precedence.test.flag") == "true"
      )
      #expect(SerenaConfiguration.bool(forKey: "serena.live.precedence.test.flag") == true)
      #expect(SerenaConfiguration.current.bool(forKey: "serena.live.precedence.test.flag") == true)

      SerenaConfiguration.withValues([
        "serena.live.precedence.test.flag": "false",
        "SERENA_MIXED_CASE_KEY": "from-override",
      ]) {
        #expect(SerenaConfiguration.bool(forKey: key, default: true) == false)
        #expect(
          SerenaConfiguration.bool(forKey: "serena.live.precedence.test.flag", default: true)
            == false
        )
        #expect(SerenaConfiguration.string(forKey: "serena.mixed.case.key") == "from-override")
        #expect(SerenaConfiguration.environmentVariable("SERENA_MIXED_CASE_KEY") == "from-override")
      }

      #expect(SerenaConfiguration.bool(forKey: "serena.live.precedence.test.flag") == true)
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
