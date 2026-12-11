internal import SerenaCore

#if canImport(CSerenaMacScroll)
  internal import CSerenaMacScroll
#endif

#if os(macOS) && canImport(CSerenaMacScroll)
  private import Synchronization
#endif

/// Pure-Swift mirror of `SerenaMacScrollSample` supporting deterministic cross-platform tests.
package struct SDL3MacScrollSample: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var x: Float
  package var y: Float
  package var deltaX: Float
  package var deltaY: Float
  package var phase: UInt8
  package var momentumPhase: UInt8
  package var hasPrecise: UInt8
  package var modifiers: UInt8
  package var timestamp: Double

  package init(
    x: Float = 0.0,
    y: Float = 0.0,
    deltaX: Float = 0.0,
    deltaY: Float = 0.0,
    phase: UInt8 = 0,
    momentumPhase: UInt8 = 0,
    hasPrecise: UInt8 = 1,
    modifiers: UInt8 = 0,
    timestamp: Double = 0.0
  ) {
    self.x = x
    self.y = y
    self.deltaX = deltaX
    self.deltaY = deltaY
    self.phase = phase
    self.momentumPhase = momentumPhase
    self.hasPrecise = hasPrecise
    self.modifiers = modifiers
    self.timestamp = timestamp
  }
}

