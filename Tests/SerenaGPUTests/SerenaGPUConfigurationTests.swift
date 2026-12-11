import Logging
import SerenaCore
import SerenaRender
import Synchronization
import Testing

@testable import SerenaGPU

private struct CapturedGPULogEvent: Sendable, Equatable {
  let level: Logger.Level
  let message: String
  let metadata: Logger.Metadata
}

private final class GPULogCaptureBuffer: Sendable {
  private let storage = Mutex<[CapturedGPULogEvent]>([])

  func append(_ event: CapturedGPULogEvent) {
    storage.withLock { $0.append(event) }
  }

  var events: [CapturedGPULogEvent] {
    storage.withLock { $0 }
  }
}

private struct CapturingGPULogHandler: LogHandler {
  var logLevel: Logger.Level = .trace
  var metadata: Logger.Metadata = [:]
  var metadataProvider: Logger.MetadataProvider?
  let buffer: GPULogCaptureBuffer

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
      CapturedGPULogEvent(
        level: event.level,
        message: event.message.description,
        metadata: merged
      )
    )
  }
}

@Suite("SerenaGPU Configuration & Structured Logging")
struct SerenaGPUConfigurationTests {
  @Test("GPUBackendPreference honors SerenaConfiguration.withValues for valid values silently")
  func backendPreferenceValidValues() {
    let cases: [(values: [String: String], expected: GPUBackendPreference)] = [
      ([:], .automatic),
      (["SERENA_GPU_BACKEND": ""], .automatic),
      (["SERENA_GPU_BACKEND": "   \t"], .automatic),
      (["SERENA_GPU_BACKEND": "auto"], .automatic),
      (["SERENA_GPU_BACKEND": "automatic"], .automatic),
      (["SERENA_GPU_BACKEND": "metal"], .metal),
      (["SERENA_GPU_BACKEND": "  MeTaL \n"], .metal),
      (["SERENA_GPU_BACKEND": "wgpu"], .wgpu),
      (["SERENA_GPU_BACKEND": "WebGPU"], .wgpu),
      (["SERENA_GPU_BACKEND": "ref"], .reference),
      (["SERENA_GPU_BACKEND": "reference"], .reference),
      (["SERENA_GPU_BACKEND": "software"], .reference),
      (["serena.gpu.backend": "wgpu"], .wgpu),
    ]

    let buffer = GPULogCaptureBuffer()
    let handler = CapturingGPULogHandler(buffer: buffer)
    withLogger(logLevel: .trace, handler: handler) { _ in
      for entry in cases {
        SerenaConfiguration.withValues(entry.values) {
          #expect(GPUBackendPreference.envBackendPreference() == entry.expected)
        }
      }
    }
    #expect(buffer.events.isEmpty)
  }

  @Test("GPUBackendPreference logs a structured warning for unrecognized SERENA_GPU_BACKEND values")
  func backendPreferenceInvalidValueLogsWarning() {
    let buffer = GPULogCaptureBuffer()
    let handler = CapturingGPULogHandler(buffer: buffer)

    withLogger(logLevel: .trace, handler: handler) { _ in
      SerenaConfiguration.withValues(["SERENA_GPU_BACKEND": "  vulkan  "]) {
        let preference = GPUBackendPreference.envBackendPreference()
        #expect(preference == .automatic)
      }
    }

    let events = buffer.events
    #expect(events.count == 1)
    #expect(events[0].level == .warning)
    #expect(events[0].message == "Unrecognized SERENA_GPU_BACKEND value; falling back to automatic")
    #expect(events[0].metadata["serena.component"] == .string("gpu"))
    #expect(events[0].metadata["value"] == .string("vulkan"))
  }

  @Test("SerenaGPUBackend and GPUTestEnvironment honor scoped SerenaConfiguration values")
  func gpuBackendAndTestEnvironmentScopedValues() throws {
    try SerenaConfiguration.withValues(["SERENA_GPU_BACKEND": "ref"]) {
      let autoBackend = try SerenaGPUBackend(width: 32, height: 32, executionMode: .automatic)
      #expect(autoBackend.isUsingHardwareGPU == false)
      #expect(autoBackend.adapterInfo.backendKind == .softwareReference)

      #expect(
        throws: SerenaGPUError.hardwareUnavailable("SERENA_GPU_BACKEND=ref disabled hardware GPU")
      ) {
        _ = try SerenaGPUBackend(width: 32, height: 32, executionMode: .hardwareOnly)
      }
    }

    SerenaConfiguration.withValues(["SERENA_REQUIRE_GPU": "1"]) {
      #expect(GPUTestEnvironment.requiresGPU == true)
    }
    SerenaConfiguration.withValues(["SERENA_REQUIRE_GPU": "true"]) {
      #expect(GPUTestEnvironment.requiresGPU == true)
    }
    SerenaConfiguration.withValues(["SERENA_REQUIRE_GPU": "TRUE"]) {
      #expect(GPUTestEnvironment.requiresGPU == true)
    }
    SerenaConfiguration.withValues(["SERENA_REQUIRE_GPU": "0"]) {
      #expect(GPUTestEnvironment.requiresGPU == false)
    }
    SerenaConfiguration.withValues([:]) {
      #expect(GPUTestEnvironment.requiresGPU == false)
    }
  }
}
