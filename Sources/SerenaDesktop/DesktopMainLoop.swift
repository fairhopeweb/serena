internal import SerenaHostSPI
internal import SerenaUI

#if (os(Linux) || os(Windows)) && canImport(Dispatch)
  internal import SerenaMainLoop

  extension MainLoopOwner: DesktopMainLoopOwner {}
#endif

internal struct RegisteredDisplaySource {
  let host: any DesktopDisplaySourceHost
  let descriptor: DisplaySourceDescriptor
}

extension DesktopAppLauncher {
  internal static func makeNativeMainLoopIfNeeded(
    nativeSession: Bool
  ) throws -> (any DesktopMainLoopOwner)? {
    guard nativeSession else { return nil }
    #if os(Linux) || os(Windows)
      #if canImport(Dispatch)
        do throws(MainLoopError) {
          return try MainLoopOwner()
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
    "[\(name)] Default run-loop mode became unavailable on the initial thread. "
      + "Ensure the initial thread owns RunLoop.main without conflicting event loops."
  }
}

extension DesktopLifecycle {
  var hasPendingRetirements: Bool {
    guard !mainLoopUnavailable else { return false }
    return mainLoop?.hasPendingRetirements == true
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
    guard let mainLoop, !mainLoopUnavailable,
      let sourceHost = host as? any DesktopDisplaySourceHost
    else {
      return
    }
    let key = ObjectIdentifier(sourceHost)
    guard registeredDisplaySources[key] == nil else { return }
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
  }

  @discardableResult
  func releaseDisplaySourceIfRegistered(for host: any LiveWindowHost) -> Bool {
    guard let mainLoop, let sourceHost = host as? any DesktopDisplaySourceHost else {
      return false
    }
    return releaseDisplaySourceIfRegistered(sourceHost: sourceHost, mainLoop: mainLoop)
  }

  @discardableResult
  private func releaseDisplaySourceIfRegistered(
    sourceHost: any DesktopDisplaySourceHost,
    mainLoop: any DesktopMainLoopOwner
  ) -> Bool {
    let key = ObjectIdentifier(sourceHost)
    sourceHost.attachDesktopExternalWakeSink(nil)
    if let registered = registeredDisplaySources.removeValue(forKey: key), !mainLoopUnavailable {
      mainLoop.releaseDisplaySource(registered.descriptor)
    }
    if !mainLoopUnavailable && mainLoop.hasPendingRetirements {
      retirementInitiatedThisTurn = true
      return true
    }
    return false
  }

  func closeHostSafely(_ host: any LiveWindowHost) {
    if mainLoopUnavailable {
      if let sourceHost = host as? any DesktopDisplaySourceHost {
        sourceHost.attachDesktopExternalWakeSink(nil)
        registeredDisplaySources.removeValue(forKey: ObjectIdentifier(sourceHost))
      }
      host.close()
      return
    }
    let awaitingRetirement = releaseDisplaySourceIfRegistered(for: host)
    if awaitingRetirement || hasPendingHostClosures {
      deferredCloseHosts.append(host)
    } else {
      host.close()
    }
  }