/// `@safe` macOS native `NSEvent` scroll phase and momentum capture bridge.
///
/// Wraps the isolated Objective-C local scroll monitor in `CSerenaMacScroll`, wakes the SDL3
/// event loop with zero latency when scroll events arrive, drains samples without heap churn on
/// idle frames, and guarantees the C monitor is uninstalled strictly before `SDL_DestroyWindow`
/// and before releasing the retained wake context.
@safe
package final class SDL3MacScrollBridge: Sendable {
  package static let drainBufferCapacity = 256

  #if os(macOS) && canImport(CSerenaMacScroll)
    @safe
    private struct Storage: @unchecked Sendable {
      var monitor: UnsafeMutableRawPointer?
      var wakeContext: UnsafeMutableRawPointer?
      var scratch: [SerenaMacScrollSample]
    }

    private let storage: Mutex<Storage>

    @unsafe
    private init(
      monitor: UnsafeMutableRawPointer,
      wakeContext: UnsafeMutableRawPointer
    ) {
      let buffer = [SerenaMacScrollSample](
        repeating: SerenaMacScrollSample(),
        count: Self.drainBufferCapacity
      )
      self.storage = Mutex(
        unsafe Storage(monitor: monitor, wakeContext: wakeContext, scratch: buffer)
      )
    }

    private static let wakeCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = {
      rawContext in
      guard let rawContext = unsafe rawContext else { return }
      let shared = unsafe Unmanaged<SDL3WakeHandle.SharedState>
        .fromOpaque(rawContext)
        .takeUnretainedValue()
      shared.wake()
    }
  #endif

  deinit {
    uninstall()
  }

  /// Installs a local scroll monitor bound strictly to `nsWindow`. Returns `nil` on non-macOS
  /// platforms, when `CSerenaMacScroll` is unavailable, or when `nsWindow` is null.
  static func install(
    nsWindow: NativeSurfaceHandle,
    wakeShared: SDL3WakeHandle.SharedState
  ) -> SDL3MacScrollBridge? {
    #if os(macOS) && canImport(CSerenaMacScroll)
      guard !nsWindow.isNull,
        let rawWindow = unsafe UnsafeMutableRawPointer(bitPattern: nsWindow.bitPattern)
      else {
        return nil
      }
      let wakeCtx = unsafe Unmanaged.passRetained(wakeShared).toOpaque()
      guard
        let rawMonitor = unsafe serena_mac_scroll_install(
          rawWindow,
          Self.wakeCallback,
          wakeCtx
        )
      else {
        unsafe Unmanaged<SDL3WakeHandle.SharedState>.fromOpaque(wakeCtx).release()
        return nil
      }
      return unsafe SDL3MacScrollBridge(monitor: rawMonitor, wakeContext: wakeCtx)
    #else
      _ = nsWindow
      _ = wakeShared
      return nil
    #endif
  }

  /// Drains all buffered native scroll samples in FIFO order and converts them to `HostEvent`s.
  func drainEvents() -> [HostEvent] {
    #if os(macOS) && canImport(CSerenaMacScroll)
      return storage.withLock { current -> [HostEvent] in
        guard let monitor = unsafe current.monitor else { return [] }
        let drainedCount = current.scratch.withUnsafeMutableBufferPointer { ptr -> Int in
          guard let base = ptr.baseAddress else { return 0 }
          return Int(unsafe serena_mac_scroll_drain(monitor, base, ptr.count))
        }
        guard drainedCount > 0 else { return [] }
        var events: [HostEvent] = []
        events.reserveCapacity(drainedCount)
        for index in 0..<drainedCount {
          if let scroll = Self.translateSample(current.scratch[index]) {
            events.append(.scroll(scroll))
          }
        }
        return events
      }
    #else
      return []
    #endif
  }

  /// Idempotently removes the native monitor, drains any in-flight wake callback, and releases
  /// the retained wake context. Must run strictly before `SDL_DestroyWindow`.
  func uninstall() {
    #if os(macOS) && canImport(CSerenaMacScroll)
      let pair: (monitor: UnsafeMutableRawPointer, wakeContext: UnsafeMutableRawPointer)? =
        unsafe storage.withLock { current in
          guard
            let monitor = unsafe current.monitor,
            let wakeContext = unsafe current.wakeContext
          else {
            return nil
          }
          unsafe current.monitor = nil
          unsafe current.wakeContext = nil
          current.scratch.removeAll(keepingCapacity: false)
          return unsafe (monitor, wakeContext)
        }
      guard let pair = unsafe pair else { return }
      unsafe serena_mac_scroll_uninstall(pair.monitor)
      unsafe Unmanaged<SDL3WakeHandle.SharedState>.fromOpaque(pair.wakeContext).release()
    #endif
  }

  // MARK: - Pure Sample Translation

  /// Translates a captured scroll sample into a portable `ScrollEvent`, or `nil` for zero-delta
  /// stationary samples or zero-delta non-precise phase markers.
  package static func translateSample(_ sample: SDL3MacScrollSample) -> ScrollEvent? {
    let rawX = sample.deltaX.isFinite ? sample.deltaX : 0.0
    let rawY = sample.deltaY.isFinite ? sample.deltaY : 0.0
    let isPrecise = sample.hasPrecise != 0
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
        hasNativePhases: false,
        modifiers: decodeModifiers(sample.modifiers),
        timestamp: sample.timestamp
      )
    }

    let mappedMomentum = decodeMomentumPhase(sample.momentumPhase)
    if sample.phase == 6 && mappedMomentum == .none && rawX == 0.0 && rawY == 0.0 {
      return nil
    }

    let mappedPhase: ScrollPhase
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
    return result
  }

  #if canImport(CSerenaMacScroll)
    package static var cSampleLayoutSize: Int? {
      MemoryLayout<SerenaMacScrollSample>.size
    }

    internal static func translateSample(_ raw: SerenaMacScrollSample) -> ScrollEvent? {
      translateSample(
        SDL3MacScrollSample(
          x: raw.x,
          y: raw.y,
          deltaX: raw.deltaX,
          deltaY: raw.deltaY,
          phase: raw.phase,
          momentumPhase: raw.momentumPhase,
          hasPrecise: raw.hasPrecise,
          modifiers: raw.modifiers,
          timestamp: raw.timestamp
        )
      )
    }

    package static func roundTripThroughCStruct(_ sample: SDL3MacScrollSample) -> ScrollEvent? {
      let cSample = SerenaMacScrollSample(
        x: sample.x,
        y: sample.y,
        deltaX: sample.deltaX,
        deltaY: sample.deltaY,
        phase: sample.phase,
        momentumPhase: sample.momentumPhase,
        hasPrecise: sample.hasPrecise,
        modifiers: sample.modifiers,
        timestamp: sample.timestamp
      )
      return translateSample(cSample)
    }
  #else
    package static var cSampleLayoutSize: Int? { nil }

    package static func roundTripThroughCStruct(_ sample: SDL3MacScrollSample) -> ScrollEvent? {
      translateSample(sample)
    }
  #endif
}
