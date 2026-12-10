import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#endif

#if os(macOS) && canImport(CSerenaMacDesktop)
  internal import CSerenaMacDesktop
#endif

/// Pure Carbon virtual key code and modifier translator (zero Carbon framework imports in Swift).
package enum MacCarbonKeyMap {
  package static let cmdKeyMask: UInt32 = 0x0100
  package static let shiftKeyMask: UInt32 = 0x0200
  package static let optionKeyMask: UInt32 = 0x0800
  package static let controlKeyMask: UInt32 = 0x1000

  package static func carbonModifiers(for modifiers: KeyModifiers) -> UInt32 {
    var mask: UInt32 = 0
    if modifiers.contains(.meta) { mask |= cmdKeyMask }
    if modifiers.contains(.shift) { mask |= shiftKeyMask }
    if modifiers.contains(.alt) { mask |= optionKeyMask }
    if modifiers.contains(.control) { mask |= controlKeyMask }
    return mask
  }

  package static func carbonKeyCode(for key: KeyCode) -> UInt32? {
    switch key {
    case .a: return 0x00
    case .b: return 0x0B
    case .c: return 0x08
    case .d: return 0x02
    case .e: return 0x0E
    case .f: return 0x03
    case .g: return 0x05
    case .h: return 0x04
    case .i: return 0x22
    case .j: return 0x26
    case .k: return 0x28
    case .l: return 0x25
    case .m: return 0x2E
    case .n: return 0x2D
    case .o: return 0x1F
    case .p: return 0x23
    case .q: return 0x0C
    case .r: return 0x0F
    case .s: return 0x01
    case .t: return 0x11
    case .u: return 0x20
    case .v: return 0x09
    case .w: return 0x0D
    case .x: return 0x07
    case .y: return 0x10
    case .z: return 0x06
    case .digit0: return 0x1D
    case .digit1: return 0x12
    case .digit2: return 0x13
    case .digit3: return 0x14
    case .digit4: return 0x15
    case .digit5: return 0x17
    case .digit6: return 0x16
    case .digit7: return 0x1A
    case .digit8: return 0x1C
    case .digit9: return 0x19
    case .arrowUp: return 0x7E
    case .arrowDown: return 0x7D
    case .arrowLeft: return 0x7B
    case .arrowRight: return 0x7C
    case .enter: return 0x24
    case .escape: return 0x35
    case .tab: return 0x30
    case .backspace: return 0x33
    case .delete: return 0x75
    case .home: return 0x73
    case .end: return 0x77
    case .pageUp: return 0x74
    case .pageDown: return 0x79
    case .space: return 0x31
    case .f1: return 0x7A
    case .f2: return 0x78
    case .f3: return 0x63
    case .f4: return 0x76
    case .f5: return 0x60
    case .f6: return 0x61
    case .f7: return 0x62
    case .f8: return 0x64
    case .f9: return 0x65
    case .f10: return 0x6D
    case .f11: return 0x67
    case .f12: return 0x6F
    case .unknown: return nil
    }
  }
}

/// `@safe` ref-counted in-flight handle lease preventing UAF when C bridge calls race with
/// teardown, while executing C calls strictly outside its internal mutex so stop/drain cannot
/// deadlock with callbacks.
@safe
internal final class NativeHandleLease: Sendable {
  private struct State: Sendable {
    var handleBits: UInt = 0
    var retainedWakeBits: UInt = 0
    var inFlight: Int = 0
    var isClosed: Bool = false
  }

  private let state = Mutex(State())

  internal var hasHandle: Bool {
    state.withLock { !$0.isClosed && $0.handleBits != 0 }
  }

  internal func install(handleBits: UInt, retainedWakeBits: UInt) -> Bool {
    state.withLock { current in
      guard !current.isClosed && current.handleBits == 0 else { return false }
      current.handleBits = handleBits
      current.retainedWakeBits = retainedWakeBits
      return true
    }
  }

  internal func borrow<R>(_ body: (UnsafeMutableRawPointer) -> R) -> R? {
    let bits = state.withLock { current -> UInt in
      guard !current.isClosed && current.handleBits != 0 else { return 0 }
      current.inFlight += 1
      return current.handleBits
    }
    guard bits != 0, let ptr = unsafe UnsafeMutableRawPointer(bitPattern: bits) else { return nil }
    defer { state.withLock { $0.inFlight -= 1 } }
    return unsafe body(ptr)
  }