  func closeDeferredHostsIfReady() {
    guard !hasPendingRetirements || mainLoopUnavailable else { return }
    if !deferredLeaseReleaseHosts.isEmpty {
      var leases: [any DesktopDisplaySourceHost] = []
      swap(&leases, &deferredLeaseReleaseHosts)
      for host in leases {
        host.endDesktopExternalEventWait()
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
    if mainLoop != nil {
      NativeEventLoopIntegration.shared.setActivationWake(nil)
    }
    guard
      !registeredDisplaySources.isEmpty || !deferredCloseHosts.isEmpty
        || !deferredLeaseReleaseHosts.isEmpty
    else {
      return
    }
    let remaining = releaseAllDisplaySourcesAndShutdownMainLoop()
    closeDeferredHostsIfReady()
    for entry in remaining {
      if let liveHost = entry.host as? any LiveWindowHost, liveHost.windowState.isOpen {
        liveHost.close()
      }
    }
  }

  @discardableResult
  private func releaseAllDisplaySourcesAndShutdownMainLoop() -> [RegisteredDisplaySource] {
    let remaining = Array(registeredDisplaySources.values)
    registeredDisplaySources.removeAll()
    for entry in remaining {
      entry.host.attachDesktopExternalWakeSink(nil)
      mainLoop?.releaseDisplaySource(entry.descriptor)
    }
    mainLoop?.shutdown()
    return remaining
  }

  func serviceDueProviders() -> Int32? {
    guard mainLoop != nil, !mainLoopUnavailable else { return nil }
    #if os(Linux)
      let capped = NativeEventLoopIntegration.shared.pump(timeoutMilliseconds: -1)
      return capped >= 0 ? capped : nil
    #else
      return nil
    #endif
  }

  func handleMainLoopModeUnavailable() {
    guard !mainLoopUnavailable else { return }
    mainLoopUnavailable = true
    let error = DesktopAppError.invalidConfiguration(
      DesktopMainLoopPlatform.modeUnavailableMessage)
    if failure == nil {
      failure = error
    }
    commands.closeAdmissionAndAbortPendingSDKCalls()
    releaseAllDisplaySourcesAndShutdownMainLoop()
    commands.wake.setPrimary(gate)
    controller.requestStop()
    if session == nil && outcome == nil {
      outcome = .failure(failure ?? error)
    }
  }

  func waitOnMainLoop(
    timeoutMilliseconds: Int32,
    shouldRecordIdleWait: Bool,
    expectedPrimary: DesktopPrimaryIdentity?,
    turnEpoch: UInt64?
  ) {
    guard let mainLoop, !mainLoopUnavailable else { return }
    if let expectedPrimary {
      guard let target = pumpTarget, target.identity == expectedPrimary,
        target.host.windowState.isOpen
      else {
        return
      }
    }
    guard let leasedHosts = acquireExternalEventWaitLeases(mainLoop: mainLoop) else { return }

    mainLoop.rearmDisplaySources()
    let wakeArrived = turnEpoch.map { mainLoop.shouldSkipSleep(since: $0) } ?? false
    if hasPreSleepWorkOrChange(expectedPrimary: expectedPrimary) || wakeArrived {
      releaseExternalEventWaitLeases(leasedHosts, mainLoop: mainLoop)
      return
    }
    if shouldRecordIdleWait {
      session?.statsStore.incrementIdleWaits()
    }
    let result = mainLoop.waitOnce(timeoutMilliseconds: timeoutMilliseconds)
    releaseExternalEventWaitLeases(leasedHosts, mainLoop: mainLoop)
    if case .modeUnavailable = result {
      handleMainLoopModeUnavailable()
    }
  }

  private func acquireExternalEventWaitLeases(
    mainLoop: any DesktopMainLoopOwner
  ) -> [any DesktopDisplaySourceHost]? {
    guard !registeredDisplaySources.isEmpty else { return [] }
    let entries = Array(registeredDisplaySources.values)
    var acquired: [any DesktopDisplaySourceHost] = []
    acquired.reserveCapacity(entries.count)
    var encounteredClosed = false
    for entry in entries {
      guard entry.host.beginDesktopExternalEventWait() else {
        encounteredClosed = true
        releaseDisplaySourceIfRegistered(sourceHost: entry.host, mainLoop: mainLoop)
        continue
      }
      acquired.append(entry.host)
    }
    if encounteredClosed {
      releaseExternalEventWaitLeases(acquired, mainLoop: mainLoop)
      return nil
    }
    return acquired
  }

  private func releaseExternalEventWaitLeases(
    _ leasedHosts: [any DesktopDisplaySourceHost],
    mainLoop: any DesktopMainLoopOwner
  ) {
    for leasedHost in leasedHosts.reversed() {
      if let liveHost = leasedHost as? any LiveWindowHost, !liveHost.windowState.isOpen {
        if releaseDisplaySourceIfRegistered(sourceHost: leasedHost, mainLoop: mainLoop) {
          deferredLeaseReleaseHosts.append(leasedHost)
          continue
        }
      }
      leasedHost.endDesktopExternalEventWait()
    }
  }
}
