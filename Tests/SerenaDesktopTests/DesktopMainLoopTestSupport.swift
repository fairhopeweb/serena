import SerenaCore
import SerenaHost
import SerenaHostSPI
import SerenaLayout
import Synchronization

@testable import SerenaDesktop

internal final class FakeMainLoopWakeSink: MainLoopWakeSink, Sendable {
  private struct State: Sendable {
    var epoch: UInt64 = 0
    var reasons: MainLoopWakeReason = []
  }

  private let state = Mutex(State())
  private let gate = OSConditionLock()

  func signal(_ reason: MainLoopWakeReason) {
    gate.withLock {
      state.withLock { current in
        current.epoch &+= 1
        current.reasons.formUnion(reason)
      }
      gate.signal()
    }
  }

  func captureEpochAndConsumeReasons() -> (epoch: UInt64, reasons: MainLoopWakeReason) {
    state.withLock { current in
      let captured = (current.epoch, current.reasons)
      current.reasons = []
      return captured
    }
  }

  func shouldSkipSleep(since epoch: UInt64) -> Bool {
    state.withLock { $0.epoch != epoch || !$0.reasons.isEmpty }
  }

  func wait(timeoutMilliseconds: Int32) -> MainLoopWaitResult {
    gate.withLock {
      let alreadySignaled = state.withLock { !$0.reasons.isEmpty }
      if !alreadySignaled {
        gate.wait(timeoutMilliseconds: timeoutMilliseconds) {
          state.withLock { $0.reasons.isEmpty }
        }
      }
      let reasons = state.withLock { current -> MainLoopWakeReason in
        let existing = current.reasons
        current.reasons = []
        return existing
      }
      return reasons.isEmpty ? .timedOut : .signaled(reasons)
    }
  }
}

internal final class FakeDesktopMainLoopOwner: DesktopMainLoopOwner, Sendable {
  private let sink = FakeMainLoopWakeSink()
  var wakeSink: any MainLoopWakeSink { sink }

  let serviceCount = Mutex(0)
  let waitCount = Mutex(0)
  let rearmCount = Mutex(0)
  let registeredDescriptors = Mutex<[DisplaySourceDescriptor]>([])
  let releasedDescriptors = Mutex<[DisplaySourceDescriptor]>([])
  let pendingRetirements = Mutex(0)
  let shutdownCount = Mutex(0)
  let failRegisterAtIndex = Mutex<Int?>(nil)
  let forceModeUnavailableOnService = Mutex(false)
  let injectWakeOnRearm = Mutex(false)
  let onWaitOnce = Mutex<(@Sendable () -> Void)?>(nil)
  let onReleaseDescriptor = Mutex<(@Sendable (DisplaySourceDescriptor) -> Void)?>(nil)
  let onShutdown = Mutex<(@Sendable () -> Void)?>(nil)

  var hasPendingRetirements: Bool {
    pendingRetirements.withLock { $0 > 0 }
  }

  func captureEpochAndConsumeReasons() -> (epoch: UInt64, reasons: MainLoopWakeReason) {
    sink.captureEpochAndConsumeReasons()
  }

  func shouldSkipSleep(since epoch: UInt64) -> Bool {
    sink.shouldSkipSleep(since: epoch)
  }

  func serviceReadyMainJobs() -> MainLoopWaitResult {
    serviceCount.withLock { $0 += 1 }
    if forceModeUnavailableOnService.withLock({ $0 }) {
      return .modeUnavailable
    }
    return .mainQueueServiced
  }

  func rearmDisplaySources() {
    rearmCount.withLock { $0 += 1 }
    if injectWakeOnRearm.withLock({ current in
      guard current else { return false }
      current = false
      return true
    }) {
      sink.signal(.display)
    }
  }

  func waitOnce(timeoutMilliseconds: Int32) -> MainLoopWaitResult {
    waitCount.withLock { $0 += 1 }
    let callback = onWaitOnce.withLock { $0 }
    callback?()
    if forceModeUnavailableOnService.withLock({ $0 }) {
      return .modeUnavailable
    }
    return sink.wait(timeoutMilliseconds: timeoutMilliseconds)
  }

  func registerDisplaySource(_ descriptor: DisplaySourceDescriptor) throws(MainLoopError) {
    let index = registeredDescriptors.withLock { $0.count }
    if failRegisterAtIndex.withLock({ $0 }) == index {
      throw MainLoopError.sourceRegistrationFailed(
        platform: "TestOS", driver: descriptor.backend, detail: "forced failure at \(index)")
    }
    registeredDescriptors.withLock { $0.append(descriptor) }
  }

  func releaseDisplaySource(_ descriptor: DisplaySourceDescriptor) {
    releasedDescriptors.withLock { $0.append(descriptor) }
    if case .posixReadDescriptor = descriptor.source {
      pendingRetirements.withLock { $0 += 1 }
    }
    let callback = onReleaseDescriptor.withLock { $0 }
    callback?(descriptor)
  }

  func acknowledgeAllRetirements() {
    pendingRetirements.withLock { $0 = 0 }
    sink.signal(.retirement)
  }

  func shutdown() {
    shutdownCount.withLock { $0 += 1 }
    pendingRetirements.withLock { $0 = 0 }
    let callback = onShutdown.withLock { $0 }
    callback?()
  }
}

internal final class FakeDisplaySourceHost: LiveWindowHost, DesktopDisplaySourceHost, Sendable {
  private struct State: Sendable {
    var windowState: WindowState
    var queue: [HostEvent] = []
    var externalWakeSink: (any MainLoopWakeSink)?
    var activeExternalWaitCount = 0
    var closeRequested = false
    var closeCount = 0
    var teardownCount = 0
    var presentCount = 0
    var drainBatchCalls = 0
  }

