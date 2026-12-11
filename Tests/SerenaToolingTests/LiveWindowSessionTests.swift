import SerenaCore
import SerenaHost
import SerenaInspector
import SerenaRender
import SerenaRuntime
import SerenaTooling
import Synchronization
import Testing

@Suite("CLIArgs Window Flags & Mode Routing")
struct CLIArgsWindowTests {
  @Test("CLIArgs parses --window, --headless, --title, and --present-mode and rejects invalid")
  func windowFlagParsingAndValidation() throws {
    let defaults = try CLIArgs.parse([])
    #expect(!defaults.forceWindow)
    #expect(!defaults.forceHeadless)
    #expect(defaults.title == nil)
    #expect(defaults.presentMode == .fifo)
    #expect(!defaults.hasHeadlessOutputFlags)
    #expect(defaults.shouldRunLiveWindow(isHeadlessEnvSet: false))
    #expect(!defaults.shouldRunLiveWindow(isHeadlessEnvSet: true))

    let explicitWindow = try CLIArgs.parse([
      "--window",
      "--title", "Serena Live",
      "--present-mode", "mailbox",
      "--inspector-sock", "/tmp/live.sock",
    ])
    #expect(explicitWindow.forceWindow)
    #expect(!explicitWindow.forceHeadless)
    #expect(explicitWindow.title == "Serena Live")
    #expect(explicitWindow.presentMode == .mailbox)
    #expect(explicitWindow.shouldRunLiveWindow(isHeadlessEnvSet: true))

    let immediateInline = try CLIArgs.parse([
      "--headless",
      "--title=Inline Title",
      "--present-mode=IMMEDIATE",
    ])
    #expect(immediateInline.forceHeadless)
    #expect(immediateInline.title == "Inline Title")
    #expect(immediateInline.presentMode == .immediate)
    #expect(!immediateInline.shouldRunLiveWindow(isHeadlessEnvSet: false))

    let inspectorOnly = try CLIArgs.parse(["--inspector-sock", "/tmp/headless.sock"])
    #expect(!inspectorOnly.shouldRunLiveWindow(isHeadlessEnvSet: false))

    let snapOnly = try CLIArgs.parse(["--snap", "/tmp/frame.png"])
    #expect(snapOnly.hasHeadlessOutputFlags)
    #expect(!snapOnly.shouldRunLiveWindow(isHeadlessEnvSet: false))

    let scriptOnly = try CLIArgs.parse(["--script", "/tmp/input.json"])
    #expect(scriptOnly.hasHeadlessOutputFlags)
    #expect(!scriptOnly.shouldRunLiveWindow(isHeadlessEnvSet: false))

    let listOnly = try CLIArgs.parse(["--list-scenes"])
    #expect(listOnly.hasHeadlessOutputFlags)
    #expect(!listOnly.shouldRunLiveWindow(isHeadlessEnvSet: false))

    let help = CLIArgs.helpText(executableName: "serena-showcase")
    #expect(help.contains("Usage: serena-showcase"))
    #expect(help.contains("--window"))
    #expect(help.contains("--headless"))
    #expect(help.contains("--title <string>"))
    #expect(help.contains("--present-mode <mode>"))
    #expect(help.contains("--log-level <level>"))

    #expect(throws: CLIArgsError.invalidPresentMode("vsync")) {
      _ = try CLIArgs.parse(["--present-mode", "vsync"])
    }
    #expect(throws: CLIArgsError.unknownFlag("--window=...")) {
      _ = try CLIArgs.parse(["--window=true"])
    }
    #expect(throws: CLIArgsError.unknownFlag("--headless=...")) {
      _ = try CLIArgs.parse(["--headless=1"])
    }
    #expect(throws: CLIArgsError.missingValue(flag: "--title")) {
      _ = try CLIArgs.parse(["--title"])
    }
  }
}

