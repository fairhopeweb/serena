internal import SerenaHostSPI
internal import SerenaUI

#if (os(Linux) || os(Windows)) && canImport(Dispatch)
  internal import SerenaMainLoop

  extension MainLoopOwner: DesktopMainLoopOwner {}
#endif

internal struct RegisteredDisplaySource {
  let host: any DesktopDisplaySourceHost
  var descriptor: DisplaySourceDescriptor?

  /// An externally closed host stays leased until both its workers and source have retired.
  mutating func retire(using mainLoop: any DesktopMainLoopOwner) {
    guard let descriptor else { return }
    self.descriptor = nil
    host.attachDesktopExternalWakeSink(nil)
    mainLoop.releaseDisplaySource(descriptor)
  }
}

extension DesktopAppLauncher {
  internal static func makeNativeMainLoopIfNeeded(
    nativeSession: Bool, controller: DesktopAppController
  ) throws -> (any DesktopMainLoopOwner)? {
    guard nativeSession else { return nil }
    #if os(Linux) || os(Windows)
      #if canImport(Dispatch)
        do throws(MainLoopError) {
          return try MainLoopOwner(onTerminationSignal: { controller.requestStop() })
        } catch {
          throw DesktopAppError.invalidConfiguration(error.description)
        }
      #else
        throw DesktopAppError.invalidConfiguration(
          "[\(DesktopMainLoopPlatform.name)] Native main-loop backend requires Dispatch support."
        )
      #endif
    #else
      return nil
    #endif
  }
}

internal enum DesktopMainLoopPlatform {
  static var name: String {
    #if os(Linux)
      return "Linux"
    #elseif os(Windows)
      return "Windows"
    #elseif os(macOS)
      return "macOS"
    #else
      return "Unknown"
    #endif
  }

  static func displaySourceFailureMessage(driver: String, detail: String) -> String {
    "[\(name)/\(driver)] Display source extraction failed: \(detail). "
      + "Verify the active display server and SDL video driver configuration."
  }

  static var modeUnavailableMessage: String {
    "[\(name)] The main executor became unavailable during a live desktop session. "
      + "Keep the initial thread free of conflicting event loops."
  }
}

extension DesktopLifecycle {
  var hasPendingRetirements: Bool {
    mainLoop?.hasPendingRetirements == true
  }

  var hasPendingHostClosures: Bool {
    !deferredCloseHosts.isEmpty || !deferredLeaseReleaseHosts.isEmpty || hasPendingRetirements
  }

  var hasPendingRetirementTransition: Bool {
    retirementInitiatedThisTurn
      || ((!deferredCloseHosts.isEmpty || !deferredLeaseReleaseHosts.isEmpty)
        && !hasPendingRetirements)
  }

  func allocateHostGeneration() -> UInt64 {
    nextHostGeneration &+= 1
    return nextHostGeneration
  }

  func installMainLoopIntegrationIfNeeded() {
    guard let mainLoop else { return }
    let sink = mainLoop.wakeSink
    commands.wake.setPrimary(MainLoopReasonWakeHandle(sink: sink, reason: .command))
    NativeEventLoopIntegration.shared.setActivationWake {
      sink.signal(.provider)
    }
  }

  func attachControllerToSessionWake(onStop: (@Sendable () -> Void)? = nil) {
    if let mainLoop {
      let sink = mainLoop.wakeSink
      controller.attach(wakeHandle: commands.wake) {
        onStop?()
        sink.signal(.stop)
      }
    } else {
      controller.attach(wakeHandle: commands.wake, onStop: onStop)
    }
  }

  func openAndRegisterHost(for descriptor: WindowSceneDescriptor) throws -> any LiveWindowHost {
    let host = try DesktopWindowLoop.openHostForDescriptor(
      descriptor, options: options, windowFactory: windowFactory)
    do {
      try registerHostIfNeeded(host)
      return host
    } catch {
      closeHostSafely(host)
      throw error
    }
  }

  func registerInitialHosts(_ hosts: [Entry]) throws {
    for entry in hosts {
      try registerHostIfNeeded(entry.host)
    }
  }

