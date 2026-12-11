import SerenaCore
import SerenaInspector
import SerenaRender
import SerenaTooling
import Synchronization
import Testing

@Suite("LiveWindowSession perf.metrics Integration", .serialized)
struct LiveWindowPerfMetricsTests {
  @Test("perf.metrics over LiveWindowSession UDS stays idle, validates fields, and resets cleanly")
  func liveWindowPerfMetricsReadOnlyAndReset() async throws {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "perf-live", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let config = LiveWindowConfig(
      title: "Live Perf Metrics",
      width: 360,
      height: 240,
      presentMode: .fifo,
      preferNativeWebGPU: false,
      inspectorSocketPath: sockPath,
      visible: false
    )

    let stats = try await LiveWindowSession.run(
      config: config,
      windowFactory: { windowConfig in
        let mock = MockLiveWindowHost(config: windowConfig)
        capturedHost.withLock { $0 = mock }
        return mock
      },
      onReady: { controller, socketPath in
        let path = try #require(socketPath)
        let mock = try #require(capturedHost.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }

        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: path))
        do {
          try await verifyLivePerfMetricsSession(client: client, mock: mock)
          await client.close()
          controller.requestStop()
        } catch {
          await client.close()
          throw error
        }
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )

    #expect(stats.framesPresented >= 2)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  private func verifyLivePerfMetricsSession(
    client: InspectorClient,
    mock: MockLiveWindowHost
  ) async throws {
    let presentsBeforeQuery = mock.presentCount
    let metrics = try await client.call(method: "perf.metrics")
    #expect((metrics["sampleCount"]?.intValue ?? 0) >= 1)
    #expect((metrics["totalFramesRecorded"]?.intValue ?? 0) >= 1)
    #expect((metrics["residentBytes"]?.intValue ?? 0) > 0)
    #expect(metrics["adapterName"]?.stringValue?.isEmpty == false)
    #expect(metrics["backendKind"]?.stringValue?.isEmpty == false)
    #expect((metrics["p50TotalMs"]?.doubleValue ?? -1.0) >= 0.0)
    #expect((metrics["p95TotalMs"]?.doubleValue ?? -1.0) >= 0.0)
    #expect((metrics["avgInstances"]?.doubleValue ?? 0.0) > 0.0)
    #expect(metrics["supportsTimestampQueries"]?.boolValue != nil)
    #expect(metrics["isUsingHardwareGPU"]?.boolValue != nil)
    #expect(metrics["recentFrames"] == nil)

    // Read-only perf.metrics must NOT spuriously wake the idle window loop.
    try await Task.sleep(for: .milliseconds(45))
    #expect(mock.presentCount == presentsBeforeQuery)

    // Reset returns the pre-reset snapshot and clears the profiler ring cleanly.
    let resetReply = try await client.call(
      method: "perf.metrics",
      params: .object(["reset": .bool(true), "recentLimit": .int(5)])
    )
    #expect((resetReply["sampleCount"]?.intValue ?? 0) >= 1)
    let recentBeforeReset = try #require(resetReply["recentFrames"]?.arrayValue)
    #expect(!recentBeforeReset.isEmpty)

    let postReset = try await client.call(
      method: "perf.metrics",
      params: .object(["recentLimit": .int(5)])
    )
    #expect(postReset["sampleCount"] == .int(0))
    #expect(postReset["totalFramesRecorded"] == .int(0))
    #expect(postReset["recentFrames"]?.arrayValue?.isEmpty == true)
    #expect(mock.presentCount == presentsBeforeQuery)

    // A real mutating action wakes the window, presents a new frame, and repopulates metrics.
    let invoked = try await client.call(
      method: "action.invoke",
      params: .object(["key": .string("inc-button"), "action": .string("press")])
    )
    #expect(invoked["invoked"] == .bool(true))
    try await LiveTestHelpers.waitUntil { mock.presentCount > presentsBeforeQuery }

    let afterAction = try await client.call(method: "perf.metrics")
    #expect((afterAction["sampleCount"]?.intValue ?? 0) >= 1)
    #expect((afterAction["totalFramesRecorded"]?.intValue ?? 0) >= 1)
  }
}
