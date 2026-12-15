package import SerenaCore
package import SerenaLayout

/// Thermal pressure tier reported by the OS power/thermal subsystem.
@frozen
package enum ThermalLevel: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable {
  case nominal = 0
  case fair = 1
  case serious = 2
  case critical = 3
}

/// Live OS display refresh rate, Low Power Mode, thermal pressure, and EDR headroom snapshot.
@frozen
package struct DisplayEnvironmentInfo: BitwiseCopyable, Sendable, Equatable {
  package let maxRefreshHz: Double
  package let isLowPowerMode: Bool
  package let thermalState: ThermalLevel
  package let edrHeadroom: Float

  @inlinable
  package init(
    maxRefreshHz: Double = 60.0,
    isLowPowerMode: Bool = false,
    thermalState: ThermalLevel = .nominal,
    edrHeadroom: Float = 1.0
  ) {
    self.maxRefreshHz =
      (maxRefreshHz.isFinite && maxRefreshHz >= 1.0 && maxRefreshHz <= 480.0)
      ? maxRefreshHz : 60.0
    self.isLowPowerMode = isLowPowerMode
    self.thermalState = thermalState
    self.edrHeadroom = (edrHeadroom.isFinite && edrHeadroom >= 1.0) ? edrHeadroom : 1.0
  }
}

/// Atomic scanout timestamp snapshot published by a platform display link.
@frozen
package struct DisplayLinkSample: BitwiseCopyable, Sendable, Equatable {
  package let targetScanoutSeconds: Double
  package let firedAtSeconds: Double
  package let nominalRefreshHz: Double
  package let tickCount: UInt64

  @inlinable
  package init(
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

/// Platform-neutral handle managing a macOS `CADisplayLink` instance.
package protocol MacDisplayLinkHandle: AnyObject, Sendable {
  var isAvailable: Bool { get }
  var isRunning: Bool { get }

  func setOnTick(_ handler: (@Sendable () -> Void)?)
  @discardableResult
  func start() -> Bool
  @discardableResult
  func stop() -> Bool
  func readSnapshot() -> DisplayLinkSample?
  @discardableResult
  func simulateTickForTesting(
    targetScanoutSeconds: Double,
    firedAtSeconds: Double,
    nominalRefreshHz: Double
  ) -> Bool
  func invalidate()
}

/// Platform-neutral handle owning a local macOS scroll-wheel monitor bound to an `NSWindow`.
package protocol MacScrollMonitorHandle: AnyObject, Sendable {
  var frontChromeLayer: NativeSurfaceHandle? { get }
  func presentChrome(_ regions: [FrontChromeRegion])
  func configureSurfaces(_ placements: [NativeSurfacePlacement])
  func matchShortcuts(_ matches: (@Sendable (KeyEvent) -> Bool)?)
  var hasFocusedChild: Bool { get }
  func drainSamples(maxCount: Int) -> [MacInputSample]
  func uninstall()
}

/// Platform-neutral handle owning regional click-through pointer monitors for a floating panel.
package protocol MacInputRegionHandle: AnyObject, Sendable {
  func update(
    regions: InputRegionRects,
    passThroughDefault: Bool,
    on window: NativeSurfaceHandle
  )
  func invalidate()
}