  func registerHostIfNeeded(_ host: any LiveWindowHost) throws {
    if nativeSession { try DesktopMainLoopPlatform.validateDriver(of: host) }
    guard let mainLoop, let sourceHost = host as? any DesktopDisplaySourceHost else {
      return
    }
    let key = ObjectIdentifier(sourceHost)
    guard registeredDisplaySources[key] == nil else { return }
    // Hold a single continuous lease. A close may race descriptor extraction, command
    // processing, callbacks, waits, or cancellation acknowledgement.
    guard sourceHost.beginDesktopDisplayLease() else {
      throw DesktopAppError.invalidConfiguration(
        DesktopMainLoopPlatform.displaySourceFailureMessage(
          driver: sourceHost.videoDriverName, detail: "Window closed before registration"))
    }
    defer {
      if registeredDisplaySources[key] == nil {
        sourceHost.endDesktopDisplayLease()
      }
    }
    let descriptor: DisplaySourceDescriptor
    do {
      descriptor = try sourceHost.desktopDisplaySourceDescriptor()
    } catch {
      throw DesktopAppError.invalidConfiguration(
        DesktopMainLoopPlatform.displaySourceFailureMessage(
          driver: sourceHost.videoDriverName, detail: "\(error)"))
    }
    do throws(MainLoopError) {
      try mainLoop.registerDisplaySource(descriptor)
    } catch {
      throw DesktopAppError.invalidConfiguration(error.description)
    }
    sourceHost.attachDesktopExternalWakeSink(mainLoop.wakeSink)
    registeredDisplaySources[key] = RegisteredDisplaySource(
      host: sourceHost, descriptor: descriptor)
    guard sourceHost.windowState.isOpen else {
      throw DesktopAppError.invalidConfiguration(
        DesktopMainLoopPlatform.displaySourceFailureMessage(
          driver: sourceHost.videoDriverName, detail: "Window closed during registration"))
    }
  }

  func closeHostSafely(_ host: any LiveWindowHost) {
    if let mainLoop, let source = host as? any DesktopDisplaySourceHost,
      var registered = registeredDisplaySources.removeValue(forKey: ObjectIdentifier(source))
    {
      registered.retire(using: mainLoop)
      if mainLoop.hasPendingRetirements {
        retirementInitiatedThisTurn = true
        deferredLeaseReleaseHosts.append(source)
      } else {
        source.endDesktopDisplayLease()
      }
    }
    if hasPendingHostClosures {
      deferredCloseHosts.append(host)
    } else {
      host.close()
    }
  }

  func closeDeferredHostsIfReady() {
    if let mainLoop {
      // External close invalidates the host wake. Retire its source here even if a worker
      // is still draining. Only closeHostSafely releases the registration lease.
      for (key, entry) in registeredDisplaySources
      where entry.descriptor != nil && !entry.host.windowState.isOpen {
        registeredDisplaySources[key]?.retire(using: mainLoop)
        retirementInitiatedThisTurn = true
      }
    }
    guard !hasPendingRetirements else { return }
    if !deferredLeaseReleaseHosts.isEmpty {
      var leases: [any DesktopDisplaySourceHost] = []
      swap(&leases, &deferredLeaseReleaseHosts)
      for host in leases {
        host.endDesktopDisplayLease()
      }
    }
    if !deferredCloseHosts.isEmpty {
      var hosts: [any LiveWindowHost] = []
      swap(&hosts, &deferredCloseHosts)
      for host in hosts {
        host.close()
      }
    }
  }

  func cleanupMainLoopOnExit() {
    guard let mainLoop else { return }
    NativeEventLoopIntegration.shared.setActivationWake(nil)
    guard !registeredDisplaySources.isEmpty || hasPendingHostClosures else { return }
    for entry in registeredDisplaySources.values {
      closeHostSafely(entry.host)
    }
    mainLoop.shutdown()
    guard !hasPendingRetirements else {
      fatalError("Display source cancellation did not finish before desktop shutdown")
    }
    closeDeferredHostsIfReady()
  }

  func serviceDueProviders() -> Int32? {
    guard mainLoop != nil else { return nil }
    #if os(Linux)
      let capped = NativeEventLoopIntegration.shared.pump(timeoutMilliseconds: -1)
      return capped >= 0 ? capped : nil
    #else
      return nil
    #endif
  }

  func handleMainLoopModeUnavailable() -> Never {
    fatalError(DesktopMainLoopPlatform.modeUnavailableMessage)
  }

  func waitOnMainLoop(
    timeoutMilliseconds: Int32,
    shouldRecordIdleWait: Bool,
    expectedPrimary: DesktopPrimaryIdentity?,
    turnEpoch: UInt64?
  ) {
    guard let mainLoop else { return }
    if let expectedPrimary {
      guard pumpTarget?.identity == expectedPrimary else { return }
    }

    mainLoop.rearmDisplaySources()
    if hasPreSleepWorkOrChange(expectedPrimary: expectedPrimary) { return }
    if let turnEpoch, mainLoop.shouldSkipSleep(since: turnEpoch) { return }
    if shouldRecordIdleWait {
      session?.statsStore.incrementIdleWaits()
    }
    let result = mainLoop.waitOnce(timeoutMilliseconds: timeoutMilliseconds)
    if case .modeUnavailable = result {
      handleMainLoopModeUnavailable()
    }
  }
}
