import SerenaHostSPI
import SerenaMainLoop
import Testing

@Suite("MainLoopDisplaySourceRegistry")
struct MainLoopDisplaySourceRegistryTests {
  private func makeFixture(
    deliversOnMainLoop: Bool = false,
    synchronousCancel: Bool = false
  ) -> (
    coordinator: MainLoopWakeCoordinator,
    factory: MockDisplayReadSourceFactory,
    registry: MainLoopDisplaySourceRegistry
  ) {
    let coordinator = MainLoopWakeCoordinator { block in
      block()
    }
    let factory = MockDisplayReadSourceFactory(
      deliversOnMainLoop: deliversOnMainLoop,
      synchronousCancel: synchronousCancel
    )
    let registry = MainLoopDisplaySourceRegistry(
      wakeCoordinator: coordinator,
      sourceFactory: factory
    )
    return (coordinator, factory, registry)
  }

  @Test("Peer windows on the same display share one refcounted read source")
  func refcountsPeerWindowsOnSameDisplay() throws {
    let (coordinator, factory, registry) = makeFixture()
    let descriptor = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(7, displayIdentity: 0x1001)
    )

    try registry.register(descriptor)
    try registry.register(descriptor)

    #expect(factory.createdSources.count == 1)
    #expect(registry.activeSourceCount == 1)
    #expect(!registry.hasPendingRetirements)
    #expect(factory.createdSources[0].suspendCount == 0)

    registry.release(descriptor)
    #expect(registry.activeSourceCount == 1)
    #expect(!registry.hasPendingRetirements)
    #expect(!factory.createdSources[0].isCancelled)

    registry.release(descriptor)
    #expect(registry.activeSourceCount == 0)
    #expect(registry.hasPendingRetirements)
    #expect(registry.pendingRetirementCount == 1)
    #expect(factory.createdSources[0].isCancelled)
    #expect(factory.createdSources[0].suspendCount == 0)

