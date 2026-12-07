import SerenaA11y
import SerenaHost
import SerenaInspector
import SerenaRuntime
import SerenaTooling
import SerenaUI
import Synchronization
import Testing

internal enum LiveA11yTestHelpers {
  internal struct ResolvedNodeIDs: Sendable {
    let buttonID: SemanticNodeID
    let textFieldID: SemanticNodeID
  }

  @AppActor
  internal static func resolveLiveSessionNodeIDs() async throws -> ResolvedNodeIDs {
    let session = try await HeadlessSession(width: 360, height: 260) {
      LiveSessionView(model: LiveSessionModel())
    }
    let rawButton = try #require(session.host.nodeID(forKey: "inc-button"))
    let rawField = try #require(session.host.nodeID(forKey: "note-field"))
    return ResolvedNodeIDs(
      buttonID: SemanticNodeID(rawButton.rawValue),
      textFieldID: SemanticNodeID(rawField.rawValue)
    )
  }

  internal static func makeHeadlessDriver() -> AccessKitLiveDriver {
    AccessKitLiveDriver(candidatePaths: ["/nonexistent/serena-p9/libaccesskit.dylib"])
  }

  internal static func dispatchInBackground(
    _ action: AccessKitIncomingAction,
    on driver: AccessKitLiveDriver
  ) async -> Bool {
    await Task.detached {
      driver.dispatchIncomingAction(action)
    }.value
  }

  internal static func expectTreeNodeValue(
    socketPath: String,
    key: String,
    expected: String
  ) async throws {
    let client = try await InspectorClient.connect(to: .unixDomainSocket(path: socketPath))
    do {
      let tree = try await client.call(method: "tree.dump")
      let fieldNode = try #require(LiveTestHelpers.findNode(in: tree, key: key))
      #expect(fieldNode["value"] == .string(expected))
      await client.close()
    } catch {
      await client.close()
      throw error
    }
  }
}