@Suite("LiveWindowSession End-to-End Integration", .serialized)
struct LiveWindowSessionTests {
  @Test("Mock LiveWindowHost runs zero-CPU idle loop, inspector UDS, IME, cursor & clean teardown")
  func mockWindowHostWithLiveInspector() async throws {
    let sockPath = LiveTestHelpers.uniquePath(prefix: "mock-insp", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let config = LiveWindowConfig(
      title: "Mock Live Window",
      width: 360,
      height: 260,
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
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: path))
        do {
          let tree = try await LiveTestHelpers.verifyCoreInspectorSession(
            client: client, expectedWidth: 360, expectedHeight: 260
          )
          let focused = try await client.call(
            method: "action.invoke",
            params: .object(["key": .string("note-field"), "action": .string("focus")])
          )
          #expect(focused["invoked"] == .bool(true))
          let mockHost = try #require(capturedHost.withLock { $0 })
          try await LiveTestHelpers.waitUntil { mockHost.textInputStartCount >= 1 }

          if let bounds = LiveTestHelpers.findNode(in: tree, key: "inc-button")?["bounds"],
            let bx = bounds["x"]?.doubleValue,
            let by = bounds["y"]?.doubleValue,
            let bw = bounds["width"]?.doubleValue,
            let bh = bounds["height"]?.doubleValue
          {
            let center = SIMD2<Float>(Float(bx + bw * 0.5), Float(by + bh * 0.5))
            mockHost.enqueueSynthetic(
              .pointer(PointerEvent(position: center, phase: .moved))
            )
            try await LiveTestHelpers.waitUntil { mockHost.recordedCursors.contains(.pointer) }
          }

          await client.close()
          controller.requestStop()
        } catch {
          await client.close()
          throw error
        }
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )

    let mock = try #require(capturedHost.withLock { $0 })
    #expect(stats.videoDriver == "mock")
    #expect(!stats.usedHardwareSurface)
    #expect(stats.framesPresented >= 2)
    #expect(stats.idleWaits >= 1)
    #expect(mock.waitCallCount >= 1)
    #expect(mock.sawNegativeTimeoutWait)
    #expect(mock.textInputStartCount >= 1)
    #expect(mock.textInputStopCount >= 1)
    #expect(mock.imeEvents.prefix(2) == ["area", "start"])
    #expect(mock.lastTextInputRect != nil)
    #expect(mock.recordedCursors.contains(.pointer))
    #expect(mock.closeCount == 1)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  @Test("Live SDL3 dummy window + concurrent InspectorServer UDS wakes, renders PNG, and unlinks")
  func liveSDL3DummyWindowWithInspectorUDS() async throws {
    guard SDL3DynamicLoader.probe().isAvailable else { return }

    let sockPath = LiveTestHelpers.uniquePath(prefix: "sdl3-insp", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }

    let config = LiveWindowConfig(
      title: "Serena SDL3 Dummy Live",
      width: 320,
      height: 220,
      presentMode: .fifo,
      inspectorSocketPath: sockPath,
      videoDriverOverride: "dummy",
      visible: false
    )

    let stats = try await LiveWindowSession.run(
      config: config,
      onReady: { controller, socketPath in
        let path = try #require(socketPath)
        let client = try await InspectorClient.connect(to: .unixDomainSocket(path: path))
        do {
          _ = try await LiveTestHelpers.verifyCoreInspectorSession(
            client: client, expectedWidth: 320, expectedHeight: 220
          )
          await client.close()
          controller.requestStop()
        } catch {
          await client.close()
          throw error
        }
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )

    #expect(stats.videoDriver == "dummy")
    #expect(!stats.usedHardwareSurface)
    #expect(stats.framesPresented >= 2)
    #expect(stats.idleWaits >= 1)
    #expect(!POSIXFileIO.fileExists(at: sockPath))
  }

  @Test("LiveWindowSession wakes on @Observable mutation, handles resize/close, & --headless runs")
  func observableWakeResizeCloseAndHeadlessRunner() async throws {
    let modelBox = Mutex<LiveSessionModel?>(nil)
    let capturedHost = Mutex<MockLiveWindowHost?>(nil)
    let config = LiveWindowConfig(
      title: "Wake & Resize",
      width: 280,
      height: 180,
      preferNativeWebGPU: false,
      visible: false
    )

    let stats = try await LiveWindowSession.run(
      config: config,
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        capturedHost.withLock { $0 = mock }
        return mock
      },
      onReady: { _, _ in
        let mock = try #require(capturedHost.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let model = try #require(modelBox.withLock { $0 })
        await { @AppActor in
          model.count = 42
        }()
        try await LiveTestHelpers.waitUntil { mock.presentCount >= 2 }

        mock.enqueueSynthetic(.resize(width: 400, height: 300))
        try await LiveTestHelpers.waitUntil { mock.presentCount >= 3 }
        mock.enqueueSynthetic(.closeRequested)
      },
      makeRoot: {
        let model = LiveSessionModel()
        modelBox.withLock { $0 = model }
        return LiveSessionView(model: model)
      }
    )

    #expect(stats.framesPresented >= 3)
    #expect(stats.eventsDispatched >= 2)
    #expect(stats.idleWaits >= 1)

    let headlessResult = try await SerenaAppRunner.run(
      sceneName: "headless-check",
      arguments: ["--headless", "--size", "240x160"],
      dropExecutableName: false,
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    #expect(headlessResult.exitCode == 0)
    #expect(headlessResult.liveWindowStats == nil)
  }
}