    #expect(factory.createdSources[0].deliverPendingCancel())
    #expect(!registry.hasPendingRetirements)
    #expect(registry.pendingRetirementCount == 0)
    #expect(coordinator.consumeReasons() == [.retirement])
  }

  @Test("Level-triggered event suspends source until rearmBeforeSleep")
  func levelTriggeredSuspensionAndRearm() throws {
    let (coordinator, factory, registry) = makeFixture()
    let descriptor = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(9, displayIdentity: 0x2001)
    )

    try registry.register(descriptor)
    let source = factory.createdSources[0]
    #expect(source.suspendCount == 0)

    source.fireEvent()
    #expect(source.suspendCount == 1)
    #expect(source.suspendCallCount == 1)
    #expect(coordinator.consumeReasons() == [.display])

    // Duplicate event while already suspended must not unbalance suspendCount or re-signal.
    source.fireEvent()
    #expect(source.suspendCount == 1)
    #expect(source.suspendCallCount == 1)
    #expect(coordinator.consumeReasons().isEmpty)

    registry.rearmBeforeSleep()
    #expect(source.suspendCount == 0)
    #expect(source.resumeCallCount == 2)

    registry.rearmBeforeSleep()
    #expect(source.suspendCount == 0)
    #expect(source.resumeCallCount == 2)

    source.fireEvent()
    #expect(source.suspendCount == 1)
    #expect(coordinator.consumeReasons() == [.display])
  }

  @Test("Retiring a suspended source calls cancel before balanced resume")
  func balancedResumeOnCancelWhenRetiringSuspendedSource() throws {
    let (coordinator, factory, registry) = makeFixture()
    let descriptor = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(12, displayIdentity: 0x3001)
    )

    try registry.register(descriptor)
    let source = factory.createdSources[0]

    source.fireEvent()
    #expect(source.suspendCount == 1)
    _ = coordinator.consumeReasons()

    registry.release(descriptor)

    #expect(source.operationLog == ["resume", "suspend", "cancel", "resume"])
    #expect(source.suspendCount == 0)
    #expect(source.isCancelled)
    #expect(registry.hasPendingRetirements)

    #expect(source.deliverPendingCancel())
    #expect(!registry.hasPendingRetirements)
    #expect(coordinator.consumeReasons() == [.retirement])
  }

  @Test("Stale event callbacks after retirement token invalidation are ignored")
  func staleCallbackDroppedAfterRetirement() throws {
    let (coordinator, factory, registry) = makeFixture()
    let descriptor = DisplaySourceDescriptor(
      backend: "wayland",
      source: .posixReadDescriptor(15, displayIdentity: 0x4001)
    )

    try registry.register(descriptor)
    let source = factory.createdSources[0]

    registry.release(descriptor)
    #expect(registry.hasPendingRetirements)

    source.fireEvent()
    #expect(source.suspendCallCount == 0)
    #expect(source.suspendCount == 0)
    #expect(coordinator.peekReasons().isEmpty)

    #expect(source.deliverPendingCancel())
    #expect(!registry.hasPendingRetirements)
    #expect(coordinator.consumeReasons() == [.retirement])
  }

  @Test("Descriptor reuse isolates new generation both after and during pending retirement")
  func descriptorReuseAfterAndDuringPendingRetirement() throws {
    let (coordinator, factory, registry) = makeFixture()
    let first = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(20, displayIdentity: 0x5001)
    )
    let second = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(20, displayIdentity: 0x5002)
    )

    try registry.register(first)
    let firstSource = factory.createdSources[0]
    registry.release(first)
    #expect(registry.pendingRetirementCount == 1)

    // Register a new generation on the same fd while the earlier retirement is still pending.
    try registry.register(second)
    #expect(factory.createdSources.count == 2)
    let secondSource = factory.createdSources[1]
    #expect(registry.activeSourceCount == 1)
    #expect(registry.pendingRetirementCount == 1)

    // Late event from the retired generation cannot affect the active generation.
    firstSource.fireEvent()
    #expect(coordinator.peekReasons().isEmpty)
    #expect(secondSource.suspendCount == 0)

    // Completing the first retirement clears pending count without disturbing the new source.
    #expect(firstSource.deliverPendingCancel())
    #expect(!registry.hasPendingRetirements)
    #expect(registry.activeSourceCount == 1)
    #expect(coordinator.consumeReasons() == [.retirement])

    secondSource.fireEvent()
    #expect(secondSource.suspendCount == 1)
    #expect(coordinator.consumeReasons() == [.display])
  }

  @Test("Invalid descriptors, fd collisions, identity mismatches, and factory failures throw")
  func registrationErrors() throws {
    let (_, factory, registry) = makeFixture()

    let invalidFD = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(-1, displayIdentity: 0x6001)
    )
    #expect(throws: MainLoopError.self) {
      try registry.register(invalidFD)
    }
    #expect(registry.activeSourceCount == 0)

    let first = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(30, displayIdentity: 0x6001)
    )
    try registry.register(first)

    let collidingFD = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(30, displayIdentity: 0x6002)
    )
    do throws(MainLoopError) {
      try registry.register(collidingFD)
      Issue.record("Expected sourceRegistrationFailed for colliding fd")
    } catch {
      if case .sourceRegistrationFailed = error {
        // Expected.
      } else {
        Issue.record("Expected sourceRegistrationFailed, got \(error)")
      }
    }

    let mismatchedFD = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(31, displayIdentity: 0x6001)
    )
    #expect(throws: MainLoopError.self) {
      try registry.register(mismatchedFD)
    }

    // Releasing with a mismatched fd for an active display identity is a safe no-op.
    registry.release(mismatchedFD)
    #expect(registry.activeSourceCount == 1)
    #expect(!registry.hasPendingRetirements)

    factory.failureError = .sourceRegistrationFailed(
      platform: "Linux",
      driver: "x11",
      detail: "injected failure"
    )
    let newDisplay = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(32, displayIdentity: 0x6003)
    )
    #expect(throws: MainLoopError.self) {
      try registry.register(newDisplay)
    }
    #expect(registry.activeSourceCount == 1)
  }

  #if !os(Linux)
    @Test("POSIX descriptor registration with nil sourceFactory throws unsupportedBackend")
    func nilSourceFactoryThrowsUnsupportedBackend() {
      let coordinator = MainLoopWakeCoordinator { block in block() }
      let registry = MainLoopDisplaySourceRegistry(wakeCoordinator: coordinator, sourceFactory: nil)
      let descriptor = DisplaySourceDescriptor(
        backend: "x11",
        source: .posixReadDescriptor(7, displayIdentity: 0x6100)
      )
      do throws(MainLoopError) {
        try registry.register(descriptor)
        Issue.record("Expected unsupportedBackend when sourceFactory is nil")
      } catch {
        if case .unsupportedBackend = error {
          // Expected.
        } else {
          Issue.record("Expected unsupportedBackend, got \(error)")
        }
      }
    }
  #endif

  @Test("Win32 message queue and dummy descriptors track without creating POSIX read sources")
  func passiveDescriptorsCreateNoPOSIXSources() throws {
    let (_, factory, registry) = makeFixture()
    let win32 = DisplaySourceDescriptor(backend: "windows", source: .win32MessageQueue)
    let dummy = DisplaySourceDescriptor(backend: "dummy", source: .none)

    try registry.register(win32)
    try registry.register(win32)
    try registry.register(dummy)

    #expect(factory.createdSources.isEmpty)
    #expect(registry.activeSourceCount == 0)
    #expect(registry.passiveRegistrationCount == 3)
    #expect(!registry.hasPendingRetirements)

    registry.release(win32)
    #expect(registry.passiveRegistrationCount == 2)
    registry.release(win32)
    registry.release(dummy)
    #expect(registry.passiveRegistrationCount == 0)

    registry.release(dummy)
    #expect(registry.passiveRegistrationCount == 0)
  }

  @Test("retireAll cancels active and suspended sources and clears passive leases idempotently")
  func retireAllCleansUpEverything() throws {
    let (coordinator, factory, registry) = makeFixture()
    let d1 = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(40, displayIdentity: 0x7001)
    )
    let d2 = DisplaySourceDescriptor(
      backend: "x11",
      source: .posixReadDescriptor(41, displayIdentity: 0x7002)
    )
    let passive = DisplaySourceDescriptor(backend: "dummy", source: .none)

    try registry.register(d1)
    try registry.register(d2)
    try registry.register(passive)

    factory.createdSources[1].fireEvent()
    _ = coordinator.consumeReasons()

    registry.retireAll()
    #expect(registry.activeSourceCount == 0)
    #expect(registry.passiveRegistrationCount == 0)
    #expect(registry.pendingRetirementCount == 2)

    for source in factory.createdSources {
      #expect(source.isCancelled)
      #expect(source.suspendCount == 0)
      #expect(source.deliverPendingCancel())
    }

    #expect(!registry.hasPendingRetirements)
    #expect(coordinator.consumeReasons() == [.retirement])

    registry.retireAll()
    #expect(!registry.hasPendingRetirements)
  }
}