@Suite("LiveWindowSession Live Accessibility Integration", .serialized)
struct LiveWindowA11yTests {
  @Test("Idle window wakes on incoming .press action, mutates @Observable state, and diffs tree")
  func idleWindowWakesOnIncomingPressAndSubmitsIncrementalDiff() async throws {
    let ids = try await LiveA11yTestHelpers.resolveLiveSessionNodeIDs()
    let driver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { driver.close() }
    let modelBox = Mutex<LiveSessionModel?>(nil)
    let hostBox = Mutex<MockLiveWindowHost?>(nil)
    let callbackClearedBeforeWindowClose = Mutex(false)

    let stats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "A11y Press Wake",
        width: 360,
        height: 260,
        preferNativeWebGPU: false,
        visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg) {
          callbackClearedBeforeWindowClose.withLock { $0 = !driver.hasActionCallback }
        }
        hostBox.withLock { $0 = mock }
        return mock
      },
      accessKitDriver: driver,
      onReady: { controller, _ in
        let mock = try #require(hostBox.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        #expect(mock.presentCount == 1)
        #expect(driver.hasActionCallback)

        let baselinePresents = mock.presentCount
        let press = AccessKitIncomingAction(targetID: ids.buttonID, action: .press)
        #expect(await LiveA11yTestHelpers.dispatchInBackground(press, on: driver))
        try await LiveTestHelpers.waitUntil { mock.presentCount > baselinePresents }
        let model = try #require(modelBox.withLock { $0 })
        #expect(await { @AppActor in model.count }() == 1)
        controller.requestStop()
      },
      makeRoot: {
        let model = LiveSessionModel()
        modelBox.withLock { $0 = model }
        return LiveSessionView(model: model)
      }
    )

    #expect(stats.framesPresented >= 2)
    #expect(stats.idleWaits >= 1)
    #expect(stats.a11yUpdatesSubmitted >= 2)
    #expect(stats.a11yActionsDispatched == 1)
    #expect(!driver.isClosed)
    #expect(!driver.hasActionCallback)
    #expect(callbackClearedBeforeWindowClose.withLock { $0 })

    let postTeardown = AccessKitIncomingAction(targetID: ids.buttonID, action: .press)
    #expect(!driver.dispatchIncomingAction(postTeardown))
    driver.close()
    #expect(driver.isClosed)
    #expect(!driver.dispatchIncomingAction(postTeardown))
    let model = try #require(modelBox.withLock { $0 })
    #expect(await { @AppActor in model.count }() == 1)
  }

  @Test("Incoming .focus and .setValue update TextField, sync IME, and submit incremental diffs")
  func incomingFocusAndSetValueUpdateTextFieldAndTeardownCleanly() async throws {
    let ids = try await LiveA11yTestHelpers.resolveLiveSessionNodeIDs()
    let driver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { driver.close() }
    let sockPath = LiveTestHelpers.uniquePath(prefix: "a11y-setval", ext: "sock")
    defer { POSIXFileIO.removeIfExists(at: sockPath) }
    let modelBox = Mutex<LiveSessionModel?>(nil)
    let hostBox = Mutex<MockLiveWindowHost?>(nil)

    let stats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "A11y TextField SetValue",
        width: 360,
        height: 260,
        preferNativeWebGPU: false,
        inspectorSocketPath: sockPath,
        visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        hostBox.withLock { $0 = mock }
        return mock
      },
      accessKitDriver: driver,
      onReady: { controller, socketPath in
        let path = try #require(socketPath)
        let mock = try #require(hostBox.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }

        let beforeFocus = mock.presentCount
        let focus = AccessKitIncomingAction(targetID: ids.textFieldID, action: .focus)
        #expect(await LiveA11yTestHelpers.dispatchInBackground(focus, on: driver))
        try await LiveTestHelpers.waitUntil {
          mock.presentCount > beforeFocus && mock.textInputStartCount >= 1
        }

        let beforeSet = mock.presentCount
        let setValue = AccessKitIncomingAction(
          targetID: ids.textFieldID,
          action: .setValue,
          stringValue: "Screen reader input"
        )
        #expect(await LiveA11yTestHelpers.dispatchInBackground(setValue, on: driver))
        try await LiveTestHelpers.waitUntil { mock.presentCount > beforeSet }

        let model = try #require(modelBox.withLock { $0 })
        #expect(await { @AppActor in model.note }() == "Screen reader input")
        try await LiveA11yTestHelpers.expectTreeNodeValue(
          socketPath: path,
          key: "note-field",
          expected: "Screen reader input"
        )
        controller.requestStop()
      },
      makeRoot: {
        let model = LiveSessionModel()
        modelBox.withLock { $0 = model }
        return LiveSessionView(model: model)
      }
    )

    #expect(stats.framesPresented >= 3)
    #expect(stats.a11yActionsDispatched == 2)
    #expect(stats.a11yUpdatesSubmitted >= 3)
    #expect(!driver.hasActionCallback)
    #expect(!POSIXFileIO.fileExists(at: sockPath))

    driver.close()
    let ignored = AccessKitIncomingAction(
      targetID: ids.textFieldID,
      action: .setValue,
      stringValue: "Should be ignored"
    )
    #expect(!driver.dispatchIncomingAction(ignored))
    let model = try #require(modelBox.withLock { $0 })
    #expect(await { @AppActor in model.note }() == "Screen reader input")
  }

  @Test("Disabled accessibility skips bridge and redraw-only frames skip duplicate a11y updates")
  func disabledAccessibilityAndNonCommitRedrawBehavior() async throws {
    let defaultStats = LiveWindowStats(
      framesPresented: 1,
      idleWaits: 0,
      eventsDispatched: 0,
      usedHardwareSurface: false,
      videoDriver: "mock"
    )
    #expect(defaultStats.a11yUpdatesSubmitted == 0)
    #expect(defaultStats.a11yActionsDispatched == 0)

    let disabledDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { disabledDriver.close() }
    let disabledStats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "A11y Disabled",
        width: 240,
        height: 160,
        preferNativeWebGPU: false,
        visible: false,
        maxFrames: 1,
        enableAccessibility: false
      ),
      windowFactory: { MockLiveWindowHost(config: $0) },
      accessKitDriver: disabledDriver,
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    #expect(disabledStats.framesPresented == 1)
    #expect(disabledStats.a11yUpdatesSubmitted == 0)
    #expect(disabledStats.a11yActionsDispatched == 0)
    #expect(!disabledDriver.hasActionCallback)
    #expect(!disabledDriver.isClosed)

    let redrawDriver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { redrawDriver.close() }
    let redrawHost = Mutex<MockLiveWindowHost?>(nil)
    let redrawStats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "A11y Noop Redraw",
        width: 240,
        height: 160,
        preferNativeWebGPU: false,
        visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg)
        redrawHost.withLock { $0 = mock }
        return mock
      },
      accessKitDriver: redrawDriver,
      onReady: { controller, _ in
        let mock = try #require(redrawHost.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let baseline = mock.presentCount
        mock.requestRedraw()
        try await LiveTestHelpers.waitUntil { mock.presentCount > baseline }
        controller.requestStop()
      },
      makeRoot: { LiveSessionView(model: LiveSessionModel()) }
    )
    #expect(redrawStats.framesPresented >= 2)
    #expect(redrawStats.a11yUpdatesSubmitted == 1)
    #expect(redrawStats.a11yActionsDispatched == 0)
    #expect(!redrawDriver.hasActionCallback)
  }

  @Test("Burst incoming actions drain in order and window close clears callbacks before close")
  func burstActionsAndCloseRequestedTeardownOrder() async throws {
    let ids = try await LiveA11yTestHelpers.resolveLiveSessionNodeIDs()
    let driver = LiveA11yTestHelpers.makeHeadlessDriver()
    defer { driver.close() }
    let modelBox = Mutex<LiveSessionModel?>(nil)
    let hostBox = Mutex<MockLiveWindowHost?>(nil)
    let clearedBeforeWindow = Mutex(false)

    let stats = try await LiveWindowSession.run(
      config: LiveWindowConfig(
        title: "A11y Burst",
        width: 300,
        height: 200,
        preferNativeWebGPU: false,
        visible: false
      ),
      windowFactory: { cfg in
        let mock = MockLiveWindowHost(config: cfg) {
          clearedBeforeWindow.withLock { $0 = !driver.hasActionCallback && !driver.isClosed }
        }
        hostBox.withLock { $0 = mock }
        return mock
      },
      accessKitDriver: driver,
      onReady: { _, _ in
        let mock = try #require(hostBox.withLock { $0 })
        try await LiveTestHelpers.waitUntil { mock.idleWaitCallCount >= 1 }
        let beforeBurst = mock.presentCount
        await Task.detached {
          for _ in 0..<3 {
            _ = driver.dispatchIncomingAction(
              AccessKitIncomingAction(targetID: ids.buttonID, action: .press)
            )
          }
        }.value

        let model = try #require(modelBox.withLock { $0 })
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
          if await { @AppActor in model.count }() == 3 { break }
          try await Task.sleep(for: .milliseconds(5))
        }
        let waitsAfterBurst = mock.idleWaitCallCount
        try await LiveTestHelpers.waitUntil {
          mock.presentCount > beforeBurst && mock.idleWaitCallCount > waitsAfterBurst
        }
        #expect(await { @AppActor in model.count }() == 3)
        mock.enqueueSynthetic(.closeRequested)
      },
      makeRoot: {
        let model = LiveSessionModel()
        modelBox.withLock { $0 = model }
        return LiveSessionView(model: model)
      }
    )

    #expect(stats.a11yActionsDispatched == 3)
    #expect(stats.a11yUpdatesSubmitted >= 2)
    #expect(clearedBeforeWindow.withLock { $0 })
    #expect(!driver.hasActionCallback)
    #expect(!driver.isClosed)
  }
}
