#if os(macOS) || os(Linux)
  import SerenaA11y
  import SerenaCore
  import SerenaLayout
  import Synchronization
  import Testing

  @Suite("AccessKitLiveDriver Native C-ABI Mock")
  struct AccessKitLiveDriverMockTests {
    @Test("Mock C dylib verifies native roles, bounds, queued_events_raise, actions, and teardown")
    func mockDylibEndToEndNativeDeliveryAndTeardown() throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "complete",
        includeQueuedRaise: true
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let received = Mutex<[AccessKitIncomingAction]>([])
      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      #expect(driver.isNativeDeliveryCapable == true)
      #expect(driver.symbols.isComplete == true)
      #expect(driver.loadedPath == artifacts.dylibPath)

      #if os(macOS)
        #expect(driver.attachNativeAdapter(windowHandle: 0) == false)
      #endif
      #expect(driver.attachNativeAdapter(windowHandle: 0x1000) == true)
      #expect(driver.isAttachedToNativeAdapter == true)

      var adapter = AccessKitAdapter(
        liveDriver: driver,
        onAction: { incoming in
          received.withLock { $0.append(incoming) }
        }
      )
      #expect(adapter.isNativeLibraryAvailable == true)

      let submitted = adapter.submit(Self.makeNativeTestTree())
      let update = try #require(submitted)
      #expect(update.nodes.count == 3)
      #expect(adapter.stats.nativeDeliveries == 1)
      #expect(adapter.stats.headlessDeliveries == 0)
      #expect(driver.nativeDeliveryCount == 1)

      let actions = received.withLock { $0 }
      #expect(
        actions == [
          AccessKitIncomingAction(targetID: 2, action: .press),
          AccessKitIncomingAction(
            targetID: 3,
            action: .setValue,
            stringValue: "hello-native",
            numericValue: 42.5
          ),
        ]
      )

      driver.close()
      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(log.contains("ADAPTER_NEW"))
      #expect(log.contains("UPDATE cap=3 focus=2"))
      #expect(
        log.contains("NODE id=1 role=133 x0=0.0 y0=0.0 x1=800.0 y1=600.0 label=Main")
      )
      #expect(
        log.contains("NODE id=2 role=18 x0=10.0 y0=20.0 x1=110.0 y1=56.0 label=Submit")
      )
      #expect(
        log.contains("NODE id=3 role=17 x0=10.0 y0=64.0 x1=230.0 y1=96.0 label=Query value=init")
      )
      #expect(log.contains("TREE root=1"))
      #if os(macOS)
        #expect(log.contains("RAISE_EVENTS"))
      #endif
      #expect(!log.contains("CONCURRENT_RACE"))

      let lines = log.split(separator: "\n").map(String.init)
      let freeIdx = try #require(lines.firstIndex(of: "ADAPTER_FREE"))
      if let unloadIdx = lines.firstIndex(of: "DYLIB_UNLOAD") {
        #expect(freeIdx < unloadIdx)
      }
    }

    @Test("Concurrent deliverUpdate racing close() stays serialized with zero UAF")
    func concurrentDeliverUpdateAndCloseSerialization() async throws {
      let artifacts = try MockDylibHarness.buildMockDylib(
        tag: "race",
        includeQueuedRaise: true
      )
      defer {
        MockDylibHarness.cleanup(
          paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
        )
      }

      let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
      #expect(driver.attachNativeAdapter(windowHandle: 0x2000) == true)
      var encoder = AccessKitAdapter()
      let submitted = encoder.submit(Self.makeNativeTestTree())
      let encoded = try #require(submitted)

      await withTaskGroup(of: Void.self) { group in
        for worker in 0..<8 {
          group.addTask {
            for step in 0..<12 {
              _ = driver.deliverUpdate(encoded)
              if worker == 3 && step == 4 {
                driver.close()
              }
            }
          }
        }
        group.addTask {
          driver.close()
        }
      }

      #expect(driver.isClosed == true)
      #expect(driver.deliverUpdate(encoded) == false)
      let log = MockDylibHarness.readTextFile(path: artifacts.logPath)
      #expect(!log.contains("CONCURRENT_RACE"))
      let lines = log.split(separator: "\n").map(String.init)
      #expect(lines.count(where: { $0 == "ADAPTER_FREE" }) == 1)
      if let freeIdx = lines.firstIndex(of: "ADAPTER_FREE"),
        let unloadIdx = lines.firstIndex(of: "DYLIB_UNLOAD")
      {
        #expect(freeIdx < unloadIdx)
      }
    }

    #if os(macOS)
      @Test("macOS rejects mock dylib missing accesskit_macos_queued_events_raise")
      func macOSRequiresQueuedEventsRaiseSymbol() throws {
        let artifacts = try MockDylibHarness.buildMockDylib(
          tag: "noraise",
          includeQueuedRaise: false
        )
        defer {
          MockDylibHarness.cleanup(
            paths: [artifacts.dylibPath, artifacts.logPath, artifacts.sourcePath]
          )
        }

        let driver = AccessKitLiveDriver(candidatePaths: [artifacts.dylibPath])
        #expect(driver.symbols.hasAllBuilderSymbols == true)
        #expect(driver.symbols.hasPlatformAdapterNew == true)
        #expect(driver.symbols.hasPlatformAdapterUpdateIfActive == true)
        #expect(driver.symbols.hasPlatformAdapterFree == true)
        #expect(driver.symbols.requiresPlatformQueuedEventsRaise == true)
        #expect(driver.symbols.hasPlatformQueuedEventsRaise == false)
        #expect(driver.symbols.isComplete == false)
        #expect(driver.isNativeDeliveryCapable == false)
        #expect(driver.attachNativeAdapter(windowHandle: 0x3000) == false)
      }
    #endif

    private static func makeNativeTestTree() -> SemanticTree {
      let prov = SourceProvenance(fileID: "App/Native.swift", line: 8, column: 2)
      let root = SemanticNode(
        id: 1,
        role: .window,
        label: "Main",
        bounds: LayoutRect(x: 0, y: 0, width: 800, height: 600),
        provenance: prov,
        children: [2, 3]
      )
      let button = SemanticNode(
        id: 2,
        role: .button,
        label: "Submit",
        bounds: LayoutRect(x: 10, y: 20, width: 100, height: 36),
        states: [.focusable],
        supportedActions: [.press, .focus],
        provenance: prov
      )
      let field = SemanticNode(
        id: 3,
        role: .textField,
        label: "Query",
        value: "init",
        bounds: LayoutRect(x: 10, y: 64, width: 220, height: 32),
        states: [.focusable],
        supportedActions: [.focus, .setValue],
        provenance: prov
      )
      return SemanticTree(rootID: 1, focusedID: 2, nodeList: [root, button, field])
    }
  }
#endif