  internal func close(
    destroyHandle: (UnsafeMutableRawPointer) -> Void,
    releaseWake: (UnsafeMutableRawPointer) -> Void
  ) {
    let taken = state.withLock { current -> (handle: UInt, wake: UInt) in
      current.isClosed = true
      let h = current.handleBits
      let w = current.retainedWakeBits
      current.handleBits = 0
      current.retainedWakeBits = 0
      return (h, w)
    }
    while state.withLock({ $0.inFlight > 0 }) {
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        _ = sched_yield()
      #endif
    }
    if taken.handle != 0, let ptr = unsafe UnsafeMutableRawPointer(bitPattern: taken.handle) {
      unsafe destroyHandle(ptr)
    }
    if taken.wake != 0, let wPtr = unsafe UnsafeMutableRawPointer(bitPattern: taken.wake) {
      unsafe releaseWake(wPtr)
    }
  }
}

/// Shared wake callback box bridging C function pointers cleanly into Swift closures.
@safe
internal final class MacWakeCallbackBox: Sendable {
  private let callback = Mutex<(@Sendable () -> Void)?>(nil)

  init(_ handler: (@Sendable () -> Void)? = nil) {
    self.callback.withLock { $0 = handler }
  }

  func setHandler(_ handler: (@Sendable () -> Void)?) {
    callback.withLock { $0 = handler }
  }

  func invoke() {
    let fn = callback.withLock { $0 }
    fn?()
  }

  #if os(macOS) && canImport(CSerenaMacDesktop)
    static let cWakeThunk: SerenaMacDesktopWakeFn = { context in
      guard let context = unsafe context else { return }
      let box = unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(context).takeUnretainedValue()
      box.invoke()
    }
  #endif
}

/// Snapshot read lock-free from `CVDisplayLink`.
@frozen
public struct DisplayLinkSample: BitwiseCopyable, Sendable, Equatable {
  public let targetScanoutSeconds: Double
  public let firedAtSeconds: Double
  public let nominalRefreshHz: Double
  public let tickCount: UInt64

  @inlinable
  public init(
    targetScanoutSeconds: Double,
    firedAtSeconds: Double,
    nominalRefreshHz: Double,
    tickCount: UInt64
  ) {
    self.targetScanoutSeconds = targetScanoutSeconds.isFinite ? targetScanoutSeconds : 0.0
    self.firedAtSeconds = firedAtSeconds.isFinite ? firedAtSeconds : 0.0
    self.nominalRefreshHz =
      (nominalRefreshHz.isFinite && nominalRefreshHz > 0.0) ? nominalRefreshHz : 60.0
    self.tickCount = tickCount
  }
}

/// Thermal pressure tier reported by the OS power/thermal subsystem.
@frozen
public enum ThermalLevel: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case nominal = 0
  case fair = 1
  case serious = 2
  case critical = 3
}

/// Live OS display refresh rate, Low Power Mode, and thermal pressure snapshot.
@frozen
public struct DisplayEnvironmentInfo: BitwiseCopyable, Sendable, Equatable {
  public let maxRefreshHz: Double
  public let isLowPowerMode: Bool
  public let thermalState: ThermalLevel

  @inlinable
  public init(
    maxRefreshHz: Double = 60.0,
    isLowPowerMode: Bool = false,
    thermalState: ThermalLevel = .nominal
  ) {
    self.maxRefreshHz =
      (maxRefreshHz.isFinite && maxRefreshHz >= 1.0 && maxRefreshHz <= 480.0)
      ? maxRefreshHz : 60.0
    self.isLowPowerMode = isLowPowerMode
    self.thermalState = thermalState
  }
}

