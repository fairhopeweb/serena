internal import SerenaCore
package import SerenaHostSPI
private import Synchronization

#if os(macOS)
  internal import SerenaMacWindow
#endif

/// Pure-Swift macOS native `NSEvent` scroll phase and momentum capture bridge backed by
/// `SerenaMacWindow.MacScrollMonitor`.
package final class SDL3MacScrollBridge: Sendable {
  package static let drainBufferCapacity = 256

  private let monitor: Mutex<(any MacScrollMonitorHandle)?>

  private init(monitor: any MacScrollMonitorHandle) {
    self.monitor = Mutex(monitor)
  }

  deinit {
    uninstall()
  }

  /// Installs a local scroll monitor bound strictly to `nsWindow`. Returns `nil` on non-macOS
  /// platforms or when `nsWindow` is null / invalid.
  static func install(
    nsWindow: NativeSurfaceHandle,
    drawsWhileInactive: Bool = false,
    wakeShared: SDL3WakeHandle.SharedState
  ) -> SDL3MacScrollBridge? {
    #if os(macOS)
      guard !nsWindow.isNull,
        let handle = MacScrollMonitor.install(
          window: nsWindow, drawsWhileInactive: drawsWhileInactive, wake: { wakeShared.wake() }
        )
      else {
        return nil
      }
      return SDL3MacScrollBridge(monitor: handle)
    #else
      _ = nsWindow
      _ = wakeShared
      return nil
    #endif
  }

  /// Drains all buffered native scroll samples in FIFO order and converts them to `HostEvent`s.
  func drainEvents() -> [HostEvent] {
    let active = monitor.withLock { $0 }
    guard let active else { return [] }
    let samples = active.drainSamples(maxCount: Self.drainBufferCapacity)
    guard !samples.isEmpty else { return [] }
    var events: [HostEvent] = []
    events.reserveCapacity(samples.count)
    for sample in samples {
      switch sample {
      case .scroll(let sample):
        if let scroll = Self.translateSample(sample) { events.append(.scroll(scroll)) }
      case .magnify(let event): events.append(.magnify(event))
      case .modifiersChanged(let flags): events.append(.modifiersChanged(flags))
      case .pointer(let event): events.append(.pointer(event))
      }
    }
    return events
  }

  /// Idempotently removes the native monitor. Must run strictly before `SDL_DestroyWindow`.
  func uninstall() {
    let existing = monitor.withLock { current -> (any MacScrollMonitorHandle)? in
      let old = current
      current = nil
      return old
    }
    existing?.uninstall()
  }

  // MARK: - Pure Sample Translation

  /// Translates a captured scroll sample into a portable `ScrollEvent`, or `nil` for zero-delta
  /// stationary samples or zero-delta non-precise phase markers.
  package static func translateSample(_ sample: MacScrollSample) -> ScrollEvent? {
    let rawX = sample.deltaX.isFinite ? sample.deltaX : 0.0
    let rawY = sample.deltaY.isFinite ? sample.deltaY : 0.0
    let isPrecise = sample.isPrecise
    if !isPrecise {
      guard rawX != 0.0 || rawY != 0.0 else {
        return nil
      }
      let scale = SDL3EventTranslator.defaultScrollLinePixels
      let deltaX: Float = rawX == 0.0 ? 0.0 : rawX * scale
      let deltaY: Float = rawY == 0.0 ? 0.0 : rawY * scale
      return ScrollEvent(
        position: SIMD2(sample.x, sample.y),
        delta: SIMD2(deltaX, deltaY),
        phase: .discrete,
        momentumPhase: .none,
        isPrecise: false,
        isDirectionInvertedFromDevice: sample.isDirectionInvertedFromDevice,
        velocity: sample.velocity * scale,
        hasNativePhases: false,
        modifiers: decodeModifiers(sample.modifiers),
        timestamp: sample.timestamp
      )
    }

    let mappedMomentum = decodeMomentumPhase(sample.momentumPhase)
    if sample.phase == 6 && mappedMomentum == .none && rawX == 0.0 && rawY == 0.0 {
      return nil
    }

    let mappedPhase: ScrollInputPhase
    if mappedMomentum != .none {
      mappedPhase = .momentum
    } else {
      switch sample.phase {
      case 1:
        mappedPhase = .mayBegin
      case 2:
        mappedPhase = .began
      case 3:
        mappedPhase = .changed
      case 4:
        mappedPhase = .ended
      case 5:
        mappedPhase = .cancelled
      default:
        mappedPhase = .changed
      }
    }

    let deltaX: Float = rawX == 0.0 ? 0.0 : rawX
    let deltaY: Float = rawY == 0.0 ? 0.0 : rawY
    let hasValidPhase = sample.phase >= 1 && sample.phase <= 6
    let hasNativePhases = hasValidPhase || mappedMomentum != .none

    return ScrollEvent(
      position: SIMD2(sample.x, sample.y),
      delta: SIMD2(deltaX, deltaY),
      phase: mappedPhase,
      momentumPhase: mappedMomentum,
      isPrecise: true,
      isDirectionInvertedFromDevice: sample.isDirectionInvertedFromDevice,
      velocity: sample.velocity,
      hasNativePhases: hasNativePhases,
      modifiers: decodeModifiers(sample.modifiers),
      timestamp: sample.timestamp
    )
  }

  package static func decodeMomentumPhase(_ raw: UInt8) -> ScrollMomentumPhase {
    switch raw {
    case 1:
      return .began
    case 2:
      return .changed
    case 3:
      return .ended
    case 4:
      return .cancelled
    default:
      return .none
    }
  }

  package static func decodeModifiers(_ mask: UInt8) -> KeyModifiers {
    var result: KeyModifiers = []
    if (mask & (1 << 0)) != 0 { result.insert(.shift) }
    if (mask & (1 << 1)) != 0 { result.insert(.control) }
    if (mask & (1 << 2)) != 0 { result.insert(.alt) }
    if (mask & (1 << 3)) != 0 { result.insert(.meta) }
    if (mask & (1 << 4)) != 0 { result.insert(.capsLock) }
    return result
  }
}