  let videoDriverName: String
  private let descriptor: DisplaySourceDescriptor
  private let failDescriptor: Bool
  private let maxDrainBatchOverride: Int?
  private let state: Mutex<State>
  private let memoryClipboard = MemoryClipboard()
  private let onClose: (@Sendable () -> Void)?
  let onDescriptor = Mutex<(@Sendable () -> Void)?>(nil)
  let onDrainBatch = Mutex<(@Sendable () -> Void)?>(nil)

  init(
    config: WindowConfig,
    descriptor: DisplaySourceDescriptor,
    failDescriptor: Bool = false,
    maxDrainBatchOverride: Int? = nil,
    onClose: (@Sendable () -> Void)? = nil
  ) {
    self.videoDriverName = descriptor.backend
    self.descriptor = descriptor
    self.failDescriptor = failDescriptor
    self.maxDrainBatchOverride = maxDrainBatchOverride
    self.state = Mutex(State(windowState: WindowState(config: config)))
    self.onClose = onClose
  }

  var windowState: WindowState { state.withLock { $0.windowState } }
  var clipboard: any ClipboardStore { memoryClipboard }
  var wakeHandle: any WindowWakeHandle {
    DesktopChannelWakeHandle { [self] in
      let sink = state.withLock { $0.externalWakeSink }
      sink?.signal(.synthetic)
    }
  }

  var closeCount: Int { state.withLock { $0.closeCount } }
  var teardownCount: Int { state.withLock { $0.teardownCount } }
  var hasExternalWakeSink: Bool { state.withLock { $0.externalWakeSink != nil } }
  var activeExternalWaitCount: Int { state.withLock { $0.activeExternalWaitCount } }
  var drainBatchCalls: Int { state.withLock { $0.drainBatchCalls } }

  func desktopDisplaySourceDescriptor() throws -> DisplaySourceDescriptor {
    let callback = onDescriptor.withLock { $0 }
    callback?()
    if failDescriptor {
      throw SDL3HostError.surfaceExtractionFailed("forced descriptor failure")
    }
    return descriptor
  }

  func attachDesktopExternalWakeSink(_ sink: (any MainLoopWakeSink)?) {
    state.withLock { $0.externalWakeSink = sink }
  }

  func beginDesktopDisplayLease() -> Bool {
    state.withLock { current in
      guard current.windowState.isOpen && !current.closeRequested else { return false }
      current.activeExternalWaitCount += 1
      return true
    }
  }

  func endDesktopDisplayLease() {
    let shouldTeardown = state.withLock { current -> Bool in
      precondition(current.activeExternalWaitCount > 0, "Unbalanced display lease")
      current.activeExternalWaitCount -= 1
      if current.activeExternalWaitCount == 0 && current.closeRequested
        && current.teardownCount == 0
      {
        current.teardownCount += 1
        return true
      }
      return false
    }
    if shouldTeardown {
      onClose?()
    }
  }

  func drainDesktopNonBlockingBatch(maxBatch: Int) -> NativeEventBatchResult {
    let callback = onDrainBatch.withLock { $0 }
    callback?()
    let limit = max(min(maxBatch, maxDrainBatchOverride ?? maxBatch), 1)
    let (taken, remaining) = state.withLock { current -> ([HostEvent], Bool) in
      current.drainBatchCalls += 1
      guard current.windowState.isOpen, !current.queue.isEmpty else { return ([], false) }
      let count = min(limit, current.queue.count)
      let events = Array(current.queue.prefix(count))
      current.queue.removeFirst(count)
      for event in events {
        if case .closeRequested = event {
          current.windowState.hasPendingCloseRequest = true
        }
      }
      return (events, !current.queue.isEmpty)
    }
    return NativeEventBatchResult(
      events: taken, rawDrainedCount: taken.count, hasMorePending: remaining)
  }

  var hasNonEmptyDesktopDisplayBacklog: Bool {
    state.withLock { $0.windowState.isOpen && !$0.queue.isEmpty }
  }

  func pollEvents() -> [HostEvent] {
    drainDesktopNonBlockingBatch(maxBatch: 512).events
  }

  func waitEvents(timeoutMilliseconds _: Int32) -> [HostEvent] {
    pollEvents()
  }

  func enqueueSynthetic(_ event: HostEvent) {
    let sink = state.withLock { current -> (any MainLoopWakeSink)? in
      guard current.windowState.isOpen else { return nil }
      current.queue.append(event)
      return current.externalWakeSink
    }
    sink?.signal(.synthetic)
  }

  func present(framebuffer _: HostFramebuffer) {
    state.withLock { $0.presentCount += 1 }
  }

  func requestRedraw() {
    wakeHandle.wake()
  }

  func extractNativeSurface() throws -> NativeSurfaceDescriptor {
    throw SDL3HostError.unsupportedVideoDriver(videoDriverName)
  }

  func setCursor(_: CursorStyle) {}
  func setTitle(_ title: String) { state.withLock { $0.windowState.title = title } }
  func startTextInput() {}
  func stopTextInput() {}
  func setTextInputArea(rect _: LayoutRect, cursorOffset _: Int32) {}
  func close() {
    let (stopSink, immediateTeardown) = state.withLock {
      current -> ((any MainLoopWakeSink)?, Bool) in
      let alreadyRequested = current.closeRequested
      current.closeRequested = true
      current.windowState.isOpen = false
      current.closeCount += 1
      if current.activeExternalWaitCount > 0 {
        return (alreadyRequested ? nil : current.externalWakeSink, false)
      }
      if current.teardownCount == 0 {
        current.teardownCount += 1
        return (nil, true)
      }
      return (nil, false)
    }
    stopSink?.signal(.stop)
    if immediateTeardown {
      onClose?()
    }
  }
}