/// `@safe` leaf owning a macOS `CVDisplayLink` handle and lock-free snapshot reader.
@safe
package final class MacDisplayLinkBridge: Sendable {
  private let wakeBox = MacWakeCallbackBox()
  private let lease = NativeHandleLease()
  private let runningFlag = Atomic<Bool>(false)

  package init(onTick: (@Sendable () -> Void)? = nil) {
    wakeBox.setHandler(onTick)
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let wakePtr = unsafe Unmanaged.passRetained(wakeBox).toOpaque()
      let raw = unsafe serena_mac_displaylink_create(MacWakeCallbackBox.cWakeThunk, wakePtr)
      if let ptr = unsafe raw {
        let installed = lease.install(
          handleBits: UInt(bitPattern: ptr), retainedWakeBits: UInt(bitPattern: wakePtr)
        )
        if !installed {
          unsafe serena_mac_displaylink_destroy(ptr)
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
        }
      } else {
        unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wakePtr).release()
      }
    #endif
  }

  deinit {
    destroy()
  }

  package var isAvailable: Bool { lease.hasHandle }
  package var isRunning: Bool { runningFlag.load(ordering: .acquiring) }

  package func setOnTick(_ handler: (@Sendable () -> Void)?) {
    wakeBox.setHandler(handler)
  }

  @discardableResult
  package func start() -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let ok = unsafe lease.borrow { ptr in unsafe serena_mac_displaylink_start(ptr) != 0 } ?? false
      if ok { runningFlag.store(true, ordering: .releasing) }
      return ok
    #else
      return false
    #endif
  }

  @discardableResult
  package func stop() -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      let ok = unsafe lease.borrow { ptr in unsafe serena_mac_displaylink_stop(ptr) != 0 } ?? false
      runningFlag.store(false, ordering: .releasing)
      return ok
    #else
      return false
    #endif
  }

  package func readSnapshot() -> DisplayLinkSample? {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return unsafe lease.borrow { ptr -> DisplayLinkSample? in
        var raw = SerenaMacDisplayLinkSnapshot(
          target_scanout_seconds: 0, fired_at_seconds: 0, nominal_refresh_hz: 60.0, tick_count: 0
        )
        guard unsafe serena_mac_displaylink_read_snapshot(ptr, &raw) != 0 else { return nil }
        return DisplayLinkSample(
          targetScanoutSeconds: raw.target_scanout_seconds,
          firedAtSeconds: raw.fired_at_seconds,
          nominalRefreshHz: raw.nominal_refresh_hz,
          tickCount: raw.tick_count
        )
      } ?? nil
    #else
      return nil
    #endif
  }

  /// Writes a deterministic test snapshot via the exact C11 atomic seqlock path.
  @discardableResult
  package func simulateTickForTesting(
    targetScanoutSeconds: Double,
    firedAtSeconds: Double,
    nominalRefreshHz: Double
  ) -> Bool {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return unsafe lease.borrow { ptr in
        unsafe serena_mac_displaylink_simulate_tick(
          ptr, targetScanoutSeconds, firedAtSeconds, nominalRefreshHz
        ) != 0
      } ?? false
    #else
      _ = targetScanoutSeconds
      _ = firedAtSeconds
      _ = nominalRefreshHz
      return false
    #endif
  }

  package func destroy() {
    runningFlag.store(false, ordering: .releasing)
    wakeBox.setHandler(nil)
    #if os(macOS) && canImport(CSerenaMacDesktop)
      unsafe lease.close(
        destroyHandle: { ptr in unsafe serena_mac_displaylink_destroy(ptr) },
        releaseWake: { wPtr in
          unsafe Unmanaged<MacWakeCallbackBox>.fromOpaque(wPtr).release()
        }
      )
    #endif
  }

  /// Queries live macOS refresh rate, Low Power Mode, and thermal pressure state.
  package static func queryEnvironment() -> DisplayEnvironmentInfo {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      var raw = SerenaMacDisplayEnvInfo(
        max_refresh_hz: 60.0, is_low_power_mode: 0, thermal_state: 0
      )
      guard unsafe serena_mac_displaylink_query_env(&raw) != 0 else {
        return DisplayEnvironmentInfo()
      }
      let thermal = ThermalLevel(rawValue: raw.thermal_state) ?? .nominal
      return DisplayEnvironmentInfo(
        maxRefreshHz: raw.max_refresh_hz,
        isLowPowerMode: raw.is_low_power_mode != 0,
        thermalState: thermal
      )
    #else
      return DisplayEnvironmentInfo()
    #endif
  }
}
